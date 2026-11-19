import 'dart:convert';

import 'package:drift/drift.dart' hide isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/seed_loader.dart';

const _fixtureV1 = '''
{
  "_meta": {"version": "test-1"},
  "lists": [
    {
      "code": "yes_no", "name": "Yes / No", "allows_other_text": false,
      "items": [
        {"code": "yes", "label_en": "Yes", "sort_order": 0},
        {"code": "no", "label_en": "No", "sort_order": 1}
      ]
    },
    {
      "code": "water_sources", "name": "Water Sources", "allows_other_text": true,
      "items": [
        {"code": "borehole", "label_en": "Borehole", "label_ha": "Rijiyar burtsatse", "sort_order": 0}
      ]
    }
  ]
}
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;

  setUp(() => db = AppDatabase.forTesting());
  tearDown(() => db.close());

  /// The loader reads two assets now, so the fake has to answer by path — an
  /// option-list fixture handed to the schema seed is a parse failure, not a seed.
  SeedLoader loaderFor(String json, {String? schemas}) => SeedLoader(
        db,
        loadAsset: (path) async => path == SeedLoader.schemaAssetPath
            ? (schemas ?? '{"_meta": {"version": "test"}, "schemas": []}')
            : json,
      );

  test('first run seeds option items with codes, labels, flags', () async {
    expect(await loaderFor(_fixtureV1).ensureSeeded(), isTrue);

    final rows = await db.select(db.optionItems).get();
    expect(rows, hasLength(3));

    final borehole =
        rows.singleWhere((r) => r.optionCode == 'borehole');
    expect(borehole.listCode, 'water_sources');
    expect(borehole.labelEn, 'Borehole');
    expect(borehole.labelHa, 'Rijiyar burtsatse');
    expect(borehole.allowsOtherText, isTrue);

    final yes = rows.singleWhere((r) => r.optionCode == 'yes');
    expect(yes.labelHa, isNull);
    expect(yes.allowsOtherText, isFalse);

    expect(await db.kvGet(SeedLoader.seedVersionKey), 'test-1');
  });

  test('same version is a no-op (idempotent across launches)', () async {
    await loaderFor(_fixtureV1).ensureSeeded();

    // Simulate a later server-side relabel via the reference stream…
    await (db.update(db.optionItems)
          ..where((t) => t.optionCode.equals('yes')))
        .write(const OptionItemsCompanion(labelEn: Value('Yes (server)')));

    // …the same seed version must not clobber it.
    expect(await loaderFor(_fixtureV1).ensureSeeded(), isFalse);
    final yes = await (db.select(db.optionItems)
          ..where((t) => t.optionCode.equals('yes')))
        .getSingle();
    expect(yes.labelEn, 'Yes (server)');
  });

  test('a new seed version upserts without deleting extra rows', () async {
    await loaderFor(_fixtureV1).ensureSeeded();

    final v2 = jsonDecode(_fixtureV1) as Map<String, dynamic>;
    (v2['_meta'] as Map<String, dynamic>)['version'] = 'test-2';
    ((v2['lists'] as List).first as Map<String, dynamic>)['items'] = [
      {'code': 'yes', 'label_en': 'Yes!', 'sort_order': 0},
    ];

    expect(await loaderFor(jsonEncode(v2)).ensureSeeded(), isTrue);

    final rows = await db.select(db.optionItems).get();
    expect(rows, hasLength(3)); // 'no' not deleted — upsert only
    final yes = rows.singleWhere((r) => r.optionCode == 'yes');
    expect(yes.labelEn, 'Yes!');
    expect(await db.kvGet(SeedLoader.seedVersionKey), 'test-2');
  });

  test('the real bundled asset seeds and matches the backend shape', () async {
    expect(await SeedLoader(db).ensureSeeded(), isTrue);

    final rows = await db.select(db.optionItems).get();
    expect(rows.length, greaterThan(250));

    // Canonical backend codes (W-SYS-013): submissions store these.
    final yes = rows.singleWhere(
        (r) => r.listCode == 'yes_no' && r.optionCode == 'yes');
    expect(yes.labelEn, 'Yes');

    // MON-02 mobile additions present.
    expect(rows.any((r) => r.listCode == 'supervision_status'), isTrue);
  });
}
