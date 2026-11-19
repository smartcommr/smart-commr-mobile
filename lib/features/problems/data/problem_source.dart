import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/constants/submission_state.dart';
import '../../../core/db/app_database.dart';
import '../../needs/domain/prioritization_ranking.dart';
import '../domain/problem_tree.dart';

/// What MOB-11 and MOB-12 need to read off this handset: the problem trees a
/// community already has, and the need it decided mattered most (FR-M-014).
///
/// **Local captures, not the server's copies.** The backend has both of these
/// (`ProblemTreeService.root_causes`, the prioritization rows) but only for
/// *approved* records, and the worker sitting under a tree with a community
/// group has neither approval nor signal. The whole point of the chain is that
/// this morning's prioritization feeds this afternoon's problem tree, so the
/// device reads its own outbox.
///
/// Drafts are excluded, exactly as MOB-10's assessment picker excludes them
/// (Phase 7): a half-finished tree's causes are not yet anybody's answer.
class ProblemSourceRepository {
  ProblemSourceRepository(this._db);

  final AppDatabase _db;

  static const treeToolCode = 'mob11_problem_tree';
  static const prioritizationToolCode = 'mob10_prioritization';
  static const assessmentToolCode = 'mob09_needs';

  /// Every problem tree captured for [communityId] on this device, newest
  /// first.
  Future<List<ProblemTree>> treesFor(
    String? communityId, {
    String? projectId,
  }) async {
    if (communityId == null || communityId.isEmpty) return const [];
    final rows = await _captures(treeToolCode, projectId);
    return [
      for (final (id, payload) in rows)
        if (_communityOf(payload) == communityId)
          ProblemTree.fromPayload(payload, clientUuid: id),
    ];
  }

  /// The need this community decided mattered most, or null when it has not
  /// decided one.
  ///
  /// A prioritization wins over an assessment when both exist, and the newest
  /// wins among prioritizations: MOB-10 is the tool whose whole job is to say
  /// which need comes first, and it ranks by the shared rule rather than by
  /// capture order, so the answer is the same one the worker saw on its result
  /// screen. Falling back to MOB-09 means a community that was assessed but
  /// never prioritized still gets an offer — its worst sector's identified
  /// need, which is the assessment's own top line.
  Future<String?> topPriorityNeed(
    String? communityId, {
    String? projectId,
  }) async {
    if (communityId == null || communityId.isEmpty) return null;

    for (final (_, payload) in await _captures(prioritizationToolCode, projectId)) {
      if (_communityOf(payload) != communityId) continue;
      final items = payload['items'];
      if (items is! List) continue;
      final ranked = rankNeeds([
        for (final item in items)
          if (item is Map<String, dynamic>) item,
      ]);
      final top = ranked.firstOrNull?.need;
      if (top != null && top.isNotEmpty) return top;
    }

    for (final (_, payload) in await _captures(assessmentToolCode, projectId)) {
      if (_communityOf(payload) != communityId) continue;
      final need = _topAssessedNeed(payload);
      if (need != null) return need;
    }
    return null;
  }

  /// The assessment's own top line: the identified need for the first sector of
  /// the ranking it ended on — the worker's override where they made one, else
  /// the ranking they confirmed (the same precedence `AssessmentSource` uses).
  String? _topAssessedNeed(Map<String, dynamic> payload) {
    List<String> list(String key) {
      final raw = payload[key];
      return raw is List ? raw.whereType<String>().toList() : const [];
    }

    final ranking =
        list('final_ranking').isNotEmpty ? list('final_ranking') : list('suggested_ranking');
    final needs = payload['identified_needs'];
    if (needs is! Map) return null;
    for (final sector in ranking) {
      final text = needs[sector];
      if (text is String && text.trim().isNotEmpty) return text.trim();
    }
    return null;
  }

  /// Non-draft captures of one tool, newest first, as (client_uuid, payload).
  ///
  /// Ordered by [Submissions.seq] — the monotonic per-device counter — rather
  /// than by the device clock, which a worker can change.
  Future<List<(String, Map<String, dynamic>)>> _captures(
    String toolCode,
    String? projectId,
  ) async {
    final rows = await (_db.select(_db.submissions)
          ..where((t) =>
              t.toolCode.equals(toolCode) &
              t.state.isNotValue(SubmissionState.draft.name) &
              (projectId == null
                  ? const Constant(true)
                  : t.projectId.equals(projectId)))
          ..orderBy([(t) => OrderingTerm.desc(t.seq)]))
        .get();

    final out = <(String, Map<String, dynamic>)>[];
    for (final row in rows) {
      try {
        final decoded = jsonDecode(row.payloadJson);
        if (decoded is Map<String, dynamic>) out.add((row.id, decoded));
      } on FormatException {
        // One unreadable payload must not hide every other community's work.
        continue;
      }
    }
    return out;
  }

  /// The payload's own answer, which is what the server falls back to and what
  /// the submission's `community_id` column was stamped from at submit.
  static String? _communityOf(Map<String, dynamic> payload) =>
      payload[ProblemTree.communityProperty] as String?;
}
