import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../l10n/gen/app_localizations.dart';
import 'sector_presentation.dart';

/// The final priority order, reorderable (FR-M-013 step 4).
///
/// Starts as the machine's suggestion and stays that way until the worker
/// deliberately moves something: the payload only gains a `final_ranking` once
/// the order actually differs, which is what makes the document's own
/// `visible_when: final_ranking is_answered` reveal the justification box at
/// exactly the right moment. Put another way — the override is recorded
/// because it happened, not because the screen was opened.
///
/// Drag handles are explicit and 48 dp: a long-press-to-drag list is
/// undiscoverable for the low-literacy audience this app is built for, and
/// press-and-hold competes with the scroll gesture on a small screen.
class PriorityRankingList extends StatelessWidget {
  const PriorityRankingList({
    super.key,
    required this.ranking,
    required this.sectors,
    required this.onReorder,
    required this.overridden,
    required this.onReset,
  });

  /// The order shown — the worker's if they overrode, else the suggestion.
  final List<String> ranking;

  final SectorPresentation sectors;

  /// Receives the whole reordered list, not a pair of indices: the caller
  /// stores an order, and translating drag indices is this widget's problem.
  final ValueChanged<List<String>> onReorder;

  /// True once the shown order differs from the suggestion.
  final bool overridden;

  /// Restores the suggestion, clearing the override and its justification.
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ReorderableListView(
          shrinkWrap: true,
          // The enclosing section is the scroller; a nested one would trap the
          // drag and fight the page.
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          // `onReorderItem`, not the deprecated `onReorder`: it hands back a
          // destination index already adjusted for the removed item, so the
          // off-by-one that plagues drag lists is not ours to get wrong.
          onReorderItem: (from, to) {
            final reordered = [...ranking];
            reordered.insert(to, reordered.removeAt(from));
            onReorder(reordered);
          },
          children: [
            for (var i = 0; i < ranking.length; i++)
              _PriorityRow(
                key: ValueKey(ranking[i]),
                index: i,
                label: sectors.label(ranking[i], l10n),
                icon: SectorPresentation.icon(ranking[i]),
              ),
          ],
        ),
        if (overridden) ...[
          const SizedBox(height: AppSpacing.s),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: onReset,
              icon: const Icon(Icons.undo_rounded),
              label: Text(l10n.priorityRestoreSuggested),
            ),
          ),
        ],
      ],
    );
  }
}

class _PriorityRow extends StatelessWidget {
  const _PriorityRow({
    super.key,
    required this.index,
    required this.label,
    required this.icon,
  });

  final int index;
  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s),
      child: Material(
        color: AppColors.surfaceCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
          side: const BorderSide(color: AppColors.outlineFaint),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.m,
            vertical: AppSpacing.s,
          ),
          child: Row(
            children: [
              _RankBadge(rank: index + 1),
              const SizedBox(width: AppSpacing.m),
              Icon(icon, size: 20, color: AppColors.inkMuted),
              const SizedBox(width: AppSpacing.s),
              Expanded(child: Text(label, style: textTheme.titleMedium)),
              ReorderableDragStartListener(
                index: index,
                child: Tooltip(
                  message: l10n.priorityReorderHint,
                  child: const SizedBox(
                    width: 48,
                    height: 48,
                    child: Center(
                      child: Icon(Icons.drag_handle_rounded,
                          color: AppColors.inkMuted),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The rank number, which is the badge M-MOB10-020 and FR-M-013 both ask for.
class _RankBadge extends StatelessWidget {
  const _RankBadge({required this.rank});

  final int rank;

  @override
  Widget build(BuildContext context) {
    final first = rank == 1;
    // A rounded square, not a circle — `prio/rank-row` draws it at
    // `radius/icon-tile`, matching every other leading plate in the app. A
    // circle here read as an avatar.
    return Container(
      width: 32,
      height: 32,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: first ? AppColors.ctaPrimary : AppColors.surfaceDim,
        borderRadius: BorderRadius.circular(AppSpacing.radiusIconTile),
      ),
      child: Text(
        // Western Arabic numerals in both languages (contract §8).
        '$rank',
        style: AppTextStyles.rowTitle.copyWith(
          color: first ? AppColors.onBrand : AppColors.inkMuted,
        ),
      ),
    );
  }
}
