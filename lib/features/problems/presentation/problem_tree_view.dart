import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../domain/problem_tree.dart';

/// The problem tree as a tree (M-MOB11-020): effects in the canopy above, the
/// core problem as the trunk in the middle, root causes below.
///
/// Vertical, because that is the shape the workbook draws on paper and the
/// shape a facilitator points at while a community group watches — and because
/// a horizontal tree on a 5-inch screen is a horizontal scrollbar. It reads
/// top-to-bottom as consequence → problem → cause, so "why is this happening"
/// is answered by scrolling down.
///
/// Read-only by design. Editing happens in the fields above it; this is the
/// picture that tells the worker whether what they typed says what they meant.
/// It carries no colour that means a sync state (M-UI-005): the trunk is the
/// brand green because it is the subject, and the two limbs are plain surfaces.
class ProblemTreeView extends StatelessWidget {
  const ProblemTreeView({super.key, required this.tree});

  final ProblemTree tree;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Limb(
          title: l10n.treeEffects,
          icon: Icons.trending_up_rounded,
          nodes: tree.effects,
          emptyText: l10n.treeNoEffects,
          tone: _LimbTone.effect,
        ),
        const _Stem(),
        _Trunk(coreProblem: tree.coreProblem),
        const _Stem(),
        _Limb(
          title: l10n.treeCauses,
          icon: Icons.account_tree_rounded,
          nodes: tree.causes,
          emptyText: l10n.treeNoCauses,
          tone: _LimbTone.cause,
        ),
      ],
    );
  }
}

/// `tree/connector` — what makes three stacked lists read as one tree.
///
/// An **arrow, pointing up**, not the plain rule this used to draw. The
/// direction is the argument the tree is making: causes feed the core problem,
/// the core problem produces the effects. A neutral line says the three groups
/// are merely adjacent; the arrow says one leads to the next, which is the only
/// reason to draw a tree rather than three lists.
class _Stem extends StatelessWidget {
  const _Stem();

  @override
  Widget build(BuildContext context) => const SizedBox(
        height: 28,
        child: Center(
          child: Icon(Icons.arrow_upward_rounded,
              size: 18, color: AppColors.inkMuted),
        ),
      );
}

class _Trunk extends StatelessWidget {
  const _Trunk({required this.coreProblem});

  final String coreProblem;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final stated = coreProblem.trim().isNotEmpty;

    // Solid navy, and it is the only solid-filled block on the screen. The core
    // problem is the thing the whole tree is arranged around, so the design
    // gives it the one treatment nothing else on the page has — weight, not a
    // tint. Unstated it stays grey rather than pretending to be filled in.
    return Container(
      padding: const EdgeInsets.all(AppSpacing.gutter - 1),
      decoration: BoxDecoration(
        color: stated ? AppColors.ctaPrimary : AppColors.surfaceDim,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        border: stated
            ? null
            : Border.all(
                color: AppColors.outlineFaint,
                width: AppSpacing.strokeHairline,
              ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.report_problem_rounded,
            size: 18,
            color: stated ? AppColors.onBrand : AppColors.inkMuted,
          ),
          const SizedBox(width: AppSpacing.tightGap),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.treeCoreProblem,
                  style: AppTextStyles.tileTitle.copyWith(
                    color: stated
                        ? AppColors.onBrand
                        : AppColors.inkMuted,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  stated ? coreProblem : l10n.treeNoCoreProblem,
                  style: AppTextStyles.labelSmall.copyWith(
                    color:
                        stated ? AppColors.onBrandMuted : AppColors.inkMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One half of the tree: a heading and its nodes, each with its sub-level.
class _Limb extends StatelessWidget {
  const _Limb({
    required this.title,
    required this.icon,
    required this.nodes,
    required this.emptyText,
    required this.tone,
  });

  final String title;
  final IconData icon;
  final List<TreeNode> nodes;
  final String emptyText;

  /// Effects and causes are not the same kind of thing, and the design does not
  /// draw them the same. Effects are harms the problem is already causing, so
  /// they carry the attention tint; causes are neutral facts to work on, so they
  /// sit on the plain canvas tone.
  final _LimbTone tone;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(icon, size: 14, color: tone.heading),
            const SizedBox(width: AppSpacing.xs),
            // Flexible so a Hausa heading wraps instead of overflowing — the
            // 62-px lesson from Phase 6's sync chip.
            Flexible(
              child: Text(
                title,
                style: AppTextStyles.overline.copyWith(color: tone.heading),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.tightGap),
        if (nodes.isEmpty)
          Text(
            emptyText,
            style: AppTextStyles.helper.copyWith(color: AppColors.inkMuted),
          )
        else
          for (final node in nodes) ...[
            _Node(node: node, tone: tone),
            const SizedBox(height: AppSpacing.chipGap),
          ],
      ],
    );
  }
}

/// The two node treatments in `tree/node`.
enum _LimbTone {
  effect(
    fill: AppColors.statusAttentionBg,
    border: AppColors.borderRedSoft,
    ink: AppColors.statusAttention,
    heading: AppColors.statusAttention,
  ),
  cause(
    fill: AppColors.surface,
    border: AppColors.outlineFaint,
    ink: AppColors.ink,
    heading: AppColors.onPrimaryContainer,
  );

  const _LimbTone({
    required this.fill,
    required this.border,
    required this.ink,
    required this.heading,
  });

  final Color fill;
  final Color border;
  final Color ink;
  final Color heading;
}

class _Node extends StatelessWidget {
  const _Node({required this.node, required this.tone});

  final TreeNode node;
  final _LimbTone tone;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.stackGap, vertical: AppSpacing.chipGap + 2),
      decoration: BoxDecoration(
        color: tone.fill,
        borderRadius: BorderRadius.circular(AppSpacing.radiusIconTile),
        border: Border.all(
            color: tone.border, width: AppSpacing.strokeHairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(node.text,
              style: AppTextStyles.labelBold.copyWith(color: tone.ink)),
          for (final child in node.children)
            Padding(
              padding: const EdgeInsets.only(
                top: AppSpacing.s,
                left: AppSpacing.m,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.subdirectory_arrow_right_rounded,
                      size: 18, color: AppColors.inkMuted),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      child,
                      style: textTheme.bodyMedium
                          ?.copyWith(color: AppColors.inkMuted),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
