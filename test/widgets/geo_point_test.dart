import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/data/geo_repository.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/core/services/location_service.dart';
import 'package:smart_commr/features/capture/data/draft_repository.dart';
import 'package:smart_commr/features/capture/data/option_catalog.dart';
import 'package:smart_commr/features/capture/data/reference_repository.dart';
import 'package:smart_commr/features/capture/domain/form_schema_doc.dart';
import 'package:smart_commr/features/capture/presentation/field_view.dart';
import 'package:smart_commr/features/capture/presentation/form_session.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

import '../helpers/fake_location.dart';

/// `geo_point` capture (BUILD_PLAN 4.2, M-SYS-030, SAD §9.5).
const _document = '''
{"type":"object","title":"Community Mapping",
 "required":["settlement_name"],
 "properties":{
   "settlement_name":{"type":"string","minLength":1},
   "location":{"type":"object","properties":{
     "lat":{"type":"number"},"lng":{"type":"number"},
     "accuracy_m":{"type":"number"},"captured_at":{"type":"string"}}}},
 "render":{"contract":"rendering-v1","tool":"MOB-04","mode":"form",
  "title":{"en":"Community Mapping","ha":""},
  "sections":[{"id":"profile","label":{"en":"Profile","ha":""},"fields":[
    {"id":"settlement_name","widget":"text",
     "label":{"en":"Settlement name","ha":""}},
    {"id":"location","widget":"geo_point","constraints":{"accuracy_m":50},
     "label":{"en":"GPS location","ha":""}}]}]}}
''';

GeoFix _fix(double accuracy) => GeoFix(
      latitude: 11.9964,
      longitude: 8.5167,
      accuracyM: accuracy,
      capturedAt: DateTime.utc(2026, 7, 26, 9, 30),
    );

Future<FormSession> _session(AppDatabase db, LocationService locations) async {
  final drafts = DraftRepository(db, DeviceIdentityService(db));
  final draft =
      await drafts.resumeOrCreate(toolCode: 'mob04_community', formVersion: 1);
  final catalog = OptionCatalog(db);
  await catalog.warmUp();
  return FormSession(
    doc: FormSchemaDoc.parse(jsonDecode(_document) as Map<String, dynamic>),
    draftId: draft.id,
    payload: drafts.decodePayload(draft),
    drafts: drafts,
    catalog: catalog,
    references: ReferenceRepository(db, GeoRepository(db)),
    locations: locations,
    projectId: 'project-1',
  );
}

Future<void> _pumpField(WidgetTester tester, FormSession session) async {
  final field =
      session.doc.fields.singleWhere((f) => f.widget == FieldWidget.geoPoint);
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: ListenableBuilder(
        listenable: session,
        builder: (context, _) => FieldView(
          session: session,
          field: field,
          scope: session.payload,
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase.forTesting());
  tearDown(() => db.close());

  testWidgets('a fix inside the threshold is offered as the plain action',
      (tester) async {
    final session = await _session(db, ScriptedLocationService([_fix(80), _fix(18)]));
    await _pumpField(tester, session);

    // The best reading wins, not the latest.
    expect(find.text('Accuracy 18 m'), findsOneWidget);
    expect(find.text('Use this position'), findsOneWidget);
    expect(find.text('Use anyway'), findsNothing);

    await tester.tap(find.text('Use this position'));
    await tester.pumpAndSettle();

    final saved = session.payload['location'] as Map<String, dynamic>;
    expect(saved['lat'], 11.9964);
    expect(saved['lng'], 8.5167);
    expect(saved['accuracy_m'], 18.0);
    expect(saved['captured_at'], '2026-07-26T09:30:00.000Z');
    // A fix that met the threshold is not degraded.
    expect(saved.containsKey('degraded'), isFalse);
    expect(find.text('Position saved'), findsOneWidget);
  });

  testWidgets('a poor fix can still be used, and says so on the record',
      (tester) async {
    final session = await _session(db, ScriptedLocationService([_fix(140)]));
    await _pumpField(tester, session);

    expect(find.text('Accuracy 140 m'), findsOneWidget);
    expect(
      find.text('Waiting for 50 m accuracy — move to open sky if you can.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Use anyway'));
    await tester.pumpAndSettle();

    final saved = session.payload['location'] as Map<String, dynamic>;
    expect(saved['degraded'], isTrue);
    expect(find.text('Saved below the required accuracy'), findsOneWidget);
  });

  testWidgets('no fix never blocks the form', (tester) async {
    final session = await _session(db, const NoLocationService());
    await _pumpField(tester, session);

    expect(
      find.text('This app needs location permission to save a position.'),
      findsOneWidget,
    );
    // The location field is optional in the schema, so nothing here is
    // holding the record back — only the missing settlement name is.
    session.payload['settlement_name'] = 'Dawakin Kudu';
    expect(session.validator.isSubmittable(session.payload), isTrue);
  });

  testWidgets('a permanently-denied permission offers the settings page',
      (tester) async {
    final locations = ScriptedLocationService(
      const [],
      availability: GeoAvailability.deniedForever,
    );
    final session = await _session(db, locations);
    await _pumpField(tester, session);

    await tester.tap(find.text('Open settings'));
    await tester.pumpAndSettle();
    expect(locations.settingsOpened, isTrue);
  });

  testWidgets('a saved position is not silently replaced on reopen',
      (tester) async {
    final session = await _session(db, ScriptedLocationService([_fix(12)]));
    session.payload['location'] = _fix(30).toPayload(degraded: false);
    await _pumpField(tester, session);

    // The stored 30 m reading stands until the worker asks for a new one.
    expect(find.text('Position saved'), findsOneWidget);
    expect(find.textContaining('30 m'), findsOneWidget);
    expect(find.text('Use this position'), findsNothing);
  });
}
