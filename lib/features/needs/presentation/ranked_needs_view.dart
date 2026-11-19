import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../capture/data/option_catalog.dart';
import '../domain/prioritization_ranking.dart';

/// MOB-10's result: the captured needs in priority order with their badges
/// (M-MOB10-020, FR-M-011 step 5).
///
/// Read-only. The order is derived from the three answers per need by the
/// shared rule, and the worker changes it by changing those answers — there is
/// no drag here on purpose. MOB-09's ranking *is* draggable because a person's
/// judgement of which sector matters most is a legitimate override of a
/// weighted average; a need's rank is arithmetic over answers they just gave,
/// so the honest way to move it is to correct an answer.
///
/// The score is spelled out per row for the same reason a deficit percentage
/// sits beside each bar in Section H: a ranking nobody can account for is a
/// ranking nobody trusts, and this one is recomputed server-side, so a worker
/// who disagrees needs to be able to see why it came out this way.
class RankedNeedsView extends StatelessWidget {
  const RankedNeedsView({
    super.key,
    required this.ranked,
    required this.catalog,
  });

  final List<RankedNeed> ranked;

  /// Resolves impact / actionable / resources codes to their refdata labels,
  /// so the badges read in the worker's language and never show a raw code.
  final OptionCatalog catalog;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final textTheme = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.prioritizationResultTitle, style: textTheme.titleMedium),
        const SizedBox(height: AppSpacing.xs),
        Text(
          l10n.prioritizationResultBody,
          style: textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted),
        ),
        const SizedBox(height: AppSpacing.m),
        for (final need in ranked) ...[
          _RankedRow(need: need, catalog: catalog, hausa: hausa),
          const SizedBox(height: AppSpacing.s),
        ],
      ],
    );
  }
}

class _RankedRow extends StatelessWidget {
  const _RankedRow({
    required this.need,
    required this.catalog,
    required this.hausa,
  });

  final RankedNeed need;
  final OptionCatalog catalog;
  final bool hausa;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    final first = need.rank == 1;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.m),
      decoration: BoxDecoration(
        color: AppColors.surfaceCard,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        border: Border.all(
          color: first ? AppColors.primary : AppColors.outlineFaint,
          width: first ? 2 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: first ? AppColors.primary : AppColors.surfaceDim,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '${need.rank}',
                  style: textTheme.titleSmall?.copyWith(
                    color: first ? Colors.white : AppColors.inkMuted,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.m),
              Expanded(
                child: Text(
                  // A need with no text yet still has to be identifiable, or
                  // the row is a rank attached to nothing.
                  need.need.isEmpty ? l10n.prioritizationUnnamedNeed : need.need,
                  style: textTheme.titleMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.s),
          // Wrap, not a Row: three badges plus a Hausa label set that runs
          // ~20% longer than English will not fit one line on a 360 dp screen.
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: [
              _Badge(
                icon: Icons.leaderboard_rounded,
                label: l10n.prioritizationScore(need.score),
                emphasised: true,
              ),
              if (need.impact case final String impact)
                _Badge(
                  icon: Icons.trending_up_rounded,
                  label: l10n.prioritizationImpact(
                    catalog.labelFor(impact, hausa: hausa),
                  ),
                ),
              _Badge(
                icon: need.actionable
                    ? Icons.engineering_rounded
                    : Icons.help_outline_rounded,
                label: need.actionable
                    ? l10n.prioritizationActionable
                    : l10n.prioritizationNotActionable,
              ),
              _Badge(
                icon: need.resourcesAvailable
                    ? Icons.inventory_2_rounded
                    : Icons.shopping_cart_rounded,
                label: need.resourcesAvailable
                    ? l10n.prioritizationResourcesAvailable
                    : l10n.prioritizationResourcesNeeded,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({
    required this.icon,
    required this.label,
    this.emphasised = false,
  });

  final IconData icon;
  final String label;
  final bool emphasised;

  @override
  Widget build(BuildContext context) {
    final foreground = emphasised ? AppColors.primary : AppColors.inkMuted;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        color: emphasised ? AppColors.primaryContainer : AppColors.surfaceDim,
        borderRadius: BorderRadius.circular(AppSpacing.radiusField),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Icon and text together, never colour alone (M-SYS-041).
          Icon(icon, size: 16, color: foreground),
          const SizedBox(width: 4),
          Text(
            label,
            style: Theme.of(context)
                .textTheme
                .labelMedium
                ?.copyWith(color: foreground),
          ),
        ],
      ),
    );
  }
}
