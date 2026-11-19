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
import 'package:smart_commr/core/widgets/fields/app_date_field.dart';
import 'package:smart_commr/core/widgets/suggestion_chips.dart';
import 'package:smart_commr/features/auth/data/auth_repository.dart';

import '../helpers/boot.dart';

/// The MOB-12 vertical slice (BUILD_PLAN 8.2) against the **published
/// document**: repeatable problem rows whose root-causes field offers the causes
/// this community's problem tree already names (M-MOB12-010).
///
/// The offers come from the device's own MOB-11 captures, not the server's
/// approved trees: the chain the workbook draws is one facilitation session,
/// and the tree from this morning has neither approval nor signal behind it.
const _optionLists = <String, List<(String, String)>>{
  'problem_category': [
    ('social', 'Social'),
    ('institutional', 'Institutional'),
    ('technical', 'Technical'),
  ],
  'priority_level': [
    ('high', 'High'),
    ('medium', 'Medium'),
    ('low', 'Low'),
  ],
};

Map<String, dynamic> _treePayload(String community) => {
      'community': community,
      'core_problem': 'Low immunization coverage',
      'root_causes': [
        {
          'text': 'Vaccine hesitancy',
          'children': [{'text': 'Rumours about side effects'}],
        },
        {'text': 'Distance to the clinic'},
      ],
      'effects': [{'text': 'Outbreaks'}],
    };

Future<void> _boot(
  WidgetTester tester, {
  bool withTree = true,

  /// A tree still being written — excluded from the offers, exactly as MOB-10's
  /// assessment picker excludes drafts.
  bool treeIsDraft = false,

  /// A tree belonging to a different community.
  String treeCommunity = 'community-1',
}) async {
  tester.view.physicalSize = const Size(1200, 5200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();

  for (final code in ['mob12_problem_analysis', 'mob11_problem_tree']) {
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
  for (final (id, name) in [
    ('community-1', 'Dawakin Kudu'),
    ('community-2', 'Gezawa'),
  ]) {
    await db.into(db.communities).insert(CommunitiesCompanion.insert(
          id: id,
          // Approved: the only kind a community picker offers, since a
          // Community exists server-side only once a supervisor has approved
          // the MOB-04 that produced it.
          serverId: Value(id),
          projectId: 'project-1',
          settlementName: name,
          payloadJson: '{}',
          syncState: SubmissionState.queued.name,
          capturedAt: DateTime.now(),
        ));
  }

  if (withTree) {
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'tree-1',
          toolCode: 'mob11_problem_tree',
          formVersion: 1,
          communityId: Value(treeCommunity),
          projectId: const Value('project-1'),
          payloadJson: jsonEncode(_treePayload(treeCommunity)),
          state: treeIsDraft
              ? SubmissionState.draft.name
              : SubmissionState.queued.name,
          capturedAt: DateTime.utc(2026, 7, 30),
          seq: 1,
          updatedAt: DateTime.utc(2026, 7, 30),
        ));
  }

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

  await db.kvPut(
    AuthRepository.sessionUserKey,
    jsonEncode({'id': 'user-1', 'full_name': 'Amina Bello'}),
  );

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
}

Future<void> _openTool(WidgetTester tester) async {
  unawaited(getIt<GoRouter>().push('/tool/mob-12'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

Future<void> _pickCommunity(WidgetTester tester, String name) async {
  await _tap(tester, find.text('Community'));
  await _tap(tester, find.text(name));
}

/// Opens the first problem row's own screen.
Future<void> _openRow(WidgetTester tester) async {
  await _tap(tester, find.text('Add Problems'));
}

Future<Map<String, dynamic>> _draft() async {
  final db = getIt<AppDatabase>();
  final row = await (db.select(db.submissions)
        ..where((t) => t.toolCode.equals('mob12_problem_analysis')))
      .getSingle();
  return jsonDecode(row.payloadJson) as Map<String, dynamic>;
}

Map<String, dynamic> _firstRow(Map<String, dynamic> payload) =>
    ((payload['problems'] as List).first) as Map<String, dynamic>;

void main() {
  setUp(() => getIt.reset());

  testWidgets('a row is offered the community\'s tree causes, parent and '
      'sub-cause alike', (tester) async {
    await _boot(tester);
    await _openTool(tester);
    await _pickCommunity(tester, 'Dawakin Kudu');
    await _openRow(tester);

    expect(
      find.text("From this community's problem tree"),
      findsOneWidget,
    );
    // Flattened the way the server flattens it: a cause, then its children.
    expect(find.text('Vaccine hesitancy'), findsOneWidget);
    expect(find.text('Rumours about side effects'), findsOneWidget);
    expect(find.text('Distance to the clinic'), findsOneWidget);
  });

  testWidgets('a second cause is added to the row, not put over the first',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);
    await _pickCommunity(tester, 'Dawakin Kudu');
    await _openRow(tester);

    await _tap(tester, find.text('Vaccine hesitancy'));
    await _tap(tester, find.text('Distance to the clinic'));

    // One longtext holds both, because a problem routinely has more than one
    // cause and taking a second chip must not throw the first away.
    expect(
      _firstRow(await _draft())['root_causes'],
      'Vaccine hesitancy; Distance to the clinic',
    );
    // A cause already in the row is no longer offered.
    expect(find.text('Vaccine hesitancy'), findsNothing);
  });

  testWidgets('another community\'s tree is not offered', (tester) async {
    await _boot(tester, treeCommunity: 'community-2');
    await _openTool(tester);
    await _pickCommunity(tester, 'Dawakin Kudu');
    await _openRow(tester);

    // M-SYS-010 in miniature: one community's answers never appear under
    // another's name.
    expect(find.byType(SuggestionChips), findsNothing);
  });

  testWidgets('a tree still being written is nobody\'s answer yet',
      (tester) async {
    await _boot(tester, treeIsDraft: true);
    await _openTool(tester);
    await _pickCommunity(tester, 'Dawakin Kudu');
    await _openRow(tester);

    // Drafts are excluded, exactly as MOB-10's assessment picker excludes them.
    expect(find.byType(SuggestionChips), findsNothing);
  });

  testWidgets('timeline is a date picker, as the field contract asks',
      (tester) async {
    // The document published `widget: text` until the backend fix that came
    // with this phase; a row's timeline is a date the work is chased against.
    await _boot(tester, withTree: false);
    await _openTool(tester);
    await _openRow(tester);

    expect(
      find.descendant(
        of: find.byType(AppDateField),
        matching: find.text('Timeline'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('completed_by arrives from the session, because the document '
      'now requires it', (tester) async {
    await _boot(tester, withTree: false);
    await _openTool(tester);

    // Editable, not read-only: a shared handset is the normal case.
    expect(find.text('Amina Bello'), findsOneWidget);
    expect((await _draft())['completed_by'], 'Amina Bello');
  });
}
