import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';

/// Shows a failure as a floating message that goes away on its own.
///
/// Errors in this app used to be written into whatever space the screen had
/// spare, and on the sign-in screen that space was a hand-typed 32-pixel box —
/// so "The connection is too slow" fitted and a two-line message was cut in
/// half, with nothing to say it had been. A worker cannot act on a sentence
/// they can only see the top of.
///
/// A snack bar has no such limit: it sizes to its text, so the whole message
/// arrives however long it is.
///
/// **It is deliberately a duplicate, not a replacement.** Anything auto-dismissed
/// can be missed — the worker may be looking at the keyboard, or away. So this
/// carries the message to someone who is looking, while the screen keeps its own
/// copy for someone who looks up late. Never make a snack bar the only place a
/// failure is stated.
///
/// [seconds] is longer than Material's default 4: these are plain-language
/// sentences meant to be read, sometimes in a second language, often outdoors.
/// Swipe dismisses it early, and a new one replaces the old rather than queueing
/// behind it — a worker retrying sign-in three times should see the third
/// answer, not wait out the first two.
void showErrorSnack(
  BuildContext context,
  String message, {
  int seconds = 8,
}) {
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        duration: Duration(seconds: seconds),
        backgroundColor: AppColors.statusAttention,
        content: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.error_outline_rounded,
                size: 20, color: Colors.white),
            const SizedBox(width: AppSpacing.s),
            // No maxLines: the point of this is that nothing is cut off.
            Expanded(child: Text(message)),
          ],
        ),
      ),
    );
}
