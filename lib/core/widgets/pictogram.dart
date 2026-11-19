import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';

enum PictogramSize { small, medium, large }

/// Tinted pictogram plate used on tool tiles, section headers and list items
/// (M-SYS-041: pictograms accompany text everywhere for low-literacy scanning).
///
/// **Rounded square, not a circle.** The Figma library draws every icon plate
/// as a squircle at `radius/icon-tile`, from the 30 dp plate inside a picker up
/// to the 56 dp plate on an empty state. A circle among them reads as a
/// different kind of object — an avatar or a status dot rather than a category
/// mark.
///
/// v1 uses Material icons; the pictogram asset set (assets/pictograms/)
/// replaces them per-tool once illustrated — same widget, swap the child.
class Pictogram extends StatelessWidget {
  const Pictogram({
    super.key,
    required this.icon,
    this.size = PictogramSize.medium,
    this.color,
    this.background,
  });

  final IconData icon;
  final PictogramSize size;
  final Color? color;
  final Color? background;

  @override
  Widget build(BuildContext context) {
    // Plate/glyph pairs taken from the components that use them: 30/16 in a
    // picker row, 36/17 on a choice tile, 56/26 on an empty state.
    final (plate, glyph, radius) = switch (size) {
      PictogramSize.small => (30.0, 16.0, AppSpacing.radiusIconTile),
      PictogramSize.medium => (AppSpacing.iconTile, 17.0, AppSpacing.radiusIconTile),
      PictogramSize.large => (56.0, 26.0, AppSpacing.radiusCardLarge),
    };

    return Container(
      width: plate,
      height: plate,
      decoration: BoxDecoration(
        color: background ?? AppColors.primaryContainer,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Icon(
        icon,
        size: glyph,
        color: color ?? AppColors.onPrimaryContainer,
      ),
    );
  }
}
