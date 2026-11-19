import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_decorations.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';

/// What sits at the end of an [AppListRow].
enum RowTrailing {
  /// A chevron — this row opens something.
  chevron,

  /// A tick — this row is finished.
  check,

  /// Nothing.
  none,
}

/// How far along the thing a row describes is.
enum RowState {
  /// The ordinary case.
  normal,

  /// The one the worker should do next — tinted plate, accent title.
  next,

  /// Finished. Deliberately *not* drawn in the approved green: a section a
  /// worker has filled in has not been approved by anybody (M-UI-005).
  done,
}

/// The design library's `row/item`: a 64 dp card row with a leading icon plate,
/// a title, an optional second line and a trailing affordance.
///
/// One widget rather than the four near-copies that were growing across
/// Settings, More, the section hub and the schedule — a row is the most-repeated
/// shape in the app and the easiest to let drift.
class AppListRow extends StatelessWidget {
  const AppListRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.onTap,
    this.trailing = RowTrailing.chevron,
    this.state = RowState.normal,
    this.trailingWidget,
    this.destructive = false,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final RowTrailing trailing;
  final RowState state;

  /// Overrides [trailing] — for a chip or a count badge.
  final Widget? trailingWidget;

  /// Tints the row's icon and title with the attention colour. For rows whose
  /// action is hard to undo, such as signing out.
  final bool destructive;

  Color get _ink => destructive
      ? AppColors.statusAttention
      : state == RowState.next
          ? AppColors.onPrimaryContainer
          : AppColors.ink;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: onTap != null,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
          child: Container(
            constraints: const BoxConstraints(minHeight: AppSpacing.tile),
            decoration: AppDecorations.card(),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.pinGap,
              vertical: AppSpacing.tightGap,
            ),
            child: Row(
              children: [
                Container(
                  width: AppSpacing.iconTile,
                  height: AppSpacing.iconTile,
                  decoration: BoxDecoration(
                    color: destructive
                        ? AppColors.statusAttentionBg
                        : state == RowState.next
                            ? AppColors.primaryContainer
                            : AppColors.surface,
                    borderRadius:
                        BorderRadius.circular(AppSpacing.radiusIconTile),
                  ),
                  child: Icon(icon, size: 18, color: _ink),
                ),
                const SizedBox(width: AppSpacing.stackGap),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: AppTextStyles.rowTitle.copyWith(color: _ink)),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          style: AppTextStyles.helper
                              .copyWith(color: AppColors.inkMuted),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.tightGap),
                if (trailingWidget != null)
                  trailingWidget!
                else
                  switch (trailing) {
                    RowTrailing.chevron => const Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: AppColors.inkMuted,
                      ),
                    RowTrailing.check => Container(
                        width: AppSpacing.check,
                        height: AppSpacing.check,
                        decoration: const BoxDecoration(
                          color: AppColors.primaryContainer,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.check_rounded,
                            size: 14, color: AppColors.onPrimaryContainer),
                      ),
                    RowTrailing.none => const SizedBox.shrink(),
                  },
              ],
            ),
          ),
        ),
      ),
    );
  }
}
