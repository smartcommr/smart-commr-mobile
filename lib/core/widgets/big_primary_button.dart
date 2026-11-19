import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';

/// The five button tones in the Figma library.
///
/// M-UI-001 still holds — one *primary* action per screen. These are tones, not
/// permission to stack CTAs: [BottomActionBar] takes exactly one primary, and a
/// screen needing two primaries is still two screens.
enum ButtonTone {
  /// `button/primary` — navy, 56 tall. The screen's single action.
  primary,

  /// `button/submit` — green, 56 tall. Reserved for the act of *submitting a
  /// record for review*, which is why it is a different colour from every other
  /// "continue": it is the irreversible one.
  submit,

  /// `button/secondary` — outlined, 52 tall, muted. A real alternative, not a
  /// dimmer primary.
  secondary,

  /// `button/destructive` — a red tint rather than a red fill, 50 tall. Loud
  /// enough to hesitate at, quiet enough not to dominate the screen it sits on.
  destructive,

  /// `button/text` — 44 tall, no border. Declining, skipping, "not now".
  text,
}

/// The one primary action per screen (M-UI-001).
///
/// Full width, bottom-docked inside [BottomActionBar] so it lands in the thumb
/// zone. Optional [icon] leads the label. Heights come from the design per
/// [ButtonTone]; the disabled state keeps the label readable rather than
/// greying it into the surface, because grey-on-grey is unreadable in sun.
class BigPrimaryButton extends StatelessWidget {
  const BigPrimaryButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.busy = false,
    this.tone = ButtonTone.primary,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool busy;
  final ButtonTone tone;

  double get _height => switch (tone) {
        ButtonTone.primary || ButtonTone.submit => AppSpacing.touchPrimary,
        ButtonTone.secondary => AppSpacing.control,
        ButtonTone.destructive => 50,
        ButtonTone.text => 44,
      };

  @override
  Widget build(BuildContext context) {
    final child = busy
        ? const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          )
        : Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 18),
                const SizedBox(width: AppSpacing.segmentGap),
              ],
              Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
            ],
          );

    // The floor is enforced here and not only in the theme: the guarantee has
    // to hold under a foreign Theme too (tests, embeds).
    final size = Size.fromHeight(_height);
    final onPress = busy ? null : onPressed;

    return switch (tone) {
      ButtonTone.primary => FilledButton(
          style: FilledButton.styleFrom(minimumSize: size),
          onPressed: onPress,
          child: child,
        ),
      ButtonTone.submit => FilledButton(
          style: FilledButton.styleFrom(
            minimumSize: size,
            backgroundColor: AppColors.ctaSubmit,
            foregroundColor: AppColors.onBrand,
          ),
          onPressed: onPress,
          child: child,
        ),
      ButtonTone.secondary => OutlinedButton(
          style: OutlinedButton.styleFrom(minimumSize: size),
          onPressed: onPress,
          child: child,
        ),
      ButtonTone.destructive => FilledButton(
          style: FilledButton.styleFrom(
            minimumSize: size,
            backgroundColor: AppColors.statusAttentionBg,
            foregroundColor: AppColors.statusAttention,
            textStyle: AppTextStyles.controlLabel,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppSpacing.radiusField),
            ),
          ),
          onPressed: onPress,
          child: child,
        ),
      ButtonTone.text => TextButton(
          style: TextButton.styleFrom(
            minimumSize: size,
            // The design tints a text button with the accent only when it
            // leads with an icon; a bare one stays muted so it cannot compete
            // with the primary action below it.
            foregroundColor:
                icon != null ? AppColors.primary : AppColors.inkMuted,
            textStyle:
                icon != null ? AppTextStyles.helperBold : AppTextStyles.body,
          ),
          onPressed: onPress,
          child: child,
        ),
    };
  }
}

/// Bottom-docked action area: primary button in the thumb zone, optional
/// secondary action above it. Adds safe-area padding and a hairline divider so
/// content never hides behind the button.
///
/// The design's `shell/action-bar` sits on the **card** colour rather than the
/// canvas, which lifts it off a scrolling list instead of letting it blend into
/// the page — so it reads as a fixed surface, not as the end of the content.
class BottomActionBar extends StatelessWidget {
  const BottomActionBar({
    super.key,
    required this.primary,
    this.secondary,
  });

  final Widget primary;
  final Widget? secondary;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: AppColors.surfaceCard,
        border: Border(
          top: BorderSide(
              color: AppColors.outlineFaint, width: AppSpacing.strokeHairline),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.gutter,
            AppSpacing.pinGap,
            AppSpacing.gutter,
            AppSpacing.pinGap,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (secondary != null) ...[
                secondary!,
                const SizedBox(height: AppSpacing.tightGap),
              ],
              primary,
            ],
          ),
        ),
      ),
    );
  }
}
