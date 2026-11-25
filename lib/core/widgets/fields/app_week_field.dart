import 'package:flutter/material.dart';

import '../../../l10n/gen/app_localizations.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_text_styles.dart';
import '../../utils/app_dates.dart';

/// Tap-to-pick **week** field — one ISO week, stored as its Monday and Sunday
/// (REP-01's reporting period; rendering contract `date_range` + `week`).
///
/// A sibling of [AppMonthField] for the same reason that one is a sibling of
/// `AppDateField`: a day picker asks for a day the answer then discards, and a
/// range of two day pickers asks twice for one fact. A weekly report is filed for
/// this week or the one before, so the sheet is a **stepper** — ◀ Week 35 · 24–30
/// August 2026 ▶ — with "This week" as the shortcut, not twelve tiles and not a
/// calendar. One tap writes both halves at once, so an end before its start
/// cannot happen here.
///
/// Everything ≥ 48 dp and one-thumb (M-UI-004); the label goes through
/// [AppDates.weekLabel], never a bare `DateFormat`, so Hausa does not throw.
class AppWeekField extends StatelessWidget {
  const AppWeekField({
    super.key,
    required this.label,
    required this.start,
    required this.end,
    required this.onChanged,
    this.helper,
    this.error,
  });

  final String label;

  /// `YYYY-MM-DD` of the week's Monday, or null/empty for unanswered.
  final String? start;

  /// `YYYY-MM-DD` of the week's Sunday. Carried for display only — the Monday
  /// decides the week.
  final String? end;

  /// Called with the Monday and the Sunday, both `YYYY-MM-DD`.
  final void Function(String start, String end) onChanged;
  final String? helper;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = !AppDates.intlKnows(Localizations.localeOf(context).languageCode);
    final picked = AppDates.parseIsoDate(start);
    final display =
        picked == null ? null : AppDates.weekLabel(picked, l10n, hausa: hausa);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: AppTextStyles.label.copyWith(color: AppColors.inkMuted),
        ),
        const SizedBox(height: AppSpacing.chipGap),
        Semantics(
          button: true,
          label: label,
          value: display ?? l10n.fieldPickWeek,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => _pick(context, picked),
              borderRadius: BorderRadius.circular(AppSpacing.radiusField),
              child: Container(
                constraints:
                    const BoxConstraints(minHeight: AppSpacing.touchMin),
                decoration: BoxDecoration(
                  color: AppColors.surfaceCard,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusField),
                  border: Border.all(
                    color: error == null
                        ? AppColors.outline
                        : AppColors.statusAttentionDot,
                    width: AppSpacing.strokeField,
                  ),
                ),
                padding:
                    const EdgeInsets.symmetric(horizontal: AppSpacing.pinGap),
                child: Row(
                  children: [
                    const Icon(Icons.date_range_rounded,
                        size: 18, color: AppColors.inkMuted),
                    const SizedBox(width: AppSpacing.keypadGap),
                    Expanded(
                      child: Text(
                        display ?? l10n.fieldPickWeek,
                        style: AppTextStyles.fieldValue.copyWith(
                          color:
                              display == null ? AppColors.inkMuted : AppColors.ink,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (error != null) ...[
          const SizedBox(height: AppSpacing.chipGap),
          Text(
            error!,
            style: AppTextStyles.label
                .copyWith(color: AppColors.statusAttention),
          ),
        ] else if (helper != null) ...[
          const SizedBox(height: AppSpacing.chipGap),
          Text(
            helper!,
            style: AppTextStyles.label.copyWith(color: AppColors.inkMuted),
          ),
        ],
      ],
    );
  }

  Future<void> _pick(BuildContext context, DateTime? current) async {
    // Drop text focus first. Left focused, the field regains it when the picker
    // closes, the keyboard reopens, and Gboard commits a suggestion into it —
    // "08035556677 to" on a handset, 2026-11-23. Unfocusing also saves it.
    FocusManager.instance.primaryFocus?.unfocus();
    final monday = await showModalBottomSheet<DateTime>(
      context: context,
      useSafeArea: true,
      builder: (_) => _WeekPicker(label: label, initial: current),
    );
    if (monday == null) return;
    onChanged(
      AppDates.formatIsoDate(monday),
      AppDates.formatIsoDate(monday.add(const Duration(days: 6))),
    );
  }
}

class _WeekPicker extends StatefulWidget {
  const _WeekPicker({required this.label, this.initial});

  final String label;
  final DateTime? initial;

  @override
  State<_WeekPicker> createState() => _WeekPickerState();
}

class _WeekPickerState extends State<_WeekPicker> {
  late DateTime _monday = AppDates.isoWeekStart(widget.initial ?? DateTime.now());

  void _step(int weeks) =>
      setState(() => _monday = _monday.add(Duration(days: 7 * weeks)));

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = !AppDates.intlKnows(Localizations.localeOf(context).languageCode);
    final theme = Theme.of(context);
    final thisWeek = AppDates.isoWeekStart(DateTime.now());

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.gutter),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.label, style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpacing.m),
            Row(
              children: [
                IconButton(
                  onPressed: () => _step(-1),
                  icon: const Icon(Icons.chevron_left_rounded),
                  tooltip: l10n.weekPickerPreviousWeek,
                ),
                Expanded(
                  child: Text(
                    AppDates.weekLabel(_monday, l10n, hausa: hausa),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  onPressed: () => _step(1),
                  icon: const Icon(Icons.chevron_right_rounded),
                  tooltip: l10n.weekPickerNextWeek,
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.s),
            if (_monday != thisWeek)
              TextButton.icon(
                onPressed: () => setState(() => _monday = thisWeek),
                icon: const Icon(Icons.today_rounded),
                label: Text(l10n.weekPickerThisWeek),
              ),
            const SizedBox(height: AppSpacing.s),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(_monday),
              child: Text(l10n.weekPickerChoose),
            ),
          ],
        ),
      ),
    );
  }
}
