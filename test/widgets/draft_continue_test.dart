import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';

import '../helpers/boot.dart';

/// The "Continue" affordance on capture-grid tiles (BUILD_PLAN 3.5): a
/// worker who left a form half-finished should not have to remember which
/// tool it was.
const _document = '''
{"type":"object","title":"Community Mapping",
 "required":["settlement_name","security_situation"],
 "properties":{
   "settlement_name":{"type":"string","minLength":1},
   "security_situation":{"type":"string","minLength":1}},
 "render":{"contract":"rendering-v1","tool":"MOB-04","mode":"sectioned",
  "title":{"en":"Community Mapping","ha":""},
  "sections":[
   {"id":"profile","label":{"en":"Community profile","ha":""},
    "fields":[{"id":"settlement_name","widget":"text",
               "label":{"en":"Settlement name","ha":""}}]},
   {"id":"security","label":{"en":"Security","ha":""},
    "fields":[{"id":"security_situation","widget":"text",
               "label":{"en":"Security situation","ha":""}}]}]}}
''';

Future<void> _seedSchema(AppDatabase db) =>
    db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
          code: 'mob04_community',
          version: 1,
          schemaJson: _document,
          receivedAt: DateTime.now(),
        ));

Future<void> _seedDraft(AppDatabase db, String payload) =>
    db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'draft-1',
          toolCode: 'mob04_community',
          formVersion: 1,
          payloadJson: payload,
          state: SubmissionState.draft.name,
          capturedAt: DateTime.now(),
          seq: 0,
          updatedAt: DateTime.now(),
        ));

void main() {
  setUp(() => getIt.reset());

  /// Lays the grid out at reference-phone geometry rather than the 800×600
  /// test default. A smoke guard, not a pixel reproduction: test text metrics
  /// differ from the device's, so the 5.8 px tile overflow this affordance
  /// first caused showed up only in an attached run on the emulator — the
  /// layout answer was to make the label [Flexible], not to tune a number.
  void useReferencePhone(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('an unfinished draft offers Continue with its section count',
      (tester) async {
    useReferencePhone(tester);
    await configureReadyDevice();
    final db = getIt<AppDatabase>();
    await _seedSchema(db);
    await _seedDraft(db, '{"settlement_name":"Dawakin Kudu"}');

    await tester.pumpWidget(const SmartCommrApp());
    await tester.pumpAndSettle();
    await landOnCapture(tester);

    // One of the two sections is answered.
    expect(find.text('Continue · 1 of 2'), findsOneWidget);
    // No overflow: the extra line has to fit the tile it is drawn in.
    expect(tester.takeException(), isNull);
  });

  testWidgets('tools with no draft show no Continue line', (tester) async {
    await configureReadyDevice();
    await _seedSchema(getIt<AppDatabase>());

    await tester.pumpWidget(const SmartCommrApp());
    await tester.pumpAndSettle();
    await landOnCapture(tester);

    expect(find.textContaining('Continue'), findsNothing);
  });

  testWidgets('a queued submission is finished work, not a draft',
      (tester) async {
    await configureReadyDevice();
    final db = getIt<AppDatabase>();
    await _seedSchema(db);
    await _seedDraft(db, '{"settlement_name":"Dawakin Kudu"}');
    await (db.update(db.submissions)..where((t) => t.id.equals('draft-1')))
        .write(SubmissionsCompanion(
            state: Value(SubmissionState.queued.name)));

    await tester.pumpWidget(const SmartCommrApp());
    await tester.pumpAndSettle();
    await landOnCapture(tester);

    expect(find.textContaining('Continue'), findsNothing);
  });
}
