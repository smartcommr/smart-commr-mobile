import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/features/tracker/data/tracker_history_repository.dart';
import 'package:smart_commr/features/tracker/domain/tracker_kind.dart';

import '../helpers/boot.dart';
import '../helpers/fake_http.dart';

/// MON-01 through the real router and the real screen (M-MON01-010..030).
///
/// `mon01_row_update` is published `mode: system`, so the renderer refuses it by
/// design and `/tool/mon-01` is the one tool route that resolves to a hand-built
/// screen. This test exists to prove that route works, that a worker's edit
/// reaches the outbox as a delta, and that a stale rejection puts the refreshed
/// row in front of them rather than merging behind their back.
/// [chosen] is the community the worker picked last time — `'comm-1'` by default,
/// because that is the state they are in on every open but the first, and it is the
/// list itself most of these cases are about. `null` leaves the screen unchosen, which
/// is the prompt state: nothing is listed until a community is picked.
Future<AppDatabase> _boot(WidgetTester tester, {String? chosen = 'comm-1'}) async {
  tester.view.physicalSize = const Size(1200, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();
  if (chosen != null) {
    await db.kvPut(TrackerKindConfig.implementation.rememberedCommunityKey, chosen);
  }
  await _seedStatuses(db);
  await db.into(db.refProjects).insert(
      RefProjectsCompanion.insert(id: 'project-1', name: 'Dashboard Demo'));
  await db.into(db.communities).insert(CommunitiesCompanion.insert(
        id: 'comm-1',
        serverId: const Value('comm-1'),
        projectId: 'project-1',
        settlementName: 'Dawakin Kudu',
        payloadJson: '{}',
        syncState: SubmissionState.synced.name,
        capturedAt: DateTime(2026, 8, 1),
      ));
  return db;
}

/// The status vocabulary, because the sheet reads it from the option mirror now rather
/// than from a `const` in the tracker feature (W-SYS-013).
///
/// **Not optional.** `ensureSeeded()` runs from `main` and from PIN verification, never
/// from `configureReadyDevice`, so a widget test starts with an empty `option_items`
/// table — and a status control with no options is a control with no options. Every
/// assertion in this file about a status label depends on this.
Future<void> _seedStatuses(
  AppDatabase db, {
  List<(String, String, bool)> items = const [
    ('planned', 'Planned', true),
    ('ongoing', 'Ongoing', true),
    ('completed', 'Completed', true),
  ],
}) async {
  var order = 0;
  for (final (code, label, active) in items) {
    await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
          listCode: 'plan_activity_status',
          optionCode: code,
          labelEn: label,
          sortOrder: Value(order++),
          active: Value(active),
        ));
  }
}

Future<void> _seedRow(
  AppDatabase db, {
  String rowId = 'row-1',
  String? trackerId = 'tracker-1',
  int version = 3,
  String activity = 'Community dialogue',
  String status = 'planned',
  String responsible = 'Amina Bello',
  String communityId = 'comm-1',
  String? pendingDelta,
  String? pendingSubmissionId,
}) =>
    db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
          rowId: rowId,
          communityId: communityId,
          rowVersion: version,
          fieldsJson: jsonEncode({
            'row_id': rowId,
            'row_version': version,
            'activity': activity,
            'status': status,
            'responsible': responsible,
            'objective': 'Raise uptake in the ward',
            'mov': 'Attendance sheet',
            'comments': '',
            'start_date': '',
            'end_date': '',
          }),
          updatedAt: DateTime(2026, 8, 1),
          trackerId: Value(trackerId),
          pendingDeltaJson: Value(pendingDelta),
          pendingSubmissionId: Value(pendingSubmissionId),
        ));

Future<void> _open(WidgetTester tester) async {
  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  unawaited(getIt<GoRouter>().push('/tool/mon-01'));
  await tester.pumpAndSettle();
}

/// Boot and push any route — the community detail screen, or the tool scoped to one.
Future<void> _openAt(WidgetTester tester, String location) async {
  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  unawaited(getIt<GoRouter>().push(location));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => getIt.reset());

  testWidgets('/tool/mon-01 opens the Action Tracker, not the phase placeholder',
      (tester) async {
    final db = await _boot(tester);
    await _seedRow(db);
    await _open(tester);

    // The tool has no renderable document on purpose; a null `schemaCode` would
    // have shown "coming in phase 9" for ever.
    expect(find.text('Action Tracker'), findsOneWidget);
    expect(find.text('Community dialogue'), findsOneWidget);
    // Twice: once naming the chosen community in the selector, once on the card.
    expect(find.text('Dawakin Kudu'), findsWidgets);
    expect(find.text('Planned'), findsOneWidget);
  });

  testWidgets('with nothing mirrored the empty state explains what will appear',
      (tester) async {
    await _boot(tester);
    await _open(tester);

    expect(find.textContaining('appear here once a plan'), findsOneWidget);
    // No filter chip to press when there is nothing to filter.
    expect(find.text('Mine'), findsNothing);
  });

  testWidgets('editing the status queues a delta and marks the row unsent',
      (tester) async {
    final db = await _boot(tester);
    await _seedRow(db);
    await _open(tester);

    await _tap(tester, find.text('Community dialogue'));
    // The sheet shows the planning columns read-only, so the worker knows which
    // activity they are answering for.
    expect(find.text('Raise uptake in the ward'), findsOneWidget);

    await _tap(tester, find.text('Ongoing'));
    await _tap(tester, find.text('Save update'));

    // Straight into the outbox as a four-key delta.
    final carrier = await db.select(db.submissions).getSingle();
    expect(carrier.toolCode, 'mon01_row_update');
    final payload = jsonDecode(carrier.payloadJson) as Map<String, dynamic>;
    expect(payload['row_version'], 3);
    expect((payload['changes'] as Map)['status'], 'ongoing');
    expect(await db.select(db.outboxEntries).get(), hasLength(1));

    // And the card says so, without borrowing a sync-status colour for the
    // activity's own status.
    expect(find.text('Waiting to send'), findsOneWidget);
    expect(find.text('Ongoing'), findsWidgets);
  });

  // --- the vocabulary comes from reference data (W-SYS-013) ----------------- #

  testWidgets('offers a status the release never knew about, in the admin order',
      (tester) async {
    final db = await _boot(tester);
    // Deliberately not alphabetical, and with a retired item in the middle: the
    // control must follow `sort_order` and must not offer the retired one.
    await (db.delete(db.optionItems)).go();
    await _seedStatuses(db, items: const [
      ('ongoing', 'Ongoing', true),
      ('shelved', 'Shelved', false),
      ('planned', 'Planned', true),
      ('blocked', 'Blocked', true),
      ('completed', 'Completed', true),
    ]);
    await _seedRow(db);
    await _open(tester);

    await _tap(tester, find.text('Community dialogue'));

    // Four options, so tiles rather than a segmented control — `BigSegmented`
    // asserts 2-3 and four segments of Hausa clips at 360 dp.
    expect(find.text('Blocked'), findsOneWidget);
    expect(find.text('Shelved'), findsNothing);

    await _tap(tester, find.text('Blocked'));
    await _tap(tester, find.text('Save update'));

    final payload = jsonDecode((await db.select(db.submissions).getSingle()).payloadJson) as Map<String, dynamic>;
    expect((payload['changes'] as Map)['status'], 'blocked');
  });

  testWidgets('a row holding a retired status still reads as that status, and saving a comment does not clear it',
      (tester) async {
    // The teeth of the requirement. The old control offered three hardcoded codes and
    // labelled anything else "Not set" in the list (or, in the sheet's dead fallback,
    // "Completed"), so the only way to save a comment was to overwrite a status the
    // worker never chose.
    final db = await _boot(tester);
    await (db.update(db.optionItems)..where((t) => t.optionCode.equals('completed')))
        .write(const OptionItemsCompanion(active: Value(false)));
    await _seedRow(db, status: 'completed');
    await _open(tester);

    expect(find.text('Completed'), findsWidgets);
    expect(find.text('Not set'), findsNothing);

    await _tap(tester, find.text('Community dialogue'));
    await tester.enterText(find.byType(TextField).last, 'Vials arrived late');
    await _tap(tester, find.text('Save update'));

    final payload = jsonDecode((await db.select(db.submissions).getSingle()).payloadJson) as Map<String, dynamic>;
    final changes = payload['changes'] as Map;
    expect(changes['comments'], 'Vials arrived late');
    expect(changes.containsKey('status'), isFalse,
        reason: 'a status the worker never touched must not ride along in the delta');
  });

  testWidgets('a status code refdata has never heard of humanizes rather than reading as Completed',
      (tester) async {
    final db = await _boot(tester);
    await _seedRow(db, status: 'awaiting_vials');
    await _open(tester);

    expect(find.text('Awaiting vials'), findsOneWidget);
    expect(find.text('Completed'), findsNothing);
  });

  testWidgets('a stale rejection offers the refreshed row and a re-apply',
      (tester) async {
    final db = await _boot(tester);
    await _seedRow(db,
        pendingDelta: jsonEncode({'status': 'ongoing'}),
        pendingSubmissionId: 'carrier-1');
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'carrier-1',
          toolCode: 'mon01_row_update',
          formVersion: 1,
          payloadJson: jsonEncode({
            'tracker': 'tracker-1',
            'row_id': 'row-1',
            'row_version': 3,
            'changes': {'status': 'ongoing'},
          }),
          state: SubmissionState.needsAttention.name,
          capturedAt: DateTime(2026, 8, 1),
          seq: 1,
          updatedAt: DateTime(2026, 8, 1),
          attentionDetailJson: Value(jsonEncode([
            {
              'error_code': 'STALE_ROW_VERSION',
              'current_row': {
                'row_id': 'row-1',
                'row_version': 4,
                'activity': 'Community dialogue',
                'status': 'completed',
                'comments': 'closed it off',
              },
            }
          ])),
        ));
    await _open(tester);

    expect(find.text('Re-apply your change'), findsOneWidget);

    await _tap(tester, find.text('Community dialogue'));

    // The notice names what the other person did — without it the worker is
    // asked to re-decide with nothing new to go on.
    expect(find.textContaining('Someone else changed this row'), findsOneWidget);
    // Twice, and both are the point: once in the notice, and once in the
    // comments box, because the refreshed row is now the base the worker edits
    // *from*. That is what "re-apply your change" means — they are typing on top
    // of the other person's work, not on top of their own stale copy.
    expect(find.textContaining('closed it off'), findsWidgets);

    // Saving again sends against the version the server actually has.
    await _tap(tester, find.text('Save update'));
    final carriers = await db.select(db.submissions).get();
    expect(carriers, hasLength(1));
    expect(carriers.single.id, isNot('carrier-1'));
    expect(
      (jsonDecode(carriers.single.payloadJson) as Map)['row_version'],
      4,
    );
  });

  // --- row history: online-only, and off the save path --------------------- #

  testWidgets('with no reachable server the history says when it will appear, and Save still works',
      (tester) async {
    // The case that matters for an offline-first app. History is provenance, never a
    // decision input, so an unreachable server must degrade to a sentence — and must
    // not touch the one thing the worker came here to do.
    final db = await _boot(tester);
    await _seedRow(db);
    final http = FakeHttp()
      ..offline('GET /api/v1/communities/comm-1/trackers/implementation/history');
    getIt.unregister<TrackerHistoryRepository>();
    getIt.registerLazySingleton<TrackerHistoryRepository>(
        () => TrackerHistoryRepository(fakeApiClient(http)));
    await _open(tester);

    await _tap(tester, find.text('Community dialogue'));
    await _tap(tester, find.text('Change history'));

    // The when, not the why — never "you are offline" (M-UI-006).
    expect(find.textContaining('appears here when the app can reach it'), findsOneWidget);

    // Close the history and save anyway.
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Vials arrived late');
    await _tap(tester, find.text('Save update'));

    final carrier = await db.select(db.submissions).getSingle();
    final payload = jsonDecode(carrier.payloadJson) as Map<String, dynamic>;
    expect((payload['changes'] as Map)['comments'], 'Vials arrived late');
  });

  testWidgets('the history lists the server trail with column names and status words',
      (tester) async {
    final db = await _boot(tester);
    await _seedRow(db);
    final http = FakeHttp()
      ..ok('GET /api/v1/communities/comm-1/trackers/implementation/history', [
        {
          'row_id': 'row-1',
          'row_version': 3,
          'diff': {
            'status': {'from': 'planned', 'to': 'ongoing'}
          },
          'source': 'web',
          'actor': 'Musa Sani',
          'at': '2026-08-27T10:00:00Z',
        },
      ]);
    getIt.unregister<TrackerHistoryRepository>();
    getIt.registerLazySingleton<TrackerHistoryRepository>(
        () => TrackerHistoryRepository(fakeApiClient(http)));
    await _open(tester);

    await _tap(tester, find.text('Community dialogue'));
    await _tap(tester, find.text('Change history'));

    expect(find.text('Musa Sani'), findsOneWidget);
    // Column named, codes resolved — the web drawer prints `status: planned → ongoing`
    // and a handset must not.
    expect(find.textContaining('Status: Planned → Ongoing'), findsOneWidget);
  });

  // --- choosing the community (M-MON01-010) --------------------------------- #

  /// Two communities, each with one activity — the shape the selector exists for.
  Future<void> seedTwoCommunities(AppDatabase db) async {
    await _seedRow(db);
    await db.into(db.communities).insert(CommunitiesCompanion.insert(
          id: 'comm-2',
          serverId: const Value('comm-2'),
          projectId: 'project-1',
          settlementName: 'Kofar Mata',
          payloadJson: '{}',
          syncState: SubmissionState.synced.name,
          capturedAt: DateTime(2026, 8, 1),
        ));
    await _seedRow(db,
        rowId: 'row-2', activity: 'Radio jingle', communityId: 'comm-2');
  }

  testWidgets('nothing is listed until a community is chosen', (tester) async {
    // The tool used to open on every activity in scope — another community's work
    // in front of somebody who came to update one row of their own. "All
    // activities" is a choice a worker can make, not what happens when they have
    // not chosen.
    final db = await _boot(tester, chosen: null);
    await seedTwoCommunities(db);
    await _open(tester);

    expect(find.textContaining('Choose a community'), findsOneWidget);
    expect(find.text('Community dialogue'), findsNothing);
    expect(find.text('Radio jingle'), findsNothing);
    // And the prompt does not claim there is nothing to show — nothing has been
    // looked at yet.
    expect(find.textContaining('appear here once a plan'), findsNothing);
  });

  testWidgets('the selector lists each community with its count, and narrows the list',
      (tester) async {
    final db = await _boot(tester, chosen: null);
    await seedTwoCommunities(db);
    await _open(tester);

    await _tap(tester, find.text('Tap to choose'));
    // Counted, so the worker can tell they picked the right one before tapping.
    expect(find.text('Dawakin Kudu (1 activity)'), findsOneWidget);
    await _tap(tester, find.text('Kofar Mata (1 activity)'));

    expect(find.text('Radio jingle'), findsOneWidget);
    expect(find.text('Community dialogue'), findsNothing);
  });

  testWidgets('the chosen community is remembered the next time the tool opens',
      (tester) async {
    // A worker who works one community all week should not re-choose it daily.
    final db = await _boot(tester, chosen: null);
    await seedTwoCommunities(db);
    await _open(tester);

    await _tap(tester, find.text('Tap to choose'));
    await _tap(tester, find.text('Kofar Mata (1 activity)'));
    expect(find.text('Community dialogue'), findsNothing);

    // Leave and come back through the router, as a worker would.
    await _open(tester);

    expect(find.text('Radio jingle'), findsOneWidget);
    expect(find.text('Community dialogue'), findsNothing);
  });

  testWidgets('a remembered community whose activities have gone asks again',
      (tester) async {
    // It must not open onto an empty screen the worker did not ask for, for a
    // reason nothing on it explains — and it must not answer with somebody else's
    // community either, which is what falling back to "all" would do.
    final db = await _boot(tester, chosen: null);
    await seedTwoCommunities(db);
    await _open(tester);
    await _tap(tester, find.text('Tap to choose'));
    await _tap(tester, find.text('Kofar Mata (1 activity)'));

    await (db.delete(db.trackerRows)..where((t) => t.rowId.equals('row-2'))).go();
    await _open(tester);

    expect(find.textContaining('Choose a community'), findsOneWidget);
    expect(find.text('Community dialogue'), findsNothing);
  });

  testWidgets('a community opens its own activities, and says how many',
      (tester) async {
    final db = await _boot(tester);
    await _seedRow(db);
    // A second community with a row of its own, so "scoped" means something.
    await db.into(db.communities).insert(CommunitiesCompanion.insert(
          id: 'comm-2',
          serverId: const Value('comm-2'),
          projectId: 'project-1',
          settlementName: 'Kofar Mata',
          payloadJson: '{}',
          syncState: SubmissionState.synced.name,
          capturedAt: DateTime(2026, 8, 1),
        ));
    await _seedRow(db, rowId: 'row-2', activity: 'Radio jingle', communityId: 'comm-2');

    await _openAt(tester, '/communities/comm-1');
    await _tap(tester, find.textContaining('1 activity'));

    expect(find.text('Community dialogue'), findsOneWidget);
    expect(find.text('Radio jingle'), findsNothing,
        reason: 'the other community\'s row must not appear in this one\'s list');
  });

  testWidgets('the community filter can be cleared, and its empty state is not the global one',
      (tester) async {
    final db = await _boot(tester);
    await db.into(db.communities).insert(CommunitiesCompanion.insert(
          id: 'comm-2',
          serverId: const Value('comm-2'),
          projectId: 'project-1',
          settlementName: 'Kofar Mata',
          payloadJson: '{}',
          syncState: SubmissionState.synced.name,
          capturedAt: DateTime(2026, 8, 1),
        ));
    await _seedRow(db); // belongs to comm-1, so comm-2 is empty

    await _openAt(tester, '/tool/mon-01?community=comm-2');

    // Not `trackerEmpty` — "for your communities" is the wrong sentence inside one.
    expect(find.textContaining('for this community'), findsOneWidget);
    expect(find.text('Community dialogue'), findsNothing);

    await _tap(tester, find.text('Show all communities'));

    expect(find.text('Community dialogue'), findsOneWidget);
  });

  testWidgets('the Mine filter narrows without hiding anything by default',
      (tester) async {
    final db = await _boot(tester);
    await _seedRow(db, responsible: 'Amina Bello');
    await _seedRow(db,
        rowId: 'row-2',
        activity: 'Radio jingle briefing',
        responsible: 'Musa Sani');
    await _open(tester);

    // Off by default: every row in scope is listed, because a name guess must
    // never be what decides whether somebody sees their own work.
    expect(find.text('Community dialogue'), findsOneWidget);
    expect(find.text('Radio jingle briefing'), findsOneWidget);

    await _tap(tester, find.text('Mine'));

    // `configureReadyDevice` signs in as the test worker, whose name does not
    // match either row — so the filter empties the list and says how to undo it,
    // rather than looking like the rows are gone.
    expect(find.textContaining('Turn off the filter'), findsOneWidget);
  });

  testWidgets('an unsent change can be discarded, leaving the server row',
      (tester) async {
    final db = await _boot(tester);
    await _seedRow(db);
    await _open(tester);

    await _tap(tester, find.text('Community dialogue'));
    await _tap(tester, find.text('Ongoing'));
    await _tap(tester, find.text('Save update'));
    expect(await db.select(db.outboxEntries).get(), hasLength(1));

    await _tap(tester, find.text('Discard my change'));

    expect(await db.select(db.submissions).get(), isEmpty);
    expect(await db.select(db.outboxEntries).get(), isEmpty);
    expect(find.text('Planned'), findsOneWidget);
  });
}
