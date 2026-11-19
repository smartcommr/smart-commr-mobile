import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_colors.dart';
import 'app_spacing.dart';
import 'app_text_styles.dart';

/// One light theme, generated from the Figma library "SMART CoMM-R — Mobile".
///
///  - **Light only.** That is now true on both sides: the Figma collection has
///    a single mode, and dark themes wash out in direct sun.
///  - **Inter**, bundled as a variable font. This replaces system Roboto, which
///    was chosen for zero APK cost and guaranteed Hausa coverage. Inter was
///    audited against the Hausa hooked consonants before being adopted
///    (tool/hausa_glyph_audit.py) and covers them; the cost is ~1 MB of APK.
///  - The type ramp lives in [AppTextStyles], one entry per Figma style. The
///    `TextTheme` below maps the Material slots onto that ramp so widgets that
///    read `Theme.of(context).textTheme` land on the right style; anything the
///    Material slots cannot express is used from [AppTextStyles] directly.
abstract final class AppTheme {
  static ThemeData light() {
    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.primary,
      primary: AppColors.primary,
      onPrimary: Colors.white,
      primaryContainer: AppColors.primaryContainer,
      onPrimaryContainer: AppColors.onPrimaryContainer,
      secondary: AppColors.secondary,
      secondaryContainer: AppColors.secondaryContainer,
      surface: AppColors.surface,
      onSurface: AppColors.ink,
      outline: AppColors.outline,
      outlineVariant: AppColors.outlineFaint,
      error: AppColors.statusAttention,
    );

    // Material slot -> Figma style. `count` and `question` take the display
    // slots because the design's largest Inter styles are a tally count and a
    // wizard question — it has nothing larger.
    //
    // **Every slot is mapped, including ones the app does not use today.** An
    // unmapped slot does not fail; it silently falls back to Material's own
    // default, at a size and weight this design never specifies. That already
    // happened once: `headlineSmall` was left out of the first pass and eleven
    // call sites — most of the entry flow — quietly rendered at Material's
    // 24/w400 while everything around them used the ramp. Nothing failed, which
    // is exactly why it survived. `test/core/text_theme_test.dart` now fails if
    // a slot is left null.
    final textTheme = TextTheme(
      displayLarge: AppTextStyles.count, // 24/800
      displayMedium: AppTextStyles.count,
      displaySmall: AppTextStyles.count,
      headlineLarge: AppTextStyles.question, // 23/800
      headlineMedium: AppTextStyles.question,
      headlineSmall: AppTextStyles.screenTitle, // 20/800
      titleLarge: AppTextStyles.screenTitle,
      titleMedium: AppTextStyles.sectionTitle, // 16/800
      titleSmall: AppTextStyles.rowTitle, // 14/700
      bodyLarge: AppTextStyles.fieldValue, // 15/400
      bodyMedium: AppTextStyles.body, // 14/400
      bodySmall: AppTextStyles.cardBody, // 13.5/400
      labelLarge: AppTextStyles.buttonLabel, // 16/700
      labelMedium: AppTextStyles.label, // 12/600
      labelSmall: AppTextStyles.navLabel, // 10/700
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      // Everything not given an explicit family lands on Inter, so a widget
      // that forgets to reach for the ramp still renders in the design's face
      // rather than falling back to the system font.
      fontFamily: 'Inter',
      scaffoldBackgroundColor: AppColors.surface,
      textTheme: textTheme.apply(
        bodyColor: AppColors.ink,
        displayColor: AppColors.ink,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.surface,
        foregroundColor: AppColors.ink,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: AppTextStyles.screenTitle.copyWith(color: AppColors.ink),
        systemOverlayStyle: SystemUiOverlayStyle.dark,
      ),
      cardTheme: CardThemeData(
        color: AppColors.surfaceCard,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
          side: const BorderSide(color: AppColors.outlineFaint),
        ),
        margin: EdgeInsets.zero,
      ),
      // `button/primary` is navy, not the accent — see AppColors.primary.
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.ctaPrimary,
          foregroundColor: AppColors.onBrand,
          minimumSize: const Size.fromHeight(AppSpacing.touchPrimary),
          textStyle: textTheme.labelLarge,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppSpacing.radiusButton),
          ),
        ),
      ),
      // `button/secondary`: 52 tall, hairline border, muted regular label — a
      // quieter thing than the filled CTA rather than the same shape unfilled.
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.inkMuted,
          minimumSize: const Size.fromHeight(AppSpacing.control),
          textStyle: textTheme.bodyMedium,
          side: const BorderSide(
              color: AppColors.outlineFaint, width: AppSpacing.strokeField),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppSpacing.radiusField),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.inkMuted,
          minimumSize: const Size(AppSpacing.touchMin, AppSpacing.touchMin),
          textStyle: textTheme.bodyMedium,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.surfaceCard,
        contentPadding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.m, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusField),
          borderSide: const BorderSide(
              color: AppColors.outline, width: AppSpacing.strokeField),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusField),
          borderSide: const BorderSide(
              color: AppColors.outline, width: AppSpacing.strokeField),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusField),
          borderSide: const BorderSide(
              color: AppColors.primary, width: AppSpacing.strokeSelected),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: AppColors.surfaceCard,
        indicatorColor: AppColors.primaryContainer,
        // The design's `shell/bottom-nav` is 68 tall.
        height: 68,
        labelTextStyle: WidgetStatePropertyAll(textTheme.labelSmall),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        contentTextStyle:
            textTheme.bodyMedium?.copyWith(color: AppColors.onBrand),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusField),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: AppColors.outlineFaint,
        thickness: AppSpacing.strokeHairline,
      ),
    );
  }
}
