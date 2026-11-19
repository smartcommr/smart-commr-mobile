import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';

import '../../../core/db/app_database.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/app_dates.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/step_badge.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../capture/data/option_catalog.dart';

/// MON-02's own-visit report (M-MON02-030), offline.
///
/// Mirrors the web `SupervisionPanel`: a compliance strip, a per-area accordion,
/// and the follow-up actions still open. **Computed here, from the device's own
/// payload**, because the server's `compliance` and `open_follow_ups` are derived
/// in its serializer and travel on no pull stream — there is nothing to mirror
/// except the arithmetic, which is why this screen exists rather than a cached
/// response.
///
/// Read-only, and only for records this device sent. A visit is a one-shot
/// submission ("visits are not living documents"), so there is no edit here and
/// no withdraw: once it is queued it belongs to the review queue.
class SupervisionReportScreen extends StatefulWidget {
  const SupervisionReportScreen({super.key, required this.submissionId});

  final String submissionId;

  @override
  State<SupervisionReportScreen> createState() =>
      _SupervisionReportScreenState();
}

class _SupervisionReportScreenState extends State<SupervisionReportScreen> {
  late final AppDatabase _db = GetIt.instance<AppDatabase>();
  Submission? _submission;
  Map<String, dynamic> _payload = const {};
  OptionCatalog? _catalog;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final row = await (_db.select(_db.submissions)
          ..where((t) => t.id.equals(widget.submissionId))
          ..limit(1))
        .getSingleOrNull();
    // Area codes are refdata; the label is what a person reads. Resolved through
    // the same catalog the form used, so the report and the capture agree — and
    // an unknown code falls back to a humanised spelling rather than vanishing.
    //
    // The catalog is held rather than the resolved labels, because resolving
    // needs the locale and the locale needs an inherited widget: reading
    // `Localizations.localeOf` here — this runs from `initState` — is an illegal
    // dependency lookup, and the symptom is not an error but a screen that never
    // finishes loading.
    final catalog = OptionCatalog(_db);
    await catalog.warmUp();
    if (!mounted) return;
    setState(() {
      _submission = row;
      _payload = row == null
          ? const <String, dynamic>{}
          : (jsonDecode(row.payloadJson) as Map<String, dynamic>);
      _catalog = catalog;
      _loaded = true;
    });
  }

  /// The area's human label, resolved at build time where the locale is legal.
  String _areaLabel(Object? code, {required bool hausa}) {
    final text = (code ?? '').toString();
    if (text.isEmpty) return text;
    return _catalog?.labelFor(text, hausa: hausa) ?? text;
  }

  static List<Map<String, dynamic>> _areasOf(Map<String, dynamic> payload) => [
        for (final area in (payload['focus_areas'] as List? ?? const []))
          if (area is Map) area.cast<String, dynamic>(),
      ];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (!_loaded) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_submission == null) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.supervisionReportTitle)),
        body: EmptyState(
          icon: Icons.fact_check_rounded,
          message: l10n.supervisionReportMissing,
        ),
      );
    }

    final areas = _areasOf(_payload);
    final counts = _compliance(areas);
    final followUps = [
      for (final area in areas)
        if ((area['follow_up_action'] ?? '').toString().trim().isNotEmpty) area,
    ];
    final hausa =
        !AppDates.intlKnows(Localizations.localeOf(context).languageCode);
    final visitDate =
        DateTime.tryParse((_payload['visit_date'] ?? '').toString());

    return Scaffold(
      appBar: AppBar(title: Text(l10n.supervisionReportTitle)),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.gutter),
        children: [
          if (visitDate != null)
            Text(AppDates.long(visitDate, l10n, hausa: hausa),
                style: Theme.of(context).textTheme.titleMedium),
          if ((_payload['supervisors'] ?? '').toString().trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(_payload['supervisors'].toString(),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: AppColors.inkMuted,
                      )),
            ),
          const SizedBox(height: AppSpacing.l),
          _ComplianceStrip(counts: counts, total: areas.length),
          const SizedBox(height: AppSpacing.l),
          if (followUps.isNotEmpty) ...[
            Text(l10n.supervisionOpenFollowUps,
                style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: AppSpacing.s),
            for (final area in followUps)
              _FollowUpRow(
                area: _areaLabel(area['area'], hausa: hausa),
                action: area['follow_up_action'].toString().trim(),
              ),
            const SizedBox(height: AppSpacing.l),
          ],
          Text(l10n.supervisionAreas,
              style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: AppSpacing.s),
          for (final (i, area) in areas.indexed)
            _AreaTile(
              index: i + 1,
              label: _areaLabel(area['area'], hausa: hausa),
              status: (area['status'] ?? '').toString(),
              observations: (area['observations'] ?? '').toString().trim(),
              followUp: (area['follow_up_action'] ?? '').toString().trim(),
            ),
          if ((_payload['general_comments'] ?? '').toString().trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.l),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.supervisionGeneralComments,
                      style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: AppSpacing.s),
                  Text(_payload['general_comments'].toString().trim()),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Done / Not done / N-A across the areas — the server's `_compliance_strip`,
  /// recomputed rather than delivered.
  static Map<String, int> _compliance(List<Map<String, dynamic>> areas) {
    final counts = {'done': 0, 'not_done': 0, 'not_applicable': 0};
    for (final area in areas) {
      final status = (area['status'] ?? '').toString().trim();
      if (counts.containsKey(status)) counts[status] = counts[status]! + 1;
    }
    return counts;
  }
}

class _ComplianceStrip extends StatelessWidget {
  const _ComplianceStrip({required this.counts, required this.total});

  final Map<String, int> counts;
  final int total;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final assessed = counts.values.fold<int>(0, (sum, value) => sum + value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.supervisionCompliance,
            style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: AppSpacing.s),
        // Counts as text and number, never a bar coloured with the sync palette.
        // The four status colours mean one thing each everywhere (M-UI-005) and
        // "not done" is a finding about a community, not a record's state.
        Wrap(
          spacing: AppSpacing.s,
          runSpacing: AppSpacing.s,
          children: [
            _Count(label: l10n.supervisionDone, value: counts['done']!),
            _Count(label: l10n.supervisionNotDone, value: counts['not_done']!),
            _Count(
                label: l10n.supervisionNotApplicable,
                value: counts['not_applicable']!),
          ],
        ),
        if (assessed < total)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.s),
            child: Text(
              // Said out loud, because a strip of three numbers that do not add
              // up to the grid is exactly how a half-finished visit reads as a
              // finished one.
              l10n.supervisionUnassessed(total - assessed),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppColors.inkMuted,
                  ),
            ),
          ),
      ],
    );
  }
}

class _Count extends StatelessWidget {
  const _Count({required this.label, required this.value});

  final String label;
  final int value;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.m, vertical: AppSpacing.s),
        decoration: BoxDecoration(
          color: AppColors.surfaceCard,
          borderRadius: BorderRadius.circular(AppSpacing.radiusField),
          border: Border.all(color: AppColors.outlineFaint),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$value', style: Theme.of(context).textTheme.headlineSmall),
            Text(label,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: AppColors.inkMuted,
                    )),
          ],
        ),
      );
}

class _FollowUpRow extends StatelessWidget {
  const _FollowUpRow({required this.area, required this.action});

  final String area;
  final String action;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.s),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.arrow_forward_rounded,
                size: 18, color: AppColors.inkMuted),
            const SizedBox(width: AppSpacing.s),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(area,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: AppColors.inkMuted,
                          )),
                  Text(action),
                ],
              ),
            ),
          ],
        ),
      );
}

/// One area, expandable — the web page's accordion.
class _AreaTile extends StatelessWidget {
  const _AreaTile({
    required this.index,
    required this.label,
    required this.status,
    required this.observations,
    required this.followUp,
  });

  final int index;
  final String label;
  final String status;
  final String observations;
  final String followUp;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final (statusLabel, icon) = switch (status) {
      'done' => (l10n.supervisionDone, Icons.check_circle_outline_rounded),
      'not_done' => (l10n.supervisionNotDone, Icons.cancel_outlined),
      'not_applicable' => (
          l10n.supervisionNotApplicable,
          Icons.remove_circle_outline_rounded
        ),
      _ => (l10n.supervisionNotAssessed, Icons.help_outline_rounded),
    };
    final hasDetail = observations.isNotEmpty || followUp.isNotEmpty;

    // Built to match `SectionHubScreen`, which is the screen a worker learns
    // this pattern on: a card, the design's own type scale, and a **numbered**
    // trailing badge rather than a chevron.
    //
    // It was a bare Material `ExpansionTile` before — so it carried Material's
    // default typography instead of `AppTextStyles`, and its dropdown arrow was
    // the `>` this screen was never meant to have. That is the gap
    // `docs/figma/COVERAGE.md` records against this file: no frame exists for
    // it, so the revamp restyled it from tokens alone and the composition was
    // never checked against anything.
    //
    // The number is the position in the checklist, not a completion state —
    // that is what the status icon and label carry, and they say four things a
    // tick cannot (done · not done · not applicable · not assessed). So the
    // badge is never drawn `done`; conflating the two would claim an area was
    // finished when it was in fact marked "not applicable".
    // A `Material` with a shape, not a decorated `Container`: an ExpansionTile
    // paints its background and ink on the nearest Material ancestor, so a
    // DecoratedBox in between hides both — Flutter asserts on exactly this.
    // The same shape My Work builds its cards from.
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s),
      child: Material(
        color: AppColors.surfaceCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
          side: const BorderSide(color: AppColors.outlineFaint),
        ),
        child: Theme(
          // The divider an ExpansionTile draws is Material's, not the design's.
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.stackGap,
              vertical: AppSpacing.xs,
            ),
            leading: Icon(icon, color: AppColors.inkMuted),
            title: Text(label, style: AppTextStyles.rowTitle),
            subtitle: Text(
              statusLabel,
              style:
                  AppTextStyles.labelSmall.copyWith(color: AppColors.inkMuted),
            ),
            // Nothing to open is still stated by the absence of an affordance —
            // the badge stays, because the number is about position, not action.
            trailing: StepBadge(index: index),
            children: [
              if (observations.isNotEmpty)
                _Detail(
                    label: l10n.supervisionObservations, value: observations),
              if (followUp.isNotEmpty)
                _Detail(label: l10n.supervisionFollowUp, value: followUp),
              if (!hasDetail) const SizedBox(height: AppSpacing.xs),
            ],
          ),
        ),
      ),
    );
  }
}

/// One observation or follow-up line inside an expanded area.
class _Detail extends StatelessWidget {
  const _Detail({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.gutter,
        0,
        AppSpacing.stackGap,
        AppSpacing.stackGap,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style:
                  AppTextStyles.labelSmall.copyWith(color: AppColors.inkMuted)),
          const SizedBox(height: AppSpacing.xs),
          Text(value, style: AppTextStyles.body),
        ],
      ),
    );
  }
}
