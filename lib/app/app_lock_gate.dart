import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';

import '../core/security/app_lock_cubit.dart';
import '../core/sync/sync_engine.dart';
import '../features/lock/lock_screen.dart';

/// Sits above the router (MaterialApp.builder): feeds pointer activity and
/// app-lifecycle transitions to [AppLockCubit] and swaps in [LockScreen]
/// while locked. Capture state underneath is untouched — unlocking resumes
/// exactly where the worker was (M-SYS-021).
class AppLockGate extends StatefulWidget {
  const AppLockGate({super.key, required this.child});

  final Widget child;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    // Arm the foreground triggers for the launch itself.
    //
    // **Flutter delivers no `resumed` event on a cold start** — the app is
    // already resumed when the first frame builds, so a lifecycle observer
    // alone never hears about the most important foreground moment there is.
    // Without this, a freshly launched app has no connectivity subscription
    // (`NetworkService.resume`), no reconnect listener, and no app-open sync:
    // `onAppForegrounded` is simply never called.
    //
    // Found on-device 2026-07-27, and it is the failure mode the field would
    // have hit hardest: a worker opens the app with no signal (the normal
    // case), captures all day, walks into coverage — and nothing syncs, because
    // the app never left the foreground to come back to it. The badge just goes
    // on saying "n waiting to send". Backgrounding the app once fixed it
    // instantly, which is what made the cause obvious and is not something a
    // worker should have to know.
    //
    // Post-frame rather than inline so the first frame is not held up by a
    // reachability probe.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) GetIt.instance<SyncEngine>().onAppForegrounded();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final cubit = context.read<AppLockCubit>();
    // The same two transitions drive the sync engine's foreground triggers
    // (BUILD_PLAN 5.4): coming back on screen is the commonest moment a
    // worker has walked into signal since they last looked.
    final sync = GetIt.instance<SyncEngine>();
    switch (state) {
      case AppLifecycleState.paused || AppLifecycleState.hidden:
        cubit.appBackgrounded();
        sync.onAppBackgrounded();
      case AppLifecycleState.resumed:
        cubit.appResumed();
        sync.onAppForegrounded();
      case _:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final locked =
        context.select((AppLockCubit c) => c.state.enabled && c.state.locked);

    if (locked) {
      // This gate sits in MaterialApp.builder — ABOVE the Navigator — so
      // the lock screen's subtree has no Overlay of its own. Tooltips
      // (PinPad backspace), text magnifiers, etc. require one: without
      // this wrapper they throw "No Overlay widget found".
      return Overlay(
        initialEntries: [
          OverlayEntry(builder: (_) => const LockScreen()),
        ],
      );
    }

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => context.read<AppLockCubit>().touch(),
      child: widget.child,
    );
  }
}
