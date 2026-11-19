import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/tools.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/seed_loader.dart';
import 'package:smart_commr/features/capture/domain/form_schema_doc.dart';

/// The bundled form documents (M-SYS-011).
///
/// A tool with a `schemaCode` and no schema row falls through to
/// `PlaceholderToolScreen`, which said "this tool arrives in build phase N" — of a tool
/// that is built, published, and simply not pulled yet. Seeding removes that state on a
/// fresh install; these tests are what keep the asset honest.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;

  setUp(() => db = AppDatabase.forTesting());
  tearDown(() => db.close());

  Future<Map<String, dynamic>> asset() async =>
      jsonDecode(await rootBundle.loadString(SeedLoader.schemaAssetPath))
          as Map<String, dynamic>;

  test('the Action Plan document ships, and parses under the rendering contract',
      () async {
    // The tool this was asked about by name. Anything that renders has to clear the
    // contract parser first, so parsing it here is the real assertion.
    final doc = await asset();
    final entry = (doc['schemas'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((s) => s['code'] == 'mob08_activity');

    final parsed = FormSchemaDoc.parse(entry['document'] as Map<String, dynamic>);

    expect(parsed.sections, isNotEmpty);
    expect(parsed.isSystem, isFalse);
  });

  test('every registered tool with a schemaCode has a document to render', () async {
    // The whole point: no tool in the grid may open onto "coming soon" on a fresh
    // install. A tool added to `kTools` with a schemaCode the seed lacks fails here
    // rather than on a handset in a ward.
    final doc = await asset();
    final seeded = {
      for (final s in (doc['schemas'] as List).cast<Map<String, dynamic>>())
        s['code'] as String,
    };

    final missing = [
      for (final tool in kTools)
        if (tool.schemaCode != null && !seeded.contains(tool.schemaCode)) tool.code,
    ];

    expect(missing, isEmpty,
        reason: 'run `python3 tool/build_form_schema_seed.py` after the backend publishes');
  });

  test('seeding makes the documents readable, and is a no-op on the next launch',
      () async {
    expect(await SeedLoader(db).ensureSchemasSeeded(), isTrue);

    final rows = await db.select(db.formSchemas).get();
    expect(rows.map((r) => r.code), contains('mob08_activity'));

    // Same version, second launch: nothing to do.
    expect(await SeedLoader(db).ensureSchemasSeeded(), isFalse);
  });

  test('a document the device already has is never overwritten by the seed', () async {
    // The safety argument for `insertOrIgnore`. The backend reconciles a published
    // document in place when a change only widens it — phase 30 removed the bound
    // `enum`s that way — so a synced v1 can be *newer* than the bundled v1. An upsert
    // would push the stale asset back over it.
    await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
          code: 'mob08_activity',
          version: 1,
          schemaJson: '{"from":"sync"}',
          receivedAt: DateTime(2026, 8, 1),
        ));

    await SeedLoader(db).ensureSchemasSeeded();

    final row = await (db.select(db.formSchemas)
          ..where((t) => t.code.equals('mob08_activity')))
        .getSingle();
    expect(row.schemaJson, '{"from":"sync"}');
  });

  test('one unreadable asset does not deny the device the other seed', () async {
    // `main` awaits `ensureSeeded()` before the app can open, so this must not throw.
    final loader = SeedLoader(db,
        loadAsset: (path) async => path == SeedLoader.schemaAssetPath
            ? 'not json at all'
            : await rootBundle.loadString(path));

    expect(await loader.ensureSeeded(), isTrue); // the option lists still landed
    expect(await db.select(db.optionItems).get(), isNotEmpty);
    expect(await db.select(db.formSchemas).get(), isEmpty);

    // …and it said so rather than failing silently.
    final diag = await db.select(db.diagEntries).get();
    expect(diag.map((e) => e.event), contains('seed.failed'));
  });
}
