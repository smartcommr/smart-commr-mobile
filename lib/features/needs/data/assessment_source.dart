import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/constants/submission_state.dart';
import '../../../core/db/app_database.dart';
import '../../../core/services/scoring_service.dart';

/// One MOB-09 assessment as MOB-10 needs to read it: the sector needs the
/// worker wrote down, in the order that assessment settled on, and the deficits
/// behind that order.
class AssessmentSource {
  const AssessmentSource({
    required this.clientUuid,
    required this.ranking,
    required this.identifiedNeeds,
    required this.normalized,
  });

  /// The submission's client_uuid — what MOB-10 stores as its `assessment`
  /// answer, and what the server remaps on ingest (M-DATA-004).
  final String clientUuid;

  /// The order the assessment ended on: the worker's override if they made
  /// one, else the ranking they confirmed.
  final List<String> ranking;

  /// sector → the free text the worker entered for it. Sectors they left blank
  /// are absent.
  final Map<String, String> identifiedNeeds;

  /// sector → 0–1 deficit, for MOB-10's third tie-break.
  final Map<String, double> normalized;

  /// The needs to prioritize, worst sector first — one per sector the worker
  /// actually wrote something for.
  ///
  /// Sectors with no text are skipped rather than seeded blank: a step asking
  /// "how bad is this need?" above an empty need is a step with no question in
  /// it, and the worker can still add needs by hand.
  List<(String sector, String need)> get needs => [
        for (final sector in ranking)
          if (identifiedNeeds[sector]?.trim().isNotEmpty ?? false)
            (sector, identifiedNeeds[sector]!.trim()),
      ];
}

/// Reads the MOB-09 assessments held on this device.
///
/// Loaded up front, once, so that seeding MOB-10's needs from the picked
/// assessment is a synchronous read from memory at the moment the worker taps
/// Next (see `CaptureAugmentation.onSectionComplete`) rather than a database
/// await in the middle of a capture.
class AssessmentSourceRepository {
  AssessmentSourceRepository(this._db);

  final AppDatabase _db;

  static const toolCode = 'mob09_needs';

  /// Every non-draft assessment for [projectId], keyed by client_uuid — the
  /// same set the `assessment` picker offers (`ReferenceRepository`).
  Future<Map<String, AssessmentSource>> forProject(String? projectId) async {
    final rows = await (_db.select(_db.submissions)
          ..where((t) =>
              t.toolCode.equals(toolCode) &
              t.state.isNotValue(SubmissionState.draft.name) &
              (projectId == null
                  ? const Constant(true)
                  : t.projectId.equals(projectId))))
        .get();

    final sources = <String, AssessmentSource>{};
    for (final row in rows) {
      final source = _parse(row);
      if (source != null) sources[source.clientUuid] = source;
    }
    return sources;
  }

  AssessmentSource? _parse(Submission row) {
    final Map<String, dynamic> payload;
    try {
      final decoded = jsonDecode(row.payloadJson);
      if (decoded is! Map<String, dynamic>) return null;
      payload = decoded;
    } on FormatException {
      // An unreadable payload must not stop the picker offering the others.
      return null;
    }

    List<String> list(String key) {
      final raw = payload[key];
      return raw is List ? raw.whereType<String>().toList() : const [];
    }

    // The override is the assessment's final word; the confirmed suggestion is
    // the fallback. An assessment from before Section H existed has neither, so
    // canonical order at least gives its needs a stable sequence.
    final ranking = [
      ...list('final_ranking').isNotEmpty
          ? list('final_ranking')
          : list('suggested_ranking'),
    ];

    final needs = payload['identified_needs'];
    final normalized = payload['normalized'];

    return AssessmentSource(
      clientUuid: row.id,
      ranking: ranking.isNotEmpty ? ranking : kSectors,
      identifiedNeeds: needs is Map
          ? {
              for (final entry in needs.entries)
                if (entry.key is String && entry.value is String)
                  entry.key as String: entry.value as String,
            }
          : const {},
      normalized: normalized is Map
          ? {
              for (final entry in normalized.entries)
                if (entry.key is String && entry.value is num)
                  entry.key as String: (entry.value as num).toDouble(),
            }
          : const {},
    );
  }
}
