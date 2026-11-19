import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../l10n/gen/app_localizations.dart';

/// What the app shows while it works out where the worker should be.
///
/// This is not decoration. It is the screen a field worker looks at while an
/// encrypted database opens on a 2 GB handset — 2.2 s on a release build, four
/// times that on debug (M-NFR-002) — so it is designed for that wait rather than
/// for a screenshot.
///
/// **The background never changes, so nothing flashes.** Android's splash and this
/// screen sit on the same `brand_navy`, byte for byte — the platform draws the
/// mark, then Flutter's first frame resolves it into the full lockup on an
/// unchanged field. That handoff is the whole reason to build a splash rather than
/// let the framework show white: on a 2 GB handset the default pale blink is not a
/// blink, it is a second of white in someone's eyes at noon.
///
/// The platform will only take a square icon, which is why the two are not the same
/// artwork. A wide signature squeezed into Android's 288 dp icon slot would be
/// unreadable, so the mark stands in for it and the lockup arrives when Flutter can
/// draw properly.
///
/// **The tagline in the lockup is deliberately left as artwork, and deliberately
/// not repeated as text.** At the ~300 dp a phone gives it, "MOBILIZE · MONITOR ·
/// REPORT" is texture rather than words — but it is *part of the signature*, and a
/// logo is not translated. What has to be legible is the name, and at this size the
/// name is large and clear. Setting the tagline again underneath would be the same
/// words twice, once unreadable. Instead it becomes the screen-reader description,
/// so the one audience that cannot see the artwork gets it in their own language.
///
/// **The three dots are the loading indicator**, not a spinner beside one. They echo
/// the three dots inside the mark and run left to right — the reading order of the
/// three words in the lockup above them, which are the app's own three components:
/// Mobilize, Monitor, Report. They are white rather than the brand's navy/teal/green
/// because two of those three have almost no contrast on a navy field. The story is
/// worth telling, but not at the cost of the one thing this screen must be, which is
/// visible in direct sunlight.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  /// Widest the lockup is allowed to get. Beyond this it starts to feel like a
  /// billboard on a 6-inch screen; below it the name stops carrying.
  static const lockupMaxWidth = 300.0;

  /// How long the app is allowed to look silent before it says something.
  ///
  /// Below this a message is noise — the screen is already gone. Above it the
  /// worker is entitled to know the app is doing something rather than stuck,
  /// which on a handset that has been force-stopped by an OEM task killer is a
  /// real question and not a rhetorical one.
  static const speakUpAfter = Duration(milliseconds: 2500);

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _dots = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();

  bool _speakUp = false;
  Timer? _speakUpTimer;

  @override
  void initState() {
    super.initState();
    // A held Timer rather than a bare `Future.delayed`: this screen is replaced the
    // moment the session stage resolves, which is usually *before* the delay ends,
    // and an uncancelled timer outlives the widget that wanted it. A `mounted`
    // guard stops the crash but leaves the timer running — and in a widget test it
    // leaves the fake clock dirty, which fails the test for a reason that has
    // nothing to do with what the test was asking.
    _speakUpTimer = Timer(SplashScreen.speakUpAfter, () {
      if (mounted) setState(() => _speakUp = true);
    });
  }

  @override
  void dispose() {
    _speakUpTimer?.cancel();
    _dots.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // Honour the platform's reduced-motion setting. A looping animation is the
    // one thing on this screen somebody may have switched off system-wide, and
    // ignoring that is how an accessibility setting becomes decorative.
    final animate = !MediaQuery.disableAnimationsOf(context);

    return Scaffold(
      backgroundColor: AppColors.brandNavy,
      body: Semantics(
        // One announcement for the whole screen. Without it TalkBack reads an
        // image with no label and three anonymous circles.
        label: '${l10n.appTitle}. ${l10n.splashTagline}',
        excludeSemantics: true,
        child: Stack(
          children: [
            // The signature, centred. Constrained rather than sized so a
            // narrow handset shrinks it instead of clipping it.
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                      maxWidth: SplashScreen.lockupMaxWidth),
                  child: Image.asset(
                    'assets/brand/commr_lockup_white.png',
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: AppSpacing.xl * 2,
              child: _ProgressDots(controller: _dots, animate: animate),
            ),
            if (_speakUp)
              Positioned(
                left: AppSpacing.xl,
                right: AppSpacing.xl,
                bottom: AppSpacing.xl,
                child: Text(
                  // Plain language, and never about connectivity (M-UI-006):
                  // nothing here is waiting on a network.
                  l10n.splashPreparing,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Colors.white.withValues(alpha: 0.62),
                      ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Three dots advancing left to right — Mobilize, Monitor, Report.
class _ProgressDots extends StatelessWidget {
  const _ProgressDots({required this.controller, required this.animate});

  final AnimationController controller;
  final bool animate;

  static const _diameter = 10.0;
  static const _gap = AppSpacing.m;

  @override
  Widget build(BuildContext context) {
    if (!animate) {
      // Still, evenly lit: the screen still reads as "three things", and nothing
      // moves for somebody who asked for nothing to move.
      return _row([0.55, 0.55, 0.55]);
    }
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final t = controller.value;
        return _row([for (var i = 0; i < 3; i++) _opacityFor(i, t)]);
      },
    );
  }

  Widget _row(List<double> opacities) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < opacities.length; i++) ...[
            if (i > 0) const SizedBox(width: _gap),
            Container(
              key: ValueKey('splash-dot-$i'),
              width: _diameter,
              height: _diameter,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: opacities[i]),
                shape: BoxShape.circle,
              ),
            ),
          ],
        ],
      );

  /// A soft wave rather than three blinking lights: each dot peaks a third of a
  /// cycle after the one before it, and never goes fully dark, so the row always
  /// reads as three dots and not as one dot moving.
  double _opacityFor(int index, double t) {
    final phase = (t - index / 3) % 1.0;
    // A raised cosine over the first half of the phase, flat after — a peak that
    // arrives and decays, instead of a sine that spends half its life dim.
    final lit = phase < 0.5 ? (1 - (phase * 4 - 1).abs()).clamp(0.0, 1.0) : 0.0;
    return 0.28 + 0.72 * lit;
  }
}
