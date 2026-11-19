import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';

/// Values the app can offer for a field, one tap each (FR-M-014: MOB-11's core
/// problem from the community's top prioritized need, MOB-12's root causes from
/// its problem tree).
///
/// An offer, not a status — so no status colour (M-UI-005). It reads as the
/// ordinary secondary-tappable the rest of the app uses: card fill, faint
/// outline, muted ink, and a leading "+" that says this is something to take
/// rather than something that already happened.
///
/// The chips **target** ≥48 dp even though the design draws the pill at 32, and
/// they wrap rather than scroll, because a suggestion half off the edge of a
/// 5-inch screen is one nobody takes; a long cause simply takes two lines.
class SuggestionChips extends StatelessWidget {
  const SuggestionChips({
    super.key,
    required this.title,
    required this.labels,
    required this.onPicked,
  });

  /// Says where these came from — "From this community's problem tree", not
  /// "Suggestions". A worker deciding whether to accept one needs to know who
  /// is offering it.
  final String title;

  final List<String> labels;

  final void Function(int index) onPicked;

  @override
  Widget build(BuildContext context) {
    if (labels.isEmpty) return const SizedBox.shrink();

    // `explicitChildNodes`, and it is load-bearing rather than tidy. With
    // several chips the strip reports one node per chip; with ONE left, the
    // framework merged the title and that chip into a single node whose label
    // read "From this community's problem tree / Rumours after the last round".
    // A tap in the upper half then lands on the heading and does nothing — the
    // last cause silently could not be taken, and on device that looked exactly
    // like a broken write. TalkBack would have announced the same thing as one
    // button. Found by dumping the screen after each tap, not by reading code.
    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Row(
              children: [
                const Icon(Icons.lightbulb_outline_rounded,
                    size: 18, color: AppColors.inkMuted),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(
                    title,
                    style: AppTextStyles.labelStrong
                        .copyWith(color: AppColors.inkMuted),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          Wrap(
            spacing: AppSpacing.s,
            runSpacing: AppSpacing.s,
            children: [
              for (var i = 0; i < labels.length; i++)
                _Chip(label: labels[i], onTap: () => onPicked(i)),
            ],
          ),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          // The design draws this pill 32 dp tall, which is below M-SYS-041's
          // 48 dp floor and would fail `androidTapTargetGuideline`. So the
          // *pill* is 32 and the *target* is 48: the extra height is transparent
          // padding around it. The chip looks as drawn and is still hittable by
          // a thumb, which is the point of the floor — it was never a statement
          // about how big the ink should be.
          child: Container(
            constraints:
                const BoxConstraints(minHeight: AppSpacing.touchMin),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.tightGap),
            child: Container(
              height: AppSpacing.chip,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.keypadGap),
              decoration: BoxDecoration(
                color: AppColors.surfaceCard,
                borderRadius: BorderRadius.circular(AppSpacing.radiusChip),
                border: Border.all(
                  color: AppColors.outlineFaint,
                  width: AppSpacing.strokeSelected,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // A "+" because this is an offer to accept, not a state.
                  // The design pairs it with a tick once taken — shape, so the
                  // difference survives colour-blindness and glare.
                  const Icon(Icons.add_rounded,
                      size: 13, color: AppColors.inkMuted),
                  const SizedBox(width: AppSpacing.chipGap - 1),
                  // Constrained, not ellipsized: the whole offer has to be
                  // readable before it is accepted.
                  Flexible(
                    child: Text(
                      label,
                      style: AppTextStyles.labelBold
                          .copyWith(color: AppColors.inkMuted),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
