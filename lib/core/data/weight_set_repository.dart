import 'dart:convert';

import 'package:drift/drift.dart';

import '../db/app_database.dart';
import '../services/scoring_service.dart';

/// Offline access to the versioned MOB-09 scoring weight-sets.
///
/// `PullService._applyWeightSets` caches each one whole — `{version, weights,
/// constants}` — because the deficit constants travel beside the numbers and
/// the parity contract covers both (M-MOB09-020). This reads them back for
/// [ScoringService], which must never touch the database itself: Section H
/// re-scores on every keystroke elsewhere in the form.
///
/// A device that has never completed a reference sync still scores, on
/// [WeightSet.v1] — the same defaults and the same version number the server
/// published first, so a handset provisioned in the field on day one stamps
/// the version the server would have used and its assessment is re-scored
/// under matching numbers rather than flagged.
class WeightSetRepository {
  WeightSetRepository(this._db);

  final AppDatabase _db;

  /// The newest weight-set the device has, or the v1 defaults.
  ///
  /// Newest by **version**, not by arrival: a reference stream replayed out of
  /// order must not roll an instance back onto retuned weights it has already
  /// moved past.
  ///
  /// Deliberately **not** cached here. One capture resolves its weight-set
  /// once when the draft opens and holds it for the life of the form — which
  /// is both the cache and the correct semantics, since an assessment keeps
  /// the numbers it was scored under. A repository-level cache would add a
  /// second copy of the same fact that a later pull could leave stale, and
  /// stale readouts have cost this project more than DB reads ever have.
  Future<WeightSet> current() async {
    final row = await (_db.select(_db.scoringWeights)
          ..orderBy([(t) => OrderingTerm.desc(t.version)])
          ..limit(1))
        .getSingleOrNull();

    return _parse(row) ?? WeightSet.v1;
  }

  /// The weight-set an existing assessment was scored under, so reopening a
  /// draft recomputes with the numbers it already carries rather than
  /// silently re-scoring it under a version that arrived since.
  Future<WeightSet> byVersion(int? version) async {
    if (version == null) return current();
    final row = await (_db.select(_db.scoringWeights)
          ..where((t) => t.version.equals(version))
          ..limit(1))
        .getSingleOrNull();
    // A draft stamped with a version this device no longer holds falls back to
    // the newest one rather than refusing to score. The submission is
    // re-stamped in that case, so the server still re-scores under something
    // it can look up.
    return _parse(row) ?? await current();
  }

  WeightSet? _parse(ScoringWeight? row) {
    if (row == null) return null;
    try {
      final json = jsonDecode(row.weightsJson);
      if (json is! Map<String, Object?>) return null;
      // The row's own version column is authoritative: it is the primary key
      // the server's version was written to, whatever the cached body says.
      return WeightSet.fromJson({...json, 'version': row.version});
    } on FormatException {
      // A corrupt cached row must not stop a worker scoring an assessment.
      return null;
    }
  }
}
