import 'package:flutter/material.dart';

import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/big_primary_button.dart';
import '../../../core/widgets/big_segmented.dart';
import '../../../core/widgets/choice_tile.dart';
import '../../../core/widgets/fields/app_text_input.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../capture/data/option_catalog.dart';
import '../domain/dip_day_view.dart';

/// "How did the day go?" — the outcome sheet for one planned day (M-MOB13-030).
///
/// Modelled on the tracker's `RowUpdateSheet`: pops `{status, reason_code,
/// comment}` for the caller to queue, and does no database work of its own — the
/// reason choices are passed in, because a modal builder that reads the database
/// renders empty on its first frame.
class DayOutcomeSheet extends StatefulWidget {
  const DayOutcomeSheet({
    super.key,
    required this.day,
    required this.reasons,
    required this.needsReapply,
  });

  final DipDayView day;

  /// Live `day_outcome_reasons`, plus the day's own code when the list no longer
  /// offers it.
  final List<OptionChoice> reasons;

  /// The last save was refused as stale; the server's record is what [day] now
  /// shows, and the worker is asked to save again on top of it.
  final bool needsReapply;

  @override
  State<DayOutcomeSheet> createState() => _DayOutcomeSheetState();
}

class _DayOutcomeSheetState extends State<DayOutcomeSheet> {
  late String? _status = _initialStatus();
  late String? _reason =
      _initial('reason_code') ?? widget.day.outcome?.reasonCode;
  late final TextEditingController _comment = TextEditingController(
    text: _initial('comment') ?? widget.day.outcome?.comment ?? '',
  );

  String? _initialStatus() {
    final pending = widget.day.pendingOutcome?['status'] as String?;
    if (pending != null && pending.isNotEmpty) return pending;
    final recorded = widget.day.outcome?.status;
    return (recorded == null || recorded.isEmpty) ? null : recorded;
  }

  String? _initial(String key) {
    final value = widget.day.pendingOutcome?[key];
    return value is String && value.isNotEmpty ? value : null;
  }

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  bool get _needsReason => _status != null && _status != 'achieved';
  bool get _canSave =>
      _status != null && (!_needsReason || (_reason ?? '').isNotEmpty);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final day = widget.day;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.gutter),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.scheduleOutcomeTitle,
                  style: theme.textTheme.titleLarge),
              const SizedBox(height: AppSpacing.xs),
              Text(day.settlement,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  )),
              if (widget.needsReapply) ...[
                const SizedBox(height: AppSpacing.m),
                Container(
                  padding: const EdgeInsets.all(AppSpacing.m),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(AppSpacing.s),
                  ),
                  child: Text(l10n.scheduleOutcomeReapply,
                      style: theme.textTheme.bodyMedium),
                ),
              ],
              const SizedBox(height: AppSpacing.l),
              BigSegmented<String>(
                options: [
                  SegmentOption(
                      value: 'achieved',
                      label: l10n.scheduleOutcomeAchieved,
                      icon: Icons.check_circle_rounded),
                  SegmentOption(
                      value: 'partially_achieved',
                      label: l10n.scheduleOutcomePartial,
                      icon: Icons.adjust_rounded),
                  SegmentOption(
                      value: 'not_achieved',
                      label: l10n.scheduleOutcomeNotAchieved,
                      icon: Icons.cancel_rounded),
                ],
                value: _status,
                onChanged: (v) => setState(() => _status = v),
              ),
              if (_needsReason) ...[
                const SizedBox(height: AppSpacing.l),
                Text(l10n.scheduleOutcomeReason,
                    style: theme.textTheme.titleSmall),
                const SizedBox(height: AppSpacing.xs),
                Text(l10n.scheduleOutcomeReasonHelp,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    )),
                const SizedBox(height: AppSpacing.s),
                for (final choice in widget.reasons)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                    child: ChoiceTile(
                      label: choice.label,
                      selected: _reason == choice.code,
                      onTap: () => setState(() => _reason = choice.code),
                    ),
                  ),
              ],
              const SizedBox(height: AppSpacing.l),
              AppTextInput(
                label: l10n.scheduleOutcomeComment,
                controller: _comment,
                maxLines: 3,
              ),
              const SizedBox(height: AppSpacing.l),
              BigPrimaryButton(
                label: l10n.scheduleOutcomeSave,
                onPressed: _canSave
                    ? () => Navigator.of(context).pop(<String, dynamic>{
                          'status': _status,
                          'reason_code': _needsReason ? _reason : '',
                          'comment': _comment.text.trim(),
                        })
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
