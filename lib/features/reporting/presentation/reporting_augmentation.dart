import 'package:flutter/material.dart';

import '../../../core/media/activity_photo_queue.dart';
import '../../../core/utils/app_dates.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../auth/data/auth_repository.dart';
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/capture_augmentation.dart';
import '../../capture/presentation/form_session.dart';
import '../../capture/presentation/plan_row_card.dart';
import '../../tracker/data/tracker_row_repository.dart';
import 'activity_pictures_screen.dart';

/// The field reports' few touches on otherwise schema-driven forms
/// (BUILD_PLAN 19.3, M-REP-005..007).
///
/// REP-01/02/05 are ordinary captures from published documents, and nearly
/// everything about them is the renderer's business. Three things are not:
///
/// * **REP-01's period defaults to this week.** A weekly report is filed for the
///   week just worked, so the blank is a question with a known answer. Filled
///   once, blanks-only, the way `CompletedByAugmentation` fills a name — a worker
///   filing last week's report steps the picker back and their choice sticks.
/// * **REP-02's prepared-by and sign-off names come from the session user**,
///   blanks-only, for the same reason as MOB-07's `completed_by`.
/// * **REP-05's plan-row picker.** The document has `activity_source_id`, a text
///   property holding the tracker `row_id` of the Action Plan (MON-01) or
///   Transition Road Map (MON-03) activity being reported on. A text box inviting
///   a worker to type a uuid is wrong, so `adapt` hides it and `below` puts a card
///   under "Where does this activity come from?" that lists the community's cached
///   plan rows of the chosen kind. Tapping one writes the id and fills the header
///   (title, dates, status) — **blanks only** for the header, because a worker who
///   already corrected the title should not lose it to a second tap.
///
/// Why a card and not a `reference` entity: a new entity touches the contract's
/// entity list, the mirror registry, `nameFor` and the web preview, for one field
/// — and a `reference` picker can write exactly one answer, whereas this one has
/// to write five. The plan rows are already on the device (`tracker_rows`, both
/// kinds), so no new inbox slot and no migration are needed either.
///
/// Written from the card's own tap handler, never from `build` — the seam has no
/// per-write hook, and `onSectionComplete` does not fire in `sectioned` mode.
class ReportingAugmentation extends CaptureAugmentation {
  const ReportingAugmentation(this._implementation, this._transition, this._auth, [this._pictures]);

  final TrackerRowRepository _implementation;
  final TrackerRowRepository _transition;
  final AuthRepository _auth;

  /// REP-05's pictures of the activity (Phase 27). Optional so the existing tests,
  /// which build this augmentation for its other hooks, need not supply one.
  final ActivityPhotoQueue? _pictures;

  static const weeklyToolCode = 'rep01_weekly';
  static const monthlyToolCode = 'rep02_monthly';
  static const activityToolCode = 'rep05_activity';
  static const toolCodes = {weeklyToolCode, monthlyToolCode, activityToolCode};

  /// REP-01's `date_range` (appearance `week`).
  static const periodProperty = 'period';

  /// REP-05's source discriminator and the row id it implies.
  static const sourceKindProperty = 'activity_source_kind';
  static const sourceIdProperty = 'activity_source_id';

  /// The `report_activity_source` codes that name a plan (the third, `unplanned`,
  /// names none and the id is cleared by skip logic).
  static const actionPlanKind = 'action_plan';
  static const transitionRoadmapKind = 'transition_roadmap';

  /// REP-02's two groups that carry a person's name.
  static const basicInfoProperty = 'basic_info';
  static const signOffProperty = 'sign_off';

  @override
  bool handles(String code) => toolCodes.contains(code);

  @override
  Future<void> prefill(FormSession session) async {
    switch (session.toolCode) {
      case weeklyToolCode:
        _prefillPeriod(session);
      case monthlyToolCode:
        await _prefillNames(session);
    }
  }

  void _prefillPeriod(FormSession session) {
    final field = session.doc.fields
        .where((f) => f.property == periodProperty && f.widget == FieldWidget.dateRange)
        .firstOrNull;
    if (field == null) return;
    final existing = session.payload[periodProperty];
    if (existing is Map && (existing['start'] ?? '').toString().isNotEmpty) return;
    final monday = AppDates.isoWeekStart(DateTime.now());
    session.write(session.payload, field, {
      'start': AppDates.formatIsoDate(monday),
      'end': AppDates.formatIsoDate(monday.add(const Duration(days: 6))),
    });
  }

  Future<void> _prefillNames(FormSession session) async {
    final targets = <(FieldSpec group, FieldSpec child)>[];
    for (final group in session.doc.fields) {
      if (group.widget != FieldWidget.group) continue;
      final String childProperty;
      switch (group.property) {
        case basicInfoProperty:
          childProperty = 'prepared_by_name';
        case signOffProperty:
          childProperty = 'name';
        default:
          continue;
      }
      final child = group.children.where((c) => c.property == childProperty).firstOrNull;
      if (child != null) targets.add((group, child));
    }
    if (targets.isEmpty) return;

    // Read without creating anything: `groupScope` materializes the nested object,
    // and an empty `sign_off: {}` in every draft is exactly what an untouched
    // group must not leave behind.
    final wanted = [
      for (final (group, child) in targets)
        if (_blank(session.payload[group.property], child.property)) (group, child),
    ];
    if (wanted.isEmpty) return;

    final user = await _auth.sessionUser();
    final name = (user?['full_name'] as String?)?.trim();
    if (name == null || name.isEmpty) return;
    for (final (group, child) in wanted) {
      session.write(session.groupScope(session.payload, group), child, name);
    }
  }

  static bool _blank(Object? nested, String key) {
    if (nested is! Map) return true;
    final value = nested[key];
    return value is! String || value.trim().isEmpty;
  }

  /// REP-05 gains an "Activity pictures" section after the document's own (Phase 27,
  /// backend phase 49). Pictures are evidence, not answers, so they never enter the
  /// payload — they are held against the draft's id, which is the push record's
  /// `client_uuid`, and the server links them to the report by it (contract §7.18).
  @override
  List<AugmentedSection> extraSections(FormSession session) {
    final pictures = _pictures;
    if (session.toolCode != activityToolCode || pictures == null) return const [];
    return [
      AugmentedSection(
        key: 'activity_pictures',
        label: (l10n) => l10n.activityPicturesTitle,
        icon: Icons.photo_library_rounded,
        subtitle: (l10n) async {
          final held = await pictures.photosFor(session.draftId);
          return held.isEmpty ? null : l10n.activityPicturesCount(held.length);
        },
        page: (context) => ActivityPicturesScreen(queue: pictures, submissionId: session.draftId),
      ),
    ];
  }

  @override
  FieldSpec? adapt(
    FieldSpec field,
    FormSession session,
    AppLocalizations l10n, {
    required bool hausa,
  }) {
    if (session.toolCode != activityToolCode) return null;
    // Amounts and head counts read with thousands separators as they are typed
    // (Phase 27): ₦1,500,000 is easy to tell from ₦150,000; 1500000 is not. REP-05
    // has no year or code among its integers, so every one of them is a quantity.
    if (field.widget == FieldWidget.integer) return field.asGroupedByTool();
    if (field.property != sourceIdProperty) return null;
    // The card below the source kind writes it; a box would invite a uuid.
    return field.asHiddenByTool();
  }

  @override
  Widget? below(
    BuildContext context,
    FieldSpec field,
    FormSession session,
    Map<String, dynamic> scope,
  ) {
    if (session.toolCode != activityToolCode) return null;
    if (field.property != sourceKindProperty) return null;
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
      startProperty: 'start_date',
      endProperty: 'end_date',
      statusProperty: 'activity_status',
    );
  }
}
