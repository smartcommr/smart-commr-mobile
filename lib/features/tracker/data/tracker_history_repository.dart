import '../../../core/network/api_client.dart';
import '../domain/tracker_kind.dart';
import '../domain/tracker_row_change.dart';

/// A tracker row's audited change trail, read from the server and never stored.
///
/// **The one read path in this app that goes to the network instead of to drift**, so
/// the reasoning is worth having in one place.
///
/// History is provenance, not capture. It answers "who changed this, and to what?",
/// which is a question asked occasionally and never needed to *decide* anything — so
/// nothing here is on the save path, and the sheet's Save button behaves identically
/// when this call fails. It deliberately does not ride the inbox stream, for three
/// reasons, in the order they matter:
///
/// * `TrackerRowChange` is append-only and never pruned server-side, so a history
///   stream grows without limit and can never quiesce. The inbox is a **shared**
///   cursor, and its merge pins the cursor to whichever stream truncated — so an
///   unbounded stream would make the others replay, including `outcomes`, the one
///   thing a device cannot re-derive.
/// * It would mirror a fleet-wide record of **other people's names** permanently onto
///   a handset. The app runs an encrypted store, FLAG_SECURE and a remote wipe; copying
///   an audit trail onto a device that gets stolen in a market is a real expansion of
///   the PII surface, for a drawer opened now and then.
/// * Keeping it out of drift keeps `schemaVersion` where it is. No migration, no
///   exported schema, no generated migration test.
///
/// The endpoint is scope-gated and needs no permission — the same scope the inbox
/// filters tracker rows on, so a device may read the history of exactly the rows it was
/// handed (platform phase 31; it checked authentication only before that).
class TrackerHistoryRepository {
  TrackerHistoryRepository(this._api);

  final ApiClient _api;

  /// Newest first. Throws whatever `ApiClient` throws — the caller renders the
  /// not-yet-reachable state rather than treating it as an error.
  Future<List<TrackerRowChange>> forRow({
    required String communityId,
    required String rowId,
    required TrackerKindConfig config,
  }) async {
    // The segment, not a literal: `implementation` was the only tracker with a mobile
    // leg until phase 18, and a hardcoded path would have read MON-01's history for a
    // MON-03 row id — an empty trail, with nothing saying why.
    final envelope = await _api.getEnvelope(
      '/api/v1/communities/$communityId/trackers/${config.historySegment}/history',
      query: {'row_id': rowId},
    );
    final data = envelope.data;
    if (data is! List) return const [];
    return [
      for (final entry in data)
        if (TrackerRowChange.tryParse(entry) case final change?) change,
    ];
  }
}
