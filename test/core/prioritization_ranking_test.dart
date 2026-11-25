import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/services/scoring_service.dart';
import 'package:smart_commr/features/needs/domain/prioritization_ranking.dart';

/// MOB-10's ranking rule, pinned against the backend's own tests
/// (`modules/mobilization/tests/test_needs.py` —
/// `test_prioritization_ranking_and_tiebreaks`,
/// `test_prioritization_tiebreak_by_sector_score`).
///
/// There is no shared fixture corpus for this rule, and no server-side
/// comparison either: the server recomputes the ranking on approval and stores
/// its own answer without checking ours. So a divergence would be invisible in
/// production — the worker submits the order they saw, the record holds a
/// different one, and nothing complains. These cases are copied from the
/// backend's assertions for exactly that reason.
void main() {
  Map<String, dynamic> need(
    String name,
    String sector,
    String impact,
    String actionable,
    String resources,
  ) =>
      {
        'need': name,
        'sector': sector,
        'negative_impact': impact,
        'actionable': actionable,
        'resources': resources,
      };

  test('score is impact + actionable + resources, worst need first', () {
    final ranked = rankNeeds(
      [
        need('Clinic', 'health', 'high', 'yes', 'available'), // 3+1+1 = 5
        need('Borehole', 'wash', 'high', 'yes', 'need'), // 3+1+0 = 4
        need('School', 'education', 'medium', 'yes', 'available'), // 2+1+1 = 4
      ],
      sectorDeficits: const {'health': 0.4, 'wash': 0.35, 'education': 0.375},
    );

    // Two needs tie on 4; the one with the higher impact wins.
    expect([for (final r in ranked) r.need], ['Clinic', 'Borehole', 'School']);
    expect(ranked.first.rank, 1);
    expect(ranked.first.score, 5);
  });

  test('an equal score and impact break on the sector deficit', () {
    final ranked = rankNeeds(
      [
        need('A', 'protection', 'high', 'no', 'need'), // 3, deficit .1
        need('B', 'health', 'high', 'no', 'need'), // 3, deficit .4
      ],
      sectorDeficits: const {'protection': 0.1, 'health': 0.4},
    );
    expect([for (final r in ranked) r.need], ['B', 'A']);
  });

  test('a full tie keeps capture order, on every device', () {
    // Dart's sort is unstable where Python's is stable, so without the index
    // tie-break this could differ between two handsets AND from the server —
    // which never compares, so nobody would ever find out.
    final ranked = rankNeeds([
      need('First', 'health', 'high', 'yes', 'available'),
      need('Second', 'health', 'high', 'yes', 'available'),
      need('Third', 'health', 'high', 'yes', 'available'),
    ]);
    expect([for (final r in ranked) r.need], ['First', 'Second', 'Third']);
  });

  test('a half-filled need scores 0 and ranks last rather than crashing', () {
    final ranked = rankNeeds([
      {'need': 'Unanswered'},
      need('Answered', 'wash', 'low', 'no', 'need'), // 1+0+0 = 1
    ]);
    expect([for (final r in ranked) r.need], ['Answered', 'Unanswered']);
    expect(ranked.last.score, 0);
  });

  test("the picker's `livelihoods` finds the `livelihood` deficit", () {
    // Fixed 2026-07-30 (D3). MOB-10's sector field is bound to the
    // `priority_sectors` option list, which publishes `livelihoods` while the
    // scoring vocabulary says `livelihood` — so that sector's deficit read 0.0
    // and its tie-break never applied. Invisible in production until D4 was
    // fixed, because until then every assessment link was null and EVERY sector
    // scored 0.0.
    //
    // Aliased rather than renamed because both spellings occur in one payload
    // set: a seeded item takes its sector from the assessment's own ranking
    // (canonical), a hand-picked one gets the published code.
    final ranked = rankNeeds(
      [need('Farm inputs', 'livelihoods', 'high', 'no', 'need')],
      sectorDeficits: const {'livelihood': 0.9},
    );
    expect(ranked.single.sectorDeficit, 0.9);
    // A lookup, not a rewrite: what the worker captured is still what is stored.
    expect(ranked.single.sector, 'livelihoods');
  });

  test('a non-sector choice borrows no deficit', () {
    // `priority_sectors` carries an `others` escape and `allows_other_text`, so
    // a captured sector need not be a sector at all. Before the canonical check
    // it would have picked up any deficit keyed under the same word.
    final ranked = rankNeeds(
      [need('Something else', 'others', 'high', 'no', 'need')],
      sectorDeficits: const {'livelihood': 0.9, 'others': 0.5},
    );
    expect(ranked.single.sectorDeficit, 0.0);
  });

  test('the alias decides a tie the way the server decides it', () {
    // Equal score and equal impact, so ONLY the sector deficit can order these —
    // the tie-break that was dead. Mirrors
    // `test_the_sector_picker_spelling_still_finds_its_deficit` in the backend.
    final ranked = rankNeeds(
      [
        need('Clinic', 'health', 'high', 'no', 'need'),
        need('Farm inputs', 'livelihoods', 'high', 'no', 'need'),
      ],
      sectorDeficits: const {'livelihood': 0.9, 'health': 0.1},
    );
    expect([for (final r in ranked) r.need], ['Farm inputs', 'Clinic']);
  });

  test('no needs ranks to nothing', () {
    expect(rankNeeds(const []), isEmpty);
  });

  // Regression (2026-11-23, Infinix X6837 against the local stack): a MOB-10
  // seeded from an assessment stored the canonical `livelihood`, which is not a
  // `priority_sectors` code, and the server rejected the whole capture.
  group('publishedSectorCode', () {
    test('maps the canonical livelihood to the published code', () {
      expect(publishedSectorCode('livelihood'), 'livelihoods');
    });
    test('leaves sectors whose codes already match alone', () {
      for (final s in ['health', 'wash', 'education', 'protection']) {
        expect(publishedSectorCode(s), s);
      }
    });
    test('round-trips through canonicalSector', () {
      for (final s in kSectors) {
        expect(canonicalSector(publishedSectorCode(s)), s);
      }
    });
  });
}
