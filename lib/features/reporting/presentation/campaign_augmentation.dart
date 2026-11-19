import 'package:flutter/material.dart';

import '../../../core/services/campaign_crosschecks.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/capture_augmentation.dart';
import '../../capture/presentation/form_session.dart';
import '../../schedule/data/dip_day_repository.dart';
import '../../schedule/domain/dip_day_view.dart';
import '../data/tally_source.dart';

/// REP-07's campaign-day context (BUILD_PLAN 10.1, M-REP-001, FR-M-050).
///
/// **The problem this solves is an affordance one, not a data one.** The document
/// declares nine identifier fields, and five of them — state, LGA, ward,
/// settlement, team — are the DIP plan's, not the worker's: the server re-derives
/// them from `dip_day` on approval (sync contract §7.4, note a). Rendered as text
/// boxes they invite a worker standing in the sun to type five values that will be
/// silently overwritten, and to wonder afterwards whether they got them wrong.
///
/// So this tool says they are not the worker's to give:
///
/// * `adapt` marks those five [FieldSpec.hiddenByTool], so no box appears.
/// * `below` puts a **read-only card under the day picker** showing what the
///   chosen plan says. Read-only is the point: it is there so a worker can
///   confirm they picked the right day — which is the one identifier decision
///   that *is* theirs — not so they can edit the plan.
/// * The values are still written to the payload, from the plan, so a reviewer
///   opening the record before approval sees where it came from rather than five
///   blanks.
///
/// The four device-only identifiers (vaccinator names, recorder, first and last
/// household landmark) stay ordinary editable fields. They are what this device
/// genuinely knows and the server merges them on top.
///
/// **Written from the card's own lifecycle, never from `build`.** The seam has no
/// per-write hook by design (see `onSectionComplete` — a hook on every keystroke
/// would put an await in the autosave path), and `onSectionComplete` does not fire
/// in `sectioned` mode, which REP-07 is. So the card watches the selected day and
/// writes when it changes, in a post-frame callback. The alternative considered
/// and rejected was `suggest` chips on each of the five fields: correct, already
/// built, and nine taps for values the server overwrites anyway.
class CampaignAugmentation extends CaptureAugmentation {
  CampaignAugmentation(this._days, this._geo, this._tallies);

  final DipDayRepository _days;
  final DipGeoNames _geo;
  final TallySourceRepository _tallies;

  /// The draft this instance serves — one augmentation per draft (see di.dart),
  /// so holding it is holding no more than the widgets around it do. Needed by
  /// the one rule that reads two collections at once: a same-day revisit must
  /// name a household THIS tally flagged (`REVISIT_UNKNOWN_HOUSEHOLD`).
  FormSession? _session;

  @override
  Future<void> prefill(FormSession session) async {
    _session = session;
  }

  /// The field the worker picks, and the group the plan's answers live in.
  static const dayProperty = 'dip_day';
  static const identifiersProperty = 'identifiers';

  /// Identifiers the **plan** owns. Re-derived server-side on approval, so the
  /// device shows them and never asks for them.
  static const planOwned = <String>[
    'state',
    'lga',
    'ward',
    'settlement',
    'team_code',
  ];

  /// REP-06 shares the cross-check plumbing below; the day card and the hidden
  /// identifiers are REP-07's, because REP-06's document declares neither.
  static const nonComplianceToolCode = 'rep06_noncompliance';

  /// Payload properties a cross-check can address, so [blocks] can decline in one
  /// comparison for every field that no rule can possibly name.
  ///
  /// A gate on cost, not on correctness: `blocks` is called for every field at
  /// every nesting level on every rebuild, and running the whole engine 240 times
  /// for an 80-household tally to discover that `recorder_name` was never at risk
  /// is work nobody needs. Derived from the codes' own paths — if a new rule
  /// addresses a new property, it must be added here or its message will not
  /// appear, which is why the conformance test asserts the set covers the corpus.
  static const addressable = <String>{
    'households', 'children_u5', 'children_immunized',
    'streets', 'parks', 'schools', 'water_points', 'social_events',
    'months_0_11', 'months_12_59', 'afp_cases_seen',
    'vaccine', 'vials_received', 'vials_used', 'vials_returned',
    'rows', 'children_absent_count', 'children_noncompliant_count',
    'children_immunized_on_revisit', 'children_not_immunized', 'who_intervened',
    'revisit_date',
    // REP-07 v2 (phase 47): the door-side card, the sites, the same-day revisits.
    'zero_dose_0_11', 'zero_dose_12_59', 'children_absent', 'children_noncompliant',
    'absent_reason_code', 'noncompliance_reason_code',
    'site_type', 'household_number',
  };

  /// The **schema** code, not the workbook code — `forTool` is called with the
  /// published document's code (`rep07_tally`), the way every other augmentation
  /// here matches. Matching 'REP-07' compiles, runs, and silently never fires:
  /// the tool simply behaves as though the augmentation were not registered.
  static const toolCode = 'rep07_tally';

  @override
  bool handles(String code) =>
      code == toolCode || code == nonComplianceToolCode;

  @override
  FieldSpec? adapt(
    FieldSpec field,
    FormSession session,
    AppLocalizations l10n, {
    required bool hausa,
  }) {
    if (session.toolCode != toolCode) return null;
    if (!planOwned.contains(field.property)) return null;
    // Hidden whether or not a day is chosen yet: a box that appears before the
    // day is picked and vanishes after it would read as the form losing a field.
    return field.asHiddenByTool();
  }

  /// Surfaces a cross-check violation **on the field that broke it** (10.4).
  ///
  /// This is the whole point of routing through `blocks` rather than showing a
  /// dialog at Submit: an issue raised here is counted by `toolIssuesIn`, so it
  /// blocks Submit *and* lands on the offending household card carrying the
  /// contract's own sentence. A dialog would tell a worker household 23 is wrong
  /// and leave them to find household 23 among eighty.
  ///
  /// **The message is produced by the shared engine and passed through
  /// untouched.** `checkTally` writes the sentence the server also writes
  /// (FR-M-050 quotes it verbatim); rewording it here for tone would put two
  /// different sentences in front of one worker for one fault.
  ///
  /// **Run against the field's own scope, not the whole payload**, which works
  /// because every one of the seven rules compares siblings: immunized against
  /// under-5 in the same household, used+returned against received in the same
  /// vaccine row, revisit details against `revisited` in the same row. The scope
  /// is wrapped back into the shape the engine expects ([containerOf]) so the
  /// message comes out identical — including its label, since "household 23"
  /// reads `n` out of that very scope. The alternative was widening the seam to
  /// pass the session, which every other augmentation would then carry for one
  /// tool's benefit.
  @override
  String? blocks(
    FieldSpec field,
    Map<String, dynamic> scope,
    AppLocalizations l10n,
  ) {
    if (!addressable.contains(field.property)) return null;

    // The one rule that spans two collections: a revisit row's household must
    // be one this tally flagged. Asked with the whole household list beside the
    // row, which only the session can supply; REP-06's own rows have no such
    // rule, so on that tool the field is left to the schema.
    if (field.property == 'household_number') {
      final session = _session;
      if (session == null || session.toolCode != toolCode) return null;
      for (final violation in checkTally({
        'households': session.payload['households'] ?? const [],
        'revisits': [scope],
      })) {
        if (violation.code == CrossCheckCode.revisitUnknownHousehold) {
          return violation.message;
        }
      }
      return null;
    }

    final container = containerOf[field.property];
    final Map<String, Object?> subject;
    if (container == null) {
      // The repeatable itself (`households`, `rows`) — its scope *is* the
      // payload, so NO_HOUSEHOLDS is asked about the real thing.
      subject = scope;
    } else {
      final (key, isList) = container;
      subject = {key: isList ? [scope] : scope};
    }

    final violations = _isNonCompliance(field)
        ? checkNoncompliance(subject)
        : checkTally(subject);

    for (final violation in violations) {
      // Filtered by the path's own last segment rather than by position: running
      // the engine on a slice also raises the container's emptiness rules, which
      // belong to a different field than the one asking.
      if (violation.path.split('/').last == field.property) {
        return violation.message;
      }
    }
    return null;
  }

  /// Which container a property lives in, and whether it is a list.
  ///
  /// Explicit rather than derived from the document: the engine's paths are fixed
  /// by the contract, and a document that renamed a section would still produce
  /// `out_of_house/streets`. Deriving it from the render tree would couple two
  /// things the server keeps apart.
  static const containerOf = <String, (String, bool)>{
    'children_u5': ('households', true),
    'children_immunized': ('households', true),
    'zero_dose_0_11': ('households', true),
    'zero_dose_12_59': ('households', true),
    'children_absent': ('households', true),
    'children_noncompliant': ('households', true),
    'absent_reason_code': ('households', true),
    'noncompliance_reason_code': ('households', true),
    // A site's `children_immunized` shares its name with the household card's;
    // the household container wins here, and a site stepper cannot go negative
    // (min 0), so the only site rule left — an unknown type — is on `site_type`.
    'site_type': ('out_of_house_sites', true),
    // A revisit row's household number is checked against the whole household
    // list (see `blocks`), never through this slice — listed so the routing
    // test's "every addressable property has a container" holds.
    'household_number': ('revisits', true),
    'streets': ('out_of_house', false),
    'parks': ('out_of_house', false),
    'schools': ('out_of_house', false),
    'water_points': ('out_of_house', false),
    'social_events': ('out_of_house', false),
    'months_0_11': ('zero_dose', false),
    'months_12_59': ('zero_dose', false),
    'afp_cases_seen': ('surveillance', false),
    'vaccine': ('vaccine_accountability', true),
    'vials_received': ('vaccine_accountability', true),
    'vials_used': ('vaccine_accountability', true),
    'vials_returned': ('vaccine_accountability', true),
    'children_absent_count': ('rows', true),
    'children_noncompliant_count': ('rows', true),
    'children_immunized_on_revisit': ('rows', true),
    'children_not_immunized': ('rows', true),
    'who_intervened': ('rows', true),
    'revisit_date': ('rows', true),
  };

  /// REP-06's properties, by the container they belong to — the two tools share
  /// no addressable property, so the container decides which engine to run and no
  /// tool code needs threading down here.
  bool _isNonCompliance(FieldSpec field) =>
      field.property == 'rows' ||
      containerOf[field.property]?.$1 == 'rows';

  /// REP-06's "revisit due" prompt (M-REP-003) — **advice, never a blocker**.
  ///
  /// A non-compliant household is meant to be revisited the same day or the next.
  /// The server does not enforce that: `_revisit_summary_for_day` counts identified
  /// against resolved and never looks at a date. So this is on the card to be
  /// useful while the round is still running, and it is routed through `advises`
  /// rather than `blocks` precisely so it cannot refuse a record the server would
  /// accept — see the note on the seam.
  ///
  /// Two states rather than one, because they call for different actions: inside
  /// the window there is still time to go back, and past it the row needs a
  /// supervisor rather than a walk. Neither stops a submit.
  ///
  /// Asked of the **repeatable field** with the row as its scope, so one note is
  /// produced per card rather than one per child field.
  @override
  String? advises(
    FieldSpec field,
    Map<String, dynamic> scope,
    Map<String, dynamic> record,
    AppLocalizations l10n,
  ) {
    if (field.property != rowsProperty) return null;
    if (isYes(scope['revisited'])) return null;

    // The day the household was found non-compliant. Read off the row's own
    // parent record rather than guessed from `DateTime.now()`: a tally filled the
    // next morning is normal, and dating the window from "today" would mark every
    // late-entered row overdue the moment it was typed.
    final found = DateTime.tryParse(
        (scope[foundOnProperty] ?? record[foundOnProperty] ?? '').toString());
    if (found == null) return l10n.revisitDue;

    // Same day or the next: the deadline is the day after it was found.
    final deadline = DateTime(found.year, found.month, found.day)
        .add(const Duration(days: 1));
    final today = _todayOf(DateTime.now());
    return today.isAfter(deadline) ? l10n.revisitOverdue : l10n.revisitDue;
  }

  static DateTime _todayOf(DateTime now) =>
      DateTime(now.year, now.month, now.day);

  /// The rows repeatable, and the row-level date the window is measured from.
  static const rowsProperty = 'rows';

  /// The last of the three vial boxes, so the balance sits under the arithmetic
  /// rather than above half of it.
  static const vialsReturnedProperty = 'vials_returned';
  static const foundOnProperty = 'implementation_date';

  /// The tally's same-day revisits, and REP-06's rows.
  static const revisitsProperty = 'revisits';

  @override
  Widget? below(
    BuildContext context,
    FieldSpec field,
    FormSession session,
    Map<String, dynamic> scope,
  ) {
    // REP-06 v2: the households this device flagged on its tally for the same
    // day, one tap each to become a revisit row (phase 47).
    if (session.toolCode == nonComplianceToolCode) {
      if (field.property != rowsProperty) return null;
      return _FromTallyPrompt(
        tallies: _tallies,
        session: session,
        field: field,
        scope: scope,
        dayId: session.payload[dayProperty] as String?,
      );
    }
    if (session.toolCode != toolCode) return null;
    // The households flagged on the cards that have no revisit row yet.
    if (field.property == revisitsProperty) {
      return _RevisitPrompt(session: session, field: field, scope: scope);
    }
    // The vial arithmetic, live under the last box it depends on (10.2).
    if (field.property == vialsReturnedProperty) {
      return _VialsBalanceCard(row: scope);
    }
    if (field.property != dayProperty) return null;
    return _DayContextCard(
      days: _days,
      geo: _geo,
      session: session,
      dayId: session.valueOf(field, scope) as String?,
    );
  }
}

class _DayContextCard extends StatefulWidget {
  const _DayContextCard({
    required this.days,
    required this.geo,
    required this.session,
    required this.dayId,
  });

  final DipDayRepository days;
  final DipGeoNames geo;
  final FormSession session;
  final String? dayId;

  @override
  State<_DayContextCard> createState() => _DayContextCardState();
}

class _DayContextCardState extends State<_DayContextCard> {
  DipDayView? _day;
  String? _wardName;

  /// The day whose identifiers are already in the payload, so a rebuild does not
  /// rewrite them and a *changed* day does.
  String? _written;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_DayContextCard old) {
    super.didUpdateWidget(old);
    if (old.dayId != widget.dayId) _load();
  }

  Future<void> _load() async {
    final id = widget.dayId;
    if (id == null || id.isEmpty) {
      if (mounted) setState(() => _day = null);
      return;
    }
    final day = await widget.days.byId(id);
    // The plan names a ward by refdata id; the name comes from the mirror the
    // device already holds. A ward that has not synced shows no ward line rather
    // than a raw uuid — the same choice My Schedule makes.
    final ward = day == null ? null : await widget.geo.wardName(day.wardId);
    if (!mounted) return;
    setState(() {
      _day = day;
      _wardName = ward;
    });
    if (day != null && _written != id) {
      _written = id;
      // Post-frame: this runs from a load a build started, and writing to the
      // session notifies its listeners — in the same frame that would be a
      // setState during build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _writeIdentifiers(day, ward);
      });
    }
  }

  /// Copies the plan's identifiers into the payload.
  ///
  /// Overwrites rather than filling blanks — the opposite of `prefill`'s rule, and
  /// deliberately so: these are not a worker's answers to protect, they are the
  /// plan's, and a worker correcting a mis-picked day must not be left with the
  /// previous day's ward attached to this one.
  ///
  /// `state` and `lga` are **not** written, because the plan does not carry them —
  /// §7.5 gives a day a ward id, a settlement and a team. The server re-derives
  /// the whole set from `dip_day` on approval (§7.4 note a), so guessing them by
  /// walking up the geo tree would be inventing data the record does not need.
  void _writeIdentifiers(DipDayView day, String? ward) {
    FieldSpec? group;
    for (final f in widget.session.doc.fields) {
      if (f.property == CampaignAugmentation.identifiersProperty) group = f;
    }
    if (group == null) return;
    final scope = widget.session.groupScope(widget.session.payload, group);
    for (final child in group.children) {
      final value = switch (child.property) {
        'ward' => ward,
        'settlement' => day.settlement,
        'team_code' => day.teamCode,
        _ => null,
      };
      if (value != null) widget.session.write(scope, child, value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final day = _day;
    if (day == null) return const SizedBox.shrink();

    final rows = <(String, String)>[
      if (_wardName case final String value) (l10n.campaignWard, value),
      (l10n.campaignSettlement, day.settlement),
      if (day.teamCode case final String value) (l10n.campaignTeam, value),
    ];

    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.m),
        decoration: BoxDecoration(
          color: AppColors.surfaceDim,
          borderRadius: BorderRadius.circular(AppSpacing.s),
          border: Border.all(color: AppColors.outlineFaint),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.event_available_rounded,
                    size: 20, color: AppColors.inkMuted),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: Text(
                    l10n.campaignFromPlan,
                    style: Theme.of(context)
                        .textTheme
                        .labelLarge
                        ?.copyWith(color: AppColors.inkMuted),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.s),
            for (final (label, value) in rows)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 104,
                      child: Text(label,
                          style: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.copyWith(color: AppColors.inkMuted)),
                    ),
                    Expanded(
                      child: Text(value,
                          key: ValueKey('plan-${label.toLowerCase()}'),
                          style: Theme.of(context).textTheme.bodyMedium),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Vaccine accountability, added up as it is typed (BUILD_PLAN 10.2, M-REP-002).
///
/// **The point is the timing, not the sum.** `VIALS_EXCEED_RECEIVED` already
/// refuses a row where used + returned exceeds received, and has since 10.3 — but
/// only at Submit, which for a supervisor reconciling a cold box at the end of a
/// long day is the wrong moment to learn that two numbers do not meet. This says
/// so as the third box is filled.
///
/// **It asks the engine rather than comparing the numbers again.** A card that
/// did its own `used + returned > received` would be an eighth implementation of a
/// rule that already exists twice, free to drift from both — and a live display
/// that disagreed with the gate is worse than none, because it teaches a worker
/// that the refusal is arbitrary. So the "over" state comes from running
/// [checkTally] on this row and looking for the code.
///
/// Read-only, and it never blocks: `blocks` does that, from the same rule.
class _VialsBalanceCard extends StatelessWidget {
  const _VialsBalanceCard({required this.row});

  final Map<String, dynamic> row;

  static int? _int(Object? v) =>
      v is num ? v.toInt() : int.tryParse((v ?? '').toString());

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final received = _int(row['vials_received']);
    // Nothing to reconcile against yet. An empty card here would be furniture on
    // the one screen that is already four boxes long.
    if (received == null) return const SizedBox.shrink();

    final used = _int(row['vials_used']) ?? 0;
    final returned = _int(row['vials_returned']) ?? 0;
    final outstanding = received - used - returned;

    // The gate's own verdict on this row, so the two can never disagree.
    final over = checkTally({'vaccine_accountability': [row]})
        .any((v) => v.code == CrossCheckCode.vialsExceedReceived);

    // Red for "over" is the app-wide refusal colour (`ThemeData.error` is
    // `statusAttention`), and this state does block Submit, so it reads like
    // every other validation message. "Balanced" is the one that must NOT be
    // teal: `statusSynced` means **sent**, and this card sits on a draft in a
    // supervisor's hand at the end of a round (M-UI-005). `noticeSettled`
    // exists for exactly this — see the note beside it in app_colors.dart.
    final (message, colour) = over
        ? (l10n.vialsOver(-outstanding), AppColors.statusAttention)
        : outstanding == 0
            ? (l10n.vialsBalanced(received), AppColors.noticeSettled)
            : (l10n.vialsRemaining(outstanding, received), AppColors.inkMuted);

    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(AppSpacing.m),
        decoration: BoxDecoration(
          color: AppColors.surfaceDim,
          borderRadius: BorderRadius.circular(AppSpacing.s),
          border: Border.all(color: AppColors.outlineFaint),
        ),
        child: Row(
          children: [
            Icon(
              over
                  ? Icons.error_outline_rounded
                  : outstanding == 0
                      ? Icons.check_circle_outline_rounded
                      : Icons.calculate_outlined,
              size: 20,
              color: colour,
            ),
            const SizedBox(width: AppSpacing.s),
            Expanded(
              child: Text(
                message,
                key: const ValueKey('vials-balance'),
                style:
                    Theme.of(context).textTheme.bodyMedium?.copyWith(color: colour),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Under the tally's Revisits list: every household the cards flagged (a child
/// absent or non-compliant) that has no revisit row yet, as one-tap adds.
///
/// Derived from the payload on every build rather than cached — a household
/// flagged five minutes ago must appear here without the worker leaving the
/// section. Nothing is added automatically: a revisit row is a claim that the
/// team went back, and only the team can make it.
class _RevisitPrompt extends StatelessWidget {
  const _RevisitPrompt({
    required this.session,
    required this.field,
    required this.scope,
  });

  final FormSession session;
  final FieldSpec field;
  final Map<String, dynamic> scope;

  static int _int(Object? v) =>
      v is num ? v.toInt() : int.tryParse((v ?? '').toString()) ?? 0;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final households = session.payload['households'];
    final flagged = <(String, int, int)>[];
    if (households is List) {
      for (var i = 0; i < households.length; i++) {
        final h = households[i];
        if (h is! Map) continue;
        final absent = _int(h['children_absent']);
        final noncompliant = _int(h['children_noncompliant']);
        if (absent + noncompliant <= 0) continue;
        final n = _int(h['n']) > 0 ? _int(h['n']) : i + 1;
        flagged.add(('$n', absent, noncompliant));
      }
    }
    final present = {
      for (final row in session.itemsOf(scope, field))
        (row['household_number'] ?? '').toString().trim(),
    };
    final pending = [for (final f in flagged) if (!present.contains(f.$1)) f];

    if (flagged.isEmpty) {
      return _Note(text: l10n.revisitFlaggedNone);
    }
    if (pending.isEmpty) {
      return _Note(text: l10n.revisitAllAdded);
    }
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.revisitFlagged,
              style: Theme.of(context)
                  .textTheme
                  .labelLarge
                  ?.copyWith(color: AppColors.inkMuted)),
          for (final (number, absent, noncompliant) in pending)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: OutlinedButton.icon(
                key: ValueKey('revisit-add-$number'),
                onPressed: () => session.addItem(scope, field, {
                  'household_number': number,
                  'revisited': 'no',
                }),
                icon: const Icon(Icons.event_repeat_rounded),
                label: Text(
                  '${l10n.revisitAddHousehold(int.tryParse(number) ?? 0)}'
                  ' · ${l10n.revisitMissed(absent, noncompliant)}',
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Under REP-06's rows: the households this device flagged on its own tally for
/// the chosen day — the next morning's revisit list, prefilled rather than
/// re-typed from memory (phase 47).
class _FromTallyPrompt extends StatefulWidget {
  const _FromTallyPrompt({
    required this.tallies,
    required this.session,
    required this.field,
    required this.scope,
    required this.dayId,
  });

  final TallySourceRepository tallies;
  final FormSession session;
  final FieldSpec field;
  final Map<String, dynamic> scope;
  final String? dayId;

  @override
  State<_FromTallyPrompt> createState() => _FromTallyPromptState();
}

class _FromTallyPromptState extends State<_FromTallyPrompt> {
  List<FlaggedHousehold>? _flagged;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_FromTallyPrompt old) {
    super.didUpdateWidget(old);
    if (old.dayId != widget.dayId) _load();
  }

  Future<void> _load() async {
    final rows = await widget.tallies.flaggedForDay(widget.dayId);
    if (mounted) setState(() => _flagged = rows);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final dayId = widget.dayId;
    final flagged = _flagged;
    if (dayId == null || dayId.isEmpty || flagged == null) {
      return const SizedBox.shrink();
    }
    if (flagged.isEmpty) return _Note(text: l10n.revisitFromTallyNone);
    final present = {
      for (final row in widget.session.itemsOf(widget.scope, widget.field))
        (row['household_number'] ?? '').toString().trim(),
    };
    final pending = [
      for (final h in flagged) if (!present.contains(h.householdNumber)) h,
    ];
    if (pending.isEmpty) return _Note(text: l10n.revisitAllAdded);
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.revisitFromTally,
              style: Theme.of(context)
                  .textTheme
                  .labelLarge
                  ?.copyWith(color: AppColors.inkMuted)),
          for (final h in pending)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: OutlinedButton.icon(
                key: ValueKey('revisit-from-tally-${h.n}'),
                onPressed: () => widget.session
                    .addItem(widget.scope, widget.field, h.toRow()),
                icon: const Icon(Icons.home_work_outlined),
                label: Text(
                  '${l10n.revisitAddHousehold(h.n)}'
                  '${h.headName.isEmpty ? '' : ' · ${h.headName}'}'
                  ' · ${l10n.revisitMissed(h.absent, h.noncompliant)}',
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: AppSpacing.s),
        child: Text(text,
            style: Theme.of(context)
                .textTheme
                .bodyMedium
                ?.copyWith(color: AppColors.inkMuted)),
      );
}
