/// Sync contract (SAD §7.1, M-DATA-001..003, FR-M-020).
///
/// The single most important architectural rule of this app:
/// **only the sync engine ever touches the network.** No capture flow, no
/// bloc, no repository issues an HTTP request. The UI reads local, writes
/// local; this engine reconciles in the background.
///
/// Protocol summary:
///  - PUSH: drain outbox in batches ≤ 200 ordered by device seq.
///    Idempotency-Key = device_id + batch_no. The server caches the full
///    per-record response for 7 days and returns it byte-for-byte on
///    retransmit — retries are structurally incapable of duplicating
///    (P-QA-2). Per-record results map server_id and drive the local state
///    machine; rejections become needsAttention with plain-language reasons.
///  - PULL: three cursored delta streams — schemas, reference, inbox
///    (review outcomes, wipe instructions). Cursors advance atomically with
///    applied data.
///  - RETRY: exponential backoff with jitter; same batch, same key.
///  - TRIGGERS: connectivity gained · schedule tick (WorkManager) ·
///    app foreground · capture submit · manual pull-to-sync.
library;

import 'dart:async';

import '../db/app_database.dart';
import '../diagnostics/diag_log.dart';
import '../media/attendance_sheet_uploader.dart';
import '../media/media_budget.dart';
import '../media/upload_preference.dart';
import 'backoff.dart';
import 'network_service.dart';
import 'pull_service.dart';
import 'push_service.dart';
import 'sent_record_purger.dart';
import 'sync_keys.dart';
import 'wipe_service.dart';

/// A snapshot of what the engine is doing, for the banner (M-UI-006).
class SyncRunState {
  const SyncRunState({
    this.running = false,
    this.lastOutcome,
    this.pushed = 0,
    this.pulled = 0,
    this.needsAttentionFromRun = 0,
    this.serverSilent = false,
  });

  final bool running;
  final SyncOutcome? lastOutcome;
  final int pushed;
  final int pulled;
  final int needsAttentionFromRun;

  /// The run got as far as trying and the transport refused, rather than the
  /// device having no route at all.
  ///
  /// Both used to read "No signal — will send later" on a phone with four bars,
  /// which sends a worker to walk uphill looking for a mast when the fault is at
  /// the other end. Only meaningful alongside [SyncOutcome.offline].
  final bool serverSilent;
}

/// How a run ended — the only vocabulary the UI needs. Deliberately coarse:
/// a worker does not care which of nine transport failures occurred, only
/// whether their work has left the device and whether they must do anything.
enum SyncOutcome {
  /// Everything queued left the device and the streams are current.
  upToDate,

  /// Real work happened and the queue is not yet empty (a run budget was
  /// spent, or more arrived while pushing).
  moreToDo,

  /// No route to the server. The normal state of a field device, not an error.
  offline,

  /// The session needs attention before sync can continue. Capture is
  /// unaffected (AC-M-SYS-004-A).
  signInNeeded,

  /// The server answered with a problem. Retry is already scheduled.
  serverProblem,

  /// The server refused one or more records outright, and they are now waiting
  /// for the worker in **Needs a fix** rather than in the queue.
  ///
  /// Distinct from [serverProblem], which promises a retry. This one has none to
  /// promise: the records were taken off the outbox when they were surfaced, so
  /// the only thing that will move them now is a person.
  recordsRefused,

  /// TLS refused the instance: its certificate could not be verified, or a
  /// configured pin no longer matches. Distinct from [offline] because nothing
  /// about waiting, walking uphill or finding signal will fix it — somebody has
  /// to reissue a certificate. Reported as "no signal" until 2026-08-10, which
  /// told a worker to keep walking about a fault only their supervisor could
  /// clear.
  certificateProblem,

  /// The server ordered this device wiped and the wipe has been carried out.
  wiped,
}

/// High-level engine handle the app interacts with.
abstract interface class SyncEngine {
  /// Manual pull-to-sync entry point; safe to call anytime, coalesces runs.
  Future<void> syncNow();

  /// Asks for the form documents and reference data again from scratch, then
  /// runs (`PullService.forgetRefreshableCursors`). For a server whose data
  /// changed in a way the delta cursor cannot see; the inbox stream is
  /// deliberately untouched, because it carries the wipe instruction.
  ///
  /// Pushes first like any other run, so a worker's queued captures are never
  /// held up by a refresh they asked for.
  Future<void> refetchReferenceData();

  /// Registers the WorkManager periodic task (connectivity + charge aware,
  /// battery budget M-NFR-004).
  Future<void> scheduleBackground();

  /// The app is on screen: watch for reconnects and sync opportunistically.
  void onAppForegrounded();

  /// The app went away: stop watching the radio. Any run in flight finishes.
  void onAppBackgrounded();

  /// Emits after every run, so the banner and My Work refresh themselves.
  Stream<SyncRunState> get runs;

  /// The engine's current view, for a listener that just subscribed.
  SyncRunState get state;
}

/// The real engine (BUILD_PLAN 5.2–5.4, 5.7).
///
/// Push before pull, always. A worker's own captures leaving the device is
/// what the app is for; review outcomes and reference updates are a courtesy
/// on top. If a flaky connection gives us one round trip, it should carry
/// their work out, not somebody's option-list edit in.
///
/// Runs coalesce rather than queue: a second `syncNow` while one is in flight
/// joins the run in progress. Four triggers plus a background task means
/// concurrent calls are routine, and two drains racing over one outbox is how
/// a batch number gets reused.
class DefaultSyncEngine implements SyncEngine {
  DefaultSyncEngine({
    required PushService push,
    required PullService pull,
    AttendanceSheetUploader? sheets,
    MediaBudget? budget,
    SentRecordPurger? sentRecords,
    UploadPreference? uploads,
    required NetworkService network,
    required AppDatabase db,
    required DiagLog diag,
    WipeService? wipe,
    Future<void> Function()? registerBackgroundTask,
    void Function()? onWiped,

    /// Spacing of the engine's own retry while work is queued. Injectable so a
    /// test does not wait five seconds to prove a ladder.
    Backoff retryBackoff = const Backoff(
      first: Duration(seconds: 5),
      factor: 3,
      ceiling: Duration(minutes: 10),
    ),
  })  : _retryBackoff = retryBackoff,
        _push = push,
        _pull = pull,
        _sheets = sheets,
        _budget = budget,
        _sentRecords = sentRecords,
        _uploads = uploads,
        _network = network,
        _db = db,
        _diag = diag,
        _wipe = wipe,
        _registerBackgroundTask = registerBackgroundTask,
        _onWiped = onWiped;

  final Backoff _retryBackoff;
  final PushService _push;
  final PullService _pull;

  /// Optional so a widget test need not wire a camera or an object store — the
  /// same seam as `locationService` and `syncEngine` in DI.
  final AttendanceSheetUploader? _sheets;

  /// Optional for the same reason [_sheets] is: a widget test wires neither, and
  /// a run without it simply does not prune.
  final MediaBudget? _budget;

  /// Optional like [_budget]: clears finished sent records past the retention
  /// setting (mobile Phase 28). A run without it keeps everything.
  final SentRecordPurger? _sentRecords;

  /// Optional like the two above. A run without it uploads unconditionally,
  /// which is the correct default: the preference restricts, it never enables.
  final UploadPreference? _uploads;
  final NetworkService _network;
  final AppDatabase _db;
  final DiagLog _diag;
  final WipeService? _wipe;
  final Future<void> Function()? _registerBackgroundTask;

  /// Fired once the wipe has been carried out, so the app can show the notice
  /// instead of continuing to run over an empty database.
  final void Function()? _onWiped;

  final _runs = StreamController<SyncRunState>.broadcast();
  Future<void>? _inFlight;
  SyncRunState _state = const SyncRunState();
  StreamSubscription<void>? _reconnects;

  /// A trigger arrived while a run was already going, so run once more when it
  /// finishes. See [syncNow] for why joining is not enough.
  bool _again = false;

  /// The self-retry, and how far up the ladder it has climbed. Foreground only;
  /// see [_scheduleRetry].
  Timer? _retry;
  int _retryStep = 0;

  @override
  Stream<SyncRunState> get runs => _runs.stream;

  @override
  SyncRunState get state => _state;

  /// Foreground trigger, and the moment the reconnect trigger is armed
  /// (BUILD_PLAN 5.4). Both of the app's own triggers live here so there is
  /// one place to reason about "when does the engine wake up".
  @override
  void onAppForegrounded() {
    _network.resume();
    _reconnects ??= _network.reconnects.listen((_) async {
      // A radio event is new evidence: start the ladder again rather than
      // making a worker who just walked into coverage wait out a ten-minute
      // step earned while they were in a dead spot.
      _retryStep = 0;
      // The media rows keep a ladder of their own, and until now this reset did
      // not reach it — so a handset back on a network could sit there, online,
      // with a sheet deferred up to half an hour by a failure from the dead
      // spot. Exhausted rows are deliberately left exhausted: a radio event is
      // not new evidence about a sheet the *server* refused, and only the
      // worker's "Send again" says that.
      try {
        await _sheets?.clearDeferrals();
      } catch (e) {
        // Never at the cost of the sync itself — the run below is the point.
        await _diag.warn(DiagEvent.mediaSheetFailed, {'stage': 'reconnect'});
      }
      // Fire-and-forget, as it was before this listener became async: `syncNow`
      // coalesces its own runs, and awaiting it here would hold the reconnect
      // subscription open for the length of a sync.
      unawaited(syncNow());
    });
    _retryStep = 0;
    syncNow();
  }

  @override
  void onAppBackgrounded() {
    _reconnects?.cancel();
    _reconnects = null;
    // The ladder is a foreground affordance. Left armed it would wake the
    // process behind the worker's back, duplicating the hourly WorkManager task
    // and spending the battery M-NFR-004 budgets — for a screen nobody is
    // looking at.
    _cancelRetry();
    _network.pause();
  }

  void _cancelRetry() {
    _retry?.cancel();
    _retry = null;
  }

  /// Try again, without being asked, while there is still something to send.
  ///
  /// **This is the fix for the field report of 2026-08-15**: a run that ended
  /// "offline" used to schedule nothing at all, so a single wrong answer — a
  /// server slow to wake, a plugin misreporting the radio, one lost packet —
  /// left the capture in the outbox until the worker force-closed the app and
  /// reopened it. That is what "I have to close the app and reopen it before it
  /// sends" was: reopening was the only trigger left.
  ///
  /// Only while work is queued, and only for outcomes that waiting can actually
  /// fix. `signInNeeded` needs a person (`/reauth`), and `wiped` must never be
  /// repeated.
  void _scheduleRetry(SyncOutcome outcome, int queueDepth, int mediaDue) {
    _cancelRetry();
    // `== 0`, not `<= 0`. A queue that could not be measured
    // ([depthUnknown]) has to earn a retry, not be silently written off as
    // empty — that is how a capture ends up waiting for the next app launch.
    //
    // **And the photographs count.** Until 2026-09-23 this read the outbox
    // alone, so a handset whose last form had been accepted but whose sheet had
    // not scheduled nothing at all: the only thing that could move that
    // photograph was a person pressing Send now, which landed straight back on
    // the offline gate above. "They send on their own when there is a
    // connection" was, for that device, simply not true.
    if (!_anyWork(queueDepth, mediaDue)) return;
    final worthRetrying = switch (outcome) {
      SyncOutcome.offline ||
      SyncOutcome.serverProblem ||
      SyncOutcome.certificateProblem ||
      SyncOutcome.moreToDo =>
        true,
      SyncOutcome.upToDate ||
      SyncOutcome.signInNeeded ||
      // The refused records are off the queue and waiting for a person. A timer
      // cannot change their fate, and one that fired anyway would keep the
      // banner alive over work nothing was going to move. Anything *else* still
      // queued is picked up by `queueDepth` on the next ordinary trigger.
      SyncOutcome.recordsRefused ||
      SyncOutcome.wiped =>
        false,
    };
    if (!worthRetrying) return;

    _retryStep++;
    final delay = _retryBackoff.delayFor(_retryStep);
    _retry = Timer(delay, () {
      _retry = null;
      // Through `syncNow`, never straight to `_run`: the coalescing and the
      // follow-up flag are the engine's only guarantee that two triggers cannot
      // become two concurrent drains of the same outbox.
      syncNow();
    });
  }

  /// Coalesces, but never *loses* a trigger.
  ///
  /// A second caller used to join the run in flight and be told it was served.
  /// For a pull that is true; for the submit trigger it is not — a capture
  /// queued while a run is already past `_push.drain()` was never in that run's
  /// batch, and nothing re-ran afterwards, so it waited for the worker to reopen
  /// the app. Joining answers "is a sync happening"; the caller asked "please
  /// send what I just wrote".
  ///
  /// So a trigger during a run sets [_again] and the run repeats once. Once,
  /// not per caller: three taps during one run are one follow-up.
  @override
  Future<void> syncNow() {
    final inFlight = _inFlight;
    if (inFlight != null) {
      _again = true;
      return inFlight;
    }
    return _inFlight = _run().whenComplete(() async {
      _inFlight = null;
      if (_again) {
        _again = false;
        await syncNow();
      }
    });
  }

  @override
  Future<void> refetchReferenceData() async {
    // Before the run, and outside the coalescing: a refresh that joined a run
    // already half-way through its pull would forget the cursors and then let
    // that run's *old* cursor value be written back on the page in flight,
    // leaving the mirrors exactly as they were and the worker told it worked.
    await _pull.forgetRefreshableCursors();
    // Drain the inbox on this run only. Having just forgotten its cursor, a
    // single page would hand back the first 100 tracker rows of however many
    // this device is entitled to and stop — under a message that said the server
    // was asked for everything again.
    _drainInboxOnce = true;
    await syncNow();
  }

  /// Consumed by the next run, whichever one that is. Set only by
  /// [refetchReferenceData]; see [PullService.pullInbox] for why draining is not
  /// what an ordinary run does.
  bool _drainInboxOnce = false;

  /// Never throws and never leaves [SyncRunState.running] set. Both matter:
  /// the run is fired and forgotten from four places, and the banner's spinner
  /// is driven straight off `running`, so an escaping exception would leave a
  /// worker staring at "Sending…" forever with nothing actually in flight.
  Future<void> _run() async {
    _emit(const SyncRunState(running: true));
    try {
      // The start line always gets written, and always carries how much work
      // was waiting — the one number that makes the rest of the log
      // interpretable. "n waiting" beside "skipped, offline" is a device with
      // work and no route; "0 waiting" beside the same line is a device with
      // nothing to send, and those read identically otherwise.
      //
      // The depth is measured through `_queueDepth()` precisely so it can
      // never delay or block this line — see that method.
      final depth = await _queueDepth();
      // Photographs are work too, and measuring them is the whole of this fix.
      // See [_mediaDue].
      final media = await _mediaDue();
      await _diag.info(DiagEvent.syncRunStarted,
          {'queue_depth': depth, 'media_due': media});

      // Inside the try on purpose: on a handset with no connectivity plugin
      // registered (or an OEM that throws from it), even asking the question
      // can fail, and that must read as "offline", not as a crash.
      // `hasWork` is the depth measured one line above: with captures queued,
      // a "no interface" claim buys a probe rather than ending the run, because
      // a plugin that is wrong must not be able to strand a worker's data.
      // `_mayHaveWork`, not `depth > 0`: an unmeasurable queue must behave like
      // a full one, or this asks a probe the question the push should answer.
      // And the outbox is not the whole of "work" — see [_anyWork].
      final reach = await _network.check(hasWork: _anyWork(depth, media));
      if (!reach.reachable) {
        // Which half failed, and how long it took to say so. Bare
        // `sync_skipped_offline` was unfalsifiable from the outside: settling
        // whether the plugin said "none" or hung took the server's own access
        // logs on 2026-08-10. `ms` near the interface timeout means it hung.
        await _diag.info(DiagEvent.syncSkippedOffline, {
          'interface': reach.hasInterface,
          'probe': reach.probeCode,
          'ms': reach.ms,
        });
        // Reachable only with nothing to send — outbox *and* media, since
        // 2026-09-23. A run with work defers to the push and never lands here.
        _emit(const SyncRunState(
          lastOutcome: SyncOutcome.offline,
          serverSilent: false,
        ));
        _scheduleRetry(SyncOutcome.offline, depth, media);
        return;
      }

      final pushed = await _push.drain();
      await _db.kvPut(SyncKeys.lastPushedCount, '${pushed.sent}');

      // A push that stopped because the network went away or the session is
      // no longer usable has already answered the question the pull would ask.
      // Spending three more doomed round trips on it wastes a metered byte
      // budget and buries the real reason under a transport error.
      if (pushed.stopped == PushStop.unreachable ||
          pushed.stopped == PushStop.blockedByCertificate ||
          pushed.stopped == PushStop.sessionUnusable) {
        final outcome = switch (pushed.stopped) {
          PushStop.blockedByCertificate => SyncOutcome.certificateProblem,
          PushStop.sessionUnusable => SyncOutcome.signInNeeded,
          _ => SyncOutcome.offline,
        };
        final remaining = await _queueDepth();
        await _diag.info(DiagEvent.syncRunFinished, {
          'pushed': pushed.sent,
          'outcome': outcome.name,
          'pull_skipped': true,
          'queue_remaining': remaining,
        });
        _emit(SyncRunState(
          lastOutcome: outcome,
          pushed: pushed.sent,
          // The push tried and the transport refused. This is THE path a
          // capture takes when the server is slow to wake or the route is bad,
          // and it is where "No signal" was being said to a worker holding a
          // phone with four bars.
          serverSilent: pushed.stopped == PushStop.unreachable,
        ));
        // **This return is the one that stranded captures.** It is the most
        // likely way for a run to end badly — the push tried and could not
        // deliver — and until 2026-08-16 it scheduled nothing, so the record
        // waited for the worker to reopen the app.
        if (pushed.sent > 0) _retryStep = 0;
        // `media` as measured at the top of the run: this path returns before
        // the media drain, so nothing has moved it.
        _scheduleRetry(outcome, remaining, media);
        return;
      }

      // Media rides *after* the forms and before the pull, and never blocks
      // either. A form is worth more than a photograph of one, and an upload is
      // a single 60-second PUT that a 2G link can sit on — putting it ahead of
      // the batch would recreate Phase 5's head-of-line block with a bigger
      // payload. Failures here are recorded on the media row and never abort the
      // run: a sheet that will not upload must not stop a verdict arriving.
      final sheets = _sheets;
      if (sheets != null) {
        try {
          // The Wi-Fi / charging preference (M-SYS-031, 11.2b) is consulted
          // **here and nowhere else**. It is deliberately below the batch push:
          // a worker who chose "Wi-Fi only" said something about their data
          // plan, not about whether their work should reach the office, so the
          // forms above have already gone regardless.
          final gate = await _uploads?.evaluate() ?? UploadGate.allowed;
          if (!gate.isAllowed) {
            // Recorded, not silent. A sheet sitting at "Waiting to send" with no
            // reason anywhere is indistinguishable from a broken uploader, and
            // that confusion has cost this project days more than once.
            await _diag.info(DiagEvent.mediaUploadDeferred, {'gate': gate.name});
          } else {
            final parked = await sheets.drain();
            if (parked > 0) {
              await _diag.info(DiagEvent.mediaSheetParked, {'sheets': parked});
            }
          }
          // Auto-prune (M-DATA-005) runs **whether or not the drain did**, and
          // that is deliberate: a device deferring uploads until Wi-Fi is
          // precisely a device accumulating files, so the one thing it must
          // still be allowed to do is free the ones already delivered. Gated on
          // the 80% mark inside `pruneIfNearFull`, so a handset with room keeps
          // its copies, and errors fall to the same handler below — failing to
          // free space must not fail a sync run.
          final budget = _budget;
          if (budget != null) await budget.pruneIfNearFull();
        } catch (e) {
          // Never aborts the run — a sheet that will not upload must not stop a
          // verdict arriving. But it is **recorded**: the first version swallowed
          // this with a bare `catch (_)`, and when the upload silently did nothing
          // on a handset there was no trace of it anywhere, which turned a
          // one-line bug into an afternoon.
          await _diag.warn(DiagEvent.mediaSheetFailed, {'stage': 'drain'});
        }
      }

      // Read and cleared together, so a refresh drains exactly one run — and a
      // run that throws below does not leave the flag armed for the next one.
      final drainInbox = _drainInboxOnce;
      _drainInboxOnce = false;
      final pulled = await _pull.pullAll(drainInbox: drainInbox);
      // After the pull, so outcomes that just arrived count. Best-effort and
      // at most daily — `autoClear` never throws.
      await _sentRecords?.autoClear();

      if (pulled.wipeRequested) {
        await _carryOutWipe();
        _emit(const SyncRunState(lastOutcome: SyncOutcome.wiped));
        return;
      }

      final remaining = await _queueDepth();
      // Re-measured, not reused: the drain above has just moved some of these.
      final mediaLeft = await _mediaDue();

      final outcome = switch (pushed.stopped) {
        null => SyncOutcome.moreToDo,
        // `nothingEligible` means nothing was eligible **this second**, not
        // that the outbox is empty: a row inside a backoff window is still
        // waiting. Reporting `upToDate` there is what put "All data sent" on
        // the banner while My Work said "Waiting 3" — two numbers on one device
        // disagreeing about whether a worker's day had left the handset, which
        // is the single most expensive class of bug in this app's history. The
        // depth is already measured for the log; it decides this too — and so
        // does the media, or "All data sent" appears over a photograph still
        // sitting in Photographs to send, which is that same bug wearing the
        // other hat.
        PushStop.nothingEligible => _anyWork(remaining, mediaLeft)
            ? SyncOutcome.moreToDo
            : SyncOutcome.upToDate,
        PushStop.unreachable => SyncOutcome.offline,
        PushStop.blockedByCertificate => SyncOutcome.certificateProblem,
        PushStop.sessionUnusable => SyncOutcome.signInNeeded,
        PushStop.serverError => SyncOutcome.serverProblem,
        // Records were refused and handed to the worker. Reporting this as a
        // server problem told them "will try again" about a queue the push had
        // already emptied — see PushStop.recordsRefused.
        PushStop.recordsRefused => SyncOutcome.recordsRefused,
      };

      await _diag.info(DiagEvent.syncRunFinished, {
        'pushed': pushed.sent,
        'rejected': pushed.rejected,
        'queue_remaining': remaining,
        'media_remaining': mediaLeft,
        'pulled': pulled.total,
        'outcome': outcome.name,
      });

      _emit(SyncRunState(
        lastOutcome: outcome,
        pushed: pushed.sent,
        pulled: pulled.total,
        needsAttentionFromRun: pushed.rejected,
        // The push reached the point of trying and the transport refused: the
        // handset has a route, the server did not answer. Distinct from having
        // no signal, and the worker is told so.
        serverSilent: pushed.stopped == PushStop.unreachable,
      ));

      // Anything sent is progress, whatever else went wrong — start the ladder
      // over so a partial drain is not punished with a growing delay.
      if (pushed.sent > 0) _retryStep = 0;
      _scheduleRetry(outcome, remaining, mediaLeft);
    } on Object catch (e) {
      // A pull that throws must not take the whole engine with it — the next
      // trigger retries, and the push half may already have succeeded.
      await _diag
          .error(DiagEvent.syncRunFailed, {'error': e.runtimeType.toString()});
      _network.invalidate();
      _emit(const SyncRunState(lastOutcome: SyncOutcome.serverProblem));
      // A thrown run is exactly the case that used to need a restart. The depth
      // is re-measured rather than reused: whatever threw may have been the
      // measurement itself.
      _scheduleRetry(
          SyncOutcome.serverProblem, await _queueDepth(), await _mediaDue());
    } finally {
      // Belt and braces on the promise in this method's docs: whatever path
      // was taken, nothing leaves here still claiming to be running.
      if (_state.running) {
        _emit(SyncRunState(lastOutcome: _state.lastOutcome));
      }
    }
  }

  /// Best-effort queue depth for the log: **bounded, and never throws.**
  ///
  /// See the note at the run's start line. A measurement that can stall the
  /// run it measures is worse than no measurement, and an unbounded
  /// `pendingCount()` inside a log call is exactly that — it made the run's
  /// first line depend on a database query, so a stuck query produced a run
  /// with no log, no completion, and (because runs coalesce on `_inFlight`) no
  /// further syncing at all. `-1` reads as "could not be measured".
  /// How much is waiting to be sent, or [depthUnknown] when it could not be
  /// measured in time.
  ///
  /// The timeout exists so the `sync_run_started` line is never delayed by a
  /// busy database — see the note at the top of [_run]. Two seconds is not
  /// generous against SQLCipher on a mid-range handset that is simultaneously
  /// committing a capture, so [depthUnknown] is a state that happens in the
  /// field, not a theoretical one.
  Future<int> _queueDepth() => _push
      .pendingCount()
      .timeout(const Duration(seconds: 2), onTimeout: () => depthUnknown)
      .catchError((Object _) => depthUnknown);

  /// The queue could not be measured. **Never equal to "empty".**
  ///
  /// It used to be `-1` read through `depth > 0`, `remaining > 0` and
  /// `queueDepth <= 0`, and every one of those comparisons turned "I do not
  /// know" into "there is nothing there" — the least safe reading available in
  /// an app whose whole premise is that captured work survives. All three
  /// decisions it feeds then went the wrong way at once:
  ///
  ///  * the reachability check was asked with `hasWork: false`, so instead of
  ///    deferring to the push it ran a probe — re-arming precisely the failure
  ///    `NetworkService.check` documents ("it says no signal, and I have to
  ///    close and reopen the app before it sends"), including on the Infinix
  ///    X6837 named there as reporting no interface over a working WiFi;
  ///  * [_scheduleRetry] returned early, so nothing was queued to try again;
  ///  * and the outcome resolved to `upToDate`, putting **"All data sent"** on
  ///    the banner above a capture that had never left the device.
  ///
  /// Together those are exactly "it only syncs when I relaunch the app": the
  /// run is skipped, nothing reschedules it, and the next launch's foreground
  /// trigger is the only thing left that can move the work.
  ///
  /// So: unknown means *assume there is work*. The cost of being wrong is one
  /// unnecessary push attempt that finds an empty outbox. The cost of the other
  /// reading is a worker's day sitting on a handset.
  static const depthUnknown = -1;

  /// Whether there may be work waiting — true unless the queue was measured and
  /// found empty.
  static bool _mayHaveWork(int depth) => depth != 0;

  /// Photographs waiting to be sent, or [depthUnknown] when they could not be
  /// counted in time. Zero when this engine has no uploader at all, which is
  /// the honest answer: nothing here can move a sheet.
  ///
  /// **Why this exists.** The outbox is not the whole of "is there anything to
  /// send". `PushService.pendingCount` counts `outbox_entries`; a photographed
  /// sheet lives in `media_index_entries` and was invisible to it. So a handset
  /// whose form had been accepted but whose sheet had not reported
  /// `queue_depth: 0`, and on that reading three separate decisions all went
  /// the wrong way at once — the same shape as [depthUnknown]'s own story:
  ///
  ///  * the reachability check was asked with `hasWork: false`, so it ran a
  ///    probe instead of deferring to the push — and the run then *returned* at
  ///    the offline gate, which sits above both the push and the media drain,
  ///    so the sheet was never attempted;
  ///  * [_scheduleRetry] returned early, so nothing was queued to try again;
  ///  * and the outcome resolved to `upToDate` — "All data sent" over a
  ///    photograph the server had never seen.
  ///
  /// Observed on an Infinix X6837 on 2026-09-23: a 317 KB attendance sheet that
  /// would not send while the same device was pinging the instance at 223 ms.
  /// Its log is the proof, because one run in the middle had a form queued too
  /// and therefore skipped the probe — that run reached the server and was
  /// accepted. The photograph's only difference was that nothing counted it.
  ///
  /// Bounded and error-swallowing exactly like [_queueDepth], and for the same
  /// reason: this is measured before the run's first log line, and a slow or
  /// failing count must not be able to delay or kill the run it is describing.
  Future<int> _mediaDue() async {
    final sheets = _sheets;
    if (sheets == null) return 0;
    return sheets
        .dueCount()
        .timeout(const Duration(seconds: 2), onTimeout: () => depthUnknown)
        .catchError((Object _) => depthUnknown);
  }

  /// Anything to send at all: outbox rows or photographs. Either half being
  /// unmeasurable reads as "there is work" — see [depthUnknown].
  static bool _anyWork(int depth, int mediaDue) =>
      _mayHaveWork(depth) || _mayHaveWork(mediaDue);

  /// Runs the wipe, then tells the app. Deliberately after the pull's
  /// transaction has committed: the instruction is on record either way, so a
  /// failure here is retried at the next contact or finished at boot.
  Future<void> _carryOutWipe() async {
    final wipe = _wipe;
    if (wipe == null) return;
    await wipe.execute();
    _onWiped?.call();
  }

  @override
  Future<void> scheduleBackground() async {
    await _registerBackgroundTask?.call();
  }

  void _emit(SyncRunState next) {
    _state = next;
    if (!_runs.isClosed) _runs.add(next);
  }

  Future<void> dispose() async {
    onAppBackgrounded();
    await _runs.close();
  }
}

/// Placeholder for tests and for any surface that must not sync. Never fails,
/// never networks — the app is fully usable offline without it, by design.
class NoopSyncEngine implements SyncEngine {
  @override
  Future<void> syncNow() async {}

  @override
  Future<void> refetchReferenceData() async {}

  @override
  Future<void> scheduleBackground() async {}

  @override
  void onAppForegrounded() {}

  @override
  void onAppBackgrounded() {}

  @override
  Stream<SyncRunState> get runs => const Stream.empty();

  @override
  SyncRunState get state => const SyncRunState();
}
