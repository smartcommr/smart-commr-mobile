import 'dart:io';

import 'fault_server.dart';

/// Standalone entry point for the fault server (BUILD_PLAN 2.7 / 5.8).
///
///   dart run tool/fault_server/main.dart
///   dart run tool/fault_server/main.dart --port 8099 --fault wipe
///   dart run tool/fault_server/main.dart --fault serverError:3 --fault timeout:1
///
/// Binds `0.0.0.0` by default so a handset on the same network can be pointed
/// at it in the server-setup screen. Faults armed on the command line apply
/// from the first request; the rest is driven over the control plane:
///
///   curl -s -X POST http://<lan-ip>:8099/__fault \
///        -H 'Content-Type: application/json' -d '{"fault":"wipe","times":1}'
///   curl -s http://<lan-ip>:8099/__state
///   curl -s -X POST http://<lan-ip>:8099/__reset
///
/// Tests do not use this file — they call [FaultServer.start] in-process.
Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.write(_usage);
    return;
  }

  final int port;
  final String host;
  final List<(Fault, int)> faults;
  try {
    port = int.parse(_option(args, '--port') ?? '8099');
    host = _option(args, '--host') ?? '0.0.0.0';
    faults = _faults(args);
  } on FormatException catch (e) {
    stderr.writeln(e.message);
    stderr.write(_usage);
    exitCode = 64; // EX_USAGE
    return;
  }

  final server = await FaultServer.start(
    port: port,
    host: (await InternetAddress.lookup(host)).first,
  );
  for (final (fault, times) in faults) {
    server.inject(fault, times: times);
    stdout.writeln('armed ${fault.name}'
        '${times == faultAlways ? ' (until cleared)' : ' × $times'}');
  }

  stdout
    ..writeln('fault server listening on ${server.baseUrl}')
    ..writeln('point the app at it in Settings → server, or:')
    ..writeln('  INSTANCE_URL=${server.baseUrl} bash tool/durability/run.sh')
    ..writeln('control: POST /__fault · POST /__reset · GET /__state')
    ..writeln('ctrl-c to stop');

  // Leave the isolate alive on the server's socket; ctrl-c ends the process.
  await ProcessSignal.sigint.watch().first;
  await server.stop();
  stdout.writeln('stopped');
}

String? _option(List<String> args, String name) {
  for (var i = 0; i < args.length; i++) {
    if (args[i] == name && i + 1 < args.length) return args[i + 1];
    if (args[i].startsWith('$name=')) return args[i].substring(name.length + 1);
  }
  return null;
}

/// `--fault name` or `--fault name:times`, repeatable. `times` of 0 means
/// "until cleared", which reads better on a command line than -1.
List<(Fault, int)> _faults(List<String> args) {
  final parsed = <(Fault, int)>[];
  for (var i = 0; i < args.length; i++) {
    final String spec;
    if (args[i] == '--fault' && i + 1 < args.length) {
      spec = args[++i];
    } else if (args[i].startsWith('--fault=')) {
      spec = args[i].substring('--fault='.length);
    } else {
      continue;
    }

    final parts = spec.split(':');
    final fault = Fault.values
        .where((f) => f.name == parts.first)
        .cast<Fault?>()
        .firstOrNull;
    if (fault == null) {
      throw FormatException('unknown fault "${parts.first}" — known: '
          '${Fault.values.map((f) => f.name).join(', ')}');
    }
    final times = parts.length > 1 ? int.tryParse(parts[1]) : 1;
    if (times == null) throw FormatException('bad repeat count in "$spec"');
    parsed.add((fault, times == 0 ? faultAlways : times));
  }
  return parsed;
}

const _usage = '''
usage: dart run tool/fault_server/main.dart [options]

  --port <n>            port to bind (default 8099)
  --host <addr>         address to bind (default 0.0.0.0)
  --fault <name[:n]>    arm a fault for n requests (0 = until cleared);
                        repeatable
  -h, --help            this message

faults: timeout, serverError, shortTtlToken, unknownSchema, wipe
''';
