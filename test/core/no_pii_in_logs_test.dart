import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// "No PII in logs" as a machine check (BUILD_PLAN 12.5, M-NFR-005).
///
/// The app already holds this discipline in two places, and neither survives on
/// its own:
///
/// * [DiagLog] asserts that a detail value is a scalar and that a string is
///   under 120 characters. **Asserts are stripped in release builds**, so what
///   they buy is a loud failure in development, not a guarantee about a shipped
///   APK. The tests beside them in `diagnostics_service_test.dart` are what make
///   them real.
/// * `lib/` contains no `print` or `debugPrint`. That is the part with nothing
///   holding it in place, and it is the part that matters most on a handset —
///   which is what this file is for.
///
/// **Why `debugPrint` is the dangerous one.** Its name reads like a
/// debug-only call and it is not: `debugPrint` writes to stdout in release
/// builds exactly as in debug, so it reaches `adb logcat` on a shipped phone.
/// Any process with READ_LOGS can read it, and on a rooted or OEM-instrumented
/// handset that is not a hypothetical. Phase 5's diagnosis is precisely how this
/// gets introduced: the way that sync bug was finally found was tagged
/// `debugPrint`s through `syncNow`/`_run`/`_nextBatch` printing queue contents
/// and record ids — the right tool for that afternoon, and a data leak if one is
/// left behind. They were all removed. This test is what notices the next one.
void main() {
  final dartFiles = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      // Generated localizations are not hand-written and carry no logging.
      .where((f) => !f.path.contains('/l10n/gen/'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  test('nothing in lib/ prints to the device log', () {
    // `debugPrint` and a bare `print`. `FlutterError.reportError` is
    // deliberately NOT matched: DiagLog uses it, under `kDebugMode`, to report
    // its own dropped writes, and it names the detail *keys* rather than their
    // values (see the comment there — a diagnostics buffer that cannot report
    // its own failure is worse than none, because it is trusted).
    final printCall = RegExp(r'(?<![\w.])(debugPrint|print)\s*\(');

    final offenders = <String, List<String>>{};
    for (final file in dartFiles) {
      final hits = <String>[];
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        final code = line.trimLeft();
        // A mention in a comment is usually a note explaining why something is
        // *not* printed, which is the behaviour to encourage.
        if (code.startsWith('//') || code.startsWith('///')) continue;
        if (printCall.hasMatch(line)) hits.add('  line ${i + 1}: $code');
      }
      if (hits.isNotEmpty) offenders[file.path] = hits;
    }

    expect(
      offenders,
      isEmpty,
      reason: 'These files write to the device log (M-NFR-005). `debugPrint` is '
          'not debug-only — it prints in release builds too, so anything passed '
          'to it is readable through `adb logcat` on a shipped handset holding '
          'household data about real families.\n\nUse `DiagLog`, which takes an '
          'event code and measurements and asserts on anything that looks like '
          'content. If you need a print to diagnose something, it belongs in the '
          'session that needed it and not in a commit.\n\n'
          '${offenders.entries.map((e) => '${e.key}\n${e.value.join('\n')}').join('\n\n')}',
    );
  });

  test('the sole reportError is the one that reports a dropped diagnostic', () {
    // `FlutterError.reportError` reaches the console, `flutter run`, logcat and
    // any installed `FlutterError.onError`. There is one legitimate use of it in
    // this app and it is guarded by `kDebugMode`; a second one appearing
    // somewhere else is worth a look, because that reach is exactly what makes
    // it a leak if it is handed content.
    final users = dartFiles
        .where((f) => f.readAsStringSync().contains('FlutterError.reportError'))
        .map((f) => f.path)
        .toList();

    expect(users, ['lib/core/diagnostics/diag_log.dart']);
  });

  test('backups stay switched off in the manifest', () {
    // Not strictly a logging check, but the same class of exposure and the same
    // reason for being a test: `allowBackup` defaults to **true**, so this is a
    // line that has to be present rather than a setting that has to be changed.
    // A Flutter upgrade that regenerates the manifest, or a merge that resolves
    // it carelessly, removes it silently — and the symptom is nothing at all,
    // until an encrypted store and a media vault turn up in somebody's Google
    // account.
    final manifest =
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

    expect(
      manifest.contains('android:allowBackup="false"'),
      isTrue,
      reason: 'android/app/src/main/AndroidManifest.xml no longer sets '
          'android:allowBackup="false". The attribute defaults to true, so its '
          'absence means the SQLCipher store, the media vault and '
          'shared_preferences are all eligible for Android cloud backup and for '
          '`adb backup` (M-NFR-005, BUILD_PLAN 12.5).',
    );
  });
}
