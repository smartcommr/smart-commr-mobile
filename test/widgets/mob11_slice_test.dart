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
import 'package:smart_commr/core/widgets/suggestion_chips.dart';
import 'package:smart_commr/features/problems/presentation/problem_tree_view.dart';

import '../helpers/boot.dart';

/// The MOB-11 vertical slice (BUILD_PLAN 8.1), driven through the REAL
/// composition root against the **published document** from the golden corpus.
///
/// MOB-11 is the first document in the corpus with a repeatable **inside** a
/// repeatable — a cause and its sub-causes — so the first thing this holds is
/// that two levels actually work on a device, not just in the parser. The rest
/// is what a document cannot say: the core problem offered from the community's
/// top prioritized need, and the tree drawn as a tree.
Future<void> _boot(
  WidgetTester tester, {
  /// A MOB-10 prioritization already on this device for the same community.
  bool withPrioritization = true,

  /// A MOB-09 assessment but no prioritization — the fallback source.
  bool withAssessmentOnly = false,
}) async {
  // Tall surface so the whole `form`-mode document is built and the assertions
  // are about behaviour, not about what a ListView bothered to lay out (the
  // Phase 6 technique). The Hausa gate keeps the real-height question.
  tester.view.physicalSize = const Size(1200, 5200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();

  for (final code in ['mob11_problem_tree', 'mob10_prioritization']) {
    await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
          code: code,
          version: 1,
          schemaJson:
              File('test/golden/rendering/documents/$code.v1.json')
                  .readAsStringSync(),
          receivedAt: DateTime.now(),
        ));
  }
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

  if (withPrioritization) {
    // Two needs, and the ranking rule — not capture order — decides which is
    // top: "No safe space for girls" is captured second and scores 5 against
    // the roof's 3.
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'prioritization-1',
          toolCode: 'mob10_prioritization',
          formVersion: 1,
          communityId: const Value('community-1'),
          projectId: const Value('project-1'),
          payloadJson: jsonEncode({
            'community': 'community-1',
            'assessment': 'assessment-1',
            'items': [
              {
                'need': 'The primary school has no roof',
                'sector': 'education',
                'negative_impact': 'medium',
                'actionable': 'no',
                'resources': 'need',
              },
              {
                'need': 'No safe space for girls',
                'sector': 'protection',
                'negative_impact': 'high',
                'actionable': 'yes',
                'resources': 'available',
              },
            ],
          }),
          state: SubmissionState.queued.name,
          capturedAt: DateTime.utc(2026, 7, 28),
          seq: 2,
          updatedAt: DateTime.utc(2026, 7, 28),
        ));
  }

  if (withAssessmentOnly) {
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'assessment-1',
          toolCode: 'mob09_needs',
          formVersion: 1,
          communityId: const Value('community-1'),
          projectId: const Value('project-1'),
          payloadJson: jsonEncode({
            'community': 'community-1',
            'final_ranking': ['wash', 'education'],
            'identified_needs': {
              'wash': 'The only borehole is broken',
              'education': 'The primary school has no roof',
            },
          }),
          state: SubmissionState.queued.name,
          capturedAt: DateTime.utc(2026, 7, 20),
          seq: 1,
          updatedAt: DateTime.utc(2026, 7, 20),
        ));
  }

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
}

Future<void> _openTool(WidgetTester tester) async {
  unawaited(getIt<GoRouter>().push('/tool/mob-11'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

/// Picks the community, which every offer on this form depends on.
Future<void> _pickCommunity(WidgetTester tester) async {
  await _tap(tester, find.text('Community'));
  await _tap(tester, find.text('Dawakin Kudu'));
}

Future<void> _typeInto(
  WidgetTester tester,
  Finder field,
  String text,
) async {
  await tester.ensureVisible(field);
  await tester.enterText(field, text);
  await tester.pumpAndSettle();
}

/// The MOB-11 draft on disk — what would actually be sent.
Future<Map<String, dynamic>> _draft() async {
  final db = getIt<AppDatabase>();
  final row = await (db.select(db.submissions)
        ..where((t) => t.toolCode.equals('mob11_problem_tree')))
      .getSingle();
  return jsonDecode(row.payloadJson) as Map<String, dynamic>;
}

void main() {
  setUp(() => getIt.reset());

  testWidgets('a cause carries its own sub-causes — a repeatable inside a '
      'repeatable, which no earlier document had', (tester) async {
    await _boot(tester, withPrioritization: false);
    await _openTool(tester);

    await _tap(tester, find.text('Add Root cause'));
    await _typeInto(
      tester,
      find.byType(TextField).first,
      'Vaccine hesitancy',
    );

    // Inside the cause's own screen there is a second add-card list: the one
    // sub-level M-MOB11-010 allows.
    await _tap(tester, find.text('Add Deeper cause'));
    await _typeInto(tester, find.byType(TextField).first, 'Rumours');
    await _tap(tester, find.text('Done'));
    await _tap(tester, find.text('Done'));

    final causes = (await _draft())['root_causes'] as List;
    expect(causes, hasLength(1));
    final cause = causes.single as Map<String, dynamic>;
    expect(cause['text'], 'Vaccine hesitancy');
    expect(
      (cause['children'] as List).single,
      containsPair('text', 'Rumours'),
    );
  });

  testWidgets('the core problem is offered from the community\'s top '
      'prioritized need, and only into a blank', (tester) async {
    await _boot(tester);
    await _openTool(tester);
    await _pickCommunity(tester);

    // The offer says where it came from — a worker deciding whether to take it
    // needs to know who is proposing it.
    expect(find.byType(SuggestionChips), findsOneWidget);
    expect(
      find.text("This community's top priority need"),
      findsOneWidget,
    );
    // The ranking rule chose this, not capture order.
    expect(find.text('No safe space for girls'), findsOneWidget);

    await _tap(tester, find.text('No safe space for girls'));
    expect((await _draft())['core_problem'], 'No safe space for girls');

    // Taken, the offer goes away: a chip sitting under a written answer invites
    // a tap that silently replaces the worker's own sentence.
    expect(find.byType(SuggestionChips), findsNothing);
  });

  testWidgets('with no prioritization the assessment\'s own top line is '
      'offered instead', (tester) async {
    await _boot(tester, withPrioritization: false, withAssessmentOnly: true);
    await _openTool(tester);
    await _pickCommunity(tester);

    // `final_ranking` puts WASH first, so its identified need is the offer.
    expect(find.text('The only borehole is broken'), findsOneWidget);
  });

  testWidgets('nothing is offered for a community that has decided nothing',
      (tester) async {
    await _boot(tester, withPrioritization: false);
    await _openTool(tester);
    await _pickCommunity(tester);

    expect(find.byType(SuggestionChips), findsNothing);
  });

  testWidgets('the tree draws itself: effects above, core problem in the '
      'middle, causes below', (tester) async {
    await _boot(tester, withPrioritization: false);
    await _openTool(tester);

    // Nothing captured yet, so there is nothing to show a picture of.
    expect(find.text('See the problem tree'), findsNothing);

    await _typeInto(
      tester,
      find.byType(TextField).first,
      'Low immunization coverage',
    );
    // A silent autosave does not rebuild the form, so the way in appears once
    // something structural happens — here, adding the first cause.
    await _tap(tester, find.text('Add Root cause'));
    await _typeInto(tester, find.byType(TextField).first, 'Vaccine hesitancy');
    await _tap(tester, find.text('Done'));

    await _tap(tester, find.text('See the problem tree'));
    expect(find.byType(ProblemTreeView), findsOneWidget);

    final canopy = tester.getCenter(find.text('What this leads to'));
    final trunk = tester.getCenter(find.text('Core problem'));
    final roots = tester.getCenter(find.text('What causes it'));
    expect(canopy.dy, lessThan(trunk.dy));
    expect(trunk.dy, lessThan(roots.dy));

    // The trunk shows the answer, and each limb says it is still empty rather
    // than showing a blank space.
    expect(
      find.descendant(
        of: find.byType(ProblemTreeView),
        matching: find.text('Low immunization coverage'),
      ),
      findsOneWidget,
    );
    expect(find.text('Vaccine hesitancy'), findsOneWidget);
    // The empty limb says it is empty rather than showing a blank space, so the
    // shape of the tool stays legible while it is half built.
    expect(find.text('No effects added yet'), findsOneWidget);
  });

  testWidgets('a tree with no community cannot be sent — the document now '
      'says so', (tester) async {
    await _boot(tester, withPrioritization: false);
    await _openTool(tester);

    await _typeInto(
      tester,
      find.byType(TextField).first,
      'Low immunization coverage',
    );
    await _tap(tester, find.text('Add Root cause'));
    await _typeInto(tester, find.byType(TextField).first, 'Vaccine hesitancy');
    await _tap(tester, find.text('Done'));
    await _tap(tester, find.text('Add Effect'));
    await _typeInto(tester, find.byType(TextField).first, 'Outbreaks');
    await _tap(tester, find.text('Done'));

    await _tap(tester, find.text('Send'));

    // Still a draft: the server would have accepted this record, approved it,
    // and dropped it with a log line (the D7 fix in the backend).
    final db = getIt<AppDatabase>();
    final row = await (db.select(db.submissions)
          ..where((t) => t.toolCode.equals('mob11_problem_tree')))
        .getSingle();
    expect(row.state, SubmissionState.draft.name);
    expect(find.text('This answer is needed'), findsWidgets);
  });
}
