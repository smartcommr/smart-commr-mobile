import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';

/// One attendance sheet held on this device, as REP-03 needs to read it: who was
/// there, for which activity.
///
/// The point of reading it at all is that the payment sheet is **validated against
/// the attendance** on the server (W-REP-013) — every payee must be on it, and there
/// may not be more payees than attendees. A worker who has just captured the
/// attendance for an activity should not retype those names into the payment sheet
/// and risk a rejection over a spelling; the prefill copies them exactly.
class AttendanceSource {
  const AttendanceSource({
    required this.activityTitle,
    required this.activitySource,
    required this.activityRowId,
    required this.communityId,
    required this.attendees,
  });

  final String activityTitle;
  final String activitySource;
  final String? activityRowId;
  final String? communityId;

  /// The attendee rows as the sheet holds them, in order.
  final List<Map<String, dynamic>> attendees;
}

/// Reads the MON-04 attendance sheets captured on this device.
///
/// Drafts included, deliberately: the two captures are filed minutes apart at the
/// same venue, and a worker filling in the payment sheet while the attendance is
/// still an unsubmitted draft is the normal case, not an edge one. What the server
/// validates against is its own committed session — this is only a typing aid.
class AttendanceSourceRepository {
  AttendanceSourceRepository(this._db);

  final AppDatabase _db;

  static const toolCode = 'mon04_attendance';

  /// The sheets captured for one community, newest first.
  Future<List<AttendanceSource>> forCommunity(String? communityId) async {
    if (communityId == null || communityId.isEmpty) return const [];
    final rows = await (_db.select(_db.submissions)
          ..where((t) => t.toolCode.equals(toolCode))
          ..orderBy([(t) => OrderingTerm.desc(t.capturedAt)]))
        .get();
    return [
      for (final row in rows)
        if (_parse(row) case final AttendanceSource source
            when source.communityId == communityId)
          source,
    ];
  }

  /// The sheet this activity's attendance was captured on, or null.
  ///
  /// Matched the way the server matches it (`sessions_for_activity`): a planned
  /// activity by its **plan row id**, which is exact; an unplanned one by its
  /// community and its normalized title, which is the only identity it has. Getting
  /// this wrong would prefill a payment sheet from the wrong sitting — and the server
  /// would then reject it, which is the confusing way to find out.
  Future<AttendanceSource?> forActivity({
    required String? communityId,
    required String activitySource,
    String? activityRowId,
    String? activityTitle,
  }) async {
    final sheets = await forCommunity(communityId);
    for (final sheet in sheets) {
      if (sheet.attendees.isEmpty) continue;
      if (activityRowId != null && activityRowId.isNotEmpty) {
        if (sheet.activityRowId == activityRowId) return sheet;
        continue;
      }
      if (titleKey(sheet.activityTitle) == titleKey(activityTitle)) return sheet;
    }
    return null;
  }

  /// Case- and whitespace-insensitive, mirroring the server's `title_key`: two
  /// workers typing "Community  Dialogue" and "community dialogue" mean one meeting.
  static String titleKey(String? value) =>
      (value ?? '').trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  AttendanceSource? _parse(Submission row) {
    final Map<String, dynamic> payload;
    try {
      final decoded = jsonDecode(row.payloadJson);
      if (decoded is! Map<String, dynamic>) return null;
      payload = decoded;
    } on FormatException {
      // An unreadable payload must not stop the others being offered.
      return null;
    }
    final attendees = payload['attendees'];
    return AttendanceSource(
      activityTitle: (payload['activity_title'] ?? '').toString(),
      activitySource: (payload['activity_source_kind'] ?? 'unplanned').toString(),
      activityRowId: (payload['activity_source_id'] as String?)?.trim(),
      communityId: (payload['community'] as String?)?.trim() ?? row.communityId,
      attendees: attendees is List
          ? [for (final a in attendees) if (a is Map<String, dynamic>) a]
          : const [],
    );
  }
}
