import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';

import '../helpers/boot.dart';

/// The wizard's review step and jump-edit (BUILD_PLAN 3.4), plus the two
/// contract rules that only show up end to end: option codes read back as
/// labels, and an answer hidden by its condition is cleared before submit
/// (rendering contract §6).
const _wizardDocument = '''
{"type":"object","title":"Screening",
 "required":["name","experience_band"],
 "properties":{
   "name":{"type":"string","minLength":1},
   "experience_band":{"enum":["1-5","5-10","10-15"],"type":"string"},
   "hf_available":{"type":"string","enum":["yes","no"]},
   "hf_functional":{"type":"string"}},
 "render":{"contract":"rendering-v1","tool":"MOB-02","mode":"wizard",
  "title":{"en":"Competency Screening","ha":""},
  "sections":[
   {"id":"bio","label":{"en":"Bio-data","ha":""},"pictogram":"person",
    "fields":[
     {"id":"name","widget":"text","label":{"en":"Full name","ha":""}}]},
   {"id":"exp","label":{"en":"Experience","ha":""},"pictogram":"certificate",
    "fields":[
     {"id":"experience_band","widget":"select_one","appearance":"segmented",
      "label":{"en":"Years of experience","ha":""},
      "options":{"source":"option_list","code":"experience_band"}}]},
   {"id":"health","label":{"en":"Health facility","ha":""},
    "fields":[
     {"id":"hf_available","widget":"select_one","appearance":"segmented",
      "label":{"en":"Facility available?","ha":""},
      "options":{"source":"option_list","code":"yes_no"}},
     {"id":"hf_functional","widget":"select_one","appearance":"segmented",
      "label":{"en":"Is it functional?","ha":""},
      "visible_when":{"field":"hf_available","op":"eq","value":"yes"},
      "options":{"source":"option_list","code":"facility_functionality"}}]}]}}
''';

Future<void> _openWizard(WidgetTester tester) async {
  await configureReadyDevice(withProject: true);
  final db = getIt<AppDatabase>();
  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'mob02_screening',
        version: 1,
        schemaJson: _wizardDocument,
        receivedAt: DateTime.now(),
      ));
  // Option labels come from refdata, never from the document (contract §5).
  for (final row in [
    ('experience_band', '1-5', '1 to 5 years'),
    ('experience_band', '5-10', '5 to 10 years'),
    ('experience_band', '10-15', '10 to 15 years'),
    ('yes_no', 'yes', 'Yes'),
    ('yes_no', 'no', 'No'),
    ('facility_functionality', 'functional', 'Functional'),
    ('facility_functionality', 'non_functional', 'Non-functional'),
  ]) {
    await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
          listCode: row.$1,
          optionCode: row.$2,
          labelEn: row.$3,
        ));
  }

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  unawaited(getIt<GoRouter>().push('/tool/mob-02'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => getIt.reset());

  testWidgets('a wizard ends in a review step that reads answers back',
      (tester) async {
    await _openWizard(tester);

    // Step 1 of 4 — three sections plus the review step.
    expect(find.text('Step 1 of 4'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).first, 'Amina Yusuf');
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();

    // Codes render as refdata labels on a segmented control.
    expect(find.text('1 to 5 years'), findsOneWidget);
    await tester.tap(find.text('5 to 10 years'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();

    // The conditional field stays hidden until its condition holds.
    expect(find.text('Facility available?'), findsOneWidget);
    expect(find.text('Is it functional?'), findsNothing);
    await tester.tap(find.text('Yes'));
    await tester.pumpAndSettle();
    expect(find.text('Is it functional?'), findsOneWidget);
    await tester.tap(find.text('Functional'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();

    // The review step: every section, every answer, in labels not codes.
    expect(find.text('Check your answers'), findsOneWidget);
    expect(find.text('Amina Yusuf'), findsOneWidget);
    expect(find.text('5 to 10 years'), findsOneWidget);
    expect(find.text('Functional'), findsOneWidget);
    expect(find.text('Change'), findsNWidgets(3));
    expect(tester.takeException(), isNull);

    // Jump-edit returns to the owning step, with the answer still there.
    await tester.tap(find.text('Change').first);
    await tester.pumpAndSettle();
    expect(find.text('Step 1 of 4'), findsOneWidget);
    expect(find.text('Amina Yusuf'), findsOneWidget);
  });

  testWidgets('an unanswered optional field says so instead of showing blank',
      (tester) async {
    await _openWizard(tester);

    await tester.enterText(find.byType(TextFormField).first, 'Amina Yusuf');
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1 to 5 years'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    // Skip the whole optional health section.
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();

    expect(find.text('Check your answers'), findsOneWidget);
    expect(find.text('Not answered'), findsOneWidget);
  });

  testWidgets('submit queues the draft and clears hidden answers (§6)',
      (tester) async {
    await _openWizard(tester);

    await tester.enterText(find.byType(TextFormField).first, 'Amina Yusuf');
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1 to 5 years'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();

    // Answer the conditional field, then take the condition away again: the
    // orphaned answer must not reach the server.
    await tester.tap(find.text('Yes'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Functional'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('No'));
    await tester.pumpAndSettle();
    expect(find.text('Is it functional?'), findsNothing);

    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();

    final db = getIt<AppDatabase>();
    final row = await (db.select(db.submissions)..limit(1)).getSingle();
    expect(row.state, SubmissionState.queued.name);
    expect(row.seq, 1);
    final payload = jsonDecode(row.payloadJson) as Map<String, dynamic>;
    expect(payload['name'], 'Amina Yusuf');
    expect(payload['experience_band'], '1-5');
    expect(payload['hf_available'], 'no');
    expect(payload.containsKey('hf_functional'), isFalse);

    // Queued means one outbox row waiting for the sync engine (Phase 5).
    expect((await db.select(db.outboxEntries).get()).single.submissionId,
        row.id);
  });

  testWidgets('a wizard step blocks on its own missing answers',
      (tester) async {
    await _openWizard(tester);

    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('1 answer is still needed'), findsOneWidget);
    expect(find.text('Step 1 of 4'), findsOneWidget);

    // Answering clears the block on the next attempt.
    await tester.enterText(find.byType(TextFormField).first, 'Amina Yusuf');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Step 2 of 4'), findsOneWidget);
  });
}
