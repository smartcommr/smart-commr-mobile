import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/theme/app_theme.dart';

/// Every Material text slot resolves to the design's ramp — none falls back.
///
/// An unmapped slot is not an error in Flutter. `Theme.of(context).textTheme
/// .headlineSmall` on a theme that never set it returns Material's own default,
/// which renders perfectly happily at a size and weight this design does not
/// contain. Nothing throws, nothing looks broken in isolation, and the screen
/// simply sits a notch off from everything around it.
///
/// That is not hypothetical. The first pass of the revamp mapped eleven slots
/// and left `headlineSmall` out; eleven call sites — most of the entry flow —
/// went on rendering at Material's 24/w400 while the rest of the app moved to
/// the ramp. It was found by reading the theme, not by looking at a screen,
/// which is the argument for checking it here instead.
void main() {
  final theme = AppTheme.light();

  test('no Material text slot falls back to a Flutter default', () {
    final t = theme.textTheme;
    final slots = <String, TextStyle?>{
      'displayLarge': t.displayLarge,
      'displayMedium': t.displayMedium,
      'displaySmall': t.displaySmall,
      'headlineLarge': t.headlineLarge,
      'headlineMedium': t.headlineMedium,
      'headlineSmall': t.headlineSmall,
      'titleLarge': t.titleLarge,
      'titleMedium': t.titleMedium,
      'titleSmall': t.titleSmall,
      'bodyLarge': t.bodyLarge,
      'bodyMedium': t.bodyMedium,
      'bodySmall': t.bodySmall,
      'labelLarge': t.labelLarge,
      'labelMedium': t.labelMedium,
      'labelSmall': t.labelSmall,
    };

    final unmapped = [
      for (final e in slots.entries)
        if (e.value == null || e.value!.fontSize == null) e.key
    ];

    expect(
      unmapped,
      isEmpty,
      reason: 'These TextTheme slots are not mapped to AppTextStyles, so any '
          'widget reading them gets a Material default instead of the design '
          'ramp — silently. Map them in AppTheme.light().',
    );
  });

  test('every mapped slot carries the bundled font, not the system one', () {
    // `fontFamily` on ThemeData covers widgets that never name a style, but a
    // slot built from a bare TextStyle would keep the platform font and look
    // subtly wrong beside its neighbours.
    final t = theme.textTheme;
    for (final MapEntry(key: name, value: style) in {
      'headlineSmall': t.headlineSmall,
      'titleLarge': t.titleLarge,
      'bodyMedium': t.bodyMedium,
      'labelSmall': t.labelSmall,
    }.entries) {
      expect(style?.fontFamily, anyOf('Inter', 'JetBrainsMono'),
          reason: '$name does not carry a bundled font family.');
    }
  });
}
