import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../l10n/gen/app_localizations.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_text_styles.dart';
import '../../utils/app_dates.dart';

/// Tap-to-pick date field (M-SYS-041): a ≥56 dp row that opens the platform
/// date picker in the active locale. Shows a friendly formatted date, never
/// an ISO string. Range defaults to sensible capture bounds.
class AppDateField extends StatelessWidget {
  const AppDateField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.firstDate,
    this.lastDate,
  });

  final String label;
  final DateTime? value;
  final ValueChanged<DateTime> onChanged;
  final DateTime? firstDate;
  final DateTime? lastDate;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final display =
        value == null ? null : AppDates.long(value!, l10n, hausa: hausa);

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
          value: display ?? l10n.fieldPickDate,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => _pick(context),
              borderRadius: BorderRadius.circular(AppSpacing.radiusField),
              child: Container(
                constraints:
                    const BoxConstraints(minHeight: AppSpacing.touchMin),
                decoration: BoxDecoration(
                  color: AppColors.surfaceCard,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusField),
                  border: Border.all(
                    color: AppColors.outline,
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
                        display ?? l10n.fieldPickDate,
                        style: AppTextStyles.fieldValue.copyWith(
                          color: display == null
                              ? AppColors.inkMuted
                              : AppColors.ink,
                        ),
                      ),
                    ),
                    const Icon(Icons.keyboard_arrow_down_rounded,
                        size: 18, color: AppColors.inkMuted),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _pick(BuildContext context) async {
    // Drop text focus first. Left focused, the field regains it when the picker
    // closes, the keyboard reopens, and Gboard commits a suggestion into it —
    // "08035556677 to" on a handset, 2026-11-23. Unfocusing also saves it.
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(HapticFeedback.selectionClick());
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: value ?? now,
      firstDate: firstDate ?? DateTime(now.year - 5),
      lastDate: lastDate ?? DateTime(now.year + 2),
    );
    if (picked != null) onChanged(picked);
  }
}
