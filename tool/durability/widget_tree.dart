// Dumps a running app's widget tree over the Dart VM Service.
//
//   flutter run -d emulator-5554 --dart-define=INSTANCE_URL=... &
//   dart run tool/durability/widget_tree.dart <ws-uri> /tmp/tree.txt
//   grep -oE 'Text\("[^"]+"' /tmp/tree.txt | sort -u
//
// The ws-uri comes from the `flutter run` banner ("A Dart VM Service on … is
// available at: http://127.0.0.1:PORT/TOKEN/"); convert it by swapping the
// scheme and appending `ws`:
//
//   ws://127.0.0.1:PORT/TOKEN/ws
//
// ## Why this exists
//
// `uiautomator dump` is how the rest of this harness reads the screen, and it
// has one blind spot that no amount of care works around: **a text field's
// label is invisible to it**. Flutter hands the label to Android as
// `hintText`, and the dump has no column for hints — the box arrives with an
// empty `content-desc` and `NAF="true"` (see `ui_fill` in adb_lib.sh). And
// FLAG_SECURE makes `screencap` a black rectangle, so there is no reading it
// off a picture either.
//
// That was fine until a tool needed a field label to be *the thing under
// test*. MOB-05's reason prompt re-words itself with the derived quadrant
// ("Why they are key" / "Why they are influential" / …, M-MOB05-020), and
// Phase 6 shipped it verified only by widget tests, with the on-device claim
// left explicitly unmade. This closes that gap: the widget tree is what the
// app actually built, labels included, in whichever language it is running.
//
// ## Why not `flutter run`'s `w` key
//
// Same dump, but the key commands need a TTY on stdin, and a scripted session
// has none — Flutter disables them without one, silently. Piping through a
// FIFO does not help. This calls the same service extension directly.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln('usage: dart run widget_tree.dart <ws-uri> <out-file>');
    exit(64);
  }

  final socket = await WebSocket.connect(args[0]);
  var id = 0;
  final pending = <String, Completer<Map<String, dynamic>>>{};

  socket.listen((raw) {
    final msg = jsonDecode(raw as String) as Map<String, dynamic>;
    pending.remove(msg['id']?.toString())?.complete(msg);
  });

  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, dynamic> params = const {},
  ]) {
    final rid = (++id).toString();
    final completer = Completer<Map<String, dynamic>>();
    pending[rid] = completer;
    socket.add(jsonEncode(
      {'jsonrpc': '2.0', 'id': rid, 'method': method, 'params': params},
    ));
    return completer.future.timeout(const Duration(seconds: 30));
  }

  final vm = await call('getVM');
  final isolates =
      (vm['result']['isolates'] as List).cast<Map<String, dynamic>>();
  final main = isolates.firstWhere(
    (i) => (i['name'] as String).contains('main'),
    orElse: () => isolates.first,
  );

  final dump =
      await call('ext.flutter.debugDumpApp', {'isolateId': main['id']});
  final tree =
      (dump['result'] as Map<String, dynamic>?)?['data'] as String? ??
          jsonEncode(dump);
  File(args[1]).writeAsStringSync(tree);
  stdout.writeln('wrote ${tree.length} chars to ${args[1]}');
  await socket.close();
}
