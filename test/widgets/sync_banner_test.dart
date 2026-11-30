import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/app/app_lock_gate.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/security/app_lock_cubit.dart';
import 'package:smart_commr/core/sync/sync_cubit.dart';
import 'package:smart_commr/core/sync/sync_engine.dart';
import 'package:smart_commr/core/widgets/sync_badge.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

import '../helpers/boot.dart';

/// The sync banner (M-UI-006, BUILD_PLAN 5.5).
///
/// The chip answers one question — has my work left this phone — and it has to
/// answer it without relying on colour, because it is read in direct sunlight
/// by people who may be colour-blind (M-SYS-041). So every assertion here is
/// about the *sentence*.
void main() {
  late AppDatabase db;
  late _ScriptedEngine engine;

  setUp(() async {
    await getIt.reset();
    engine = _ScriptedEngine();
    await configureReadyDevice(syncEngine: engine);
    db = getIt<AppDatabase>();
  });

  tearDown(() async {
    await engine.dispose();
    await db.close();
    await getIt.reset();
  });

  Future<void> queue(String id) async {
    final now = DateTime.utc(2026, 7, 26);
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: id,
          toolCode: 'mob04_community',
          formVersion: 1,
          payloadJson: jsonEncode({'settlement_name': 'Dawakin Kudu'}),
          state: SubmissionState.queued.name,
          capturedAt: now,
          seq: 1,
          updatedAt: now,
        ));
    await db.into(db.outboxEntries).insert(
        OutboxEntriesCompanion.insert(submissionId: id, queuedAt: now));
  }

  Future<void> needsFix(String id) =>
      db.into(db.submissions).insert(SubmissionsCompanion.insert(
            id: id,
            toolCode: 'mob04_community',
            formVersion: 1,
            payloadJson: '{}',
            state: SubmissionState.needsAttention.name,
            capturedAt: DateTime.utc(2026, 7, 26),
            seq: 1,
            attentionReason: const Value('Add the phone number.'),
            updatedAt: DateTime.utc(2026, 7, 26),
          ));

  /// [run] is emitted *after* the cubit exists: the engine's run stream is a
  /// broadcast stream, so anything announced before it has a listener is gone.
  Future<AppLocalizations> show(WidgetTester tester, {SyncRunState? run}) async {
    final cubit = getIt<SyncCubit>();
    if (run != null) engine.emit(run);
    await cubit.refresh();
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: BlocProvider.value(
        value: cubit,
        child: const Scaffold(body: Center(child: SyncBadge())),
      ),
    ));
    await tester.pumpAndSettle();
    return AppLocalizations.delegate.load(const Locale('en'));
  }

  testWidgets('an empty queue says everything is sent', (tester) async {
    final l10n = await show(tester);
    expect(find.text(l10n.syncStatusOk), findsOneWidget);
  });

  testWidgets('a certificate problem is not reported as no signal',
      (tester) async {
    // The distinction the `certificate` kind was introduced for on 2026-08-07,
    // which push_service then erased by folding it back into `unreachable`. A
    // worker told "No signal" waits and walks; a worker told the server cannot
    // be reached safely goes to their supervisor, which is the only thing that
    // ends it.
    await queue('c1');
    final l10n = await show(tester,
        run: const SyncRunState(lastOutcome: SyncOutcome.certificateProblem));

    expect(find.text(l10n.syncStatusCertificate), findsOneWidget);
    expect(find.text(l10n.syncStatusOffline), findsNothing);
  });

  testWidgets('the details sheet offers a full re-pull, and it reaches the '
      'engine', (tester) async {
    // The escape hatch for a server whose data changed in a way the delta
    // cursor cannot see (M-DATA-002). It lives in the sheet that already
    // answers "how is my data doing", because that is where somebody stands
    // when they find a form or a ward missing — and it is a button, never
    // automatic, because it costs a full download of the reference set.
    final l10n = await show(tester);

    await tester.tap(find.byType(SyncBadge));
    await tester.pumpAndSettle();
    expect(find.text(l10n.syncRefetch), findsOneWidget);

    // Scrolled to first: the sheet gained a "Send now" block above this one in
    // 12.9, which puts the refetch action below the fold at the test viewport's
    // 600 px — a real height, and the reason the sheet is a
    // SingleChildScrollView in the first place.
    await tester.ensureVisible(find.text(l10n.syncRefetch));
    await tester.pumpAndSettle();

    await tester.tap(find.text(l10n.syncRefetch));
    await tester.pumpAndSettle();

    expect(engine.refetches$, 1);
    // The sheet closes and says what is happening: the run itself is reported
    // by the badge, and a modal left open over it would hide the answer.
    expect(find.text(l10n.syncRefetch), findsNothing);
    expect(find.text(l10n.syncRefetchStarted), findsOneWidget);
  });

  testWidgets('launching the app arms the foreground triggers (BUILD_PLAN 5.4)',
      (tester) async {
    // The cold-start hole, found on-device 2026-07-27. Flutter delivers no
    // `resumed` lifecycle event for a launch — the app is already resumed when
    // the first frame builds — so an observer-only AppLockGate never called
    // `onAppForegrounded`. A freshly launched app therefore had no connectivity
    // subscription, no reconnect listener and no app-open sync at all: two
    // captures sat at "waiting to send" with the network up until the app was
    // backgrounded and brought back, which no worker would think to do.
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: BlocProvider.value(
        value: getIt<AppLockCubit>(),
        child: const AppLockGate(child: Scaffold(body: SizedBox.shrink())),
      ),
    ));
    await tester.pumpAndSettle();

    expect(engine.foregrounded$, 1,
        reason: 'the launch itself is a foreground moment, and the only one '
            'a lifecycle observer cannot hear');
  });

  testWidgets('a waiting capture is counted', (tester) async {
    await queue('c1');
    final l10n = await show(tester);
    expect(find.text(l10n.syncStatusPending(1)), findsOneWidget);
  });

  testWidgets('offline is stated as a fact, not as an error', (tester) async {
    await queue('c1');
    final l10n = await show(tester,
        run: const SyncRunState(lastOutcome: SyncOutcome.offline));
    expect(find.text(l10n.syncStatusOffline), findsOneWidget);
  });

  testWidgets('a dead session asks for a sign-in without blocking anything',
      (tester) async {
    await queue('c1');
    final l10n = await show(tester,
        run: const SyncRunState(lastOutcome: SyncOutcome.signInNeeded));
    expect(find.text(l10n.syncStatusSignIn), findsOneWidget);
  });

  testWidgets('needing a fix outranks everything else', (tester) async {
    // Something the worker must *do* beats something the phone is waiting for.
    await queue('c1');
    await needsFix('c2');
    final l10n = await show(tester,
        run: const SyncRunState(lastOutcome: SyncOutcome.offline));

    expect(find.text(l10n.syncStatusNeedsAttention(1)), findsOneWidget);
    expect(find.text(l10n.syncStatusOffline), findsNothing);
  });

  testWidgets('tapping the chip starts a sync and opens the details',
      (tester) async {
    final l10n = await show(tester);

    await tester.tap(find.byType(SyncBadge));
    await tester.pumpAndSettle();

    expect(engine.runs$, 1);
    expect(find.text(l10n.syncDetailsTitle), findsOneWidget);
    // Per-stream freshness is the supervisor's view, one tap down.
    expect(find.text(l10n.syncStreamSchemas), findsOneWidget);
    expect(find.text(l10n.syncStreamReference), findsOneWidget);
    expect(find.text(l10n.syncStreamSettlements), findsOneWidget);
    expect(find.text(l10n.syncStreamInbox), findsOneWidget);
    // Never received is said plainly rather than shown as a blank.
    expect(find.text(l10n.syncStreamNever), findsNWidgets(4));
    expect(find.text(l10n.syncNeverSent), findsOneWidget);
  });

  testWidgets('stream freshness comes from the cursor rows themselves',
      (tester) async {
    await db.into(db.syncCursors).insert(SyncCursorsCompanion.insert(
          stream: 'schemas',
          cursor: 'abc',
          updatedAt: DateTime.now().subtract(const Duration(minutes: 5)),
        ));

    final l10n = await show(tester);
    await tester.tap(find.byType(SyncBadge));
    await tester.pumpAndSettle();

    expect(find.text(l10n.syncWhenMinutes(5)), findsOneWidget);
    expect(find.text(l10n.syncStreamNever), findsNWidgets(3));
  });

  testWidgets('the chip re-reads its counts when a run finishes',
      (tester) async {
    await queue('c1');
    final l10n = await show(tester);
    expect(find.text(l10n.syncStatusPending(1)), findsOneWidget);

    // The engine drained it and announced the run.
    await db.delete(db.outboxEntries).go();
    engine.emit(const SyncRunState(lastOutcome: SyncOutcome.upToDate));
    await tester.pumpAndSettle();

    expect(find.text(l10n.syncStatusOk), findsOneWidget);
  });
}

/// A [SyncEngine] whose run states a test writes directly.
class _ScriptedEngine implements SyncEngine {
  final _controller = StreamController<SyncRunState>.broadcast();
  SyncRunState _state = const SyncRunState();
  int runs$ = 0;

  void emit(SyncRunState next) {
    _state = next;
    _controller.add(next);
  }

  @override
  Stream<SyncRunState> get runs => _controller.stream;

  @override
  SyncRunState get state => _state;

  @override
  Future<void> syncNow() async => runs$++;

  @override
  Future<void> refetchReferenceData() async => refetches$++;

  int refetches$ = 0;

  @override
  Future<void> scheduleBackground() async {}

  @override
  void onAppForegrounded() => foregrounded$++;

  @override
  void onAppBackgrounded() => backgrounded$++;

  int foregrounded$ = 0;
  int backgrounded$ = 0;

  Future<void> dispose() => _controller.close();
}
