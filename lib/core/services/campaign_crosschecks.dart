/// Campaign-execution cross-checks for REP-07 (tally) and REP-06
/// (non-compliance) — M-REP-002, FR-M-050/051.
///
/// A **pure port** of the backend's `modules/monitoring/crosschecks.py`, sharing
/// one golden corpus (`test/golden/campaign_crosschecks/`, vendored by
/// `tool/sync_campaign_corpus.sh`) — the same arrangement as [ScoringService]
/// and the same reason for it: these rules carry arithmetic no JSON Schema can
/// express, so both platforms implement them and must agree exactly.
///
/// **Why "exactly" is stronger here than in most golden tests.** The server runs
/// these same checks at ingest (sync contract §7.4). If the device is *laxer*, a
/// worker's finished record comes back `rejected` for something the device could
/// have caught at the point of capture — the worst outcome in this app, because
/// by then they have left the settlement. If the device is *stricter*, submit is
/// blocked on a record the server would have taken. Either way the divergence is
/// a bug in this file, never a message to soften.
///
/// So three things are contract, not cosmetics:
///
/// * **The codes** — the device switches on them, and they are additive only.
/// * **The messages** — FR-M-050 quotes "Immunized cannot exceed children under
///   5 in household 23" verbatim, and the corpus asserts it character for
///   character. These are not copy to be edited for tone; they are not even
///   localized, for the same reason the codes are not (see the note below).
/// * **The order** — violations come out in payload position, so the device and
///   the server surface the *same first problem*. A worker told to fix a
///   different field than the reviewer sees is a support call.
///
/// Localization note: the messages are English here because the corpus pins the
/// English sentence and the server sends the same string back on rejection.
/// Translating them on device would put two different sentences in front of the
/// same worker for the same fault. Hausa message text is an M-SYS-040 item for
/// whenever the backend translates its side; until then one sentence, one
/// meaning, both platforms.
///
/// Pure by design — a `Map` in, a list of [CrossCheckViolation] out. No BLoC, no
/// database, no `BuildContext`, so the conformance harness runs it directly on
/// the vendored fixtures.
///
/// **One deliberate divergence from the reference, and only one.** These
/// functions are *total*: a structurally wrong payload (`households` a string,
/// say) comes back as violations, where `crosschecks.py` raises `AttributeError`.
/// Matching that would mean throwing out of the submit path — on the server an
/// unhandled raise is a 500 nobody sees, but here it would land between a worker
/// and the Submit button with a finished day's work behind it. Neither platform
/// can actually reach those inputs: the JSON Schema validates before either
/// engine runs, and on device the payload comes from our own renderer, whose
/// repeatable groups only ever produce maps. So this guards an unreachable
/// branch rather than changing a rule — and it is asserted in its own group in
/// the conformance test, named as a divergence, so nobody later reads it as
/// parity.
library;

/// Machine codes. **Additive only** — the UI switches on these to decide which
/// card or field to surface a problem against.
abstract final class CrossCheckCode {
  static const noHouseholds = 'NO_HOUSEHOLDS';
  static const negativeCount = 'NEGATIVE_COUNT';
  static const immunizedExceedsU5 = 'IMMUNIZED_EXCEEDS_U5';
  static const vialsExceedReceived = 'VIALS_EXCEED_RECEIVED';
  static const unknownVaccine = 'UNKNOWN_VACCINE';
  static const revisitFieldsWithoutRevisit = 'REVISIT_FIELDS_WITHOUT_REVISIT';
  static const revisitDateRequired = 'REVISIT_DATE_REQUIRED';
  // REP-07 v2 (backend phase 47, M-REP-010): the door-side card. Every v2 rule is
  // skipped when its fields are absent, so a v1 payload produces exactly what it
  // always did.
  static const zeroDoseExceedsImmunized = 'ZERO_DOSE_EXCEEDS_IMMUNIZED';
  static const missedExceedsUnimmunized = 'MISSED_EXCEEDS_UNIMMUNIZED';
  static const missedReasonRequired = 'MISSED_REASON_REQUIRED';
  static const unknownSiteType = 'UNKNOWN_SITE_TYPE';
  static const revisitUnknownHousehold = 'REVISIT_UNKNOWN_HOUSEHOLD';
}

/// Every code the two implementations share.
///
/// Exists so the rejection path can ask "is this one of *ours*?" — a server
/// rejection carrying one of these means the device should have caught it and
/// did not, which is a bug in this file (BUILD_PLAN 10.8). Derived from
/// [CrossCheckCode] rather than typed out again, so a new rule cannot be added
/// to one list and forgotten in the other.
const kCampaignCrossCheckCodes = <String>{
  CrossCheckCode.noHouseholds,
  CrossCheckCode.negativeCount,
  CrossCheckCode.immunizedExceedsU5,
  CrossCheckCode.vialsExceedReceived,
  CrossCheckCode.unknownVaccine,
  CrossCheckCode.revisitFieldsWithoutRevisit,
  CrossCheckCode.revisitDateRequired,
  CrossCheckCode.zeroDoseExceedsImmunized,
  CrossCheckCode.missedExceedsUnimmunized,
  CrossCheckCode.missedReasonRequired,
  CrossCheckCode.unknownSiteType,
  CrossCheckCode.revisitUnknownHousehold,
};

/// One broken rule, addressed at the payload path that broke it.
class CrossCheckViolation {
  const CrossCheckViolation({
    required this.code,
    required this.path,
    required this.message,
  });

  /// One of [CrossCheckCode].
  final String code;

  /// The `/`-joined payload path — the convention the server's own validation
  /// errors already use, so a rejection from §7.4 addresses the same field this
  /// does and the UI needs one lookup rather than two.
  final String path;

  /// The sentence the worker reads. Contract (see the library note).
  final String message;

  @override
  String toString() => '$code $path: $message';

  @override
  bool operator ==(Object other) =>
      other is CrossCheckViolation &&
      other.code == code &&
      other.path == path &&
      other.message == message;

  @override
  int get hashCode => Object.hash(code, path, message);
}

/// Display labels for the `vaccine_types` option list.
///
/// Reference data owns the authoritative labels, but this file is deliberately
/// DB-free — these are the message fallbacks, and they must match
/// `VACCINE_LABELS` in `crosschecks.py` because they appear inside asserted
/// message text ("…for nOPV2").
const _vaccineLabels = <String, String>{'nopv2': 'nOPV2', 'bopv': 'bOPV'};

/// The vaccine codes a tally may name. An unknown one is a violation rather than
/// a silently accepted string, because vaccine accountability aggregates by code.
Set<String> get knownVaccineCodes => _vaccineLabels.keys.toSet();

/// The `out_of_house_site_types` list (REP-07 v2) — must match `SITE_TYPE_LABELS`
/// in `crosschecks.py` for the same reason as the vaccine labels.
const _siteTypeLabels = <String, String>{
  'street': 'Street',
  'motor_park': 'Motor park',
  'playground': 'Playground',
  'school': 'School',
  'water_point': 'Water point',
  'social_event': 'Social event',
  'other': 'Other',
};

Set<String> get knownSiteTypeCodes => _siteTypeLabels.keys.toSet();

/// The paper's sign beside each household number, derived from the counts and
/// never tapped (backend phase 47, `crosschecks.household_mark`).
abstract final class HouseholdMark {
  static const tick = '√';
  static const revisit = 'R';
  static const noncompliance = 'N';
  static const resolved = 'Rx';
  static const none = '—';
}

/// `N` when a child was non-compliant, `R` when a child was absent (both when
/// both); `Rx` replaces them once a revisit resolved the household (revisited
/// with ≥1 child immunized). With nothing missed: `√` when every under-5 was
/// immunized, `—` when the household had no under-5s, and no mark on a partly
/// immunized card that recorded nothing about why. Mirrors the server exactly —
/// the export prints the same sign the card badge shows.
List<String> householdMark(Map<String, Object?> item, [Map<String, Object?>? revisit]) {
  final u5 = _int(item['children_u5']);
  final immunized = _int(item['children_immunized']);
  final marks = <String>[];
  if ((_int(item['children_noncompliant']) ?? 0) > 0) {
    marks.add(HouseholdMark.noncompliance);
  }
  if ((_int(item['children_absent']) ?? 0) > 0) {
    marks.add(HouseholdMark.revisit);
  }
  if (marks.isNotEmpty) {
    if (revisit != null &&
        isYes(revisit['revisited']) &&
        (_int(revisit['children_immunized_on_revisit']) ?? 0) > 0) {
      return const [HouseholdMark.resolved];
    }
    return marks;
  }
  if (u5 != null && u5 == 0) return const [HouseholdMark.none];
  if (u5 != null && immunized != null && immunized >= u5) {
    return const [HouseholdMark.tick];
  }
  return const [];
}

// Counter fields that may never be negative, each with the label its message
// uses. Order matters: it is the order violations come out in.
const _tallyHouseholdCounters = <(String, String)>[
  ('children_u5', 'Children under 5'),
  ('children_immunized', 'Immunized children'),
  ('zero_dose_0_11', 'Zero-dose children 0–11 months'),
  ('zero_dose_12_59', 'Zero-dose children 12–59 months'),
  ('children_absent', 'Children absent'),
  ('children_noncompliant', 'Non-compliant children'),
];
const _tallyVialCounters = <(String, String)>[
  ('vials_received', 'Vials received'),
  ('vials_used', 'Vials used'),
  ('vials_returned', 'Vials returned unused'),
];
const _tallyGroupCounters = <(String, List<(String, String)>)>[
  (
    'out_of_house',
    [
      ('streets', 'Children immunized on streets'),
      ('parks', 'Children immunized in parks'),
      ('schools', 'Children immunized in schools'),
      ('water_points', 'Children immunized at water points'),
      ('social_events', 'Children immunized at social events'),
    ]
  ),
  (
    'zero_dose',
    [
      ('months_0_11', 'Zero-dose children 0–11 months'),
      ('months_12_59', 'Zero-dose children 12–59 months'),
    ]
  ),
];
const _ncRowCounters = <(String, String)>[
  ('children_absent_count', 'Children absent'),
  ('children_noncompliant_count', 'Non-compliant children'),
  ('children_immunized_on_revisit', 'Children immunized on revisit'),
  ('children_not_immunized', 'Children not immunized'),
];

/// Revisit-only fields: present ⇒ the household must be marked revisited
/// (M-REP-003). Also the order they are reported in.
const kRevisitFields = <String>[
  'revisit_date',
  'children_immunized_on_revisit',
  'children_not_immunized',
  'who_intervened',
];

/// Coerces a counter to an int; null when absent or not a number.
///
/// A `bool` is deliberately **not** a number here — `surveillance` carries
/// `guinea_worm_seen: true` beside `afp_cases_seen`, and Python's `int(True)`
/// is 1, which would have made a checkbox a counter. The server guards this
/// explicitly and so does this.
int? _int(Object? value) {
  if (value is bool || value == null || value == '') return null;
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value.toString());
}

/// The number a field worker sees on the card: the recorded `n`, else 1-based
/// position. The card's own label, not its array index — a worker who deleted a
/// card mid-round is looking at "household 23", not at index 22.
String _householdLabel(Map<String, Object?> item, int index) {
  final n = _int(item['n']);
  return '${n ?? index + 1}';
}

/// Whether a field carries anything. **Zero counts as answered** — a revisit
/// field set to 0 is still a revisit detail, so it still trips
/// `REVISIT_FIELDS_WITHOUT_REVISIT` on a household that was never revisited.
bool _answered(Object? value) {
  if (value == null || value == '') return false;
  if (value is List) return value.isNotEmpty;
  if (value is Map) return value.isNotEmpty;
  return true;
}

/// `revisited` arrives as the yes/no option code, or as a bool from a stricter
/// client. Both are accepted for the same reason the server accepts both.
bool isYes(Object? value) {
  if (value is bool) return value;
  return const {'yes', 'true', 'y'}
      .contains((value ?? '').toString().trim().toLowerCase());
}

Map<String, Object?> _map(Object? value) =>
    value is Map ? value.cast<String, Object?>() : const {};

List<Object?> _list(Object? value) => value is List ? value : const [];

/// REP-07 cross-checks (M-REP-002), ordered by payload position.
List<CrossCheckViolation> checkTally(Map<String, Object?> payload) {
  final violations = <CrossCheckViolation>[];

  final households = _list(payload['households']);
  if (households.isEmpty) {
    violations.add(const CrossCheckViolation(
      code: CrossCheckCode.noHouseholds,
      path: 'households',
      message: 'Record at least one household before submitting the tally.',
    ));
  }
  for (var i = 0; i < households.length; i++) {
    final item = _map(households[i]);
    final label = _householdLabel(item, i);
    for (final (key, fieldLabel) in _tallyHouseholdCounters) {
      final value = _int(item[key]);
      if (value != null && value < 0) {
        violations.add(CrossCheckViolation(
          code: CrossCheckCode.negativeCount,
          path: 'households/$i/$key',
          message: '$fieldLabel cannot be negative in household $label.',
        ));
      }
    }
    final u5 = _int(item['children_u5']);
    final immunized = _int(item['children_immunized']);
    if (u5 != null && immunized != null && immunized > u5) {
      violations.add(CrossCheckViolation(
        code: CrossCheckCode.immunizedExceedsU5,
        path: 'households/$i/children_immunized',
        message:
            'Immunized cannot exceed children under 5 in household $label.',
      ));
    }
    violations.addAll(_checkHouseholdV2(item, i, label, u5, immunized));
  }

  for (final (group, counters) in _tallyGroupCounters) {
    final values = _map(payload[group]);
    for (final (key, fieldLabel) in counters) {
      final value = _int(values[key]);
      if (value != null && value < 0) {
        violations.add(CrossCheckViolation(
          code: CrossCheckCode.negativeCount,
          path: '$group/$key',
          message: '$fieldLabel cannot be negative.',
        ));
      }
    }
  }

  final sites = _list(payload['out_of_house_sites']);
  for (var i = 0; i < sites.length; i++) {
    final site = _map(sites[i]);
    final label = _householdLabel(site, i);
    final code = (site['site_type'] ?? '').toString();
    if (code.isNotEmpty && !_siteTypeLabels.containsKey(code)) {
      violations.add(CrossCheckViolation(
        code: CrossCheckCode.unknownSiteType,
        path: 'out_of_house_sites/$i/site_type',
        message: "'$code' is not a known site type.",
      ));
    }
    final value = _int(site['children_immunized']);
    if (value != null && value < 0) {
      violations.add(CrossCheckViolation(
        code: CrossCheckCode.negativeCount,
        path: 'out_of_house_sites/$i/children_immunized',
        message: 'Children immunized cannot be negative at site $label.',
      ));
    }
  }

  // A same-day revisit must name a household that missed a child on THIS tally.
  final flagged = <String>{
    for (var i = 0; i < households.length; i++)
      if (_missed(_map(households[i])) > 0) _householdLabel(_map(households[i]), i),
  };
  final revisits = _list(payload['revisits']);
  for (var i = 0; i < revisits.length; i++) {
    final row = _map(revisits[i]);
    final label = _labelOr(row['household_number'], i + 1);
    if (_answered(row['household_number']) &&
        !flagged.contains(row['household_number'].toString().trim())) {
      violations.add(CrossCheckViolation(
        code: CrossCheckCode.revisitUnknownHousehold,
        path: 'revisits/$i/household_number',
        message: 'Household $label was not flagged absent or non-compliant on '
            'this tally — record the children missed on its card, or remove '
            'the revisit.',
      ));
    }
    violations.addAll(_checkRevisitRow(row, 'revisits/$i', label));
  }

  final afp = _int(_map(payload['surveillance'])['afp_cases_seen']);
  if (afp != null && afp < 0) {
    violations.add(const CrossCheckViolation(
      code: CrossCheckCode.negativeCount,
      path: 'surveillance/afp_cases_seen',
      message: 'AFP cases seen cannot be negative.',
    ));
  }

  final vaccines = _list(payload['vaccine_accountability']);
  for (var i = 0; i < vaccines.length; i++) {
    final row = _map(vaccines[i]);
    final code = (row['vaccine'] ?? '').toString();
    // An unknown code appears in its own message *raw*, so the worker sees what
    // was actually recorded; a known one is shown by its display label.
    final name = _vaccineLabels[code] ?? (code.isEmpty ? 'this vaccine' : code);
    if (code.isNotEmpty && !_vaccineLabels.containsKey(code)) {
      violations.add(CrossCheckViolation(
        code: CrossCheckCode.unknownVaccine,
        path: 'vaccine_accountability/$i/vaccine',
        message: "'$code' is not a known vaccine type.",
      ));
    }
    for (final (key, fieldLabel) in _tallyVialCounters) {
      final value = _int(row[key]);
      if (value != null && value < 0) {
        violations.add(CrossCheckViolation(
          code: CrossCheckCode.negativeCount,
          path: 'vaccine_accountability/$i/$key',
          message: '$fieldLabel cannot be negative for $name.',
        ));
      }
    }
    final received = _int(row['vials_received']);
    // Absent reads as 0 so a half-filled row still balances against what was
    // received, rather than skipping the check until every box is typed.
    final used = _int(row['vials_used']) ?? 0;
    final returned = _int(row['vials_returned']) ?? 0;
    if (received != null && used + returned > received) {
      violations.add(CrossCheckViolation(
        code: CrossCheckCode.vialsExceedReceived,
        path: 'vaccine_accountability/$i/vials_used',
        message: 'Vials used plus returned ($used + $returned) cannot exceed '
            'vials received ($received) for $name.',
      ));
    }
  }
  return violations;
}

/// REP-06 cross-checks (M-REP-002/003): counters non-negative, and revisit
/// details only on households actually revisited.
List<CrossCheckViolation> checkNoncompliance(Map<String, Object?> payload) {
  final violations = <CrossCheckViolation>[];

  final rows = _list(payload['rows']);
  if (rows.isEmpty) {
    violations.add(const CrossCheckViolation(
      code: CrossCheckCode.noHouseholds,
      path: 'rows',
      message: 'Add at least one household row before submitting.',
    ));
  }
  for (var i = 0; i < rows.length; i++) {
    final row = _map(rows[i]);
    // The worker's own household number, which is a *string* here (REP-06 rows
    // are transcribed from a paper register, where "12b" is a real answer) —
    // unlike REP-07's numeric `n`. Falls back to position when unanswered.
    final label = _labelOr(row['household_number'], i + 1);

    for (final (key, fieldLabel) in _ncRowCounters) {
      final value = _int(row[key]);
      if (value != null && value < 0) {
        violations.add(CrossCheckViolation(
          code: CrossCheckCode.negativeCount,
          path: 'rows/$i/$key',
          message: '$fieldLabel cannot be negative in household $label.',
        ));
      }
    }

    violations.addAll(_checkRevisitRow(row, 'rows/$i', label));
  }
  return violations;
}

/// The M-REP-003 pair, shared by REP-06 rows and the tally's same-day `revisits`
/// (mirrors `_check_revisit_row`).
List<CrossCheckViolation> _checkRevisitRow(
  Map<String, Object?> row,
  String path,
  String label,
) {
  final violations = <CrossCheckViolation>[];
  if (!isYes(row['revisited'])) {
    for (final key in kRevisitFields) {
      if (_answered(row[key])) {
        violations.add(CrossCheckViolation(
          code: CrossCheckCode.revisitFieldsWithoutRevisit,
          path: '$path/$key',
          message: "Revisit details are only recorded once 'Revisited' is "
              'Yes — household $label.',
        ));
      }
    }
  } else if (!_answered(row['revisit_date'])) {
    violations.add(CrossCheckViolation(
      code: CrossCheckCode.revisitDateRequired,
      path: '$path/revisit_date',
      message: 'Enter the revisit date for household $label — it is marked '
          'revisited.',
    ));
  }
  return violations;
}

/// Children absent + non-compliant on a card (0 on a v1 card).
int _missed(Map<String, Object?> item) =>
    (_int(item['children_absent']) ?? 0) + (_int(item['children_noncompliant']) ?? 0);

/// REP-07 v2 door-side arithmetic (mirrors `_check_household_v2`). Each rule
/// needs its own fields answered, so a v1 card contributes nothing here.
List<CrossCheckViolation> _checkHouseholdV2(
  Map<String, Object?> item,
  int i,
  String label,
  int? u5,
  int? immunized,
) {
  final violations = <CrossCheckViolation>[];
  final zd0 = _int(item['zero_dose_0_11']);
  final zd1 = _int(item['zero_dose_12_59']);
  if (immunized != null &&
      (zd0 != null || zd1 != null) &&
      (zd0 ?? 0) + (zd1 ?? 0) > immunized) {
    violations.add(CrossCheckViolation(
      code: CrossCheckCode.zeroDoseExceedsImmunized,
      path: 'households/$i/zero_dose_0_11',
      message: 'Zero-dose children (${zd0 ?? 0} + ${zd1 ?? 0}) cannot exceed '
          'children immunized ($immunized) in household $label.',
    ));
  }
  final absent = _int(item['children_absent']);
  final noncompliant = _int(item['children_noncompliant']);
  if (u5 != null &&
      immunized != null &&
      immunized <= u5 &&
      (absent != null || noncompliant != null)) {
    final unimmunized = u5 - immunized;
    if ((absent ?? 0) + (noncompliant ?? 0) > unimmunized) {
      violations.add(CrossCheckViolation(
        code: CrossCheckCode.missedExceedsUnimmunized,
        path: 'households/$i/children_absent',
        message: 'Absent plus non-compliant children (${absent ?? 0} + '
            '${noncompliant ?? 0}) cannot exceed the children not immunized '
            '($unimmunized) in household $label.',
      ));
    }
  }
  if (absent != null && absent > 0 && !_answered(item['absent_reason_code'])) {
    violations.add(CrossCheckViolation(
      code: CrossCheckCode.missedReasonRequired,
      path: 'households/$i/absent_reason_code',
      message: 'Choose why the children were absent in household $label.',
    ));
  }
  if (noncompliant != null &&
      noncompliant > 0 &&
      !_answered(item['noncompliance_reason_code'])) {
    violations.add(CrossCheckViolation(
      code: CrossCheckCode.missedReasonRequired,
      path: 'households/$i/noncompliance_reason_code',
      message: 'Choose the reason for non-compliance in household $label.',
    ));
  }
  return violations;
}

/// Mirrors `str(row.get("household_number") or fallback)` — Python's `or`, not
/// Dart's null check.
///
/// Spelled out rather than approximated, because the difference is visible in a
/// message the corpus asserts. Python falls back for `None`, `""`, `0`, `False`
/// and empty collections — but **`"0"` is a truthy string**, so a household
/// genuinely numbered "0" on the paper register keeps its own label. Converting
/// to a string first (the obvious way to write this) erases exactly that
/// distinction: `0` and `"0"` would become the same thing and one of them would
/// be labelled wrongly.
String _labelOr(Object? recorded, int fallback) {
  final falsy = recorded == null ||
      recorded == '' ||
      recorded == 0 ||
      recorded == false ||
      (recorded is List && recorded.isEmpty) ||
      (recorded is Map && recorded.isEmpty);
  return falsy ? '$fallback' : recorded.toString();
}
