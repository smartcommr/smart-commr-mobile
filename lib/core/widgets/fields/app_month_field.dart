import 'package:flutter/material.dart';

import '../../../l10n/gen/app_localizations.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_decorations.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_text_styles.dart';
import '../../utils/app_dates.dart';

/// Tap-to-pick **month** field — `YYYY-MM`, no day (MOB-18's timeline).
///
/// A sibling of [AppDateField] rather than a variant of it, and the reason is the
/// picker: `showDatePicker` makes a worker choose a day, and a month field then throws
/// it away. A control that asks for something it discards is the shape of bug this
/// codebase keeps writing comments about — so this asks for a year and a month, which
/// is exactly what the roadmap plans in and exactly what the grid stores.
///
/// Twelve tiles and a year stepper: no keypad, no scroll wheel, everything ≥ 48 dp,
/// and it works with one thumb (M-UI-004).
class AppMonthField extends StatelessWidget {
  const AppMonthField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.helper,
    this.error,
  });

  final String label;

  /// `YYYY-MM`, or null/empty for unanswered.
  final String? value;
  final ValueChanged<String> onChanged;
  final String? helper;

  /// Shown under the row in the error colour — the range check lives in the
  /// caller, because only it can see both halves.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = !AppDates.intlKnows(Localizations.localeOf(context).languageCode);
    final picked = AppDates.parseMonth(value);
    final display =
        picked == null ? null : AppDates.monthYear(picked, l10n, hausa: hausa);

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
          value: display ?? l10n.fieldPickMonth,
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
                    const Icon(Icons.calendar_month_rounded,
                        size: 18, color: AppColors.inkMuted),
                    const SizedBox(width: AppSpacing.keypadGap),
                    Expanded(
                      child: Text(
                        display ?? l10n.fieldPickMonth,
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
    final chosen = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (_) => _MonthPicker(label: label, initial: current),
    );
    if (chosen != null) onChanged(chosen);
  }
}

class _MonthPicker extends StatefulWidget {
  const _MonthPicker({required this.label, this.initial});

  final String label;
  final DateTime? initial;

  @override
  State<_MonthPicker> createState() => _MonthPickerState();
}

class _MonthPickerState extends State<_MonthPicker> {
  late int _year = (widget.initial ?? DateTime.now()).year;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = !AppDates.intlKnows(Localizations.localeOf(context).languageCode);
    final theme = Theme.of(context);
    final selected = widget.initial;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.gutter),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.label, style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpacing.m),
            // A stepper rather than a year list: a roadmap is planned a year or two
            // out, so the year is nearly always this one or the next.
            Row(
              children: [
                IconButton(
                  onPressed: () => setState(() => _year -= 1),
                  icon: const Icon(Icons.chevron_left_rounded),
                  tooltip: l10n.monthPickerPreviousYear,
                ),
                Expanded(
                  child: Text(
                    '$_year',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  onPressed: () => setState(() => _year += 1),
                  icon: const Icon(Icons.chevron_right_rounded),
                  tooltip: l10n.monthPickerNextYear,
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.s),
            GridView.count(
              shrinkWrap: true,
              // Two columns, not three: the tiles carry full month names, and Hausa's
              // are longer than English's ("Satumba"). Six rows in a sheet beats a
              // clipped grid at 360 dp.
              crossAxisCount: 2,
              childAspectRatio: 3.2,
              mainAxisSpacing: AppSpacing.s,
              crossAxisSpacing: AppSpacing.s,
              children: [
                for (var month = 1; month <= 12; month++)
                  _MonthTile(
                    // The month alone — the year is the stepper above.
                    label: AppDates.monthName(month, l10n, hausa: hausa),
                    selected: selected != null &&
                        selected.year == _year &&
                        selected.month == month,
                    onTap: () => Navigator.of(context)
                        .pop(AppDates.formatMonth(DateTime(_year, month))),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MonthTile extends StatelessWidget {
  const _MonthTile({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusField),
        child: Container(
          alignment: Alignment.center,
          // The same decoration `ChoiceTile` uses, so a selected month reads as
          // selected the way every other choice in the app does.
          decoration: AppDecorations.selectable(
              selected: selected, radius: AppSpacing.radiusField),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: AppTextStyles.fieldValue.copyWith(
              color: selected ? AppColors.primary : AppColors.ink,
            ),
          ),
        ),
      ),
    );
  }
}
