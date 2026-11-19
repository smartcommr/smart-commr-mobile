import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_decorations.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../tracker/data/tracker_row_repository.dart';
import '../../tracker/domain/tracker_row_view.dart';
import 'form_session.dart';

/// The community's plan rows, to tap one instead of typing a uuid.
///
/// Lifted out of `ReportingAugmentation` in phase 20 (2026-09-09), where it served
/// REP-05 alone. Three tools now ask the same question — "which activity is this
/// about?" — and they have to agree on the answer, because an attendance sheet and
/// the payment sheet validated against it are matched on exactly this row id:
///
///   * **REP-05** the activity report, since phase 19;
///   * **MON-04** the attendance sheet, whose session header gained the anchor in v2;
///   * **REP-03** the payment sheet, which the server checks against that attendance.
///
/// The property names differ between them (REP-05 writes `start_date`/`end_date`,
/// MON-04 and REP-03 write `activity_start`/`activity_end`), so they are inputs
/// rather than constants. What does not differ: the **id is overwritten** and
/// everything else is **blanks-only** — a worker who typed their own wording keeps
/// it, and a second tap changes the activity rather than half-changing it.
///
/// Written from the tile's own tap handler, never from `build`: the seam has no
/// per-write hook, and `onSectionComplete` does not fire in `sectioned` mode.
class PlanRowCard extends StatefulWidget {
  const PlanRowCard({
    super.key,
    required this.repository,
    required this.session,
    required this.kind,
    required this.communityId,
    required this.rowIdProperty,
    this.titleProperty = 'activity_title',
    this.startProperty,
    this.endProperty,
    this.statusProperty,
  });

  final TrackerRowRepository repository;
  final FormSession session;

  /// The `report_activity_source` code being chosen from — the card reloads when it
  /// changes, because the two kinds are two different lists.
  final String kind;
  final String? communityId;

  /// Where the chosen row's id goes. Always overwritten.
  final String rowIdProperty;

  /// The header fields the row seeds, blanks-only. A tool that does not carry one
  /// passes null and nothing is written for it.
  final String titleProperty;
  final String? startProperty;
  final String? endProperty;
  final String? statusProperty;

  /// The `report_activity_source` codes that name a plan, and so need a row picked.
  /// The third, `unplanned`, names none.
  static const plannedKinds = {'action_plan', 'transition_roadmap'};

  /// True when [kind] says the activity comes from a plan but no row was picked.
  ///
  /// The server refuses exactly this (`resolve_activity_anchor`: "Pick the plan row
  /// this activity comes from, or mark the activity as unplanned"), and for a
  /// photographed sheet the refusal arrives **after** the photograph is queued, with
  /// the missing row frozen into it — so every resend is refused again and the sheet
  /// sits in "Photographs to send" for good. It happened on 2026-09-23, with an
  /// empty picker. The paper path's camera asks this first instead.
  static bool lacksRow(String? kind, String? rowId) =>
      plannedKinds.contains((kind ?? '').trim()) && (rowId ?? '').trim().isEmpty;

  @override
  State<PlanRowCard> createState() => _PlanRowCardState();
}

class _PlanRowCardState extends State<PlanRowCard> {
  List<TrackerRowView>? _rows;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(PlanRowCard old) {
    super.didUpdateWidget(old);
    if (old.kind != widget.kind || old.communityId != widget.communityId) {
      _load();
    }
  }

  Future<void> _load() async {
    final community = widget.communityId;
    if (community == null || community.isEmpty) {
      if (mounted) setState(() => _rows = const []);
      return;
    }
    final rows = await widget.repository.rows(communityId: community);
    if (!mounted) return;
    setState(() => _rows = rows);
  }

  /// Writes the tapped row into the header. The id always; the rest blanks-only.
  void _pick(TrackerRowView row) {
    final session = widget.session;
    final fields = {for (final f in session.doc.fields) f.property: f};

    void set(String? property, String? value, {bool overwrite = false}) {
      if (property == null) return;
      final field = fields[property];
      if (field == null || value == null || value.trim().isEmpty) return;
      final existing = session.payload[property];
      if (!overwrite && existing is String && existing.trim().isNotEmpty) return;
      session.write(session.payload, field, value.trim());
    }

    set(widget.rowIdProperty, row.rowId, overwrite: true);
    set(widget.titleProperty, row.activity);
    // MON-01 rows carry a start and an end; MON-03 rows a single activity date.
    set(widget.startProperty, row.text('start_date') ?? row.text('activity_date'));
    set(widget.endProperty, row.text('end_date') ?? row.text('activity_date'));
    set(widget.statusProperty, row.status);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final rows = _rows;
    final chosen = widget.session.payload[widget.rowIdProperty];
    final noCommunity = widget.communityId == null || widget.communityId!.isEmpty;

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
                const Icon(Icons.playlist_add_check_rounded,
                    size: 20, color: AppColors.inkMuted),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: Text(
                    l10n.reportPlanRowsTitle,
                    style: theme.textTheme.labelLarge
                        ?.copyWith(color: AppColors.inkMuted),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.s),
            if (noCommunity)
              Text(l10n.reportPlanPickCommunityFirst,
                  style: theme.textTheme.bodyMedium)
            else if (rows == null)
              const Padding(
                padding: EdgeInsets.all(AppSpacing.s),
                child: Center(child: CircularProgressIndicator.adaptive()),
              )
            else if (rows.isEmpty)
              Text(l10n.reportPlanNoRows, style: theme.textTheme.bodyMedium)
            else
              for (final row in rows)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                  child: _PlanRowTile(
                    row: row,
                    selected: chosen == row.rowId,
                    selectedLabel: l10n.reportPlanRowChosen,
                    onTap: () => _pick(row),
                  ),
                ),
          ],
        ),
      ),
    );
  }
}

class _PlanRowTile extends StatelessWidget {
  const _PlanRowTile({
    required this.row,
    required this.selected,
    required this.selectedLabel,
    required this.onTap,
  });

  final TrackerRowView row;
  final bool selected;
  final String selectedLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final date = row.text('start_date') ?? row.text('activity_date');
    final detail = [
      if (row.status case final String status when status.isNotEmpty) status,
      if (date != null && date.isNotEmpty) date,
    ].join(' · ');

    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusField),
        child: Container(
          constraints: const BoxConstraints(minHeight: AppSpacing.touchMin),
          padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.m, vertical: AppSpacing.s),
          decoration: AppDecorations.selectable(
              selected: selected, radius: AppSpacing.radiusField),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      row.activity ?? row.rowId,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: selected ? AppColors.primary : AppColors.ink,
                      ),
                    ),
                    if (detail.isNotEmpty)
                      Text(detail,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: AppColors.inkMuted)),
                    if (selected)
                      Text(selectedLabel,
                          style: theme.textTheme.labelSmall
                              ?.copyWith(color: AppColors.primary)),
                  ],
                ),
              ),
              if (selected)
                const Icon(Icons.check_circle_rounded, color: AppColors.primary),
            ],
          ),
        ),
      ),
    );
  }
}
