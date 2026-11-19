import 'dart:convert';

// The three constants that used to live here — `kTrackerEditableColumns`,
// `kTrackerStatusList` and `kTrackerFieldsAWorkerMayEdit` — moved to
// `TrackerKindConfig` in phase 18, when a second living tracker arrived and each of
// them turned out to be one kind's answer stated as everyone's.
//
// `kTrackerEditableColumns` went entirely: it mirrored the server's
// `EDITABLE_COLUMNS[IMPLEMENTATION]` and had no reader anywhere in the app, so it was
// documentation pretending to be code — and documentation that a second kind would
// have quietly falsified.

/// One tracker row as the Implementation Plan shows it (M-MON01-010).
///
/// Carries the **server's base** and the worker's **unsent delta** separately,
/// and that separation is the whole design:
///
///   * the base is what a delta was computed against, so it must stay exactly
///     as the server sent it — that is what makes `row_version` optimistic
///     concurrency work at all;
///   * the delta is what the worker typed and has not sent;
///   * [effective] is what they see, which is the base with their delta on top.
///
/// Folding the two together locally would look tidier and would destroy the
/// ability to re-apply a change onto a refreshed row, which is precisely what
/// M-MON01-030 requires when someone else got there first.
class TrackerRowView {
  const TrackerRowView({
    required this.rowId,
    required this.trackerId,
    required this.communityId,
    required this.rowVersion,
    required this.base,
    this.pending = const {},
    this.pendingSubmissionId,
    this.pendingState,
    this.staleServerRow,
    this.communityName,
  });

  final String rowId;

  /// Null only for a row mirrored before the tracker id was carried. Without it
  /// the delta payload cannot be composed, so the sheet refuses to save rather
  /// than sending something the server will drop.
  final String? trackerId;

  final String communityId;
  final String? communityName;
  final int rowVersion;

  /// The server's copy, verbatim.
  final Map<String, dynamic> base;

  /// Changed columns the device has not had accepted yet.
  final Map<String, dynamic> pending;

  final String? pendingSubmissionId;

  /// The carrier submission's state, when there is one — how the row knows to
  /// read "Waiting to send" or "Someone else changed this".
  final String? pendingState;

  /// The server's current row, from a `STALE_ROW_VERSION` rejection. Present
  /// only while the row is waiting for a person to re-apply their change.
  final Map<String, dynamic>? staleServerRow;

  /// What the worker sees: the base with their unsent change on top.
  Map<String, dynamic> get effective => {...base, ...pending};

  bool get hasPending => pending.isNotEmpty;

  /// A rejected delta whose base has moved on. The worker is shown the
  /// refreshed row and re-applies on top of it — never a silent merge.
  bool get needsReapply => staleServerRow != null;

  /// An editable column as the worker sees it — base with their unsent change on top.
  ///
  /// Keyed, because which columns exist is `TrackerKindConfig`'s answer: MON-01 has
  /// `comments` and two dates, MON-03 a `follow_up_action` and one. Named getters for
  /// each would be one kind's shape written into a type both kinds use.
  String? text(String key) => _text(effective[key]);

  /// A planning column, from the **base** only. A worker cannot edit these, so
  /// showing `effective` would be showing a change that cannot exist.
  String? fact(String key) => _text(base[key]);

  String? get activity => _text(effective['activity']);
  String? get status => _text(effective['status']);
  String? get responsible => _text(base['responsible']);

  /// Whether this row names [name] as responsible.
  ///
  /// A deliberately loose, case-insensitive substring match, because
  /// `responsible` is **free text** on the server — not a user reference — and
  /// there is no Team model anywhere. It backs a *filter the worker turns on*,
  /// never a rule that hides a row: a bad guess with the filter off costs
  /// nothing, and a bad guess that hid somebody's own activity would read
  /// exactly like data loss.
  bool isResponsible(String? name) {
    final needle = (name ?? '').trim().toLowerCase();
    if (needle.isEmpty) return false;
    final haystack = (base['responsible'] ?? '').toString().toLowerCase();
    if (haystack.isEmpty) return false;
    if (haystack.contains(needle)) return true;
    // Also match on any single word of the worker's name — a tracker that says
    // "Amina" for "Amina Bello" is the common case, not the exception.
    return needle
        .split(RegExp(r'\s+'))
        .where((part) => part.length > 2)
        .any(haystack.contains);
  }

  /// The changed columns between [base] and a set of proposed values, restricted to
  /// [allowed] — the columns this tracker kind lets a worker edit. Empty means
  /// nothing to send.
  ///
  /// Compared against the **base**, not against `effective`: the delta the
  /// server applies is always relative to `row_version`, so a second edit
  /// before the first has synced must carry both changes, not just the newest.
  ///
  /// [allowed] is passed rather than read from a constant so the narrowing and the
  /// controls that produced `proposed` come from one source. The server would accept
  /// more than this — the columns are in its `EDITABLE_COLUMNS` — which is exactly why
  /// the device has to be the one to refuse.
  Map<String, dynamic> changesFrom(
    Map<String, dynamic> proposed, {
    required Iterable<String> allowed,
  }) {
    final changes = <String, dynamic>{};
    for (final key in allowed) {
      if (!proposed.containsKey(key)) continue;
      final next = _normalize(proposed[key]);
      if (_normalize(base[key]) != next) changes[key] = next;
    }
    return changes;
  }

  static Object? _normalize(Object? value) {
    if (value == null) return '';
    if (value is String) return value.trim();
    return value;
  }

  static String? _text(Object? value) {
    if (value == null) return null;
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }

  static Map<String, dynamic> decode(String? source) {
    if (source == null || source.isEmpty) return const {};
    final decoded = jsonDecode(source);
    return decoded is Map<String, dynamic> ? decoded : const {};
  }
}
