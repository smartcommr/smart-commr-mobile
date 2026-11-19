import '../../../core/db/app_database.dart';
import '../data/dip_day_repository.dart' show decodeMap;

/// One DIP day as My Schedule shows it (M-MOB13-010).
///
/// A plain value object over the cached row: the screen must not decode JSON
/// while building a list, and a test must be able to make one from literals.
class DipDayView {
  const DipDayView({
    required this.id,
    required this.date,
    required this.settlement,
    this.teamCode,
    this.transport,
    this.distanceFromMeetingPoint,
    this.estimatedTravelTime,
    this.meetingPoint,
    this.startPoint,
    this.viaMidpoint,
    this.endPoint,
    this.importantPlaces = const [],
    this.targets = const {},
    this.highRisk = false,
    this.settlementProfile,
    this.socialEvent,
    this.roundType,
    this.year,
    this.wardId,
    this.settlementHead,
    this.capturedBy,
    this.capturedById,
    this.outcome,
    this.implementationStatus = 'upcoming',
    this.pendingOutcome,
  });

  factory DipDayView.fromRow(DipDay row) {
    final landmarks = decodeMap(row.landmarksJson);
    final targets = decodeMap(row.targetsJson);
    final payload = decodeMap(row.payloadJson);
    final plan = (payload['plan'] as Map?)?.cast<String, dynamic>() ?? const {};
    return DipDayView(
      id: row.id,
      date: row.dayDate,
      settlement: row.settlement,
      teamCode: row.teamId.isEmpty ? null : row.teamId,
      transport: _text(row.transport),
      distanceFromMeetingPoint: _text(row.distanceFromMeetingPoint),
      estimatedTravelTime: _text(row.estimatedTravelTime),
      meetingPoint: _text(row.meetingPoint),
      startPoint: _text(landmarks['start_point']),
      viaMidpoint: _text(landmarks['via_midpoint']),
      endPoint: _text(landmarks['end_point']),
      importantPlaces: [
        for (final place
            in (landmarks['important_places'] as List? ?? const []))
          if (place is Map) place.cast<String, dynamic>(),
      ],
      targets: {
        for (final entry in targets.entries)
          if (entry.value is num && (entry.value as num) > 0)
            entry.key: (entry.value as num).toInt(),
      },
      highRisk: payload['high_risk'] == true,
      settlementProfile: _text(payload['settlement_profile']),
      socialEvent: _text(payload['social_event']),
      roundType: _text(plan['round_type']),
      year: (plan['year'] as num?)?.toInt(),
      wardId: _text(plan['ward']),
      settlementHead: _text(plan['settlement_head']),
      capturedBy: capturedByName(payload),
      capturedById: capturedByIdOf(payload),
      outcome: DayOutcome.fromPayload(payload['outcome']),
      implementationStatus:
          _text(payload['implementation_status']) ?? 'upcoming',
      pendingOutcome: row.pendingOutcomeJson == null
          ? null
          : decodeMap(row.pendingOutcomeJson),
    );
  }

  /// The field user whose day this is. Since contract §7.17 every day carries
  /// `assigned_to` — the planner names one on a web day, a field day belongs to
  /// its filer — and `captured_by` is kept as an alias of it for older builds.
  /// Read the new key first, fall back to the old, so a server from either side
  /// of the change names the same person. Null only on a web day saved before
  /// the rule, which belongs to the team. Shared with the day picker so the two
  /// cannot name the same day differently.
  static String? capturedByName(Map<String, dynamic> payload) =>
      _text(_ownerOf(payload)?['name']);

  /// The owner's user id; null on an ownerless legacy day. The id and not the
  /// name is what [isOwnedBy] compares, because two people can share a name
  /// and nobody shares a pk.
  static String? capturedByIdOf(Map<String, dynamic> payload) =>
      _text(_ownerOf(payload)?['id']);

  static Map<dynamic, dynamic>? _ownerOf(Map<String, dynamic> payload) {
    final assigned = payload['assigned_to'];
    if (assigned is Map) return assigned;
    final captured = payload['captured_by'];
    return captured is Map ? captured : null;
  }

  /// Whether this day is [userId]'s to see.
  ///
  /// A day belongs to the one field user it names (contract §7.17) and to
  /// nobody else: the planner assigns a web day, a field day belongs to its
  /// filer. Asked with a null [userId] — no session user cached, which a test
  /// harness or a wiped KV row can produce — every day passes: hiding a
  /// worker's schedule because we lost track of who they are would read as the
  /// plan having vanished.
  ///
  /// **An ownerless day is nobody's, not everybody's**, which is the opposite
  /// of what this used to say. Reading a null owner as "the team's" leaked the
  /// whole team's plan to every handset, and it was not a rare case: the
  /// server's `assigned_to` migration deliberately left every pre-rule web day
  /// null — "their owner was never recorded and is not ours to guess" — and
  /// expected the planner to supply one on the next save. A plan only reaches
  /// the inbox once it is *approved*, and an approved plan's day list cannot be
  /// re-saved, so on a live instance those nulls are permanent. A day the
  /// server cannot put a name to is one a planner must assign (the backend has
  /// a per-day assignment endpoint for exactly these), not one every worker in
  /// the ward opens.
  bool isOwnedBy(String? userId) => _ownedBy(capturedById, userId);

  /// [isOwnedBy] asked of a raw cached payload, so a list can be filtered
  /// before any view is built. The schedule's reads and the DIP day picker
  /// both come through here — that is what stops the two offering a worker
  /// different days.
  static bool payloadIsOwnedBy(Map<String, dynamic> payload, String? userId) =>
      _ownedBy(capturedByIdOf(payload), userId);

  static bool _ownedBy(String? owner, String? userId) =>
      userId == null || owner == userId;

  final String id;
  final DateTime date;
  final String settlement;
  final String? teamCode;
  final String? transport;

  /// Contract §7.5 splits these, so they stay split. Both are free text on the
  /// server ("3 km", "45 minutes"); joining them here would invent a separator
  /// the plan never specified.
  final String? distanceFromMeetingPoint;
  final String? estimatedTravelTime;

  final String? meetingPoint;
  final String? startPoint;
  final String? viaMidpoint;
  final String? endPoint;
  final List<Map<String, dynamic>> importantPlaces;

  /// Only the targets that carry a number. A day plan defaults every counter to
  /// 0, and a row of zeros reads as a plan for no work at all rather than as an
  /// unfilled field.
  final Map<String, int> targets;

  final bool highRisk;
  final String? settlementProfile;
  final String? socialEvent;
  final String? roundType;
  final int? year;
  final String? wardId;
  final String? settlementHead;

  /// What became of the day, as the server last told us (sync contract §7.16).
  final DayOutcome? outcome;

  /// The recorded status, else `not_reported` once the date has passed, else
  /// `upcoming` — derived server-side so every surface agrees.
  final String implementationStatus;

  /// An outcome saved here and not yet applied by the server: the status the
  /// card should show, over [implementationStatus], until the carrier lands.
  final Map<String, dynamic>? pendingOutcome;

  /// The status a card shows: the worker's unsent edit wins over the server's.
  String get shownStatus =>
      (pendingOutcome?['status'] as String?) ?? implementationStatus;

  /// Whether the day has arrived on this device's clock — the only gate on
  /// recording an outcome; the server refuses a future day too
  /// (`DAY_NOT_REACHED`), so a clock a day ahead costs one needs-attention.
  bool get hasArrived {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final local = date.toLocal();
    return !DateTime(local.year, local.month, local.day).isAfter(today);
  }

  /// Who filed this day from the handset, when someone did. Under one plan every
  /// field user has their own days, so a date can carry several and the name is
  /// how a teammate tells them apart (M-MOB13-020).
  final String? capturedBy;

  /// Their user id, for [isOwnedBy]; null on a planner day.
  final String? capturedById;

  /// The route as one line, when there is one — "A → B → C", skipping the
  /// landmarks the planner left blank.
  String? get route {
    final stops = [startPoint, viaMidpoint, endPoint]
        .where((s) => s != null && s.isNotEmpty)
        .cast<String>()
        .toList();
    return stops.isEmpty ? null : stops.join(' → ');
  }

  static String? _text(Object? value) {
    if (value == null) return null;
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }
}

/// The outcome recorded against a day (W-MOB13-060), and the version a writer
/// must present to change it — the server's `outcome` object, verbatim.
class DayOutcome {
  const DayOutcome({
    required this.status,
    required this.version,
    this.reasonCode,
    this.comment,
    this.byName,
    this.at,
  });

  static DayOutcome? fromPayload(Object? raw) {
    if (raw is! Map) return null;
    final map = raw.cast<String, dynamic>();
    final by = map['by'];
    return DayOutcome(
      status: (map['status'] as String?) ?? '',
      version: (map['outcome_version'] as num?)?.toInt() ?? 1,
      reasonCode: DipDayView._text(map['reason_code']),
      comment: DipDayView._text(map['comment']),
      byName: by is Map ? DipDayView._text(by['name']) : null,
      at: DipDayView._text(map['at']),
    );
  }

  /// `''` until somebody records one.
  final String status;
  final int version;
  final String? reasonCode;
  final String? comment;
  final String? byName;
  final String? at;

  bool get isRecorded => status.isNotEmpty;
}
