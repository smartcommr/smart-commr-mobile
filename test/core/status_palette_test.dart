import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// M-UI-005 as a machine check, not a checklist line.
///
/// The four status colours mean **one thing each, everywhere in the app**:
/// amber = waiting to send, teal = sent, green = approved, neutral = draft.
/// They describe where a record is between this handset and the server, and
/// nothing else.
///
/// **This rule has now been broken in three separate phases, and every time it
/// was found by a person reading source rather than by a test.** Phase 7 shipped
/// a teal "Priorities confirmed" card and an amber "confirm the priorities" one,
/// and had to unpick them. Phase 9 got it right *and wrote down why*
/// (`my_activities_screen.dart`, `repeatable_card_list.dart`). Phase 10 then
/// shipped a teal "vials balanced" card and an amber "revisit due" note anyway —
/// the second of those because BUILD_PLAN task 10.5 says the word "amber", in
/// wording that predates the advisory palette.
///
/// A teal card on a draft reads at a glance as "this has been sent". That is the
/// whole cost, and it lands on somebody at the end of a round.
///
/// So the invariant is enforced here. `AppColors.noticeAction` (violet, "this
/// wants your attention") and `AppColors.noticeSettled` (slate-blue, "settled")
/// exist for the non-sync cases; the quadrant palette exists for MOB-05.
///
/// **`statusAttention` is deliberately NOT policed.** It is wired to
/// `ThemeData.error`, so red is the app-wide colour of a refusal — every
/// validation message in every tool uses it, which is consistent rather than
/// borrowed.
void main() {
  /// Files allowed to name a sync-state colour, because they display a sync or
  /// review state. Adding a file here should feel like a decision: if the thing
  /// being coloured is not "where this record sits between the device and the
  /// server", it belongs in the advisory palette instead.
  const permitted = {
    'lib/core/theme/app_colors.dart', // the definitions themselves
    'lib/core/theme/app_theme.dart',
    'lib/core/widgets/sync_status_chip.dart',
    'lib/core/widgets/sync_badge.dart',
    'lib/features/my_work/my_work_screen.dart',
    'lib/features/communities/communities_screen.dart',
    'lib/features/settings/diagnostics_screen.dart',
    'lib/features/auth/presentation/sync_gate_screen.dart',
    // Home's count tiles: "Waiting" is literally the queued-to-send count, so
    // amber there is the sync state itself rather than a borrowing of it.
    'lib/features/home/dashboard_screen.dart',
  };

  /// **Empty, and it stays empty.** It held two pre-existing violations from the
  /// day this test was written (Phase 10): `section_hub_screen.dart`'s "Complete"
  /// tick and `geo_point_field.dart`'s good-GPS-fix indicator, both colouring
  /// "this is finished / good enough" in the teal that means *sent*. Both predate
  /// the advisory palette (Phase 3B and Phase 4), so both were recorded rather
  /// than hidden and left for a design call on shipped screens.
  ///
  /// Swept 2026-08-03 (Phase 12.4) at Salim's direction — they now use
  /// `noticeSettled`. The set is kept, rather than deleted along with its last
  /// entry, because it is the mechanism that makes an exemption cost something:
  /// a future violation someone cannot fix today has to be written down here, in
  /// public, with a reason — and the second test below then fails the moment the
  /// entry goes stale. This set must only ever shrink.
  const knownViolations = <String>{};

  const syncColours = ['statusPending', 'statusSynced', 'statusApproved'];

  test('sync-state colours are not borrowed for anything else (M-UI-005)', () {
    final offenders = <String, List<String>>{};

    final dartFiles = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        // Generated localizations carry `statusSynced` as a *message key*, which
        // is the string "Sent" — not a colour.
        .where((f) => !f.path.contains('/l10n/'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    for (final file in dartFiles) {
      final path = file.path;
      if (permitted.contains(path) || knownViolations.contains(path)) continue;

      final hits = <String>[];
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        // A mention in a comment is usually a note explaining why the colour was
        // *not* borrowed — which is the behaviour this test wants to encourage.
        if (line.trimLeft().startsWith('//')) continue;
        for (final colour in syncColours) {
          if (line.contains('AppColors.$colour')) {
            hits.add('  line ${i + 1}: ${line.trim()}');
          }
        }
      }
      if (hits.isNotEmpty) offenders[path] = hits;
    }

    expect(
      offenders,
      isEmpty,
      reason: 'These files colour something with a sync-state colour that is not '
          'a sync state (M-UI-005). Amber means "waiting to send", teal means '
          '"sent", green means "approved" — everywhere, with no exceptions, '
          'because a worker reads the colour before the words.\n\n'
          'Use AppColors.noticeAction (violet, needs attention) or '
          'AppColors.noticeSettled (slate-blue, settled) instead, or add the '
          'file to `permitted` if it genuinely shows a record\'s sync state.\n\n'
          '${offenders.entries.map((e) => '${e.key}\n${e.value.join('\n')}').join('\n\n')}',
    );
  });

  test('the known-violation list has not grown, and every entry is real', () {
    // A stale entry is worse than none: it silently exempts a file that has
    // since been fixed, so the next borrowing there goes unnoticed.
    for (final path in knownViolations) {
      final source = File(path).readAsStringSync();
      expect(
        syncColours.any((c) => source.contains('AppColors.$c')),
        isTrue,
        reason: '$path no longer borrows a sync-state colour — remove it from '
            '`knownViolations` so the file is policed again.',
      );
    }
    expect(knownViolations, isEmpty,
        reason: 'This set must only ever shrink, and it reached empty in Phase '
            '12.4. A new entry here is a shipped screen borrowing a sync-state '
            'colour — if it truly cannot be fixed now, lower this bound in the '
            'same commit and say why in the doc comment above.');
  });
}
