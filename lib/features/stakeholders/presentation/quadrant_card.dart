import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../domain/quadrant.dart';

/// The localized name of a quadrant, and the colours it wears everywhere in
/// the app — the capture card, the stakeholder list, the filter chips. One
/// definition so a stakeholder that is indigo while being captured is still
/// indigo in the list afterwards.
extension QuadrantPresentation on Quadrant {
  String label(AppLocalizations l10n) => switch (this) {
        Quadrant.q1KeyPlayers => l10n.quadrantKeyPlayers,
        Quadrant.q2KeepSatisfied => l10n.quadrantKeepSatisfied,
        Quadrant.q3KeepInformed => l10n.quadrantKeepInformed,
        Quadrant.q4Monitor => l10n.quadrantMonitor,
      };

  Color get color => switch (this) {
        Quadrant.q1KeyPlayers => AppColors.quadrantKey,
        Quadrant.q2KeepSatisfied => AppColors.quadrantSatisfied,
        Quadrant.q3KeepInformed => AppColors.quadrantInformed,
        Quadrant.q4Monitor => AppColors.quadrantMonitor,
      };

  Color get background => switch (this) {
        Quadrant.q1KeyPlayers => AppColors.quadrantKeyBg,
        Quadrant.q2KeepSatisfied => AppColors.quadrantSatisfiedBg,
        Quadrant.q3KeepInformed => AppColors.quadrantInformedBg,
        Quadrant.q4Monitor => AppColors.quadrantMonitorBg,
      };

  /// A pictogram per quadrant (M-SYS-041: pictogram **and** text, never
  /// colour alone — a worker who cannot tell indigo from magenta in the sun
  /// still reads the icon and the name).
  IconData get icon => switch (this) {
        Quadrant.q1KeyPlayers => Icons.star_rounded,
        Quadrant.q2KeepSatisfied => Icons.shield_rounded,
        Quadrant.q3KeepInformed => Icons.campaign_rounded,
        Quadrant.q4Monitor => Icons.visibility_rounded,
      };
}

/// The derived quadrant, shown the instant both levels are answered
/// (M-MOB05-020).
///
/// Read-only by construction: it renders what the two segmented controls
/// above it imply, and the payload never carries a `quadrant` property — the
/// MOB-05 document forbids one, and the server derives its own.
class QuadrantCard extends StatelessWidget {
  const QuadrantCard({
    super.key,
    required this.quadrant,
    required this.axes,
  });

  final Quadrant quadrant;

  /// "High influence · Low interest", already localized.
  final String axes;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // Built to the design's `quadrant/card` — a filled tint with a solid border,
    // the quadrant's short code as an overline, its name at display size, then
    // the axes that produced it, then a line saying it was computed.
    //
    // **The design's colours are not used.** It paints the four quadrants in the
    // four status families — q1 approved green, q2 teal, q3 pending amber, q4
    // neutral — and this is the one screen where that cannot stand: the
    // stakeholder list renders a `SyncStatusChip` beside these cards
    // (`stakeholders_screen.dart`), so a "Key Player" card and an "Approved"
    // chip would be the same green, side by side, meaning entirely different
    // things. `status_palette_test` fails the build on it.
    //
    // The app's own quadrant palette — four distinct hues rather than one ramp,
    // argued in app_colors.dart — is kept. Form from the design, colour from the
    // rule that predates it.
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.gutter),
      decoration: BoxDecoration(
        color: quadrant.background,
        borderRadius: BorderRadius.circular(AppSpacing.radiusSheet),
        border: Border.all(
            color: quadrant.color, width: AppSpacing.strokeHairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(quadrant.icon, color: quadrant.color, size: 14),
              const SizedBox(width: AppSpacing.xs),
              Text(
                l10n.quadrantHeading,
                style: AppTextStyles.overline.copyWith(color: quadrant.color),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            quadrant.label(l10n),
            style: AppTextStyles.screenTitle.copyWith(color: quadrant.color),
          ),
          const SizedBox(height: AppSpacing.chipGap - 1),
          Text(
            axes,
            style: AppTextStyles.subtitle.copyWith(color: quadrant.color),
          ),
          const SizedBox(height: AppSpacing.tightGap + 1),
          // The design says this in words on the card, and it is worth having:
          // the two segmented controls above imply this result, and a worker
          // who does not know it is derived will look for a way to change it.
          Text(
            l10n.quadrantComputed,
            style: AppTextStyles.labelSmall.copyWith(color: quadrant.color),
          ),
        ],
      ),
    );
  }
}

/// The same quadrant as a compact chip, for stakeholder rows and the list's
/// filter row.
class QuadrantChip extends StatelessWidget {
  const QuadrantChip({super.key, required this.quadrant});

  final Quadrant quadrant;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: quadrant.background,
        borderRadius: BorderRadius.circular(AppSpacing.radiusField),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(quadrant.icon, size: 16, color: quadrant.color),
          const SizedBox(width: AppSpacing.xs),
          Text(
            quadrant.label(l10n),
            style: Theme.of(context)
                .textTheme
                .labelMedium
                ?.copyWith(color: quadrant.color),
          ),
        ],
      ),
    );
  }
}
