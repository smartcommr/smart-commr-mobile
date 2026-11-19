import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';

/// Friendly empty state: pictogram + short message + optional action.
///
/// Copy rules (M-UI-006): explain what will appear here and when — never
/// mention connectivity as a problem, never show raw errors.
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.message,
    this.title,
    this.action,
    this.settled = false,
  });

  final IconData icon;
  final String? title;
  final String message;
  final Widget? action;

  /// Tints the plate for an empty state that is *good news* — "nothing left to
  /// send", "no rejections" — where a neutral grey would read as "nothing here
  /// yet" and understate a queue that just cleared.
  ///
  /// The design paints this green. It is slate here. Green means **approved by
  /// a reviewer** everywhere in this app (M-UI-005), and baking that into a
  /// *generic* widget would hand a green approved-looking plate to every caller,
  /// including the many whose empty state has nothing to do with review.
  /// `noticeSettled` is the token that already exists for "settled, and
  /// deliberately not one of the four" — it was added the last two times this
  /// same question came up. `status_palette_test` caught the first attempt.
  final bool settled;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sectionGap,
          vertical: 50,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: settled
                    ? AppColors.noticeSettledBg
                    : AppColors.surfaceDim,
                borderRadius:
                    BorderRadius.circular(AppSpacing.radiusCardLarge),
              ),
              child: Icon(
                icon,
                size: 26,
                color: settled
                    ? AppColors.noticeSettled
                    : AppColors.inkMuted,
              ),
            ),
            const SizedBox(height: AppSpacing.pinGap),
            if (title != null) ...[
              Text(
                title!,
                style: AppTextStyles.sectionTitle,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: AppSpacing.xs),
            ],
            Text(
              message,
              style:
                  AppTextStyles.subtitle.copyWith(color: AppColors.inkMuted),
              textAlign: TextAlign.center,
            ),
            if (action != null) ...[
              const SizedBox(height: AppSpacing.sectionGap),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}
