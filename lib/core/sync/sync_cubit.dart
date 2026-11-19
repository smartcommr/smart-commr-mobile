import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../features/my_work/data/my_work_repository.dart';
import '../db/app_database.dart';
import 'push_service.dart';
import 'sync_engine.dart';
import 'sync_keys.dart';

/// What the sync banner shows (M-UI-006, BUILD_PLAN 5.5).
///
/// Framed around the only two questions a field worker actually has: *has my
/// work left this device*, and *is there anything I have to do about it*. Every
/// other number here exists for the supervisor looking over their shoulder.
class SyncStatus extends Equatable {
  const SyncStatus({
    this.running = false,
    this.pending = 0,
    this.needsAttention = 0,
    this.outcome,
    this.serverSilent = false,
    this.lastPushAt,
    this.streamFreshness = const {},
    this.lastPushed = 0,
    this.lastPulled = 0,
  });

  /// A run is in flight.
  final bool running;

  /// Captures still in the outbox — the number the chip leads with.
  final int pending;

  /// Records the worker has to fix (FR-M-021).
  final int needsAttention;

  /// How the last run ended, or null before the first run of this launch.
  final SyncOutcome? outcome;

  /// With [outcome] offline: the server did not answer, rather than the handset
  /// having no route. See `SyncRunState.serverSilent`.
  final bool serverSilent;

  /// When the last push landed anything.
  final DateTime? lastPushAt;

  /// Per-stream last-applied time, from the cursor rows themselves — so the
  /// freshness shown is the freshness of the *data*, not of the last attempt.
  final Map<PullStream, DateTime> streamFreshness;

  final int lastPushed;
  final int lastPulled;

  /// True when there is genuinely nothing outstanding.
  bool get allClear => pending == 0 && needsAttention == 0;

  SyncStatus copyWith({
    bool? running,
    int? pending,
    int? needsAttention,
    SyncOutcome? outcome,
    bool? serverSilent,
    DateTime? lastPushAt,
    Map<PullStream, DateTime>? streamFreshness,
    int? lastPushed,
    int? lastPulled,
  }) =>
      SyncStatus(
        running: running ?? this.running,
        pending: pending ?? this.pending,
        needsAttention: needsAttention ?? this.needsAttention,
        outcome: outcome ?? this.outcome,
        serverSilent: serverSilent ?? this.serverSilent,
        lastPushAt: lastPushAt ?? this.lastPushAt,
        streamFreshness: streamFreshness ?? this.streamFreshness,
        lastPushed: lastPushed ?? this.lastPushed,
        lastPulled: lastPulled ?? this.lastPulled,
      );

  @override
  List<Object?> get props => [
        running,
        pending,
        needsAttention,
        outcome,
        serverSilent,
        lastPushAt,
        streamFreshness,
        lastPushed,
        lastPulled,
      ];
}

/// The bloc behind the banner and the pull-to-sync gesture.
///
/// It owns no protocol knowledge — the engine does. Its whole job is turning
/// local counts and cursor timestamps into something a person can read, and
/// refreshing them when the engine says a run finished. Counts are re-read on
/// demand rather than watched: the shell keeps tab branches alive, so a drift
/// `watch()` here would outlive every screen that uses it (the Phase 4 lesson
/// about live queries in kept-alive branches).
class SyncCubit extends Cubit<SyncStatus> {
  SyncCubit(this._engine, this._db, this._push, this._myWork)
      : super(const SyncStatus()) {
    _runs = _engine.runs.listen(_onRun);
  }

  final SyncEngine _engine;
  final AppDatabase _db;
  final PushService _push;

  /// Owns the "needs a fix" predicate. The banner's count and the My Work
  /// list must never disagree, so they ask the same object.
  final MyWorkRepository _myWork;

  late final StreamSubscription<SyncRunState> _runs;

  /// Reads the durable facts. Called on first build and after every run.
  Future<void> refresh() async {
    final pending = await _push.pendingCount();
    final needsAttention = await _myWork.needsAttentionCount();
    final lastPush = await _db.kvGet(SyncKeys.lastPushAt);
    final cursors = await _db.select(_db.syncCursors).get();

    emit(state.copyWith(
      pending: pending,
      needsAttention: needsAttention,
      lastPushAt: lastPush == null ? null : DateTime.tryParse(lastPush),
      streamFreshness: {
        for (final row in cursors)
          if (_streamFor(row.stream) case final stream?) stream: row.updatedAt,
      },
    ));
  }

  /// Manual pull-to-sync (M-UI-006). Always attempts, even when the last run
  /// said offline: the worker may know something the cache does not — they
  /// just walked up a hill.
  Future<void> syncNow() async {
    await _engine.syncNow();
    await refresh();
  }

  /// Re-ask the server for forms and reference data from scratch (M-DATA-002).
  ///
  /// Rare and deliberate: a supervisor whose instance changed something the
  /// delta cursor cannot see. It costs a full download of the reference set, so
  /// it is a button somebody presses, never anything automatic.
  Future<void> refetchReferenceData() async {
    await _engine.refetchReferenceData();
    await refresh();
  }

  void _onRun(SyncRunState run) {
    emit(state.copyWith(
      running: run.running,
      outcome: run.lastOutcome,
      serverSilent: run.serverSilent,
      lastPushed: run.pushed,
      lastPulled: run.pulled,
    ));
    if (!run.running) refresh();
  }

  static PullStream? _streamFor(String name) {
    for (final stream in PullStream.values) {
      if (stream.name == name) return stream;
    }
    return null;
  }

  @override
  Future<void> close() {
    _runs.cancel();
    return super.close();
  }
}
