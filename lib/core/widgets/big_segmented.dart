import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_colors.dart';
import '../theme/app_decorations.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';

/// One option in a [BigSegmented] control.
class SegmentOption<T> {
  const SegmentOption({required this.value, required this.label, this.icon});

  final T value;
  final String label;
  final IconData? icon;
}

/// Large segmented control for 2–3 mutually exclusive answers:
/// Yes/No, High/Low, Done / Not done / N-A, Planned/Ongoing/Completed.
///
/// Replaces dropdowns for short option lists — every choice is visible at
/// once, targets are ≥64 dp, and the selected state reads through fill +
/// check, not colour alone (M-SYS-041).
class BigSegmented<T> extends StatelessWidget {
  const BigSegmented({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
  }) : assert(options.length >= 2 && options.length <= 3,
            'BigSegmented is for 2-3 options; use ChoiceTile lists beyond that');

  final List<SegmentOption<T>> options;
  final T? value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Row(
      children: [
        for (var i = 0; i < options.length; i++) ...[
          if (i > 0) const SizedBox(width: AppSpacing.s),
          Expanded(
            child: _Segment(
              option: options[i],
              selected: options[i].value == value,
              scheme: scheme,
              textTheme: textTheme,
              onTap: () {
                HapticFeedback.selectionClick();
                onChanged(options[i].value);
              },
            ),
          ),
        ],
      ],
    );
  }
}

class _Segment<T> extends StatelessWidget {
  const _Segment({
    required this.option,
    required this.selected,
    required this.onTap,
    required this.scheme,
    required this.textTheme,
  });

  final SegmentOption<T> option;
  final bool selected;
  final VoidCallback onTap;
  final ColorScheme scheme;
  final TextTheme textTheme;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      button: true,
      label: option.label,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppSpacing.radiusField),
          child: Container(
            constraints: const BoxConstraints(minHeight: AppSpacing.control),
            // Tinted-and-outlined when chosen, not filled solid. The design
            // uses one selection language across tiles, segments and pickers;
            // it lives in AppDecorations so the three cannot drift apart.
            decoration: AppDecorations.selectable(selected: selected),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.tightGap,
              vertical: AppSpacing.tightGap,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (option.icon != null) ...[
                  Icon(
                    option.icon,
                    size: 22,
                    color: selected
                        ? AppColors.onPrimaryContainer
                        : AppColors.inkMuted,
                  ),
                  const SizedBox(height: AppSpacing.xs),
                ],
                Text(
                  option.label,
                  textAlign: TextAlign.center,
                  style: AppTextStyles.controlLabel.copyWith(
                    color: selected
                        ? AppColors.onPrimaryContainer
                        : AppColors.ink,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
