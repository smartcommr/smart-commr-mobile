import 'package:flutter/material.dart';

import '../../../core/services/scoring_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../l10n/gen/app_localizations.dart';
import 'sector_presentation.dart';

/// The ranked sector deficits, worst first (M-MOB09-020, FR-M-013 step 2).
///
/// Read-only: it shows what sections A–G already imply. The bar is a
/// **deficit** — longer means more missing — which is the opposite of the
/// progress bars elsewhere in the app, so each row states its percentage in
/// words beside the bar and the heading says what is being measured. A bar
/// nobody can read the direction of is worse than a number on its own.
class SectorScoreBars extends StatelessWidget {
  const SectorScoreBars({
    super.key,
    required this.score,
    required this.sectors,
  });

  final NeedsScore score;
  final SectorPresentation sectors;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final ranking = score.suggestedRanking;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < ranking.length; i++) ...[
          _SectorBar(
            label: sectors.label(ranking[i], l10n),
            icon: SectorPresentation.icon(ranking[i]),
            deficit: score.normalized[ranking[i]] ?? Ratio.zero,
            worst: i == 0,
          ),
          if (i < ranking.length - 1) const SizedBox(height: AppSpacing.s),
        ],
      ],
    );
  }
}

class _SectorBar extends StatelessWidget {
  const _SectorBar({
    required this.label,
    required this.icon,
    required this.deficit,
    required this.worst,
  });

  final String label;
  final IconData icon;
  final Ratio deficit;

  /// The suggested Priority 1. Emphasised in weight and marked with a chip —
  /// not by colour, which a low-end panel in sunlight may not distinguish.
  final bool worst;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    final percent = deficit.percent;

    return Semantics(
      // One spoken sentence per row: TalkBack reading "Health, 40 percent
      // deficit" is the whole content of the row, and the bar adds nothing
      // it can say (M-SYS-041).
      label: l10n.sectorDeficitSemantics(label, percent),
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: AppColors.inkMuted),
              const SizedBox(width: AppSpacing.s),
              Expanded(
                child: Text(
                  label,
                  style: worst
                      ? textTheme.titleMedium
                      : textTheme.bodyLarge?.copyWith(color: AppColors.ink),
                ),
              ),
              if (worst) ...[
                const _PriorityChip(),
                const SizedBox(width: AppSpacing.s),
              ],
              Text(
                l10n.sectorDeficitPercent(percent),
                style: textTheme.titleSmall?.copyWith(
                  color: worst ? AppColors.ink : AppColors.inkMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppSpacing.radiusChip),
            child: LinearProgressIndicator(
              // The ratio, not the rounded percentage — the bar and the number
              // then never disagree by a pixel at 49.5%.
              value: deficit.toDouble().clamp(0.0, 1.0),
              minHeight: 9,
              backgroundColor: AppColors.surfaceDim,
              // ONE colour for every bar, worst included. Two things pushed this
              // way. The bars used `statusAttention` red for the worst sector,
              // and that red means "a supervisor sent this back" everywhere else
              // in the app — a deficit is not a review state (M-UI-005 keeps the
              // four status colours meaning one thing each). And a bar already
              // encodes magnitude in its *length*, so colouring the longest one
              // differently says nothing the length has not said. What marks the
              // worst sector is the chip, the heavier label and the darker
              // percentage — words and weight, never colour alone (M-SYS-041).
              //
              // The accent, not `secondary`. That reasoning above is unchanged,
              // but the token under it moved: the revamp collapsed `secondary`
              // onto the design's single amber family, so it is now the *exact*
              // colour of "waiting to send". A deficit bar in the pending amber
              // is the same borrowing this comment was written to prevent — it
              // simply arrived through the palette rather than through a call
              // site. `prio/deficit-bar` fills with the accent, which carries no
              // status meaning at all.
              valueColor: const AlwaysStoppedAnimation(AppColors.primary),
            ),
          ),
        ],
      ),
    );
  }
}

class _PriorityChip extends StatelessWidget {
  const _PriorityChip();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: AppColors.noticeActionBg,
        borderRadius: BorderRadius.circular(AppSpacing.radiusField),
      ),
      child: Text(
        l10n.priorityBadge(1),
        style: Theme.of(context)
            .textTheme
            .labelMedium
            ?.copyWith(color: AppColors.noticeAction),
      ),
    );
  }
}
