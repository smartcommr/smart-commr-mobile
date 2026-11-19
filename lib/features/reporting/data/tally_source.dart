import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';

/// A household a v2 tally flagged at the door (a child absent or non-compliant),
/// read back from this device's own captures so the REP-06 revisit tool can be
/// prefilled with it the next morning (backend phase 47, M-REP-010).
class FlaggedHousehold {
  const FlaggedHousehold({
    required this.n,
    required this.settlement,
    required this.headName,
    required this.locationStreet,
    required this.absent,
    required this.noncompliant,
    required this.absentReasonCode,
    required this.noncomplianceReasonCode,
    required this.reasonOther,
  });

  final int n;
  final String settlement;
  final String headName;
  final String locationStreet;
  final int absent;
  final int noncompliant;
  final String absentReasonCode;
  final String noncomplianceReasonCode;
  final String reasonOther;

  String get householdNumber => '$n';

  /// A REP-06 v2 row, ready for `addItem`.
  Map<String, dynamic> toRow() => {
        'settlement': settlement,
        'household_number': householdNumber,
        'origin_tally_household_n': n,
        if (headName.isNotEmpty) 'head_name': headName,
        if (locationStreet.isNotEmpty) 'location_street': locationStreet,
        'children_absent_count': absent,
        'children_noncompliant_count': noncompliant,
        if (absentReasonCode.isNotEmpty) 'absent_reason_code': absentReasonCode,
        if (noncomplianceReasonCode.isNotEmpty)
          'noncompliance_reason_code': noncomplianceReasonCode,
        if (reasonOther.isNotEmpty) 'reason_other': reasonOther,
        'revisited': 'no',
      };
}

/// Reads this device's own REP-07 captures — drafts and queued/synced alike,
/// because the revisit usually happens the morning after, before the tally has
/// been reviewed, and the household is just as real either way. What the server
/// merges against is its own approved record; this is a typing aid
/// (`AttendanceSourceRepository` is the precedent).
class TallySourceRepository {
  TallySourceRepository(this._db);

  final AppDatabase _db;

  static const toolCode = 'rep07_tally';

  /// Households flagged on the tallies for one DIP day, newest capture first,
  /// one entry per household number.
  Future<List<FlaggedHousehold>> flaggedForDay(String? dipDayId) async {
    if (dipDayId == null || dipDayId.isEmpty) return const [];
    final rows = await (_db.select(_db.submissions)
          ..where((t) => t.toolCode.equals(toolCode))
          ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
        .get();
    final seen = <String>{};
    final out = <FlaggedHousehold>[];
    for (final row in rows) {
      final payload = _decode(row.payloadJson);
      if (payload == null || payload['dip_day']?.toString() != dipDayId) {
        continue;
      }
      final settlement =
          ((payload['identifiers'] as Map?)?['settlement'] ?? '').toString();
      final households = payload['households'];
      if (households is! List) continue;
      for (var i = 0; i < households.length; i++) {
        final h = households[i];
        if (h is! Map) continue;
        final absent = _int(h['children_absent']);
        final noncompliant = _int(h['children_noncompliant']);
        if (absent + noncompliant <= 0) continue;
        final n = _int(h['n']) > 0 ? _int(h['n']) : i + 1;
        if (!seen.add('$n')) continue;
        out.add(FlaggedHousehold(
          n: n,
          settlement: settlement,
          headName: (h['head_name'] ?? '').toString(),
          locationStreet: (h['location_street'] ?? '').toString(),
          absent: absent,
          noncompliant: noncompliant,
          absentReasonCode: (h['absent_reason_code'] ?? '').toString(),
          noncomplianceReasonCode:
              (h['noncompliance_reason_code'] ?? '').toString(),
          reasonOther: (h['reason_other'] ?? '').toString(),
        ));
      }
    }
    out.sort((a, b) => a.n.compareTo(b.n));
    return out;
  }

  static Map<String, dynamic>? _decode(String json) {
    try {
      final decoded = jsonDecode(json);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  static int _int(Object? v) =>
      v is num ? v.toInt() : int.tryParse((v ?? '').toString()) ?? 0;
}
