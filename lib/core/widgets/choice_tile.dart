import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_colors.dart';
import '../theme/app_decorations.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';

/// Large selectable tile — the default control for enum / multi-enum fields
/// (M-MOB02-020 toggle tiles, engagement-strategy tiles, etc.).
///
/// One column, ≥64 dp tall, pictogram + label + trailing check. Selection is
/// shown by fill + border + check icon (never colour alone). Works for both
/// single-select (radio semantics) and multi-select (checkbox semantics).
class ChoiceTile extends StatelessWidget {
  const ChoiceTile({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.sublabel,
    this.multiSelect = false,
  });

  final String label;
  final String? sublabel;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;
  final bool multiSelect;

  @override
  Widget build(BuildContext context) {
    // No `label:` here on purpose. The Text children below already supply the
    // name, and setting it on the wrapper too made the node announce
    // "Hausa, Hausa" — the label twice, once from the wrapper and once from the
    // merged child. Flags and state belong on the wrapper; the words come from
    // the widgets that draw them.
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
          child: Container(
            constraints: const BoxConstraints(minHeight: AppSpacing.tile),
            decoration: AppDecorations.selectable(
                selected: selected, radius: AppSpacing.radiusCard),
            padding: const EdgeInsets.symmetric(
              horizontal: 13,
              vertical: AppSpacing.tightGap,
            ),
            child: Row(
              children: [
                // The design gives the icon a rounded plate rather than letting
                // it float on the tile: it holds the row's left edge steady
                // whether or not a given option has an icon.
                if (icon != null) ...[
                  Container(
                    width: AppSpacing.iconTile,
                    height: AppSpacing.iconTile,
                    decoration: AppDecorations.iconPlate(active: selected),
                    child: Icon(
                      icon,
                      size: 17,
                      color:
                          selected ? AppColors.onPrimaryContainer : AppColors.inkMuted,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.stackGap),
                ],
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: AppTextStyles.tileTitle),
                      if (sublabel != null)
                        Text(
                          sublabel!,
                          style: AppTextStyles.labelSmall
                              .copyWith(color: AppColors.inkMuted),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.tightGap),
                // A filled disc with a tick when chosen, an empty ring when
                // not — shape, not just hue. `multiSelect` keeps the square
                // form so "you may pick several" is legible before tapping.
                _Check(selected: selected, multiSelect: multiSelect),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Check extends StatelessWidget {
  const _Check({required this.selected, required this.multiSelect});

  final bool selected;
  final bool multiSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: AppSpacing.check,
      height: AppSpacing.check,
      decoration: BoxDecoration(
        color: selected ? AppColors.primary : Colors.transparent,
        shape: multiSelect ? BoxShape.rectangle : BoxShape.circle,
        borderRadius: multiSelect
            ? BorderRadius.circular(AppSpacing.tightGap)
            : null,
        border: Border.all(
          color: selected ? AppColors.primary : AppColors.outline,
          width: AppSpacing.strokeSelected,
        ),
      ),
      child: selected
          ? const Icon(Icons.check_rounded, size: 14, color: AppColors.onBrand)
          : null,
    );
  }
}
