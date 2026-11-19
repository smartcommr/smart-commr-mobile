import '../../../core/db/app_database.dart';
import '../../../core/media/attendance_sheet_queue.dart';
import 'attendance_source.dart';

/// Which sheets this device has already photographed for an activity
/// (M-REP-009, M-MON04-030, contract §7.7/§7.14).
///
/// **The trace the form was missing.** REP-03 takes either route — type the
/// payees, or photograph the signed sheet and let finance enter it — and the
/// paper route's own explainer promises "you do not need to enter the payees
/// here". But photographing left no mark anywhere the form looked, so the form
/// went on demanding at least one payee, the red "Add at least 1" pointed at
/// work the worker had deliberately not done, and there was no way out of a
/// capture they had already finished by other means. Reported from a handset on
/// 2026-09-23 by a worker who had photographed both sheets and could not get
/// past the payees screen.
///
/// Read-only, and it reads the media index rather than the server: the whole
/// point is that this works at the venue, before anything has synced.
class PhotographedSheets {
  const PhotographedSheets(this._db);

  final AppDatabase _db;

  /// Pages photographed for one activity and one destination, in page order.
  ///
  /// [parkPath] separates the two papers that ride this one queue —
  /// [kParkPaymentSheet] and [kParkAttendanceSheet] — because "have I
  /// photographed this payment sheet" and "was the attendance for it on paper"
  /// are different questions with different answers for the worker.
  ///
  /// Matched on the activity the same way [AttendanceSourceRepository.forActivity]
  /// matches: the tracker row id when there is one, else the normalised title.
  /// Deliberately the same rule, because a device that decided two different
  /// things about "same activity" would offer a prefill from an attendance it
  /// then refused to admit existed.
  ///
  /// Pages already handed in are included. A sheet that reached the server is
  /// *more* of a reason not to type its payees, not less — this is not the
  /// "still waiting to send" question that Photographs to send asks.
  Future<List<MediaIndexEntry>> forActivity({
    required String parkPath,
    String? activityRowId,
    String? activityTitle,
  }) async {
    final rows = await _db.select(_db.mediaIndexEntries).get();
    final mine = [
      for (final row in rows)
        if (row.kind == kMediaKindPhoto &&
            parkPathOf(row) == parkPath &&
            _isActivity(row, activityRowId, activityTitle))
          row,
    ];
    mine.sort((a, b) => pageNumberOf(a).compareTo(pageNumberOf(b)));
    return mine;
  }

  /// [forActivity], asked as a yes/no. The common case, and the one the cards
  /// on the form are gated on.
  Future<bool> any({
    required String parkPath,
    String? activityRowId,
    String? activityTitle,
  }) async =>
      (await forActivity(
        parkPath: parkPath,
        activityRowId: activityRowId,
        activityTitle: activityTitle,
      ))
          .isNotEmpty;

  /// A row id identifies an activity exactly; a title only nearly. So when the
  /// form has a row id, a page without one is **not** assumed to match — an
  /// unanchored photograph of some other meeting must not switch off the payees
  /// requirement for this one.
  static bool _isActivity(
    MediaIndexEntry row,
    String? activityRowId,
    String? activityTitle,
  ) {
    final wantedRow = (activityRowId ?? '').trim();
    if (wantedRow.isNotEmpty) return activityRowIdOf(row) == wantedRow;
    final title = AttendanceSourceRepository.titleKey(activityTitle);
    if (title.isEmpty) return false;
    return AttendanceSourceRepository.titleKey(activityTitleOf(row)) == title;
  }
}
