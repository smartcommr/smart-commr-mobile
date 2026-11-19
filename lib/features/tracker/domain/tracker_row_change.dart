/// One audited change to a tracker row (FR-W-060 step 3, W-MON-001).
///
/// Provenance, not capture: read from the server when the sheet is opened and never
/// stored. See `TrackerHistoryRepository` for why it is not mirrored.
class TrackerRowChange {
  const TrackerRowChange({
    required this.rowVersion,
    required this.diff,
    required this.source,
    required this.actor,
    required this.at,
  });

  /// The version this change *produced*, so the newest entry matches the row's own.
  final int rowVersion;

  /// `{column: {from, to}}`, exactly as the server recorded it. Values are raw —
  /// a coded column holds a code, and resolving it is the view's job.
  final Map<String, Map<String, dynamic>> diff;

  /// `web` for the grid, `sync` for a handset delta, `plan_seed` / `plan_sync` when a
  /// plan put the row there. Worth showing: "nobody typed this" is an answer.
  final String source;

  /// Full name, or null when the change had no actor — a plan sync, or a deleted user.
  final String? actor;

  final DateTime? at;

  static TrackerRowChange? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final diff = <String, Map<String, dynamic>>{};
    final rawDiff = raw['diff'];
    if (rawDiff is Map) {
      for (final entry in rawDiff.entries) {
        final value = entry.value;
        if (value is Map) {
          diff[entry.key.toString()] = {
            'from': value['from'],
            'to': value['to'],
          };
        }
      }
    }
    return TrackerRowChange(
      rowVersion: raw['row_version'] is int ? raw['row_version'] as int : 0,
      diff: diff,
      source: (raw['source'] ?? '').toString(),
      actor: (raw['actor'] as String?)?.trim().isEmpty ?? true ? null : (raw['actor'] as String).trim(),
      at: DateTime.tryParse((raw['at'] ?? '').toString()),
    );
  }
}
