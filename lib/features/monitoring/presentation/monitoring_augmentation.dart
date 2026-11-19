import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/capture_augmentation.dart';
import '../../capture/presentation/form_session.dart';
import '../../capture/presentation/plan_row_card.dart';
import '../../tracker/data/tracker_row_repository.dart';
import 'sheet_capture_screen.dart';

/// MON-02's and MON-04's two rules that no JSON Schema can state
/// (M-MON02-010, M-MON04-010).
///
/// **These mirror server validators, and the direction matters.** The backend
/// registered `visit_checks.check_supervision` and `check_attendance` this phase,
/// so a record breaking either rule now comes back per-record `rejected`. Mobile
/// must therefore block *first* — otherwise a worker queues a record offline,
/// walks away, and finds it refused hours later for something the handset could
/// have said at the time. This is the sanctioned pair the contract describes:
/// `register_validator(tool_code, fn)` on the server, `blocks` here, same rule
/// twice by design (M-NFR-007).
///
/// Why neither rule could live in the document instead — the question worth
/// asking every time, because most rules can:
///
/// * **MON-02: at least one focus area assessed.** `minItems` cannot express it.
///   The 13 areas are a fixed grid and the device pre-creates all 13 cards
///   (`preset_items`), each with `status: ""` until answered, so any count is
///   satisfied before the supervisor has looked at one. And a *missing*
///   `focus_areas` is worse than an empty one: the server's normalizer fills it
///   out to 13 blank rows, so the visit materialized reading complete with a
///   `{done: 0, not_done: 0, not_applicable: 0}` compliance strip —
///   indistinguishable from a real visit where nothing was in place.
/// * **MON-04: an attendee has a name.** Expressible as per-item `required` in
///   principle, and it is not in the published document — so rather than wait for
///   a schema change to reach every handset, the rule lives here where the server
///   already enforces it. An attendance row with no name is not evidence of
///   anyone attending.
///
/// The phone rule beside it needed no seam at all: `phone` is a widget, and
/// `FormValidator` derives NG-11 from the widget (Phase 8). That is still the
/// first thing to try.
class MonitoringAugmentation extends CaptureAugmentation {
  const MonitoringAugmentation(this._implementation, this._transition);

  /// The two tracker vocabularies MON-04 v2's anchor can point at — the same pair
  /// `ReportingAugmentation` holds for REP-05, and the same rows: a plan row chosen
  /// on the attendance sheet and one chosen on the activity report about it must be
  /// the same row, because that is what the server matches them on.
  final TrackerRowRepository _implementation;
  final TrackerRowRepository _transition;

  static const supervisionTool = 'mon02_supervision';
  static const attendanceTool = 'mon04_attendance';

  static const focusAreasProperty = 'focus_areas';
  static const statusProperty = 'status';
  static const attendeeNameProperty = 'full_name';
  static const attendeePhoneProperty = 'phone';
  static const attendeesProperty = 'attendees';
  static const activityTitleProperty = 'activity_title';

  /// MON-04 v2's activity anchor (W-MON-04-040). Same property names REP-05 uses,
  /// because it is the same question and the same option list
  /// (`report_activity_source`) — see `sourceKindProperty` there.
  static const sourceKindProperty = 'activity_source_kind';
  static const sourceIdProperty = 'activity_source_id';
  static const actionPlanKind = 'action_plan';
  static const transitionRoadmapKind = 'transition_roadmap';

  /// The three answers that count as *assessed*. `""` is a legal stored value —
  /// it is how an unanswered area of the fixed grid is represented — and
  /// deliberately not one of these.
  static const assessedStatuses = {'done', 'not_done', 'not_applicable'};

  @override
  bool handles(String code) =>
      code == supervisionTool || code == attendanceTool;

  /// The plan row's id is written by the card below the source picker; a text box
  /// would invite somebody to type a uuid.
  @override
  FieldSpec? adapt(
    FieldSpec field,
    FormSession session,
    AppLocalizations l10n, {
    required bool hausa,
  }) {
    if (session.toolCode != attendanceTool) return null;
    if (field.property != sourceIdProperty) return null;
    return field.asHiddenByTool();
  }

  @override
  String? blocks(
    FieldSpec field,
    Map<String, dynamic> scope,
    AppLocalizations l10n,
  ) {
    // MON-02. Attached to the repeatable itself, which `toolIssuesIn` visits
    // with the section scope after its children — so the blocker renders against
    // the grid rather than against one arbitrary card.
    if (field.property == focusAreasProperty &&
        field.widget == FieldWidget.repeatableGroup) {
      final items = scope[focusAreasProperty];
      if (items is! List) return l10n.supervisionNoAreaAssessed;
      for (final item in items) {
        if (item is! Map) continue;
        final status = (item[statusProperty] ?? '').toString().trim();
        if (assessedStatuses.contains(status)) return null;
      }
      return l10n.supervisionNoAreaAssessed;
    }

    // MON-04. Attached to the child, which is visited with the *item* scope, so
    // the blocker lands on the card it blames and carries its index.
    if (field.property == attendeeNameProperty &&
        field.widget == FieldWidget.text) {
      final name = (scope[attendeeNameProperty] ?? '').toString().trim();
      // Only once the card has something else on it. A freshly added card is a
      // card the worker is still filling in, and refusing it the instant it
      // appears would make Add feel broken.
      if (name.isEmpty && _hasAnyOtherAnswer(scope)) {
        return l10n.attendanceNameRequired;
      }
    }
    return null;
  }

  /// MON-04's duplicate assist (M-MON04-020): same name **and** phone as an
  /// earlier attendee in this session.
  ///
  /// A `below` widget, not a `blocks` rule, and that is the requirement rather
  /// than a shortcut: the SRD says it "flags the new card for confirmation". Two
  /// people at one venue really can share a name, and a phone is often the
  /// household's rather than the person's, so a device that refused the row would
  /// be overruling the only person who can tell. The same judgement MOB-04's
  /// duplicate guard makes about settlements — warn, never block.
  ///
  /// Keyed on name + the phone's **digits**, mirroring the server's own
  /// `dedup_key`, so the two agree on what a duplicate is.
  @override
  Widget? below(
    BuildContext context,
    FieldSpec field,
    FormSession session,
    Map<String, dynamic> scope,
  ) {
    // The paper path's way in (M-MON04-030). Hung off `activity_title` because
    // that is the one header field step 4 requires, so a sheet can never be
    // photographed before the thing it is a sheet *for* has a name.
    //
    // A `below` widget that navigates rather than collects — the same shape
    // MOB-11 uses to reach its tree screen. It does not answer a field, and the
    // venue is deliberately not where transcription happens.
    // MON-04 v2's anchor: the community's plan rows, to tap one rather than type a
    // uuid. Returns null for `unplanned` — that names no row, and the worker types
    // the title in the ordinary box below.
    if (field.property == sourceKindProperty &&
        session.toolCode == attendanceTool) {
      final kind = session.valueOf(field, scope) as String?;
      final TrackerRowRepository repository;
      switch (kind) {
        case actionPlanKind:
          repository = _implementation;
        case transitionRoadmapKind:
          repository = _transition;
        default:
          return null;
      }
      return PlanRowCard(
        repository: repository,
        session: session,
        kind: kind!,
        communityId: (session.payload['community'] as String?)?.trim(),
        rowIdProperty: sourceIdProperty,
        // MON-04's header dates, which are not REP-05's names.
        startProperty: 'activity_start',
        endProperty: 'activity_end',
      );
    }

    // At the foot of the session section, not under `activity_title` — the same
    // move REP-03's card made, for the same reason and on the same day: the title
    // is what *gates* the paper path (the park endpoint requires it), which says
    // nothing about where the card belongs. Mid-header it interrupted the fields
    // a worker is still filling in. See [isSectionFootFor].
    if (session.doc.tool == 'MON-04' &&
        isSectionFootFor(session.doc, field, activityTitleProperty)) {
      // **Always rendered, never gated on the title's value.**
      //
      // The first cut returned null until `activity_title` was non-empty, which
      // works in a test that seeds the draft and never on a handset: a form
      // autosaves text *silently* — `write(silent: true)`, no `notifyListeners`,
      // so the cursor survives — and nothing rebuilds when the worker types. The
      // card therefore never appeared, whatever they typed. Phase 8 wrote this
      // lesson down after the problem tree showed a core problem several
      // keystrokes stale, and recorded that any `below` widget depending on a
      // text field will lag. This was that widget.
      //
      // So the card does not read the title at build time at all. It reads it on
      // **tap**, from the session, and says so if it is still blank — the same
      // recompute-at-tap-time rule that a silent-write form forces everywhere
      // else (gotcha 5).
      return _PaperPathCard(session: session);
    }

    // Hung off `phone`, the second half of the key: warning on `full_name` would
    // fire while the worker was still typing the number that distinguishes them.
    if (field.property != attendeePhoneProperty) return null;

    final key = _dedupKey(scope);
    if (key == null) return null;

    final items = session.payload[attendeesProperty];
    if (items is! List) return null;

    var seenSelf = false;
    for (final item in items) {
      if (item is! Map<String, dynamic>) continue;
      if (identical(item, scope)) {
        seenSelf = true;
        continue;
      }
      // Only *earlier* cards count, so the notice appears on the new one — the
      // card the worker is looking at — rather than on the person who signed
      // first and did nothing wrong.
      if (seenSelf) break;
      if (_dedupKey(item) == key) {
        return _DuplicateNotice(
          name: (scope[attendeeNameProperty] ?? '').toString().trim(),
        );
      }
    }
    return null;
  }

  /// Normalized name + phone digits, or null when either half is missing — a
  /// half-filled card is not a duplicate of anything yet.
  static String? _dedupKey(Map<dynamic, dynamic> item) {
    final name = (item[attendeeNameProperty] ?? '')
        .toString()
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ');
    final digits =
        (item[attendeePhoneProperty] ?? '').toString().replaceAll(RegExp(r'\D'), '');
    if (name.isEmpty || digits.isEmpty) return null;
    return '$name|$digits';
  }

  bool _hasAnyOtherAnswer(Map<String, dynamic> scope) {
    for (final entry in scope.entries) {
      if (entry.key == attendeeNameProperty) continue;
      final value = entry.value;
      if (value == null) continue;
      if (value is String && value.trim().isEmpty) continue;
      if (value is bool && !value) continue;
      if (value is Iterable && value.isEmpty) continue;
      return true;
    }
    return false;
  }
}

/// The duplicate-assist notice. Advisory, in the notice palette — it is asking a
/// question, not reporting a sync state or an error (M-UI-005).
class _DuplicateNotice extends StatelessWidget {
  const _DuplicateNotice({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      margin: const EdgeInsets.only(top: AppSpacing.s),
      padding: const EdgeInsets.all(AppSpacing.m),
      decoration: BoxDecoration(
        color: AppColors.noticeActionBg,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.people_alt_rounded,
              size: 20, color: AppColors.noticeAction),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: Text(
              l10n.attendanceDuplicateNotice(name),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}


/// The way into the paper path from the form the worker is already filling.
class _PaperPathCard extends StatelessWidget {
  const _PaperPathCard({required this.session});

  final FormSession session;

  String _text(String key) =>
      (session.payload[key] ?? '').toString().trim();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Card(
      margin: const EdgeInsets.only(top: AppSpacing.s),
      child: ListTile(
        leading: const Icon(Icons.photo_camera_rounded,
            color: AppColors.noticeAction),
        title: Text(l10n.sheetOpenPaperPath),
        subtitle: Text(l10n.sheetEmptyBody),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () {
          // Read at tap time, not at build time — see the note in `below`.
          final title = _text(MonitoringAugmentation.activityTitleProperty);
          if (title.isEmpty) {
            // Refused with a reason rather than a dead tile. A card that does
            // nothing when pressed is the shape of bug this project has chased
            // more than once.
            ScaffoldMessenger.of(context)
              ..clearSnackBars()
              ..showSnackBar(SnackBar(content: Text(l10n.sheetNeedsTitle)));
            return;
          }
          final community = _text('community');
          final location = _text('activity_location');
          // Read at tap time like the title, and for the same reason: the picker
          // writes silently, so nothing rebuilds when a row is chosen.
          final source = _text(MonitoringAugmentation.sourceKindProperty);
          final rowId = _text(MonitoringAugmentation.sourceIdProperty);
          // Before the camera, not after — see `PlanRowCard.lacksRow`.
          if (PlanRowCard.lacksRow(source, rowId)) {
            ScaffoldMessenger.of(context)
              ..clearSnackBars()
              ..showSnackBar(SnackBar(content: Text(l10n.sheetNeedsPlanRow)));
            return;
          }
          // Pushed with a raw route from inside the augmentation, as MOB-11's
          // tree screen is: the renderer must not learn what a tool's extra
          // screens are.
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => SheetCaptureScreen(
                activityTitle: title,
                communityId: community.isEmpty ? null : community,
                projectId: session.projectId,
                activityLocation: location.isEmpty ? null : location,
                activitySource: source.isEmpty ? null : source,
                activityRowId: rowId.isEmpty ? null : rowId,
              ),
            ),
          );
        },
      ),
    );
  }
}
