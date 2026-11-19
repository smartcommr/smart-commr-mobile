import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';

/// Field-grade numeric stepper for tally capture (M-REP-001).
///
/// Replaces the paper 1–100 tick grid: two 60 dp buttons a walking user can
/// hit without looking, a huge readout, haptic tick per change, and a hard
/// [min]/[max] clamp so cross-check rules (e.g. immunized ≤ under-5) can be
/// enforced live at the control (M-REP-002).
class CounterStepper extends StatelessWidget {
  const CounterStepper({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max,
  });

  final String label;
  final int value;
  final ValueChanged<int> onChanged;
  final int min;
  final int? max;

  bool get _canDecrement => value > min;
  bool get _canIncrement => max == null || value < max!;

  void _step(int delta) {
    HapticFeedback.lightImpact();
    onChanged(value + delta);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: AppTextStyles.sectionTitle),
        const SizedBox(height: AppSpacing.stackGap),
        Row(
          children: [
            _StepButton(
              icon: Icons.remove_rounded,
              enabled: _canDecrement,
              onTap: () => _step(-1),
              semanticLabel: '$label −1',
            ),
            const SizedBox(width: AppSpacing.pinGap),
            Expanded(
              child: Semantics(
                label: label,
                value: '$value',
                child: Text(
                  '$value',
                  textAlign: TextAlign.center,
                  // JetBrains Mono, and this is the one place it earns its
                  // keep: the number changes under the worker's thumb, and
                  // tabular figures stop it jittering sideways as digits
                  // change width. Safe for Hausa because it is only ever
                  // digits — see test/core/mono_usage_test.dart.
                  style: AppTextStyles.stepperValue.copyWith(
                    color: AppColors.ink,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.pinGap),
            _StepButton(
              icon: Icons.add_rounded,
              enabled: _canIncrement,
              onTap: () => _step(1),
              semanticLabel: '$label +1',
              emphasized: true,
            ),
          ],
        ),
      ],
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    required this.icon,
    required this.enabled,
    required this.onTap,
    required this.semanticLabel,
    this.emphasized = false,
  });

  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;
  final String semanticLabel;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: enabled,
      label: semanticLabel,
      child: Material(
        // The design fills only the "+" and outlines the "−". The asymmetry is
        // right: adding is what a tally does over and over, and removing is the
        // correction. Giving both equal weight would make the correction as
        // easy to hit as the action, on a control operated while walking.
        color: !enabled
            ? AppColors.surfaceDim
            : emphasized
                ? AppColors.ctaPrimary
                : AppColors.surfaceCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusCardLarge),
          side: BorderSide(
            color: enabled && !emphasized
                ? AppColors.outline
                : Colors.transparent,
            width: AppSpacing.strokeField,
          ),
        ),
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(AppSpacing.radiusCardLarge),
          child: SizedBox(
            // 60, from the design. Down from 72, but still well clear of
            // M-SYS-041's 48 dp floor and of the 56 dp mid-walk guidance —
            // this is the control that guidance was written for.
            width: AppSpacing.touchCounter,
            height: AppSpacing.touchCounter,
            child: Icon(
              icon,
              size: 28,
              color: !enabled
                  ? AppColors.outline
                  : emphasized
                      ? AppColors.onBrand
                      : AppColors.ink,
            ),
          ),
        ),
      ),
    );
  }
}
