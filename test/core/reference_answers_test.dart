import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/data/geo_repository.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/core/widgets/fields/geo_picker_field.dart';
import 'package:smart_commr/features/capture/data/draft_repository.dart';
import 'package:smart_commr/features/capture/data/option_catalog.dart';
import 'package:smart_commr/features/capture/data/reference_repository.dart';
import 'package:smart_commr/features/capture/domain/form_schema_doc.dart';
import 'package:smart_commr/features/capture/presentation/form_session.dart';

import '../helpers/fake_location.dart';

/// A `reference` answer stores the **server entity id** (rendering contract
/// §4: "string (entity id)"), because that is what the server resolves into a
/// foreign key when it materializes the record —
/// `Community(state_id=payload["state"], …)`. Storing the mirror's natural
/// code instead is silently lossy: the submission is accepted (the JSON
/// Schema only says "string") and then fails to materialize server-side.
const _document = '''
{"type":"object","title":"Community Mapping",
 "required":["state","lga","ward","settlement_name"],
 "properties":{
   "state":{"type":"string"},"lga":{"type":"string"},
   "ward":{"type":"string"},"settlement":{"type":"string"},
   "settlement_name":{"type":"string","minLength":1}},
 "render":{"contract":"rendering-v1","tool":"MOB-04","mode":"form",
  "title":{"en":"Community Mapping","ha":""},
  "sections":[{"id":"profile","label":{"en":"Profile","ha":""},"fields":[
    {"id":"state","widget":"reference","label":{"en":"State","ha":""},
     "options":{"source":"reference","entity":"state"}},
    {"id":"lga","widget":"reference","label":{"en":"LGA","ha":""},
     "options":{"source":"reference","entity":"lga","parent_field":"state"}},
    {"id":"ward","widget":"reference","label":{"en":"Ward","ha":""},
     "options":{"source":"reference","entity":"ward","parent_field":"lga"}},
    {"id":"settlement","widget":"reference","label":{"en":"Settlement","ha":""},
     "options":{"source":"reference","entity":"settlement","parent_field":"ward"}},
    {"id":"settlement_name","widget":"text",
     "label":{"en":"Settlement name","ha":""}}]}]}}
''';

void main() {
  late AppDatabase db;
  late GeoRepository geo;
  late FormSession session;

  setUp(() async {
    db = AppDatabase.forTesting();
    geo = GeoRepository(db);

    await db.into(db.refStates).insert(RefStatesCompanion.insert(
          id: const Value('11111111-1111-4111-8111-111111111111'),
          code: 'NG-KN',
          name: 'Kano',
        ));
    await db.into(db.refLgas).insert(RefLgasCompanion.insert(
          id: const Value('22222222-2222-4222-8222-222222222222'),
          code: 'KN-RANO',
          stateCode: 'NG-KN',
          name: 'Rano',
        ));
    await db.into(db.refWards).insert(RefWardsCompanion.insert(
          id: const Value('33333333-3333-4333-8333-333333333333'),
          code: 'KN-RANO-01',
          lgaCode: 'KN-RANO',
          name: 'Rano Central',
        ));
    await db.into(db.refSettlements).insert(RefSettlementsCompanion.insert(
          id: const Value('44444444-4444-4444-8444-444444444444'),
          code: 'KN-RANO-01-A',
          wardCode: 'KN-RANO-01',
          name: 'Dawakin Kudu',
        ));
    // Added in the field: no server identity yet.
    await db.into(db.refSettlements).insert(RefSettlementsCompanion.insert(
          code: 'local-abc',
          wardCode: 'KN-RANO-01',
          name: 'Sabon Gari',
          isLocalAddition: const Value(true),
        ));

    final drafts = DraftRepository(db, DeviceIdentityService(db));
    final draft =
        await drafts.resumeOrCreate(toolCode: 'mob04_community', formVersion: 1);
    final catalog = OptionCatalog(db);
    await catalog.warmUp();
    session = FormSession(
      doc: FormSchemaDoc.parse(jsonDecode(_document) as Map<String, dynamic>),
      draftId: draft.id,
      payload: drafts.decodePayload(draft),
      drafts: drafts,
      catalog: catalog,
      references: ReferenceRepository(db, geo),
      locations: const NoLocationService(),
      projectId: 'project-1',
    );
  });

  tearDown(() => db.close());

  FieldSpec cascade() => session.doc.fields
      .singleWhere((f) => f.widget == FieldWidget.geoCascade);

  test('the geo cascade stores entity ids, not mirror codes', () async {
    session.writeGeoSelection(
      cascade(),
      GeoSelection(
        state: (await geo.states()).single,
        lga: (await geo.lgasOf('NG-KN')).single,
        ward: (await geo.wardsOf('KN-RANO')).single,
        settlement: (await geo.settlementByRef('KN-RANO-01-A')),
      ),
    );

    expect(session.payload, {
      'state': '11111111-1111-4111-8111-111111111111',
      'lga': '22222222-2222-4222-8222-222222222222',
      'ward': '33333333-3333-4333-8333-333333333333',
      'settlement': '44444444-4444-4444-8444-444444444444',
    });
  });

  test('a settlement added in the field travels by name, not a local id',
      () async {
    session.writeGeoSelection(
      cascade(),
      GeoSelection(
        state: (await geo.states()).single,
        lga: (await geo.lgasOf('NG-KN')).single,
        ward: (await geo.wardsOf('KN-RANO')).single,
        settlement: await geo.settlementByRef('local-abc'),
      ),
    );

    // The server cannot resolve a device-local id; an unset optional
    // reference plus settlement_name is the honest payload.
    expect(session.payload.containsKey('settlement'), isFalse);
    expect(session.payload['ward'], '33333333-3333-4333-8333-333333333333');
  });

  test('clearing a parent clears the children it invalidates', () async {
    session.writeGeoSelection(
      cascade(),
      GeoSelection(
        state: (await geo.states()).single,
        lga: (await geo.lgasOf('NG-KN')).single,
      ),
    );
    expect(session.payload.containsKey('lga'), isTrue);

    session.writeGeoSelection(
      cascade(),
      GeoSelection(state: (await geo.states()).single),
    );
    expect(session.payload.containsKey('lga'), isFalse);
    expect(session.payload.containsKey('ward'), isFalse);
  });

  test('a resumed draft rebuilds the picker from stored ids', () async {
    session.payload
      ..['state'] = '11111111-1111-4111-8111-111111111111'
      ..['ward'] = '33333333-3333-4333-8333-333333333333';
    await session.restoreGeoSelections(geo);

    final selection = session.geoSelection(cascade());
    expect(selection.state?.name, 'Kano');
    expect(selection.ward?.name, 'Rano Central');
  });

  test('a draft written before ids existed still resumes from its codes',
      () async {
    // Pre-v2 drafts hold mirror codes; a resumed draft must never come back
    // blank just because the answer predates the schema change.
    session.payload['state'] = 'NG-KN';
    await session.restoreGeoSelections(geo);
    expect(session.geoSelection(cascade()).state?.name, 'Kano');
  });

  test('reference pickers offer entity ids as their stored value', () async {
    final options = await ReferenceRepository(db, geo)
        .optionsFor('ward', parentCode: 'KN-RANO');
    expect(options.single.value, '33333333-3333-4333-8333-333333333333');
    expect(options.single.name, 'Rano Central');
  });

  test('a dip_day answer resumes as its date and settlement, not its id', () async {
    // Found on an Infinix, not here. `optionsFor` labels the picker and `nameFor`
    // labels a stored answer — two code paths for one string — so adding an entity
    // to the first and forgetting the second fails **only on resume**. A first run
    // never reaches it, and no widget test in this repo did either: the tally
    // showed `019fb07f-4b31-73a0-973a-fbeb647a38ea` where the day should be, and a
    // worker reopening their own record could not tell which day it was.
    final db = AppDatabase.forTesting();
    addTearDown(db.close);
    await db.into(db.dipDays).insert(DipDaysCompanion.insert(
          id: 'day-1',
          teamId: 'T-04',
          dayDate: DateTime.utc(2026, 3, 2),
          settlement: 'Demo Settlement 1',
        ));
    final references = ReferenceRepository(db, GeoRepository(db));

    expect(await references.nameFor('dip_day', 'day-1'),
        '2026-03-02 · Demo Settlement 1');
    // And it is the *same* string the picker offers, because both read one helper.
    final offered = await references.optionsFor('dip_day');
    expect(offered.single.name, await references.nameFor('dip_day', 'day-1'));
    // A day revoked by the plan's author between capture and resume shows nothing
    // rather than a uuid — the row is gone, and inventing a label would be worse.
    expect(await references.nameFor('dip_day', 'day-gone'), isNull);
  });
}
