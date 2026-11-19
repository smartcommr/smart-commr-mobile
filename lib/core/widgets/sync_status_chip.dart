import 'package:flutter/material.dart';

import '../../l10n/gen/app_localizations.dart';
import '../constants/submission_state.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';

/// Status chip used identically everywhere (M-UI-005):
/// Pending amber · Synced teal · Needs-attention red · Approved green.
///
/// Always icon + localized label + colour — never colour alone.
class SyncStatusChip extends StatelessWidget {
  const SyncStatusChip({super.key, required this.state});

  final SubmissionState state;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final (bg, fg, dot, icon, label) = switch (state) {
      SubmissionState.draft => (
          AppColors.statusDraftBg,
          AppColors.statusDraft,
          AppColors.statusDraftDot,
          Icons.edit_note_rounded,
          l10n.statusDraft,
        ),
      SubmissionState.queued => (
          AppColors.statusPendingBg,
          AppColors.statusPending,
          AppColors.statusPendingDot,
          Icons.schedule_rounded,
          l10n.statusPending,
        ),
      SubmissionState.synced => (
          AppColors.statusSyncedBg,
          AppColors.statusSynced,
          AppColors.statusSyncedDot,
          Icons.cloud_done_rounded,
          l10n.statusSynced,
        ),
      SubmissionState.underReview => (
          AppColors.statusSyncedBg,
          AppColors.statusSynced,
          AppColors.statusSyncedDot,
          Icons.pending_actions_rounded,
          l10n.statusInReview,
        ),
      SubmissionState.needsAttention => (
          AppColors.statusAttentionBg,
          AppColors.statusAttention,
          AppColors.statusAttentionDot,
          Icons.error_rounded,
          l10n.statusNeedsAttention,
        ),
      SubmissionState.approved => (
          AppColors.statusApprovedBg,
          AppColors.statusApproved,
          AppColors.statusApprovedDot,
          Icons.verified_rounded,
          l10n.statusApproved,
        ),
      // Settled, not alarming — so deliberately none of the four M-UI-005
      // colours. `noticeSettled` exists for exactly this distinction (see
      // app_colors.dart): "this is finished" is not a sync state, and borrowing
      // amber or red for it would read as an outstanding task.
      SubmissionState.superseded => (
          AppColors.noticeSettledBg,
          AppColors.noticeSettled,
          AppColors.noticeSettled,
          Icons.swap_horiz_rounded,
          l10n.statusSuperseded,
        ),
    };

    return Container(
      constraints: const BoxConstraints(minHeight: AppSpacing.chip),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.tightGap + AppSpacing.xs,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: bg,
        // `radius/chip` is a pill.
        borderRadius: BorderRadius.circular(AppSpacing.radiusChip),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // The design's chip carries a colour dot. It is **additive** — the
          // icon stays. A 7 px dot is colour alone, and M-SYS-041 exists
          // because a colour-blind worker and a worker in glare both need the
          // meaning carried by something other than hue.
          Container(
            width: AppSpacing.dot,
            height: AppSpacing.dot,
            decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
          ),
          const SizedBox(width: AppSpacing.chipGap),
          Icon(icon, size: 14, color: fg),
          const SizedBox(width: AppSpacing.xs),
          // Flexible, not bare: the chip sizes to its label, and Hausa's
          // labels are up to 175% of the English ones ("Sent" → "An aika").
          // Found by the Phase 6 Hausa checkpoint, where this chip overflowed
          // a community card by 62 px at 360 dp. Wrapping to a second line
          // inside the chip is ugly on one row; clipping the word "sent" off
          // a status chip is a lie about what the app knows.
          Flexible(
            child: Text(
              label,
              style: AppTextStyles.chip.copyWith(color: fg),
            ),
          ),
        ],
      ),
    );
  }
}
