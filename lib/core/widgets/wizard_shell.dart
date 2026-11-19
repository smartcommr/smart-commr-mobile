import 'package:flutter/material.dart';

import '../../l10n/gen/app_localizations.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';
import 'big_primary_button.dart';

/// One step of a [WizardShell].
///
/// [canAdvance] gates the Next button reactively; return null message via
/// [validate] to advance, or a plain-language reason to block (shown inline,
/// never as a code — FRD §6.3).
class WizardStep {
  const WizardStep({
    required this.title,
    required this.builder,
    this.validate,
  });

  final String title;
  final WidgetBuilder builder;

  /// Returns null when the step is complete, else a plain-language message.
  final String? Function()? validate;
}

/// The wizard pattern (M-UI-002): linear steps, progress dots, one concern
/// per step, per-step validation before advance, Back never loses data,
/// bottom-docked primary action, confirm-exit that reassures answers are
/// saved (drafts autosave upstream — M-SYS-021).
///
/// Used by Screening (9 steps), Prioritization (one need per step), and as
/// the in-section pager of sectioned tools.
class WizardShell extends StatefulWidget {
  const WizardShell({
    super.key,
    required this.title,
    required this.steps,
    required this.onSubmit,
    this.onStepChanged,
    this.initialStep = 0,
    this.submitLabel,
  });

  final String title;
  final List<WizardStep> steps;

  /// Called when the last step passes validation and the user submits.
  final VoidCallback onSubmit;

  /// Autosave hook — fires on every step transition.
  final ValueChanged<int>? onStepChanged;

  /// Resume support: "Continue (step 4 of 9)" re-enters here.
  final int initialStep;

  final String? submitLabel;

  @override
  State<WizardShell> createState() => _WizardShellState();
}

class _WizardShellState extends State<WizardShell> {
  late int _index = widget.initialStep.clamp(0, widget.steps.length - 1);
  String? _blockMessage;

  bool get _isLast => _index == widget.steps.length - 1;

  void _next() {
    final message = widget.steps[_index].validate?.call();
    if (message != null) {
      setState(() => _blockMessage = message);
      return;
    }
    setState(() => _blockMessage = null);
    if (_isLast) {
      widget.onSubmit();
    } else {
      setState(() => _index++);
      widget.onStepChanged?.call(_index);
    }
  }

  void _back() {
    if (_index == 0) return;
    setState(() {
      _index--;
      _blockMessage = null;
    });
    widget.onStepChanged?.call(_index);
  }

  Future<void> _confirmExit() async {
    final l10n = AppLocalizations.of(context);
    final leave = await showModalBottomSheet<bool>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.confirmExitTitle,
                style: Theme.of(sheetContext).textTheme.titleLarge,
              ),
              const SizedBox(height: AppSpacing.s),
              Text(
                l10n.confirmExitBody,
                style: Theme.of(sheetContext).textTheme.bodyLarge,
              ),
              const SizedBox(height: AppSpacing.l),
              FilledButton(
                onPressed: () => Navigator.of(sheetContext).pop(false),
                child: Text(l10n.confirmExitStay),
              ),
              const SizedBox(height: AppSpacing.s),
              OutlinedButton(
                onPressed: () => Navigator.of(sheetContext).pop(true),
                child: Text(l10n.confirmExitLeave),
              ),
            ],
          ),
        ),
      ),
    );
    if (leave == true && mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    final step = widget.steps[_index];

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmExit();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.title),
          leading: IconButton(
            icon: const Icon(Icons.close_rounded, size: 22),
            onPressed: _confirmExit,
            tooltip: l10n.actionCancel,
          ),
        ),
        body: Column(
          children: [
            _ProgressDots(count: widget.steps.length, current: _index),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.gutter,
                vertical: AppSpacing.s,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // "Step 3 of 7" in the accent, above the question. Small and
                  // coloured rather than large and grey: it is orientation, not
                  // content, and the question is what the worker reads aloud.
                  Text(
                    l10n.wizardStepOf(_index + 1, widget.steps.length),
                    style: AppTextStyles.overline
                        .copyWith(color: AppColors.primary),
                  ),
                  const SizedBox(height: AppSpacing.tightGap + 2),
                  Text(step.title, style: AppTextStyles.question),
                ],
              ),
            ),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeIn,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0.05, 0),
                      end: Offset.zero,
                    ).animate(animation),
                    child: child,
                  ),
                ),
                child: SingleChildScrollView(
                  key: ValueKey(_index),
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.gutter,
                    AppSpacing.s,
                    AppSpacing.gutter,
                    AppSpacing.l,
                  ),
                  child: step.builder(context),
                ),
              ),
            ),
            if (_blockMessage != null)
              Container(
                width: double.infinity,
                color: AppColors.statusAttentionBg,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.gutter,
                  vertical: AppSpacing.s,
                ),
                child: Row(
                  children: [
                    const Icon(Icons.error_outline_rounded,
                        color: AppColors.statusAttention),
                    const SizedBox(width: AppSpacing.s),
                    Expanded(
                      child: Text(
                        _blockMessage!,
                        style: textTheme.bodyLarge
                            ?.copyWith(color: AppColors.statusAttention),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
        bottomNavigationBar: BottomActionBar(
          primary: BigPrimaryButton(
            label: _isLast
                ? (widget.submitLabel ?? l10n.actionSubmit)
                : l10n.actionNext,
            icon: _isLast ? Icons.send_rounded : Icons.arrow_forward_rounded,
            onPressed: _next,
          ),
          secondary: _index > 0
              ? OutlinedButton.icon(
                  onPressed: _back,
                  icon: const Icon(Icons.arrow_back_rounded),
                  label: Text(l10n.actionBack),
                )
              : null,
        ),
      ),
    );
  }
}

class _ProgressDots extends StatelessWidget {
  const _ProgressDots({required this.count, required this.current});

  final int count;
  final int current;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.gutter,
        vertical: AppSpacing.stackGap,
      ),
      child: Row(
        children: [
          for (var i = 0; i < count; i++) ...[
            if (i > 0) const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                height: AppSpacing.progressBar,
                decoration: BoxDecoration(
                  // Three states, not two: steps already **done**, the one you
                  // are **on**, and those still **to do**. So the bar answers
                  // "how much is left" and "where am I" at once, where a
                  // single accent colour only answered the first.
                  //
                  // The design draws "done" in green. It is not green here.
                  // Green means **approved by a reviewer** everywhere in this
                  // app (M-UI-005), and a finished wizard step has not been
                  // approved by anyone — it has been filled in, on a form that
                  // is still a draft in the worker's hand. `status_palette_test`
                  // caught this on the first run, which is precisely why it
                  // exists. Teal (the accent) says "done" without claiming a
                  // review outcome; navy marks the current step.
                  color: switch (i.compareTo(current)) {
                    < 0 => AppColors.primary,
                    0 => AppColors.ctaPrimary,
                    _ => AppColors.surfaceDim,
                  },
                  borderRadius:
                      BorderRadius.circular(AppSpacing.radiusChip),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
