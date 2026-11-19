import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/sync/push_service.dart';
import 'package:smart_commr/core/sync/sync_engine.dart';
import 'package:smart_commr/features/capture/data/draft_repository.dart';
import 'package:smart_commr/features/my_work/data/my_work_repository.dart';
import 'package:smart_commr/features/my_work/my_work_screen.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

import '../helpers/boot.dart';

/// My Work triage and the rejection path (FR-M-021, BUILD_PLAN 5.6).
void main() {
  late AppDatabase db;
  late MyWorkRepository repo;
  late _ScriptedEngine engine;

  setUp(() async {
    await getIt.reset();
    engine = _ScriptedEngine();
    await configureReadyDevice(syncEngine: engine);
    db = getIt<AppDatabase>();
    repo = getIt<MyWorkRepository>();
  });

  tearDown(() async {
    await engine.dispose();
    await db.close();
    await getIt.reset();
  });

  Future<void> insert(
    String id, {
    required SubmissionState state,
    String? reason,
    String? code,
    String? detailJson,
    String? linkedTo,
    Map<String, dynamic> payload = const {'settlement_name': 'Dawakin Kudu'},
  }) =>
      db.into(db.submissions).insert(SubmissionsCompanion.insert(
            id: id,
            toolCode: 'mob04_community',
            formVersion: 1,
            payloadJson: jsonEncode(payload),
            state: state.name,
            capturedAt: DateTime.utc(2026, 7, 26),
            seq: 1,
            attentionReason: Value(reason),
            attentionCode: Value(code),
            attentionDetailJson: Value(detailJson),
            linkedTo: Value(linkedTo),
            updatedAt: DateTime.utc(2026, 7, 26),
          ));

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: MyWorkScreen(),
    ));
    await tester.pumpAndSettle();
  }

  // ------------------------------------------------------------ repository ----

  group('MyWorkRepository', () {
    test('each state lands in exactly one tab', () async {
      await insert('draft', state: SubmissionState.draft);
      await insert('queued', state: SubmissionState.queued);
      await insert('rejected', state: SubmissionState.needsAttention);
      await insert('synced', state: SubmissionState.synced);
      await insert('review', state: SubmissionState.underReview);
      await insert('approved', state: SubmissionState.approved);

      expect(
          (await repo.itemsFor(TriageTab.drafts)).map((s) => s.id), ['draft']);
      expect((await repo.itemsFor(TriageTab.pending)).map((s) => s.id),
          ['queued']);
      expect((await repo.itemsFor(TriageTab.needsAttention)).map((s) => s.id),
          ['rejected']);
      // Sent, in review and approved all mean "nothing for you to do", so they
      // share a tab and differ only by chip.
      expect((await repo.itemsFor(TriageTab.done)).map((s) => s.id).toSet(),
          {'synced', 'review', 'approved'});
    });

    test('a fix carries the answers over into a new, linked draft', () async {
      // M-DATA-003: never mutate the rejected row — the record of what was
      // sent and why it came back is a supervisor's audit trail.
      await insert(
        'rejected',
        state: SubmissionState.needsAttention,
        reason: 'Add the ward head’s phone number.',
        payload: const {'settlement_name': 'Dawakin Kudu', 'population': 4200},
      );
      final rejected = await (db.select(db.submissions)
            ..where((t) => t.id.equals('rejected')))
          .getSingle();

      final fix = await repo.startFix(rejected);

      expect(fix.id, isNot('rejected'));
      expect(fix.state, SubmissionState.draft.name);
      expect(fix.linkedTo, 'rejected');
      // Everything the worker already typed comes across: a rejection over one
      // bad field must not cost them the other forty.
      expect(fix.payloadJson, contains('4200'));
      // A fix joins the back of the push queue rather than inheriting a place.
      expect(fix.seq, 0);

      final original = await (db.select(db.submissions)
            ..where((t) => t.id.equals('rejected')))
          .getSingle();
      expect(original.state, SubmissionState.needsAttention.name);
      expect(original.attentionReason, contains('phone number'));
    });

    test('a superseded rejection leaves the needs-a-fix list and its count',
        () async {
      await insert('rejected', state: SubmissionState.needsAttention);
      expect(await repo.needsAttentionCount(), 1);

      await insert('replacement',
          state: SubmissionState.draft, linkedTo: 'rejected');

      // Derived from the link, not from a write — so the count on the banner
      // and the list on the screen can never disagree.
      expect(await repo.itemsFor(TriageTab.needsAttention), isEmpty);
      expect(await repo.needsAttentionCount(), 0);
    });

    test('a server-side supersession lands in Done, not in needs-a-fix',
        () async {
      // The local case above hides the row because its replacement is sitting
      // in Drafts. A supersession decided server-side has no local replacement
      // to stand in for it, so it must land somewhere visible rather than
      // vanish — and it must not read as a request for a fix.
      await insert('replaced', state: SubmissionState.superseded);

      expect(await repo.itemsFor(TriageTab.needsAttention), isEmpty);
      expect(await repo.needsAttentionCount(), 0);
      final done = await repo.itemsFor(TriageTab.done);
      expect(done.map((s) => s.id), contains('replaced'));
    });

    test('replacementFor finds a fix already in progress', () async {
      await insert('rejected', state: SubmissionState.needsAttention);
      await insert('fix', state: SubmissionState.draft, linkedTo: 'rejected');

      expect((await repo.replacementFor('rejected'))?.id, 'fix');
      expect(await repo.replacementFor('nobody'), isNull);
    });

    test('a discarded draft is gone, and takes nothing else with it', () async {
      await insert('draft', state: SubmissionState.draft);
      await insert('keeper', state: SubmissionState.draft);

      expect(await getIt<DraftRepository>().discard('draft'), isTrue);

      expect(
          (await repo.itemsFor(TriageTab.drafts)).map((s) => s.id), ['keeper']);
    });

    test('discard refuses anything the sync engine has seen', () async {
      // Once a capture is queued it is the outbox's, not the worker's: the
      // record may already be in a batch, and deleting it here would be a
      // silent data loss no supervisor could account for. Withdrawing a queued
      // record is a different act with its own guard
      // (StakeholderRepository.withdrawForEdit).
      for (final state in [
        SubmissionState.queued,
        SubmissionState.needsAttention,
        SubmissionState.synced,
        SubmissionState.approved,
      ]) {
        await insert(state.name, state: state);
        expect(await getIt<DraftRepository>().discard(state.name), isFalse,
            reason: '${state.name} must not be discardable');
        expect(
          await (db.select(db.submissions)
                ..where((t) => t.id.equals(state.name)))
              .getSingleOrNull(),
          isNotNull,
          reason: '${state.name} must still be there',
        );
      }
      expect(await getIt<DraftRepository>().discard('never-existed'), isFalse);
    });

    test('discarding a draft clears any outbox row pointing at it', () async {
      // Defensive: a draft should never have one. If it somehow does, leaving it
      // behind strands an outbox entry naming a submission that no longer exists.
      await insert('draft', state: SubmissionState.draft);
      await db.into(db.outboxEntries).insert(OutboxEntriesCompanion.insert(
            submissionId: 'draft',
            queuedAt: DateTime.utc(2026, 7, 26),
          ));

      expect(await getIt<DraftRepository>().discard('draft'), isTrue);

      expect(await db.select(db.outboxEntries).get(), isEmpty);
    });
  });

  // ---------------------------------------------------------------- screen ----

  testWidgets('the four tabs show their counts', (tester) async {
    await insert('draft', state: SubmissionState.draft);
    await insert('queued', state: SubmissionState.queued);
    await insert('rejected', state: SubmissionState.needsAttention);

    await open(tester);

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.myWorkTabDrafts), findsOneWidget);
    expect(find.text(l10n.myWorkTabPending), findsOneWidget);
    expect(find.text(l10n.myWorkTabAttention), findsOneWidget);
    expect(find.text(l10n.myWorkTabDone), findsOneWidget);
    // One badge per non-empty tab.
    expect(find.text('1'), findsNWidgets(3));
  });

  testWidgets(
      'an ingest rejection reads as the server’s problem, with the note and '
      'the field detail folded away', (tester) async {
    await insert(
      'rejected',
      state: SubmissionState.needsAttention,
      code: PushService.reasonCodeIngestRejected,
      reason: 'Immunized cannot exceed children under 5 in household 23.',
      detailJson: jsonEncode([
        {
          'code': 'IMMUNIZED_EXCEEDS_U5',
          'path': 'households/22/children_immunized',
          'message': 'Immunized cannot exceed children under 5.',
        }
      ]),
    );

    await open(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.tap(find.text(l10n.myWorkTabAttention));
    await tester.pumpAndSettle();

    // The app's own localized headline, not the server's prose.
    expect(find.text(l10n.myWorkAttentionFromServer), findsOneWidget);
    expect(find.text(l10n.myWorkNoteFromServer), findsOneWidget);
    // The server's sentence is shown as content, labelled as theirs.
    expect(find.textContaining('household 23'), findsOneWidget);
    // Machine detail is behind "Details" until asked for.
    expect(find.textContaining('IMMUNIZED_EXCEEDS_U5'), findsNothing);

    await tester.tap(find.text(l10n.myWorkDetails));
    await tester.pumpAndSettle();
    expect(find.textContaining('IMMUNIZED_EXCEEDS_U5'), findsOneWidget);
  });

  testWidgets('a reviewer rejection reads as the supervisor asking',
      (tester) async {
    await insert(
      'rejected',
      state: SubmissionState.needsAttention,
      // A reviewer's free-text code, not one the device wrote.
      code: 'incomplete',
      reason: 'Please add the ward head’s phone number.',
    );

    await open(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.tap(find.text(l10n.myWorkTabAttention));
    await tester.pumpAndSettle();

    expect(find.text(l10n.myWorkAttentionFromReviewer), findsOneWidget);
    expect(find.text(l10n.myWorkNoteFromReviewer), findsOneWidget);
  });

  testWidgets('a record the server kept refusing reads as undeliverable',
      (tester) async {
    await insert(
      'stuck',
      state: SubmissionState.needsAttention,
      code: PushService.reasonCodeServerUnavailable,
      reason: 'No published schema for mob04_community v1.',
    );

    await open(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.tap(find.text(l10n.myWorkTabAttention));
    await tester.pumpAndSettle();

    // Not "you got it wrong" — the worker cannot fix an unpublished schema.
    expect(find.text(l10n.myWorkAttentionNotSent), findsOneWidget);
  });

  testWidgets('an empty tab still scrolls, so pull-to-sync works there',
      (tester) async {
    await open(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    // The tab a worker waiting on a review outcome will pull on.
    expect(find.text(l10n.myWorkEmptyDrafts), findsOneWidget);
    expect(find.byType(RefreshIndicator), findsWidgets);
  });

  testWidgets('a draft can be thrown away, once the worker confirms',
      (tester) async {
    await insert('draft', state: SubmissionState.draft);
    await open(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    // Cancelling changes nothing — this is the only destructive action a
    // worker can take on their own data, so a mis-tap must cost them nothing.
    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pumpAndSettle();
    expect(find.text(l10n.myWorkDiscardTitle), findsOneWidget);
    await tester.tap(find.text(l10n.actionCancel));
    await tester.pumpAndSettle();
    expect(await repo.itemsFor(TriageTab.drafts), hasLength(1));

    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.actionDelete));
    await tester.pumpAndSettle();

    expect(await repo.itemsFor(TriageTab.drafts), isEmpty);
    expect(find.text(l10n.myWorkEmptyDrafts), findsOneWidget);
  });

  testWidgets('only a draft offers to be discarded', (tester) async {
    await insert('queued', state: SubmissionState.queued);
    await insert('synced', state: SubmissionState.synced);
    await open(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    for (final tab in [l10n.myWorkTabPending, l10n.myWorkTabDone]) {
      await tester.tap(find.text(tab));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.delete_outline_rounded), findsNothing,
          reason: 'a record already in the engine\'s hands is not discardable');
    }
  });

  testWidgets('a done record wears its own chip', (tester) async {
    await insert('approved', state: SubmissionState.approved);

    await open(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.tap(find.text(l10n.myWorkTabDone));
    await tester.pumpAndSettle();

    expect(find.text(l10n.statusApproved), findsOneWidget);
  });

  testWidgets('a link naming a tab opens on it, and a later link moves to it',
      (tester) async {
    // Home's count tiles link to `/my-work?tab=…`. The shell keeps this branch
    // alive, so the second tap never runs initState again — the screen has to
    // pick the new tab up from didUpdateWidget, or the first tile tapped
    // decides the tab for the rest of the session.
    await insert('c1', state: SubmissionState.queued);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    Widget app(TriageTab? tab) => MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MyWorkScreen(initialTab: tab),
        );

    await tester.pumpWidget(app(TriageTab.needsAttention));
    await tester.pumpAndSettle();
    expect(find.text(l10n.myWorkEmptyAttention), findsOneWidget,
        reason: 'opens straight on Needs a fix, not Drafts');

    await tester.pumpWidget(app(TriageTab.pending));
    await tester.pumpAndSettle();
    expect(find.text(l10n.myWorkEmptyAttention), findsNothing);
    expect(find.text(l10n.myWorkEmptyPending), findsNothing,
        reason: 'moved to Waiting, which lists the queued capture');

    // The worker swipes elsewhere; a rebuild with the *same* request must not
    // drag them back.
    await tester.tap(find.text(l10n.myWorkTabDone));
    await tester.pumpAndSettle();
    await tester.pumpWidget(app(TriageTab.pending));
    await tester.pumpAndSettle();
    expect(find.text(l10n.myWorkEmptyDone), findsOneWidget,
        reason: 'stays on Sent');
  });

  test('tab query values round-trip, and junk falls back to the default', () {
    for (final tab in TriageTab.values) {
      expect(TriageTab.fromQuery(tab.queryValue), tab);
    }
    expect(TriageTab.fromQuery('drafts'), TriageTab.drafts);
    expect(TriageTab.fromQuery('needs-attention'), TriageTab.needsAttention);
    expect(TriageTab.fromQuery('bogus'), isNull);
    expect(TriageTab.fromQuery(null), isNull);
  });

  testWidgets('a sync finishing while the screen is open updates it',
      (tester) async {
    // The staleness that cost a day of debugging (BUILD_PLAN 5, item (o)).
    // My Work read its counts once and never corrected itself, so a worker who
    // walked into signal with this tab open watched a capture sit in "Waiting"
    // for as long as they looked at it — while the record had in fact been
    // accepted by the server and marked `synced`. Only restarting the app
    // showed the truth, and the stale tab was read as proof that sync was
    // broken.
    await insert('c1', state: SubmissionState.queued);
    await open(tester);

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.myWorkEmptyDone), findsNothing,
        reason: 'starts on Drafts with one queued capture behind Waiting');

    // The engine drains it and announces the finished run — exactly what a
    // reconnect does, with nobody touching the screen.
    await db
        .update(db.submissions)
        .write(SubmissionsCompanion(state: Value(SubmissionState.synced.name)));
    engine.emit(const SyncRunState(lastOutcome: SyncOutcome.upToDate));
    await tester.pumpAndSettle();

    await tester.tap(find.text(l10n.myWorkTabDone));
    await tester.pumpAndSettle();
    expect(find.text(l10n.myWorkEmptyDone), findsNothing,
        reason: 'the sent capture is listed without reopening the screen');

    await tester.tap(find.text(l10n.myWorkTabPending));
    await tester.pumpAndSettle();
    expect(find.text(l10n.myWorkEmptyPending), findsOneWidget,
        reason: 'and Waiting has emptied itself');
  });
}

/// Engine stand-in whose runs this screen must listen to.
class _ScriptedEngine implements SyncEngine {
  final _controller = StreamController<SyncRunState>.broadcast();
  SyncRunState _state = const SyncRunState();

  void emit(SyncRunState next) {
    _state = next;
    _controller.add(next);
  }

  @override
  Stream<SyncRunState> get runs => _controller.stream;
  @override
  SyncRunState get state => _state;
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

  Future<void> dispose() => _controller.close();
}
