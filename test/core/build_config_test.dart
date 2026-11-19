import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/env/build_config.dart';

/// Build-time configuration (BUILD_PLAN 11.6).
void main() {
  test('BuildConfig.appVersion matches pubspec.yaml', () {
    // The whole reason `appVersion` is allowed to be a hand-written constant.
    // Flutter cannot read the pubspec version at runtime without
    // `package_info_plus`, and 11.2b already declined three packages for one
    // boolean — so the duplication is deliberate and this test is the thing that
    // makes it safe. A version bumped in one place and not the other means a
    // supervisor reads out a number that does not identify the build they have.
    final pubspec = File('pubspec.yaml').readAsLinesSync();
    final line = pubspec.firstWhere((l) => l.startsWith('version:'));
    final declared = line.split(':').last.trim();

    expect(
      BuildConfig.appVersion,
      declared,
      reason: 'pubspec.yaml says "$declared" but BuildConfig.appVersion says '
          '"${BuildConfig.appVersion}". Update lib/env/build_config.dart to match, '
          'and note that the About screen shows this to people who are trying to '
          'tell you which build they are running.',
    );
  });
}
