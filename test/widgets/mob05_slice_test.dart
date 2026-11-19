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
import 'package:smart_commr/features/stakeholders/data/stakeholder_repository.dart';
import 'package:smart_commr/features/stakeholders/domain/quadrant.dart';

import '../helpers/boot.dart';

/// The MOB-05 vertical slice (BUILD_PLAN 6.1–6.3), driven through the REAL
/// composition root against the **production document** from the golden
/// corpus — `form` mode, fifteen fields, six of them required.
///
/// What the phase promises and this test holds to: the quadrant appears the
/// moment both levels are answered and re-words the reason prompt with it,
/// "Others" opens a companion whose text survives into the payload, and a
/// submitted stakeholder is on the community's list before any network
/// exists.
const _optionLists = <String, List<(String, String)>>{
  'sex': [('male', 'Male'), ('female', 'Female')],
  'yes_no': [('yes', 'Yes'), ('no', 'No')],
  'age_category': [('25_34_years', '25-34 years'), ('35_44_years', '35-44 years')],
  'influence_level': [('high', 'High'), ('low', 'Low')],
  'interest_level': [('high', 'High'), ('low', 'Low')],
  'engagement_strategy': [
    ('meetings', 'Meetings'),
    ('media_engagement', 'Media engagement'),
    ('others', 'Others'),
  ],
};

/// Only `engagement_strategy` invites a free-text companion — the flag is a
/// property of the refdata list, exactly as the backend fixture has it.
const _allowsOtherText = {'engagement_strategy'};

Future<void> _boot(WidgetTester tester) async {
  // MOB-05 is `form` mode — fifteen fields in one scroll, roughly three
  // phone screens. The test gives itself a surface tall enough to hold the
  // whole form so assertions are about behaviour rather than about which
  // fields a ListView has bothered to build. Layout at real phone height is
  // judged on hardware (docs/TESTING_GUIDE.md), where the font metrics are
  // the device's own.
  tester.view.physicalSize = const Size(1200, 4400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();

  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'mob05_stakeholder',
        version: 1,
        schemaJson: File(
          'test/golden/rendering/documents/mob05_stakeholder.v1.json',
        ).readAsStringSync(),
        receivedAt: DateTime.now(),
      ));
  await db.into(db.refProjects).insert(RefProjectsCompanion.insert(
        id: 'project-1',
        name: 'Polio Outreach Kano',
      ));
  // A community already mapped on this device — the picker is project-scoped
  // and would otherwise be empty (M-MOB05-010).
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
            allowsOtherText: Value(_allowsOtherText.contains(entry.key)),
          ));
    }
  }

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
}

Future<void> _openTool(WidgetTester tester, {String? community}) async {
  final query = community == null ? '' : '?community=$community';
  unawaited(getIt<GoRouter>().push('/tool/mob-05$query'));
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

/// "High" and "Low" label both segmented controls; in tree order the first
/// pair belongs to Influence and the second to Interest.
Finder _influence(String level) => find.text(level).at(0);
Finder _interest(String level) => find.text(level).at(1);

/// A text field addressed by the label above it — the flat form has six of
/// them and only the labels tell them apart.
///
/// `AppTextInput` draws the label as a **sibling** above the box (so Hausa's
/// longer strings fit) and wraps the pair in one `MergeSemantics`, so that
/// wrapper is what ties a label to its field.
Finder _textField(String label) => find.descendant(
      of: find
          .ancestor(
            of: find.text(label),
            matching: find.byType(MergeSemantics),
          )
          .first,
      matching: find.byType(TextFormField),
    );

/// Answers everything MOB-05 requires except the two levels, which each test
/// sets for itself.
Future<void> _fillIdentity(WidgetTester tester) async {
  await _tap(tester, find.text('Community'));
  await tester.tap(find.text('Dawakin Kudu').last);
  await tester.pumpAndSettle();

  await _type(tester, _textField('Name'), 'Alhaji Musa');
}

Future<void> _send(WidgetTester tester) async {
  await _tap(tester, find.text('Send'));
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => getIt.reset());

  testWidgets('the quadrant appears as soon as both levels are answered, and '
      'the reason prompt follows it', (tester) async {
    await _boot(tester);
    await _openTool(tester);

    // Nothing claimed before the worker has classified anyone: an empty form
    // must not show "Monitor", which is what the total derivation returns.
    expect(find.text('Their group'), findsNothing);
    expect(find.text('Reason'), findsOneWidget);

    await _tap(tester, _influence('High'));
    // One level is not a quadrant either.
    expect(find.text('Their group'), findsNothing);

    await _tap(tester, _interest('High'));
    expect(find.text('Their group'), findsOneWidget);
    expect(find.text('Key Players'), findsOneWidget);
    expect(find.text('High influence · High interest'), findsOneWidget);
    // The prompt asks the question the quadrant implies (M-MOB05-020).
    expect(find.text('Why they are key'), findsOneWidget);
    expect(find.text('Reason'), findsNothing);

    // Flipping a level re-derives immediately — no stale card, no stale
    // prompt, and nothing written to the payload either way.
    await _tap(tester, _interest('Low'));
    expect(find.text('Keep Satisfied'), findsOneWidget);
    expect(find.text('High influence · Low interest'), findsOneWidget);
    expect(find.text('Why they are influential'), findsOneWidget);

    await _tap(tester, _influence('Low'));
    expect(find.text('Monitor'), findsOneWidget);
    expect(find.text('What you noticed'), findsOneWidget);

    await _tap(tester, _interest('High'));
    expect(find.text('Keep Informed'), findsOneWidget);
    expect(find.text('Why they are interested'), findsOneWidget);
  });

  testWidgets('the payload never carries a quadrant', (tester) async {
    await _boot(tester);
    await _openTool(tester);
    await _fillIdentity(tester);
    await _tap(tester, _influence('High'));
    await _tap(tester, _interest('High'));
    await _type(tester, _textField('Why they are key'), 'Chairs the council');
    await _tap(tester, find.text('Meetings'));
    await _send(tester);

    final db = getIt<AppDatabase>();
    final submission = await (db.select(db.submissions)..limit(1)).getSingle();
    final payload = jsonDecode(submission.payloadJson) as Map<String, dynamic>;

    // MOB-05's document is additionalProperties:false and declares no
    // `quadrant` — a device that added one would have every capture rejected
    // by the server's schema validation at ingest.
    expect(payload.containsKey('quadrant'), isFalse);
    expect(payload['influence_level'], 'high');
    expect(payload['interest_level'], 'high');
  });

  testWidgets('Others opens a companion, and its text reaches the payload',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);
    await _fillIdentity(tester);
    await _tap(tester, _influence('Low'));
    await _tap(tester, _interest('Low'));
    await _type(tester, _textField('What you noticed'), 'Quiet but respected');

    // The companion is not asked for until Others is chosen.
    expect(find.text('Say which'), findsNothing);
    await _tap(tester, find.text('Meetings'));
    expect(find.text('Say which'), findsNothing);

    await _tap(tester, find.text('Others'));
    expect(find.text('Say which'), findsOneWidget);
    await _type(tester, _textField('Say which'), 'Radio jingles');

    await _send(tester);

    final db = getIt<AppDatabase>();
    final submission = await (db.select(db.submissions)..limit(1)).getSingle();
    final payload = jsonDecode(submission.payloadJson) as Map<String, dynamic>;

    // One entry per chosen strategy, the text riding the choice it qualifies
    // — no invented property for the server to reject.
    expect(payload['engagement_strategy'], ['meetings', 'others:Radio jingles']);
  });

  testWidgets('un-ticking Others takes its text with it', (tester) async {
    await _boot(tester);
    await _openTool(tester);

    await _tap(tester, find.text('Others'));
    await _type(tester, _textField('Say which'), 'Radio jingles');
    await _tap(tester, find.text('Others'));
    expect(find.text('Say which'), findsNothing);

    // The draft autosaves per keystroke, so the text is genuinely gone rather
    // than merely hidden — a dismissed answer must not be submitted invisibly.
    final db = getIt<AppDatabase>();
    final draft = await (db.select(db.submissions)..limit(1)).getSingle();
    expect(draft.payloadJson, isNot(contains('Radio jingles')));

    await _tap(tester, find.text('Others'));
    expect(find.text('Radio jingles'), findsNothing);
  });

  testWidgets('a submitted stakeholder is on the community list at once',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);
    await _fillIdentity(tester);
    await _type(tester, _textField('Role in community'), 'Village head');
    await _tap(tester, _influence('High'));
    await _tap(tester, _interest('High'));
    await _type(tester, _textField('Why they are key'), 'Chairs the council');
    await _tap(tester, find.text('Meetings'));
    await _send(tester);

    final db = getIt<AppDatabase>();
    final submission = await (db.select(db.submissions)..limit(1)).getSingle();

    // Materialized inside the submit transaction, keyed on the client_uuid.
    final stakeholder = await (db.select(db.stakeholders)..limit(1)).getSingle();
    expect(stakeholder.id, submission.id);
    expect(stakeholder.name, 'Alhaji Musa');
    expect(stakeholder.roleLabel, 'Village head');
    expect(stakeholder.communityId, 'community-1');
    expect(stakeholder.quadrant, Quadrant.q1KeyPlayers.code);

    // The batch record's `community` is stamped from the answer, not left
    // null for the server to guess at.
    expect(submission.communityId, 'community-1');

    unawaited(getIt<GoRouter>().push('/communities/community-1/stakeholders'));
    await tester.pumpAndSettle();

    expect(find.text('Alhaji Musa'), findsOneWidget);
    expect(find.text('Village head'), findsOneWidget);
    expect(find.text('Key Players'), findsWidgets);
    expect(find.text('Waiting to send'), findsOneWidget);
    expect(find.text('All 1'), findsOneWidget);
  });

  testWidgets('quadrant chips filter the list', (tester) async {
    await _boot(tester);
    final db = getIt<AppDatabase>();
    final stakeholders = getIt<StakeholderRepository>();

    // Two people in different quadrants, materialized the way a capture does.
    for (final (id, name, influence, interest) in [
      ('s-1', 'Alhaji Musa', 'high', 'high'),
      ('s-2', 'Hajiya Zainab', 'low', 'low'),
    ]) {
      await db.into(db.submissions).insert(SubmissionsCompanion.insert(
            id: id,
            toolCode: 'mob05_stakeholder',
            formVersion: 1,
            payloadJson: '{}',
            state: SubmissionState.synced.name,
            capturedAt: DateTime.now(),
            seq: 1,
            updatedAt: DateTime.now(),
          ));
      await stakeholders.materializeFromSubmission(
        submissionId: id,
        projectId: 'project-1',
        payload: {
          'community': 'community-1',
          'name': name,
          'influence_level': influence,
          'interest_level': interest,
        },
        capturedAt: DateTime.now(),
      );
    }

    unawaited(getIt<GoRouter>().push('/communities/community-1/stakeholders'));
    await tester.pumpAndSettle();
    expect(find.text('Alhaji Musa'), findsOneWidget);
    expect(find.text('Hajiya Zainab'), findsOneWidget);

    // Counts come from the unfiltered list, so they stay put while filtering.
    await tester.tap(find.text('Key Players 1'));
    await tester.pumpAndSettle();
    expect(find.text('Alhaji Musa'), findsOneWidget);
    expect(find.text('Hajiya Zainab'), findsNothing);
    expect(find.text('Monitor 1'), findsOneWidget);

    // Tapping the selected chip clears the filter.
    await tester.tap(find.text('Key Players 1'));
    await tester.pumpAndSettle();
    expect(find.text('Hajiya Zainab'), findsOneWidget);
  });

  testWidgets('starting the tool from a community fills the community in',
      (tester) async {
    await _boot(tester);
    await _openTool(tester, community: 'community-1');

    // The worker came out of this community — they should not have to find
    // it again in a list.
    expect(find.text('Dawakin Kudu'), findsOneWidget);
  });
}
