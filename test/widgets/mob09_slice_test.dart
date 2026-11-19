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
import 'package:smart_commr/features/auth/data/auth_repository.dart';
import 'package:smart_commr/features/capture/presentation/field_view.dart';

import '../helpers/boot.dart';

/// The MOB-09 vertical slice (BUILD_PLAN 7.1–7.3), driven through the REAL
/// composition root against the **production document** from the golden
/// corpus — `sectioned` mode, eight sections, two of them `computed`.
///
/// What the phase promises and this test holds to: Section H derives the
/// sector deficits from sections A–G with no network and no server, the
/// ranking has to be *confirmed* by a person before the assessment can be
/// sent, an edit to A–G that changes the picture demands re-confirmation, and
/// a reordering is only recorded — with its justification — once the worker
/// actually moves something.
///
/// The scoring numbers themselves are pinned against the backend's shared
/// corpus in `test/core/needs_scoring_conformance_test.dart`; this test is
/// about the flow around them.
const _optionLists = <String, List<(String, String)>>{
  'yes_no': [('yes', 'Yes'), ('no', 'No')],
  'facility_functionality': [
    ('functional', 'Functional'),
    ('non_functional', 'Non-functional'),
  ],
  'common_diseases': [
    ('malaria', 'Malaria'),
    ('cholera', 'Cholera'),
    ('measles', 'Measles'),
  ],
  'water_sources': [
    ('borehole', 'Borehole'),
    ('unprotected_well', 'Unprotected well'),
  ],
  'water_reliability': [
    ('reliable', 'Reliable'),
    ('unreliable', 'Unreliable'),
  ],
  'sanitation_status': [
    ('improved', 'Improved sanitation'),
    ('open_defecation', 'Open defecation'),
  ],
  'school_status': [
    ('functional', 'Functional'),
    ('non_functional', 'Non-Functional'),
  ],
  'economic_activities': [
    ('agriculture', 'Agriculture'),
    ('unemployed', 'Unemployed'),
  ],
};

Future<void> _boot(WidgetTester tester, {String? locale, String? fullName}) async {
  // Section H holds five bars, a notice card, a five-row drag list and a
  // justification box. A tall surface builds the whole section so assertions
  // are about behaviour rather than about what a ListView bothered to build;
  // real phone height is judged on hardware (docs/TESTING_GUIDE.md).
  tester.view.physicalSize = const Size(1200, 4400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice(locale: locale);
  final db = getIt<AppDatabase>();

  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'mob09_needs',
        version: 1,
        schemaJson:
            File('test/golden/rendering/documents/mob09_needs.v1.json')
                .readAsStringSync(),
        receivedAt: DateTime.now(),
      ));
  await db.into(db.refProjects).insert(RefProjectsCompanion.insert(
        id: 'project-1',
        name: 'Polio Outreach Kano',
      ));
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

  if (fullName != null) {
    await db.kvPut(
      AuthRepository.sessionUserKey,
      jsonEncode({'id': 'user-1', 'full_name': fullName}),
    );
  }

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
}

Future<void> _openTool(WidgetTester tester) async {
  unawaited(getIt<GoRouter>().push('/tool/mob-09'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

/// Answers one Yes/No question by its label.
///
/// Position would be the obvious way and is the wrong one: every question in
/// these sections renders the same two words, so `find.text('No').at(3)`
/// encodes the document's field order into the test and breaks silently when
/// the backend reorders a section. `FieldView` is the one widget that wraps
/// exactly one field, so scoping through it ties the answer to the question.
Future<void> _answer(
  WidgetTester tester,
  String question,
  String answer,
) async {
  final field = find
      .ancestor(of: find.text(question), matching: find.byType(FieldView))
      .first;
  await _tap(tester, find.descendant(of: field, matching: find.text(answer)));
}

/// Opens a section from the Hub, runs [body], then comes back.
Future<void> _inSection(
  WidgetTester tester,
  String section,
  Future<void> Function() body,
) async {
  await _tap(tester, find.text(section));
  await body();
  await _tap(tester, find.byTooltip('Back'));
}

/// The payload as it stands in the encrypted draft row — the only honest
/// readout. Asserting on the screen would prove the screen agrees with
/// itself; what has to be true is that the record on disk is right.
Future<Map<String, dynamic>> _draft() async {
  final db = getIt<AppDatabase>();
  final row = await db.select(db.submissions).getSingle();
  return jsonDecode(row.payloadJson) as Map<String, dynamic>;
}

void main() {
  setUp(() => getIt.reset());

  testWidgets('Section H says nothing until sections A–G do', (tester) async {
    await _boot(tester);
    await _openTool(tester);

    await _tap(tester, find.text('Priority ranking'));

    // A blank assessment already scores a WASH deficit (nothing selected reads
    // as "no improved source"), so the one thing Section H must NOT do is
    // present that as this community's worst problem.
    expect(find.text('No scores yet'), findsOneWidget);
    expect(
      find.text('Answer the sector sections first — the priorities are worked '
          'out from those answers.'),
      findsOneWidget,
    );
    expect(find.text('Confirm priorities'), findsNothing);
    // Nothing derived means nothing written.
    final payload = await _draft();
    expect(payload.containsKey('suggested_ranking'), isFalse);
    expect(payload.containsKey('normalized'), isFalse);
  });

  testWidgets('the deficits derive from A–G and must be confirmed by a person',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);

    // Protection is the worst sector here — every one of its five questions is
    // a gap, so 10/10 — while Health loses only its facility (3/8, because a
    // community with no facility is not asked whether it works).
    await _inSection(tester, 'Protection', () async {
      await _answer(tester, 'Child protection concerns?', 'Yes');
      await _answer(tester, 'GBV present?', 'Yes');
      await _answer(tester, 'Protection mechanisms exist?', 'No');
      await _answer(tester, 'Rights awareness?', 'No');
      await _answer(tester, 'Safety & security adequate?', 'No');
    });
    await _inSection(tester, 'Health', () async {
      await _answer(tester, 'Health facility available?', 'No');
    });

    await _tap(tester, find.text('Priority ranking'));

    // The bars are on screen, worst first, with the deficit stated in words.
    expect(find.text('100% gap'), findsOneWidget);
    expect(find.text('Priority 1'), findsOneWidget);
    expect(find.text('Confirm the suggested priorities'), findsOneWidget);

    // Derived but NOT yet recorded: the server compares the device's numbers
    // against its own and flags the record when they differ, so the figure it
    // receives has to be one a person actually read.
    expect((await _draft()).containsKey('suggested_ranking'), isFalse);

    await _tap(tester, find.text('Confirm priorities'));

    final payload = await _draft();
    expect(payload['suggested_ranking'], isA<List<dynamic>>());
    expect((payload['suggested_ranking'] as List).first, 'protection');
    // The numbers and the weight-set version travel with the ranking, which is
    // what lets the server re-score under the same weights.
    expect((payload['normalized'] as Map)['protection'], 1.0);
    expect(payload['weightset_version'], 1);
    expect(find.text('Priorities confirmed'), findsOneWidget);
  });

  testWidgets('an unconfirmed ranking blocks Send, and says so on the field',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);

    await _inSection(tester, 'Protection', () async {
      await _answer(tester, 'GBV present?', 'Yes');
    });

    await _tap(tester, find.text('Send'));
    await tester.pumpAndSettle();

    // Refused, and the Hub says which section is unfinished — a Submit that
    // silently does nothing is the worst version of this.
    expect(await getIt<AppDatabase>().select(getIt<AppDatabase>().submissions)
        .getSingle().then((r) => r.state), SubmissionState.draft.name);
    expect(find.text('1 missing'), findsWidgets);

    await _tap(tester, find.text('Priority ranking'));
    expect(find.text('Confirm the suggested priorities'), findsWidgets);
  });

  testWidgets('editing A–G after confirming demands re-confirmation',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);

    await _inSection(tester, 'Protection', () async {
      await _answer(tester, 'GBV present?', 'Yes'); // protection 3/10
    });
    await _tap(tester, find.text('Priority ranking'));
    await _tap(tester, find.text('Confirm priorities'));
    expect(find.text('Priorities confirmed'), findsOneWidget);
    expect((await _draft())['suggested_ranking'], ['protection', 'wash', 'health', 'education', 'livelihood']);

    await _tap(tester, find.byTooltip('Back'));

    // Now make Education the worst sector, which changes the suggested order.
    await _inSection(tester, 'Education', () async {
      await _answer(tester, 'Schools available?', 'No');
      await _answer(tester, 'Teachers available?', 'No');
      await _answer(tester, 'Learning resources available?', 'No');
    });

    await _tap(tester, find.text('Priority ranking'));
    expect(find.text('The scores have changed'), findsOneWidget);
    expect(find.text('Priorities confirmed'), findsNothing);

    // The stored ranking is still the old one until the worker reads the new
    // one — a score that re-derived itself into the payload would be a number
    // nobody had seen.
    expect((await _draft())['suggested_ranking'].first, 'protection');

    await _tap(tester, find.text('Confirm priorities'));
    expect((await _draft())['suggested_ranking'].first, 'education');
  });

  testWidgets('a reordering is recorded only when the order really changes, '
      'and then it needs a reason', (tester) async {
    await _boot(tester);
    await _openTool(tester);

    await _inSection(tester, 'Protection', () async {
      await _answer(tester, 'GBV present?', 'Yes');
    });
    await _tap(tester, find.text('Priority ranking'));
    await _tap(tester, find.text('Confirm priorities'));

    // No override yet, so the document's own `visible_when` keeps the
    // justification box hidden.
    expect(find.text('Override justification'), findsNothing);
    expect((await _draft()).containsKey('final_ranking'), isFalse);

    // Drag the second sector above the first. A single `tester.drag` does not
    // drive ReorderableListView — it needs the pointer to move in steps so the
    // list can pick the item up, decide a new slot and settle into it.
    final handles = find.byIcon(Icons.drag_handle_rounded);
    final gesture = await tester.startGesture(tester.getCenter(handles.at(1)));
    await tester.pump(const Duration(milliseconds: 200));
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(0, -12));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await gesture.up();
    await tester.pumpAndSettle();

    final payload = await _draft();
    expect(payload['final_ranking'], isA<List<dynamic>>());
    expect((payload['final_ranking'] as List).first, 'wash');
    // The box appears because the override exists, not because the screen was
    // opened — and it is now required.
    expect(find.text('Override justification'), findsOneWidget);
    expect(find.text('Say why you changed the order'), findsNothing);

    // Done refuses while the reason is missing, and says so on the field that
    // caused it rather than in a dialog that names nothing.
    await _tap(tester, find.text('Done'));
    expect(find.text('Say why you changed the order'), findsOneWidget);

    // Restoring the suggestion drops the override *and* the reason it existed
    // to explain, so a form cannot be left demanding a reason for nothing.
    await _tap(tester, find.text('Restore the suggested order'));
    final restored = await _draft();
    expect(restored.containsKey('final_ranking'), isFalse);
    expect(restored.containsKey('override_justification'), isFalse);
    expect(find.text('Override justification'), findsNothing);
  });

  testWidgets('completed-by fills the name from the session, not the '
      'designation', (tester) async {
    await _boot(tester, fullName: 'Test Worker');
    await _openTool(tester);

    // MOB-09 publishes completed_by as a GROUP of name/designation, where
    // MOB-07 publishes a single text property — the augmentation handles both
    // and only ever knows the name.
    final completed = (await _draft())['completed_by'] as Map<String, dynamic>?;
    expect(completed?['name'], 'Test Worker');
    expect(completed?.containsKey('designation'), isFalse);
  });
}
