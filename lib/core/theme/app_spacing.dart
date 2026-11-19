/// Spacing, sizing and shape tokens, generated from the Figma collection
/// "SMART CoMM-R" (file `lkRHzTr9wvHJCnpn4RTUuG`). Each constant names the
/// Figma variable it carries.
///
/// CONFLICT (flagged): the touch floors drop. M-SYS-041's floor is 48 dp, and
/// the pre-redesign system deliberately sat above it — 56/64/72 — because the
/// user is walking, one-handed, in sun. The design returns to 48/56/52. Every
/// value still clears the Material floor, so `androidTapTargetGuideline` in
/// accessibility_test keeps passing, but DESIGN_SYSTEM.md's "≥ 56 dp if used
/// mid-walk" rule no longer holds. Resolution pending.
abstract final class AppSpacing {
  // -- generic scale (retained; used by ~58 files) -----------------------------
  static const double xs = 4;
  static const double s = 8;
  static const double m = 16;
  static const double l = 24;
  static const double xl = 32;

  // -- named gaps -------------------------------------------------------------
  /// `space/screen-x`. Entry and wizard screens. Shell screens (those under the
  /// bottom nav) use [gutter] — the design itself draws them at 16.
  static const double screenX = 22;
  static const double screenY = 26; // space/screen-y
  static const double sectionGap = 20; // space/section-gap
  static const double stackGap = 12; // space/stack-gap
  static const double tightGap = 8; // space/tight-gap
  static const double chipGap = 7; // space/chip-gap
  static const double segmentGap = 9; // space/segment-gap
  static const double keypadGap = 11; // space/keypad-gap
  static const double pinGap = 14; // space/pin-gap
  static const double navGap = 3; // space/nav-gap

  /// Horizontal gutter on shell screens.
  static const double gutter = 16;

  // -- sizes ------------------------------------------------------------------
  /// `size/touch-min`. Minimum interactive target (list rows, chips).
  static const double touchMin = 48;

  /// `size/button-primary`. Primary actions.
  static const double touchPrimary = 56;

  /// `size/control`. Segmented options, pin keys, steppers.
  static const double control = 52;

  /// `size/tile`. Choice tiles and list rows.
  static const double tile = 64;

  /// Tally counter steppers — hit while walking, one-handed. The Figma
  /// `stepper` component draws these at 60 (down from 72). Still comfortably
  /// above M-SYS-041's 48 dp floor and above the 56 dp mid-walk guidance, which
  /// this control is the archetype for.
  static const double touchCounter = 60;

  static const double statusBar = 32; // size/status-bar
  static const double icon = 24; // size/icon
  static const double iconTile = 36; // size/icon-tile
  static const double chip = 28; // size/chip
  static const double dot = 7; // size/dot
  static const double pinDot = 15; // size/pin-dot
  static const double check = 26; // size/check
  static const double progressBar = 5; // size/progress-bar
  static const double logo = 52; // size/logo

  // -- radii ------------------------------------------------------------------
  static const double radiusChip = 999; // radius/chip (pill)
  static const double radiusField = 12; // radius/field
  static const double radiusCard = 13; // radius/card
  static const double radiusCardLarge = 15; // radius/card-large
  static const double radiusButton = 14; // radius/button
  static const double radiusIconTile = 10; // radius/icon-tile
  static const double radiusSheet = 16; // radius/sheet

  // -- strokes ----------------------------------------------------------------
  static const double strokeHairline = 1; // stroke/hairline
  static const double strokeField = 1.5; // stroke/field
  static const double strokeSelected = 2; // stroke/selected
  static const double strokeIcon = 1.7; // stroke/icon
}
