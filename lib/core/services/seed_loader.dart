import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../db/app_database.dart';
import '../diagnostics/diag_log.dart';

typedef AssetStringLoader = Future<String> Function(String path);

/// First-launch seeding of the two things a tool needs before it can render
/// (M-SYS-011): the option lists it offers, and the form documents themselves.
///
/// Loads the backend's own artefacts from `assets/seed/` — so item codes agree with
/// the server by construction (submissions store codes, never labels) and a document
/// is byte-for-byte the one the server published. Idempotent and versioned: each seed
/// records its applied `_meta.version` under its own [KvStore] key, and an unchanged
/// version is a no-op. Both are superseded by the sync streams on first sync.
class SeedLoader {
  SeedLoader(this._db, {AssetStringLoader? loadAsset})
      : _loadAsset = loadAsset ?? rootBundle.loadString;

  final AppDatabase _db;
  final AssetStringLoader _loadAsset;

  static const seedVersionKey = 'seed_version';
  static const assetPath = 'assets/seed/commr_option_lists_seed.json';

  static const schemaSeedVersionKey = 'form_schema_seed_version';
  static const schemaAssetPath = 'assets/seed/form_schemas_seed.json';

  /// Applies both seeds. Returns true when either of them did something.
  ///
  /// Each is gated on its own version key, so a change to one does not re-run the
  /// other. They are also **isolated from each other**: `main` awaits this before the
  /// app can open, so one unreadable asset must not take the launch down or deny the
  /// device the other seed. A failure is written to the diagnostics log rather than
  /// swallowed — a device that renders no forms should be able to say why.
  Future<bool> ensureSeeded() async {
    var applied = false;
    for (final seed in [
      (name: 'option_lists', run: _ensureOptionsSeeded),
      (name: 'form_schemas', run: ensureSchemasSeeded),
    ]) {
      try {
        applied = await seed.run() || applied;
      } catch (e) {
        await DiagLog(_db).warn('seed.failed', {'seed': seed.name, 'error': e.toString()});
      }
    }
    return applied;
  }

  /// Form documents, so a tool renders before the first `/sync/schemas` pull.
  ///
  /// Without this, a tool with a `schemaCode` and no schema row falls through to
  /// `PlaceholderToolScreen` — which tells the worker the tool "arrives in build phase
  /// N", of a tool that is built, published and waiting on the wire.
  ///
  /// **Fills a gap; never overwrites.** `insertOrIgnore`, not upsert, and that is the
  /// whole safety argument: the backend reconciles a published document in place when a
  /// change only widens it (phase 30 removed the bound `enum`s that way), so a device
  /// that has synced holds the *newer* v1 while this asset holds whatever was current
  /// when the app was built. An upsert here would push the stale one back over it. A
  /// document the device already has, from any source, wins.
  ///
  /// Only the highest version of each code is seeded — see the generator. A device
  /// that has never synced holds no drafts against an older version, so there is
  /// nothing for one to bind to.
  Future<bool> ensureSchemasSeeded() async {
    final doc = jsonDecode(await _loadAsset(schemaAssetPath)) as Map<String, dynamic>;
    final meta = doc['_meta'] as Map<String, dynamic>? ?? const {};
    final version = meta['version'] as String? ?? 'unversioned';
    if (await _db.kvGet(schemaSeedVersionKey) == version) return false;

    final now = DateTime.now();
    final rows = [
      for (final entry in (doc['schemas'] as List).cast<Map<String, dynamic>>())
        FormSchemasCompanion.insert(
          code: entry['code'] as String,
          version: entry['version'] as int,
          schemaJson: jsonEncode(entry['document']),
          receivedAt: now,
        ),
    ];

    await _db.transaction(() async {
      await _db.batch((b) => b.insertAll(_db.formSchemas, rows,
          mode: InsertMode.insertOrIgnore));
      await _db.kvPut(schemaSeedVersionKey, version);
    });
    return true;
  }

  /// Returns true when the option-list seed was (re)applied, false when current.
  Future<bool> _ensureOptionsSeeded() async {
    final doc =
        jsonDecode(await _loadAsset(assetPath)) as Map<String, dynamic>;
    final meta = doc['_meta'] as Map<String, dynamic>? ?? const {};
    final version = meta['version'] as String? ?? 'unversioned';
    if (await _db.kvGet(seedVersionKey) == version) return false;

    final rows = <OptionItemsCompanion>[];
    for (final list in (doc['lists'] as List).cast<Map<String, dynamic>>()) {
      final listCode = list['code'] as String;
      final allowsOther = list['allows_other_text'] as bool? ?? false;
      for (final item in (list['items'] as List).cast<Map<String, dynamic>>()) {
        rows.add(OptionItemsCompanion.insert(
          listCode: listCode,
          optionCode: item['code'] as String,
          labelEn: item['label_en'] as String,
          labelHa: Value(item['label_ha'] as String?),
          sortOrder: Value(item['sort_order'] as int? ?? 0),
          allowsOtherText: Value(allowsOther),
          // Retired items ship in the seed on purpose: a legacy code spelling has
          // to resolve a label for rows that already store it. It must not reach a
          // picker, though, and `OptionCatalog` filters on this flag — so a seed
          // that dropped it would offer two spellings of one option on a fresh
          // handset, offline, until the first reference pull corrected it.
          active: Value(item['active'] as bool? ?? true),
        ));
      }
    }

    // One transaction: the version marker advances atomically with the data
    // it describes — a kill mid-seed re-seeds cleanly on next launch.
    await _db.transaction(() async {
      await _db.batch(
          (b) => b.insertAllOnConflictUpdate(_db.optionItems, rows));
      await _db.kvPut(seedVersionKey, version);
    });
    return true;
  }
}
