import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/seed_loader.dart';

import '../helpers/boot.dart';

/// The MOB-08 vertical slice (BUILD_PLAN 13.1), driven through the REAL
/// composition root against the **production document** from the golden corpus.
///
/// MOB-08 is a web-owned grid; this adds *one activity* to it. That shape is the
/// whole reason the tool costs almost no Dart: because the activity goes through the
/// ordinary review gate, it is an ordinary capture — one `submissions` row, one
/// `outbox_entries` row, and `PushService` does the rest. There is no mirror table
/// and no per-tool push code, and the tests below are the proof of that rather than
/// of anything bespoke.
///
/// What a supervisor's approval then does with it — append it to the community's
/// Action Plan, from where the MON-01 tracker sync picks it up — is the backend's
/// half and is covered there.
const _optionLists = <String, List<(String, String)>>{
  'plan_activity_status': [
    ('planned', 'Planned'),
    ('ongoing', 'Ongoing'),
    ('completed', 'Completed'),
    ('deferred', 'Deferred'),
  ],
};

Future<void> _boot(WidgetTester tester,
    {bool withSchema = true, bool seedSchemas = false}) async {
  // `form` mode, eleven fields in one scroll. A surface tall enough to hold the
  // whole form keeps the assertions about behaviour rather than about which rows a
  // ListView has bothered to build; real phone-height layout is judged on hardware.
  tester.view.physicalSize = const Size(1200, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();

  // Three states a device can be in, and each case here picks one: the document
  // delivered by sync (the default, read from the vendored corpus), the document from
  // the bundled seed alone, or no document at all.
  if (seedSchemas) {
    // `runAsync`, because the seed reads a real asset through `rootBundle` and a
    // widget test's fake-async zone never drains that — awaiting it directly
    // deadlocks the test rather than failing it.
    await tester.runAsync(() => SeedLoader(db).ensureSchemasSeeded());
  } else if (withSchema) {
    await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
          code: 'mob08_activity',
          version: 1,
          schemaJson: File('test/golden/rendering/documents/mob08_activity.v1.json').readAsStringSync(),
          receivedAt: DateTime.now(),
        ));
  }
  await db.into(db.refProjects).insert(RefProjectsCompanion.insert(
        id: 'project-1',
        name: 'Polio Outreach Kano',
      ));
  // The community picker is project-scoped and would otherwise be empty.
  await db.into(db.communities).insert(CommunitiesCompanion.insert(
        id: 'community-1',
        serverId: const Value('community-1'),
        projectId: 'project-1',
        settlementName: 'Dawakin Kudu',
        payloadJson: '{}',
        syncState: SubmissionState.queued.name,
        capturedAt: DateTime.now(),
      ));

  for (final entry in _optionLists.entries) {
    var order = 0;
    for (final (code, label) in entry.value) {
      await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
            listCode: entry.key,
            optionCode: code,
            labelEn: label,
            sortOrder: Value(order++),
          ));
    }
  }

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
}

Future<void> _openTool(WidgetTester tester, {String? community}) async {
  final query = community == null ? '' : '?community=$community';
  unawaited(getIt<GoRouter>().push('/tool/mob-08$query'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

Future<void> _type(WidgetTester tester, Finder field, String text) async {
  await tester.ensureVisible(field.first);
  await tester.pumpAndSettle();
  await tester.enterText(field.first, text);
  await tester.pumpAndSettle();
}

Finder _textField(String label) => find.descendant(
      of: find.ancestor(of: find.text(label), matching: find.byType(MergeSemantics)).first,
      matching: find.byType(TextFormField),
    );

Future<void> _send(WidgetTester tester) async {
  await _tap(tester, find.text('Send'));
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

Future<void> _fillActivity(WidgetTester tester) async {
  await _type(tester, _textField('Activity'), 'Door-to-door sensitisation');
  await _tap(tester, find.text('Planned'));
}

/// Retires an option item the way a sync does — the row stays, `active` flips.
Future<void> _retire(WidgetTester tester, String code) async {
  final db = getIt<AppDatabase>();
  await (db.update(db.optionItems)
        ..where((t) => t.optionCode.equals(code)))
      .write(const OptionItemsCompanion(active: Value(false)));
  await tester.pumpAndSettle();
}

Future<void> _scrollToStatus(WidgetTester tester) async {
  await tester.ensureVisible(find.text('Status').first);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => getIt.reset());

  testWidgets('the tool renders from the published document', (tester) async {
    await _boot(tester);
    await _openTool(tester, community: 'community-1');

    // Every MOB-08 column a field worker fills, and nothing the grid owns.
    expect(find.text('Activity'), findsWidgets);
    expect(find.text('Objective'), findsWidgets);
    expect(find.text('Responsible person / team'), findsWidgets);
    expect(find.text('Timeline'), findsWidgets);
    expect(find.text('Means of verification'), findsWidgets);
    // Status codes come from the shared refdata list, not from the document.
    expect(find.text('Planned'), findsWidgets);
    expect(find.text('Ongoing'), findsWidgets);
  });

  testWidgets('renders from the bundled seed alone, with nothing ever synced',
      (tester) async {
    // The state a fresh install is in. Before the seed existed, a device that had not
    // pulled `/sync/schemas` opened this tool onto "This tool arrives in build phase
    // 13" — of a tool that is built and published. The other cases here insert the
    // corpus file by hand, so only this one proves the shipped asset is enough.
    await _boot(tester, seedSchemas: true);
    await _openTool(tester, community: 'community-1');

    expect(find.text('Activity'), findsWidgets);
    expect(find.textContaining('build phase'), findsNothing);
  });

  testWidgets('a tool the device has no document for says a sync brings it, not that it is unbuilt',
      (tester) async {
    // Still reachable after the seed: a tool published after this build shipped. The
    // sentence has to be about the device, not about the roadmap.
    await _boot(tester, withSchema: false);
    await _openTool(tester, community: 'community-1');

    expect(find.textContaining('arrives with the next sync'), findsOneWidget);
    expect(find.textContaining('build phase'), findsNothing);
  });

  testWidgets('a submitted activity is queued for sync with the right shape', (tester) async {
    await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _fillActivity(tester);
    await _send(tester);

    final db = getIt<AppDatabase>();
    final submission = await (db.select(db.submissions)..limit(1)).getSingle();
    expect(submission.toolCode, 'mob08_activity');
    expect(submission.formVersion, 1);
    expect(submission.state, SubmissionState.queued.name);
    expect(submission.communityId, 'community-1');
    expect(submission.seq, isNotNull);

    // One outbox row, so the generic PushService carries it — no second channel.
    final outbox = await db.select(db.outboxEntries).get();
    expect(outbox, hasLength(1));
    expect(outbox.first.submissionId, submission.id);
    expect(outbox.first.batchNo, isNull);

    final payload = jsonDecode(submission.payloadJson) as Map<String, dynamic>;
    expect(payload['activity'], 'Door-to-door sensitisation');
    expect(payload['status'], 'planned');
    expect(payload['community'], 'community-1');
  });

  testWidgets('the payload carries only the four-and-eleven keys the document pins', (tester) async {
    await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _fillActivity(tester);
    await _send(tester);

    final db = getIt<AppDatabase>();
    final submission = await (db.select(db.submissions)..limit(1)).getSingle();
    final payload = jsonDecode(submission.payloadJson) as Map<String, dynamic>;

    // The document is additionalProperties:false, so a stray key is a hard
    // rejection at ingest — and `row_id` / `provenance` are the *server's* to mint,
    // never a handset's to claim.
    const allowed = {
      'community',
      'activity',
      'objective',
      'responsible_person_team',
      'resources_needed',
      'partners_stakeholders',
      'timeline',
      'expected_outcome',
      'key_indicators',
      'status',
      'mov',
    };
    expect(payload.keys.toSet().difference(allowed), isEmpty);
    expect(payload.containsKey('row_id'), isFalse);
    expect(payload.containsKey('provenance'), isFalse);
  });

  testWidgets('an activity with no name cannot be sent', (tester) async {
    await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _tap(tester, find.text('Planned'));
    await _send(tester);

    // `activity` is required (minLength 1), and the refusal has to be visible —
    // a rule seam whose refusal no widget renders is the bug, not the rule.
    final db = getIt<AppDatabase>();
    final queued = await (db.select(db.submissions)..where((t) => t.state.equals(SubmissionState.queued.name))).get();
    expect(queued, isEmpty);
  });

  testWidgets('a draft resumed after a project switch stays in its own project',
      (tester) async {
    // A submission is stamped when its **draft** is made, and
    // `DraftRepository._adoptProject` deliberately never re-stamps it. So a
    // draft outlives the project chip: start a capture in one project, switch,
    // and "Continue" hands the draft back under a project it does not belong to.
    //
    // Scoping the pickers to the *active* project let the two disagree. The
    // worker was offered the new project's communities while the record kept
    // the old project's stamp, and the server takes that: it resolves the plan
    // from `community` alone, so the activity edited the right community's plan
    // while being filed under a project that has nothing to do with it — wrong
    // for every reader of `project_id`, the review queue's scope check first
    // among them, which decides who is allowed to see it at all.
    //
    // The pickers follow the draft, so what a worker may name and what the
    // record will be stamped with cannot come apart.
    await _boot(tester);
    await _openTool(tester);
    await _type(tester, _textField('Activity'), 'Night market vaccination stand');

    getIt<GoRouter>().pop();
    await tester.pumpAndSettle();

    final db = getIt<AppDatabase>();
    await db.into(db.communities).insert(CommunitiesCompanion.insert(
          id: 'community-2',
          serverId: const Value('community-2'),
          projectId: 'project-2',
          settlementName: 'Rimin Gado',
          payloadJson: '{}',
          syncState: SubmissionState.queued.name,
          capturedAt: DateTime.now(),
        ));
    await activateTestProject(id: 'project-2', name: 'Measles Campaign Jigawa');

    await _openTool(tester);
    expect(find.text('Night market vaccination stand'), findsOneWidget,
        reason: 'the same draft, resumed');

    await _tap(tester, find.text('Community'));
    expect(find.text('Dawakin Kudu'), findsWidgets,
        reason: "the draft's own project is what it may name");
    expect(find.text('Rimin Gado'), findsNothing,
        reason: 'the project on the chip is not the project of this record');

    await tester.tap(find.text('Dawakin Kudu').last);
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Planned'));
    await _send(tester);

    final submission = await (db.select(db.submissions)..limit(1)).getSingle();
    expect(submission.projectId, 'project-1');
    expect(submission.communityId, 'community-1',
        reason: 'community and project agree, so the record is filable');
  });

  testWidgets('a retired option is not offered', (tester) async {
    await _boot(tester);
    await _retire(tester, 'deferred');
    await _openTool(tester, community: 'community-1');
    await _scrollToStatus(tester);

    expect(find.text('Planned'), findsOneWidget);
    expect(find.text('Deferred'), findsNothing,
        reason: 'a retired option is not an answer anyone may newly give');
  });

  testWidgets('a retired option still renders the answer that already holds it',
      (tester) async {
    // Retiring is defined to keep an existing answer readable while making it
    // unofferable — `delete_item` on the server says so in as many words. Only
    // the second half survived Phase 13.2: `choicesFor` builds from the
    // **active** list, and the `enumCodes` loop that used to put a missing code
    // back has nothing to iterate now that no bound property pins an enum. So a
    // status answered before the option was retired rendered as *nothing* — the
    // field read unanswered while the payload still carried the code, and the
    // worker either sent a value they thought they had cleared or overwrote one
    // they were never shown.
    //
    // The label was always there to read: `warmUp` filters `active` into
    // `_byList` only, so `_byCode` keeps the retired row and its labels.
    await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _type(tester, _textField('Activity'), 'Cold chain audit');
    await _scrollToStatus(tester);
    await _tap(tester, find.text('Deferred'));

    getIt<GoRouter>().pop();
    await tester.pumpAndSettle();
    await _retire(tester, 'deferred');

    await _openTool(tester, community: 'community-1');
    await _scrollToStatus(tester);
    expect(find.text('Deferred'), findsOneWidget,
        reason: "the worker's own answer, still readable");

    // And it is still the answer — sending it changes nothing about the record.
    await _send(tester);
    final db = getIt<AppDatabase>();
    final submission = await (db.select(db.submissions)..limit(1)).getSingle();
    final payload = jsonDecode(submission.payloadJson) as Map<String, dynamic>;
    expect(payload['status'], 'deferred');
  });
}
