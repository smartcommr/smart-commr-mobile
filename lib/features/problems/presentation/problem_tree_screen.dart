import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../domain/problem_tree.dart';
import 'problem_tree_view.dart';

/// The problem tree, full screen and scrollable (M-MOB11-020).
///
/// Its own screen rather than a panel inside the form, for two reasons that
/// turned out to be the same one. A form autosaves **silently** — a text write
/// does not notify, so the cursor survives — which means a picture embedded in
/// the form would show the core problem as it was several keystrokes ago and
/// quietly disagree with the field above it. And a facilitator holding the
/// handset up to a community group wants the whole screen, not the bottom third
/// of a form.
///
/// Built from the draft each time it opens, so what it shows is what is stored.
class ProblemTreeScreen extends StatelessWidget {
  const ProblemTreeScreen({super.key, required this.tree});

  final ProblemTree tree;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.treeTitle)),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.gutter),
          child: ProblemTreeView(tree: tree),
        ),
      ),
    );
  }
}

/// The affordance that opens it, hung under the last field of the form.
///
/// A read-only card with one action, so the seam's rule holds: an augmentation
/// explains answers, it does not collect them.
class ProblemTreeLauncher extends StatelessWidget {
  const ProblemTreeLauncher({super.key, required this.treeOf});

  /// Read at the moment of the tap, never at build: the draft has moved on
  /// since this card was laid out.
  final ProblemTree Function() treeOf;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Container(
      padding: const EdgeInsets.all(AppSpacing.m),
      decoration: BoxDecoration(
        color: AppColors.surfaceDim,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        border: Border.all(color: AppColors.outlineFaint),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.park_rounded, color: AppColors.inkMuted),
              const SizedBox(width: AppSpacing.s),
              Expanded(
                child: Text(
                  l10n.treeLauncherBody,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: AppColors.inkMuted,
                      ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.s),
          OutlinedButton.icon(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ProblemTreeScreen(tree: treeOf()),
              ),
            ),
            icon: const Icon(Icons.account_tree_rounded),
            label: Text(l10n.treeLauncherAction),
          ),
        ],
      ),
    );
  }
}
