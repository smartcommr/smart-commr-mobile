import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_text_styles.dart';

/// The trailing badge on a list of numbered steps: the **number** while a step
/// is unfinished, a filled tick once it is done.
///
/// Not a chevron. The number tells a worker how many steps there are and which
/// one they are looking at; a chevron said only "this opens", which every row on
/// such a screen does. The number→tick swap is a change of *shape*, so
/// completion survives colour-blindness and glare (M-SYS-041).
///
/// Extracted from `SectionHubScreen` so the supervision report can use the same
/// badge rather than a near-copy. Two hand-made versions of one affordance is
/// how the hub and the tools that imitate it drift apart, and this app has
/// already paid for that once — the hub shipped with a chevron because nobody
/// had opened the frame that specified this.
class StepBadge extends StatelessWidget {
  const StepBadge({super.key, required this.index, this.done = false});

  /// 1-based: it is read aloud as "step 3 of 7", never used as an offset.
  final int index;
  final bool done;

  @override
  Widget build(BuildContext context) {
    // Deliberately NOT the design's approved green (#2F7D4F). Green means
    // "approved by a reviewer" everywhere in this app, and a finished step is
    // finished *on this handset* — the record it belongs to is still a draft in
    // the worker's hand. A green tick here would be the app's loudest place to
    // claim something had been reviewed. `noticeSettled` exists for exactly
    // this, and `status_palette_test` enforces it.
    return Container(
      width: 24,
      height: 24,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: done ? AppColors.noticeSettled : AppColors.surfaceDim,
        shape: BoxShape.circle,
      ),
      child: done
          ? const Icon(Icons.check_rounded, size: 14, color: AppColors.onBrand)
          : Text(
              '$index',
              style:
                  AppTextStyles.labelBold.copyWith(color: AppColors.inkMuted),
            ),
    );
  }
}
