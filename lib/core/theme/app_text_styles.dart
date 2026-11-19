import 'package:flutter/material.dart';

/// The type ramp, one entry per text style in the Figma library
/// "SMART CoMM-R — Mobile". Names match the Figma style names so a component
/// can be built by lookup rather than by reading numbers off a mock.
///
/// CONFLICT (flagged): this ramp is materially smaller than the one it
/// replaces. Body text goes 16 → 14, labels 14 → 12, and the smallest styles
/// are 10 and 8. The previous scale was sized one notch *above* Material on
/// purpose — reading distance is arm's length, while walking, often through a
/// scratched screen protector (DESIGN_SYSTEM.md §1). Resolution pending; the
/// Hausa 360×640 suite is the thing that will tell us whether it fits.
///
/// **Variable fonts.** Both families are single-file variable fonts, so weight
/// comes from the `wght` axis. `fontWeight` alone does not reliably drive that
/// axis, so every style sets `fontVariations` as well — the two must agree.
///
/// **`Inter` vs `JetBrainsMono`.** JetBrains Mono does not contain the Hausa
/// hooked consonants (ɓ ɗ ƙ Ɓ Ɗ Ƙ) — see tool/hausa_glyph_audit.py. The three
/// mono styles are therefore for digits, codes and identifiers only, never for
/// a localized string. test/core/mono_usage_test.dart enforces that.
abstract final class AppTextStyles {
  static const _inter = 'Inter';
  static const _mono = 'JetBrainsMono';

  static TextStyle _s(
    String family,
    double size,
    int weight, {
    double? height,
    double? letterSpacing,
  }) =>
      TextStyle(
        fontFamily: family,
        fontSize: size,
        fontWeight: FontWeight.values[(weight ~/ 100) - 1],
        fontVariations: [FontVariation('wght', weight.toDouble())],
        height: height,
        letterSpacing: letterSpacing,
      );

  // -- headings ---------------------------------------------------------------
  /// The wizard's one question per screen.
  static final question = _s(_inter, 23, 800, height: 1.18, letterSpacing: -0.5);
  static final screenTitle = _s(_inter, 20, 800, letterSpacing: -0.4);
  static final sectionTitle = _s(_inter, 16, 800, letterSpacing: -0.2);
  static final brandMark = _s(_inter, 22, 800);

  // -- body -------------------------------------------------------------------
  static final body = _s(_inter, 14, 400, height: 1.5);
  static final cardBody = _s(_inter, 13.5, 400, height: 1.5);
  static final subtitle = _s(_inter, 13, 400);
  static final helper = _s(_inter, 11.5, 400, height: 1.5);
  static final helperStrong = _s(_inter, 11.5, 600);
  static final helperBold = _s(_inter, 11.5, 700);

  // -- titles within surfaces -------------------------------------------------
  static final tileTitle = _s(_inter, 14.5, 700);
  static final rowTitle = _s(_inter, 14, 700);
  static final cardTitle = _s(_inter, 13.5, 700);

  // -- controls ---------------------------------------------------------------
  static final buttonLabel = _s(_inter, 16, 700);
  static final controlLabel = _s(_inter, 15, 700);
  static final fieldValue = _s(_inter, 15, 400);
  static final chip = _s(_inter, 13, 600);

  // -- labels -----------------------------------------------------------------
  static final label = _s(_inter, 12, 600);
  static final labelBold = _s(_inter, 12, 700);
  static final labelStrong = _s(_inter, 13, 600);
  static final labelSmall = _s(_inter, 11, 400);
  static final navLabel = _s(_inter, 10, 700);
  static final navLabelMuted = _s(_inter, 10, 500);

  /// Drawn upper-case in the design. **Call sites do not upper-case localized
  /// strings.** Dart's `toUpperCase()` is not locale-aware, and acquiring a
  /// class of casing bug for a typographic effect is a bad trade — the size,
  /// weight and letter spacing carry the treatment on their own. Reserve any
  /// actual upper-casing for strings the app authors itself, never for l10n.
  static final overline = _s(_inter, 11, 700, letterSpacing: 0.5);
  static final badgeMicro = _s(_inter, 8, 700, letterSpacing: 0.4);

  // -- numerals ---------------------------------------------------------------
  static final count = _s(_inter, 24, 800);
  static final keypadDigit = _s(_inter, 22, 700);

  /// JetBrains Mono. Digits and identifiers only — see the class doc.
  static final mono = _s(_mono, 13, 500);
  static final monoStrong = _s(_mono, 13, 700);
  static final stepperValue = _s(_mono, 34, 700, letterSpacing: -0.5);
}
