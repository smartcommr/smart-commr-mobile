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
import 'package:smart_commr/features/capture/presentation/field_view.dart';
import 'package:smart_commr/features/needs/presentation/ranked_needs_view.dart';

import '../helpers/boot.dart';

/// The MOB-10 vertical slice (BUILD_PLAN 7.4), driven through the REAL
/// composition root against the **production document** from the golden
/// corpus — `wizard` mode, whose second section is a `step_per_item`
/// repeatable.
///
/// What the phase promises and this test holds to: step 0 picks a MOB-09
/// assessment that has never left the device, the needs it identified become
/// one wizard step each, and the result screen ranks them by the same rule the
/// server will re-run on approval.
const _optionLists = <String, List<(String, String)>>{
  'priority_sectors': [
    ('health', 'Health'),
    ('wash', 'WASH'),
    ('education', 'Education'),
  ],
  'impact_level': [('low', 'Low'), ('medium', 'Medium'), ('high', 'High')],
  'actionable': [('yes', 'Yes'), ('no', 'No')],
  'resource_availability': [('available', 'Available'), ('need', 'Need')],
};

/// A MOB-09 assessment already captured on this device and **never pushed** —
/// the case FR-M-011 calls out: the link travels by client_uuid and the server
/// remaps it on ingest.
const _assessmentUuid = 'assessment-uuid-1';

Map<String, dynamic> _assessmentPayload() => {
      'community': 'community-1',
      'sections': {'gbv_present': 'yes', 'schools_available': 'no'},
      'suggested_ranking': [
        'education',
        'protection',
        'wash',
        'health',
        'livelihood',
      ],
      'normalized': {
        'education': 0.375,
        'protection': 0.3,
        'wash': 0.2,
        'health': 0.0,
        'livelihood': 0.0,
      },
      'weightset_version': 1,
      'identified_needs': {
        'education': 'The primary school has no roof',
        'protection': 'No safe space for girls',
        // Health and the rest were left blank, so they are not needs to rank.
        'health': '   ',
      },
    };

Future<void> _boot(
  WidgetTester tester, {
  bool withAssessment = true,

  /// Captures the assessment with NO project stamped — what happens when the
  /// project chip reads "No project selected" at the moment the draft is
  /// created. Observed on device, so it is a fixture here rather than a theory.
  bool assessmentWithoutProject = false,
}) async {
  tester.view.physicalSize = const Size(1200, 4400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();

  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'mob10_prioritization',
        version: 1,
        schemaJson: File(
          'test/golden/rendering/documents/mob10_prioritization.v1.json',
        ).readAsStringSync(),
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

  if (withAssessment) {
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: _assessmentUuid,
          toolCode: 'mob09_needs',
          formVersion: 1,
          communityId: const Value('community-1'),
          projectId: assessmentWithoutProject
              ? const Value<String?>(null)
              : const Value('project-1'),
          payloadJson: jsonEncode(_assessmentPayload()),
          state: SubmissionState.queued.name,
          capturedAt: DateTime.utc(2026, 7, 20),
          seq: 1,
          updatedAt: DateTime.utc(2026, 7, 20),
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

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
}

Future<void> _openTool(WidgetTester tester) async {
  unawaited(getIt<GoRouter>().push('/tool/mob-10'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

/// Answers a choice control by the label of the question above it.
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

/// The prioritization draft on disk — the only honest readout of what would
/// actually be sent.
Future<Map<String, dynamic>> _draft() async {
  final db = getIt<AppDatabase>();
  final row = await (db.select(db.submissions)
        ..where((t) => t.toolCode.equals('mob10_prioritization')))
      .getSingle();
  return jsonDecode(row.payloadJson) as Map<String, dynamic>;
}

List<Map<String, dynamic>> _items(Map<String, dynamic> payload) =>
    ((payload['items'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();

void main() {
  setUp(() => getIt.reset());

  testWidgets('an assessment that never left the device is pickable, by its '
      'community and date', (tester) async {
    await _boot(tester);
    await _openTool(tester);

    await _tap(tester, find.text('Needs assessment'));
    // Recognisable to a worker: the community they visited and when. Not a
    // client_uuid, and not the tool code they already chose.
    expect(find.text('Dawakin Kudu · 2026-07-20'), findsOneWidget);

    await _tap(tester, find.text('Dawakin Kudu · 2026-07-20').last);

    // Stored as the client_uuid — the server remaps it on ingest, and there is
    // no server id to store because this assessment has never been pushed.
    expect((await _draft())['assessment'], _assessmentUuid);
  });

  testWidgets('with no assessment on the device the picker is empty rather '
      'than wrong', (tester) async {
    await _boot(tester, withAssessment: false);
    await _openTool(tester);

    await _tap(tester, find.text('Needs assessment'));
    expect(find.text('Dawakin Kudu · 2026-07-20'), findsNothing);
  });

  testWidgets('an assessment captured with no project active is still pickable',
      (tester) async {
    // Found on device 2026-07-29: a submission is stamped with whatever project
    // was active when its draft was created, and that can be none. A strictly
    // project-scoped picker then hid the assessment the moment a project WAS
    // selected — stranding exactly the case the client_uuid link exists for,
    // and with no error anywhere, just an empty list.
    await _boot(tester, assessmentWithoutProject: true);
    await _openTool(tester);

    await _tap(tester, find.text('Needs assessment'));
    expect(
      find.text('Dawakin Kudu · 2026-07-20'),
      findsOneWidget,
      reason: 'a capture with no project is still the worker own',
    );
  });

  testWidgets("the assessment's identified needs become one step each",
      (tester) async {
    await _boot(tester);
    await _openTool(tester);

    await _tap(tester, find.text('Needs assessment'));
    await _tap(tester, find.text('Dawakin Kudu · 2026-07-20').last);
    await _tap(tester, find.text('Community'));
    await _tap(tester, find.text('Dawakin Kudu').last);

    // Nothing is seeded while the worker is still on the source step.
    expect(_items(await _draft()), isEmpty);

    await _tap(tester, find.text('Next'));

    // Two needs, in the assessment's own priority order — Education first,
    // because that is the sector it ranked worst. Health was left blank in the
    // assessment, so it is not a need to prioritize.
    final seeded = _items(await _draft());
    expect(seeded, hasLength(2));
    expect(seeded[0]['need'], 'The primary school has no roof');
    expect(seeded[0]['sector'], 'education');
    expect(seeded[1]['need'], 'No safe space for girls');

    // One need per screen, and the step is titled by the need itself so a
    // worker stepping back knows which one they are on.
    expect(find.text('The primary school has no roof'), findsWidgets);
    expect(find.text('Negative impact'), findsOneWidget);
    expect(find.text('Actionable by community?'), findsOneWidget);
    expect(find.text('Resources'), findsOneWidget);
  });

  testWidgets('the result ranks the needs by the shared rule', (tester) async {
    await _boot(tester);
    await _openTool(tester);

    await _tap(tester, find.text('Needs assessment'));
    await _tap(tester, find.text('Dawakin Kudu · 2026-07-20').last);
    await _tap(tester, find.text('Community'));
    await _tap(tester, find.text('Dawakin Kudu').last);
    await _tap(tester, find.text('Next'));

    // Need 1 (school roof): low impact, not actionable, resources needed → 1.
    await _answer(tester, 'Negative impact', 'Low');
    await _answer(tester, 'Actionable by community?', 'No');
    await _answer(tester, 'Resources', 'Need');
    await _tap(tester, find.text('Next'));

    // Need 2 (safe space): high impact, actionable, resources available → 5.
    await _answer(tester, 'Negative impact', 'High');
    await _answer(tester, 'Actionable by community?', 'Yes');
    await _answer(tester, 'Resources', 'Available');
    await _tap(tester, find.text('Next'));

    // The set-review step: the ranked result, worst-scoring need first — which
    // is the *opposite* of the assessment's sector order, because these three
    // answers are about this need and not about its sector.
    expect(find.text('Priority order'), findsOneWidget);
    expect(find.text('Score 5'), findsOneWidget);
    expect(find.text('Score 1'), findsOneWidget);

    // Scoped to the ranked view: the standard card list renders on this step
    // too, in capture order, and searching the whole tree would measure that
    // instead of the ranking.
    final rows = tester
        .widgetList<Text>(find.descendant(
          of: find.byType(RankedNeedsView),
          matching: find.byType(Text),
        ))
        .map((t) => t.data)
        .whereType<String>()
        .toList();
    expect(
      rows.indexOf('No safe space for girls'),
      lessThan(rows.indexOf('The primary school has no roof')),
      reason: 'the higher-scoring need ranks first',
    );

    // The payload carries the captured items, not the ranking: the server
    // recomputes that on approval and stores its own (materialize_prioritization).
    final payload = await _draft();
    expect(_items(payload), hasLength(2));
    expect(payload.containsKey('rank'), isFalse);
    expect(_items(payload).first.containsKey('score'), isFalse);
  });

  testWidgets('a step refuses to advance until its three answers are in',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);

    await _tap(tester, find.text('Needs assessment'));
    await _tap(tester, find.text('Dawakin Kudu · 2026-07-20').last);
    await _tap(tester, find.text('Community'));
    await _tap(tester, find.text('Dawakin Kudu').last);
    await _tap(tester, find.text('Next'));

    await _answer(tester, 'Negative impact', 'High');
    await _tap(tester, find.text('Next'));

    // Still on the same need — the document requires all three per item.
    expect(find.text('Actionable by community?'), findsOneWidget);
    expect(find.textContaining('still needed'), findsWidgets);
  });

  testWidgets('a seeded need that turns out not to belong can be dropped',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);

    await _tap(tester, find.text('Needs assessment'));
    await _tap(tester, find.text('Dawakin Kudu · 2026-07-20').last);
    await _tap(tester, find.text('Community'));
    await _tap(tester, find.text('Dawakin Kudu').last);
    await _tap(tester, find.text('Next'));

    expect(_items(await _draft()), hasLength(2));

    await _tap(tester, find.text('Remove this one'));

    final left = _items(await _draft());
    expect(left, hasLength(1));
    expect(left.single['need'], 'No safe space for girls');
    // And the wizard is on that need now, not stranded on a step that no
    // longer exists.
    expect(find.text('Negative impact'), findsOneWidget);
  });
}
