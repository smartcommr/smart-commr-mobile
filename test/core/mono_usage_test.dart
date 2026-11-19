import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// JetBrains Mono cannot render Hausa. This test keeps Hausa away from it.
///
/// The UI revamp bundled two fonts from the Figma library. Inter carries the
/// Hausa Boko hooked consonants — ɓ ɗ ƙ and their capitals — and was audited
/// before adoption. **JetBrains Mono does not.** It maps 976 codepoints and
/// none of the six; `tool/hausa_glyph_audit.py` records this and classifies it
/// `numeric` for exactly that reason.
///
/// That is fine for what the design uses it for: a tally total, a build id, a
/// diagnostics line. It is a disaster for a sentence, because the failure is
/// silent and invisible in English. `AppLocalizations.of(context).someLabel`
/// rendered in `AppTextStyles.mono` looks perfect in `en` and comes out as a
/// row of tofu boxes in `ha` — and no widget test would catch it, because they
/// assert on the string, and the string is fine. It is the glyphs that are
/// missing.
///
/// So the rule is structural rather than visual: the three mono styles may only
/// be named in files that display numbers, codes and identifiers. It is the
/// same shape of check as `status_palette_test.dart`, and for the same reason —
/// an invariant a person has to remember is one that gets broken on a Friday.
void main() {
  /// Files allowed to name a JetBrains Mono text style.
  ///
  /// Adding a file here is a claim: **nothing in it routes a localized string
  /// into a mono style.** Digits, hex ids, version numbers, ISO timestamps and
  /// tool codes are all fine — they are the same glyphs in both locales. A
  /// label, a title, a hint, a validation message or anything reached through
  /// `AppLocalizations` is not.
  const permitted = {
    'lib/core/theme/app_text_styles.dart', // the definitions themselves
    'lib/core/theme/app_theme.dart',

    // The tally readout, and the clearest case for mono in the app: the number
    // changes under the worker's thumb, and tabular figures stop it shifting
    // sideways as digit widths change. The claim: this Text renders `'$value'`
    // for an `int` and nothing else — no label, no localized string.
    'lib/core/widgets/counter_stepper.dart',
  };

  const monoStyles = ['mono', 'monoStrong', 'stepperValue'];

  test('JetBrains Mono is used only where Hausa can never reach it', () {
    final offenders = <String, List<String>>{};

    final dartFiles = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where((f) => !f.path.contains('/l10n/'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    for (final file in dartFiles) {
      final path = file.path;
      if (permitted.contains(path)) continue;

      final hits = <String>[];
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        // A mention in a comment is usually a note explaining why mono was not
        // used, which is the behaviour this test wants to encourage.
        if (line.trimLeft().startsWith('//')) continue;
        for (final style in monoStyles) {
          if (line.contains('AppTextStyles.$style')) {
            hits.add('  line ${i + 1}: ${line.trim()}');
          }
        }
      }
      if (hits.isNotEmpty) offenders[path] = hits;
    }

    expect(
      offenders,
      isEmpty,
      reason: 'These files use a JetBrains Mono text style. That font has no '
          'ɓ ɗ ƙ Ɓ Ɗ Ƙ, so any localized string routed through it renders as '
          'tofu in Hausa — silently, and invisibly in English.\n\n'
          'If the text is genuinely digits, codes or identifiers, add the file '
          'to `permitted` above with that claim in mind. If it is prose, use an '
          'Inter style instead.\n\n'
          '${offenders.entries.map((e) => '${e.key}\n${e.value.join('\n')}').join('\n\n')}',
    );
  });

  test('the mono styles still exist under the names this test polices', () {
    // If the ramp is renamed, the grep above silently starts finding nothing
    // and the gate quietly stops gating.
    final source =
        File('lib/core/theme/app_text_styles.dart').readAsStringSync();
    for (final style in monoStyles) {
      expect(source, contains('static final $style'),
          reason: 'AppTextStyles.$style no longer exists under that name, so '
              'this test is no longer checking anything. Update `monoStyles`.');
    }
    expect(source, contains("_mono = 'JetBrainsMono'"),
        reason: 'The mono family constant changed — re-check which styles use '
            'a font without Hausa coverage.');
  });
}
