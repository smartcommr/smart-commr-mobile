import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/db/app_database.dart';

import '../helpers/boot.dart';

void main() {
  testWidgets(
      'a schema-backed tool renders through the REAL composition root '
      '(regression: GeoRepository was missing from DI)', (tester) async {
    await configureReadyDevice(withProject: true);
    final db = getIt<AppDatabase>();
    await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
          code: 'mob02_screening',
          version: 1,
          schemaJson: '''
{"type":"object","title":"Screening","required":["name"],
 "properties":{
  "state":{"type":"string"},"lga":{"type":"string"},
  "ward":{"type":"string"},"settlement":{"type":"string"},
  "name":{"type":"string","minLength":1},
  "experience_band":{"enum":["1-5","5-10"],"type":"string"}},
 "render":{"contract":"rendering-v1","mode":"wizard",
  "title":{"en":"Competency Screening","ha":""},
  "sections":[
   {"id":"bio","label":{"en":"Bio-data","ha":""},"pictogram":"person",
    "fields":[{"id":"name","label":{"en":"Full name","ha":""},"widget":"text"}]},
   {"id":"loc","label":{"en":"Location","ha":""},"pictogram":"map_pin",
    "fields":[
     {"id":"state","label":{"en":"State","ha":""},"widget":"reference"},
     {"id":"lga","label":{"en":"LGA","ha":""},"widget":"reference"},
     {"id":"ward","label":{"en":"Ward","ha":""},"widget":"reference"},
     {"id":"settlement","label":{"en":"Settlement","ha":""},"widget":"reference"}]},
   {"id":"exp","label":{"en":"Experience","ha":""},
    "fields":[{"id":"experience_band","label":{"en":"Years of experience","ha":""},"widget":"select_one"}]}]}}
''',
          receivedAt: DateTime.now(),
        ));

    await tester.pumpWidget(const SmartCommrApp());
    await tester.pumpAndSettle();
    await landOnCapture(tester);

    unawaited(getIt<GoRouter>().push('/tool/mob-02'));
    await tester.pumpAndSettle();

    // Rendering contract v1, mode wizard: one section per step with the
    // contract's bilingual labels — never a flat scroll (design mantra).
    expect(find.text('Bio-data'), findsOneWidget);
    expect(find.text('Full name'), findsOneWidget);
    expect(find.text('Years of experience'), findsNothing); // later step
    expect(tester.takeException(), isNull);

    // Step gate: required name missing → plain-language block, no advance.
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('1 answer is still needed'), findsOneWidget);
    expect(find.text('Bio-data'), findsOneWidget);

    // Answer → advance → the folded geo picker step.
    await tester.enterText(find.byType(TextFormField).first, 'Amina Yusuf');
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('State'), findsOneWidget);
    expect(find.text('Location'), findsWidgets);
  });
}
