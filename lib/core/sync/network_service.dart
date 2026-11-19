import 'dart:async';

import '../network/api_client.dart';
import '../services/connectivity_service.dart';

/// Is the server actually reachable right now? (BUILD_PLAN 5.1)
///
/// `connectivity_plus` answers a different, weaker question: does this handset
/// have *a* network interface up. In the field that is routinely a lie — a
/// hotel captive portal, a SIM with no data left, an Airtel cell that
/// associates but never routes. So a radio signal only ever *invites* a
/// probe; the probe is what decides.
///
/// Two rules keep this cheap on a Tecno with a 2 000 mAh battery:
///  * results are cached for [ttl] — a sync run that asks three times pays
///    for one round trip;
///  * the connectivity subscription is dropped while the app is backgrounded
///    ([pause]/[resume]). Radio events fire constantly on the move, and
///    waking the app to observe them is exactly the battery drain M-NFR-004
///    budgets against.
///
/// This class never gates capture. Nothing in the app asks it for permission
/// to save; only the sync engine asks it whether now is a good moment.
///
/// What a reachability question answered, in enough detail to diagnose it later.
///
/// The bare bool was not enough: on 2026-08-10 a handset spent hours logging
/// `sync_skipped_offline` with nothing beside it, and working out whether the
/// plugin had said "none" or simply never answered took the *server's* logs to
/// settle. [hasInterface], [probed] and [ms] are what that afternoon cost.
class Reachability {
  const Reachability({
    required this.hasInterface,
    required this.probed,
    required this.ms,
    this.deferredToPush = false,
  });

  /// What `connectivity_plus` claimed — a hint about the radio, nothing more.
  final bool hasInterface;

  /// The probe's verdict, or **null when it was never attempted**. The
  /// difference matters: "the server did not answer" and "we never asked" are
  /// different faults with different fixes.
  final bool? probed;

  /// The probe was deliberately not run because there is work queued and the
  /// push itself is the better test. See [NetworkService.check].
  final bool deferredToPush;

  /// How long the whole question took. A value near [interfaceTimeout] means
  /// the platform channel hung rather than answered.
  final int ms;

  bool get reachable => deferredToPush || (probed ?? false);

  /// For the diagnostics log — a code, never free text.
  String get probeCode => switch (this) {
        _ when deferredToPush => 'deferred',
        _ => switch (probed) {
            null => 'skipped',
            true => 'answered',
            false => 'silent',
          },
      };
}

class NetworkService {
  NetworkService(
    this._connectivity,
    this._api, {
    this.ttl = const Duration(seconds: 20),
    this.interfaceTimeout = const Duration(seconds: 5),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final ConnectivityService _connectivity;
  final ApiClient _api;

  /// How long a probe result is trusted before another round trip is spent.
  final Duration ttl;

  /// Ceiling on the `connectivity_plus` platform call. Generous — the answer
  /// is local and normally instant — but finite, which is the point.
  final Duration interfaceTimeout;
  final DateTime Function() _now;

  Reachability? _cached;
  DateTime? _cachedAt;

  StreamSubscription<bool>? _radio;
  final _reconnects = StreamController<void>.broadcast();

  /// Fires when the handset goes from "no route" to a server that answers.
  /// One of the four foreground sync triggers (BUILD_PLAN 5.4).
  Stream<void> get reconnects => _reconnects.stream;

  /// True when the configured instance answered a probe. [force] skips the
  /// cache — use it when the user pressed something, so "try again" tries.
  /// [hasWork] says the outbox is not empty; see [check].
  Future<bool> isReachable({bool force = false, bool hasWork = false}) async =>
      (await check(force: force, hasWork: hasWork)).reachable;

  /// The same question, with its working shown — see [Reachability].
  Future<Reachability> check({bool force = false, bool hasWork = false}) async {
    final startedAt = _now();

    // With work queued, DO NOT ASK — send.
    //
    // A probe is a 4-second guess at a question the push is about to answer
    // properly. The push has real timeouts (20 s connect, 40 s receive) and
    // classifies its own failures — transport, certificate, session, server —
    // where the probe collapses all of them into "offline". Anything that makes
    // that one guess wrong therefore strands a capture: a server slow to wake
    // (`commr.neoaltus.com` takes 15–25 s cold, measured 2026-08-13), a plugin
    // misreporting the radio, a moment of packet loss. Reported from the field
    // 2026-08-15 as "it says no signal, and I have to close and reopen the app
    // before it sends" — because until this, nothing retried.
    //
    // Saving the round trip was always the point of this class, and it still is
    // — for an EMPTY outbox, below, where a wrong answer costs nothing. When
    // there is something to send, the cheapest correct thing is to send it.
    if (hasWork) {
      final result = Reachability(
        hasInterface: true,
        probed: null,
        deferredToPush: true,
        ms: _now().difference(startedAt).inMilliseconds,
      );
      // Deliberately not cached: it is not a measurement of anything, and
      // storing it would let "we didn't ask" masquerade as "we know".
      return result;
    }

    // Only a negative is worth re-testing early; a cached positive with an empty
    // outbox has nothing riding on it.
    final cachedAt = _cachedAt;
    if (!force &&
        _cached != null &&
        cachedAt != null &&
        _now().difference(cachedAt) < ttl) {
      return _cached!;
    }

    // No interface at all: skip the round trip, but still cache the answer so
    // a drain loop does not re-ask the platform channel per batch.
    //
    // **Bounded, because this is a platform channel.** `connectivity_plus`
    // answers over the Android binder, and a channel that never replies leaves
    // this `await` outstanding forever — there is no built-in timeout. That is
    // not hypothetical: it is the shape of the hang seen on-device 2026-07-27,
    // where `sync_run_started` appeared with no `sync_run_finished`, no
    // `sync_skipped_offline` and no `sync_run_failed` after it.
    //
    // The blast radius is what makes it worth a timeout rather than a comment.
    // `_run()` awaits this before anything else, so a hang here means the run
    // never completes; runs coalesce on `_inFlight`, which is cleared in
    // `whenComplete`; so **one hung question disables sync for the rest of the
    // process** and every later trigger silently joins the dead run. The engine
    // already treats a connectivity plugin that *throws* as "offline" (see
    // `DefaultSyncEngine._run`); one that simply never answers has to be
    // treated the same way, and only a timeout can do that.
    final hasInterface = await _connectivity
        .isOnline()
        .timeout(interfaceTimeout, onTimeout: () => false);

    // A hint, never a veto.
    //
    // The comment above explains why the plugin answers a weaker question. This
    // is what happens when it answers the weaker question *wrongly*: on
    // 2026-08-10 an Infinix X6837 reported no interface while its WiFi was
    // VALIDATED as the default network, DNS resolved, ICMP ran at 170 ms and
    // TCP/443 to the instance connected. Every run logged `sync_skipped_offline`
    // and no socket was opened, so a worker's community mapping sat in the
    // outbox for hours on a phone that could reach the server the whole time.
    //
    // A wrong "no interface" used to cost at most a probe; with work queued it
    // now costs nothing at all, because we no longer ask (see the top of this
    // method). What is left here is the empty-outbox path, where believing the
    // plugin loses nothing and saves the radio.
    final probed = hasInterface ? await _api.probe() : null;

    final result = Reachability(
      hasInterface: hasInterface,
      probed: probed,
      ms: _now().difference(startedAt).inMilliseconds,
    );
    _cached = result;
    _cachedAt = _now();
    return result;
  }

  /// Invalidates the cache — called when a request fails in a way that proves
  /// the network moved under us, so the next question re-probes.
  void invalidate() {
    _cached = null;
    _cachedAt = null;
  }

  /// Starts watching the radio (app foregrounded).
  void resume() {
    if (_radio != null) return;
    _radio = _connectivity.onlineChanges.listen((hasInterface) async {
      invalidate();
      // The cached verdict is not the only thing the radio invalidates. Dart's
      // HttpClient keeps connections alive, and every socket in that pool is
      // bound to the interface it was opened on — so a move from mobile to
      // WiFi leaves a pool of sockets that resolve, connect instantly, and
      // fail. Dropping them here is cheaper than discovering it one failed
      // push at a time. See `ApiClient.resetConnections`.
      _api.resetConnections();
      if (!hasInterface) return;
      // An interface came up — confirm before telling anyone we reconnected,
      // or every captive portal triggers a doomed sync run.
      if (await isReachable(force: true) && !_reconnects.isClosed) {
        _reconnects.add(null);
      }
    });
  }

  /// Stops watching the radio (app backgrounded). The cache is dropped too:
  /// whatever was true when the screen went off is not evidence now.
  void pause() {
    _radio?.cancel();
    _radio = null;
    invalidate();
  }

  Future<void> dispose() async {
    pause();
    await _reconnects.close();
  }
}
