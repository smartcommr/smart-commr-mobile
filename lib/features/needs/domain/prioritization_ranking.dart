/// MOB-10's shared ranking rule (M-MOB10-020, FR-M-011 step 5).
///
/// A **pure port** of the backend's `NeedPrioritizationService.rank`, which
/// re-ranks every prioritization server-side on approval
/// (`materialize_prioritization`). Unlike MOB-09's scores the server does not
/// compare the two results — it simply recomputes and stores its own — so a
/// divergence here would not be flagged anywhere: the worker would submit the
/// order they saw and the record would quietly hold a different one. That
/// makes matching this rule exactly *more* important than for scoring, not
/// less, and it is why the tie-breaks below are reproduced down to the last
/// one rather than approximated.
///
///     score = impact(high 3 / medium 2 / low 1)
///           + actionable(yes → 1)
///           + resources(available → 1)
///
/// Ties break by impact points, then by the source assessment's sector
/// deficit, then by the order the needs were captured in.
library;

import '../../../core/services/scoring_service.dart';

/// Impact level → points. An unrecognised (or missing) level scores 0, exactly
/// as the server's `dict.get` does — a half-filled need ranks last rather than
/// crashing the screen.
const _impactPoints = <String, int>{'high': 3, 'medium': 2, 'low': 1};

/// One need with its computed score and rank.
class RankedNeed {
  const RankedNeed({
    required this.item,
    required this.rank,
    required this.score,
    required this.sectorDeficit,
  });

  /// The captured item, untouched — `{need, sector, negative_impact,
  /// actionable, resources}`.
  final Map<String, dynamic> item;

  /// 1-based.
  final int rank;

  /// 0–5.
  final int score;

  /// The source assessment's normalized deficit for this need's sector, or 0
  /// when there is no assessment, no sector, or no matching key.
  final double sectorDeficit;

  String get need => (item['need'] as String?)?.trim() ?? '';
  String? get sector => item['sector'] as String?;
  String? get impact => item['negative_impact'] as String?;

  bool get actionable => item['actionable'] == 'yes';
  bool get resourcesAvailable => item['resources'] == 'available';
}

/// Ranks captured needs highest score first.
///
/// [sectorDeficits] is the source assessment's `normalized` map. Passing it is
/// what makes the third tie-break work; without it two needs with the same
/// score and impact fall back to capture order, which is still deterministic.
List<RankedNeed> rankNeeds(
  List<Map<String, dynamic>> items, {
  Map<String, double> sectorDeficits = const {},
}) {
  // Through `canonicalSector`, not a bare lookup: the sector picker publishes
  // `livelihoods` where the scoring vocabulary says `livelihood`, so that
  // sector's deficit read 0.0 and its tie-break never applied — and a
  // non-sector choice like `others` could borrow a deficit that happened to be
  // keyed under the same word. The server aliases identically; it does not
  // compare MOB-10 rankings, so a divergence here would be invisible in
  // production (see the note at the top of this file).
  double deficitOf(Object? sector) {
    final key = canonicalSector(sector);
    return key == null ? 0.0 : (sectorDeficits[key] ?? 0.0);
  }

  int impactOf(Map<String, dynamic> item) =>
      _impactPoints[item['negative_impact']] ?? 0;

  int scoreOf(Map<String, dynamic> item) =>
      impactOf(item) +
      (item['actionable'] == 'yes' ? 1 : 0) +
      (item['resources'] == 'available' ? 1 : 0);

  // Index carried through the sort because Dart's `List.sort` is NOT stable
  // while Python's is: without it, two needs identical on all three keys could
  // come out in one order here and the other on the server, and nothing would
  // flag the difference. Capture order is the last tie-break on both sides.
  final indexed = [
    for (var i = 0; i < items.length; i++) (index: i, item: items[i]),
  ]..sort((a, b) {
      final byScore = scoreOf(b.item).compareTo(scoreOf(a.item));
      if (byScore != 0) return byScore;
      final byImpact = impactOf(b.item).compareTo(impactOf(a.item));
      if (byImpact != 0) return byImpact;
      final byDeficit =
          deficitOf(b.item['sector']).compareTo(deficitOf(a.item['sector']));
      if (byDeficit != 0) return byDeficit;
      return a.index.compareTo(b.index);
    });

  return [
    for (var i = 0; i < indexed.length; i++)
      RankedNeed(
        item: indexed[i].item,
        rank: i + 1,
        score: scoreOf(indexed[i].item),
        sectorDeficit: deficitOf(indexed[i].item['sector']),
      ),
  ];
}
