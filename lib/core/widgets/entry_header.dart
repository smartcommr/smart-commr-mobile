import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';

/// The hero block at the top of a provisioning screen: icon, title, one line
/// of explanation.
///
/// The design's "01 Entry" page draws all seven of its screens this way, and
/// they were four near-identical copies in Dart. Worth one widget: these are
/// the screens a worker sees exactly once, on a handset someone else set up,
/// usually while being talked through it — the last place an inconsistency
/// should appear.
///
/// The icon sits on a tinted plate rather than floating as a large bare glyph.
/// A 56 dp coloured icon on white reads as decoration; the same icon at 24 on a
/// plate reads as an object, and matches every other icon in the app.
class EntryHeader extends StatelessWidget {
  const EntryHeader({
    super.key,
    required this.icon,
    required this.title,
    this.body,
    this.tone,
  });

  final IconData icon;
  final String title;
  final String? body;

  /// Overrides the plate colour. For a screen whose news is not neutral — a
  /// wiped device, an expired session.
  final (Color fg, Color bg)? tone;

  @override
  Widget build(BuildContext context) {
    final (fg, bg) =
        tone ?? (AppColors.ctaPrimary, AppColors.primaryContainer);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(AppSpacing.radiusCardLarge),
            ),
            child: Icon(icon, size: 26, color: fg),
          ),
        ),
        const SizedBox(height: AppSpacing.pinGap),
        Text(
          title,
          style: AppTextStyles.screenTitle,
          textAlign: TextAlign.center,
        ),
        if (body != null) ...[
          const SizedBox(height: AppSpacing.chipGap),
          Text(
            body!,
            style: AppTextStyles.subtitle.copyWith(color: AppColors.inkMuted),
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }
}
