import 'package:flutter/material.dart';

import 'app_colors.dart';
import 'app_spacing.dart';

/// Shared surface decorations from the Figma library.
///
/// The design expresses "this one is chosen" the same way on every control —
/// choice tiles, segmented options, tile-segments, focused pickers, quadrant
/// cards. Extracting it once means a component cannot drift, and means the
/// selected-state contract is written down in exactly one place.
abstract final class AppDecorations {
  /// A selectable surface.
  ///
  /// The border is **2 dp in both states** and only its colour changes. That is
  /// deliberate in the design and worth preserving: a border that thickened on
  /// selection would reflow the content inside it by a pixel, and on a list of
  /// tiles that reads as the row twitching under the thumb.
  ///
  /// Selection is carried by fill *and* border *and* — at every call site — a
  /// check mark or equivalent shape. Never by colour alone (M-SYS-041).
  static BoxDecoration selectable({
    required bool selected,
    double? radius,
  }) =>
      BoxDecoration(
        color: selected ? AppColors.primaryContainer : AppColors.surfaceCard,
        borderRadius: BorderRadius.circular(radius ?? AppSpacing.radiusField),
        border: Border.all(
          color: selected ? AppColors.primary : AppColors.outlineFaint,
          width: AppSpacing.strokeSelected,
        ),
      );

  /// A plain card: white on the canvas, hairline border, no shadow. The design
  /// separates surfaces with borders rather than elevation — shadows disappear
  /// in direct sun, a line does not.
  static BoxDecoration card({double? radius}) => BoxDecoration(
        color: AppColors.surfaceCard,
        borderRadius: BorderRadius.circular(radius ?? AppSpacing.radiusCard),
        border: Border.all(
          color: AppColors.outlineFaint,
          width: AppSpacing.strokeHairline,
        ),
      );

  /// The rounded square behind a leading icon (`radius/icon-tile`), tinted when
  /// its row is selected or active.
  static BoxDecoration iconPlate({bool active = false}) => BoxDecoration(
        color: active ? AppColors.primaryContainer : AppColors.surface,
        borderRadius: BorderRadius.circular(AppSpacing.radiusIconTile),
      );
}
