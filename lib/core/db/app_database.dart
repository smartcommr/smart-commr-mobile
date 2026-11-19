import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlcipher_flutter_libs/sqlcipher_flutter_libs.dart';
import 'package:sqlite3/open.dart';

import 'db_key_manager.dart';
import 'tables.dart';

part 'app_database.g.dart';

/// The device's single system of record (SAD §6.3).
///
/// Every write in the app lands here first; the UI reads only from here;
/// the sync engine drains/refreshes it in the background. Encrypted with
/// SQLCipher AES-256, key in the platform keystore (M-NFR-005).
///
/// Run `dart run build_runner build` after schema changes (generates
/// app_database.g.dart — tool/bootstrap.sh does this for you).
@DriftDatabase(tables: [
  RefStates,
  RefLgas,
  RefWards,
  RefSettlements,
  RefProjects,
  OptionItems,
  ScoringWeights,
  FormSchemas,
  Communities,
  Stakeholders,
  Submissions,
  OutboxEntries,
  MediaIndexEntries,
  DipDays,
  DipPlans,
  TrackerRows,
  SyncCursors,
  DiagEntries,
  KvStore,
  OrgProfile,
])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor);

  factory AppDatabase.open() => AppDatabase(_openEncrypted());

  /// In-memory database for widget/unit tests (unencrypted).
  /// In-memory database for tests. [executor] lets a migration test open the
  /// app's schema over a connection it prepared at an older version.
  factory AppDatabase.forTesting([QueryExecutor? executor]) =>
      AppDatabase(executor ?? NativeDatabase.memory());

  @override
  int get schemaVersion => 10;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) => m.createAll(),
        // Phase upgrades add typed drift migrations here; never destructive.
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            // v2 (Phase 4): the geo mirrors carry the server entity id, so a
            // capture can reference a state/LGA/ward/settlement the way the
            // rendering contract and the server's materializer expect.
            // Existing rows get null and are refilled by the next reference
            // sync, which replaces the geo snapshot wholesale.
            await m.addColumn(refStates, refStates.id);
            await m.addColumn(refLgas, refLgas.id);
            await m.addColumn(refWards, refWards.id);
            await m.addColumn(refSettlements, refSettlements.id);

            // Communities hold the same references their capture does, and
            // the list needs a few fields without parsing every payload.
            await m.renameColumn(communities, 'state_code', communities.stateRef);
            await m.renameColumn(communities, 'lga_code', communities.lgaRef);
            await m.renameColumn(communities, 'ward_code', communities.wardRef);
            await m.addColumn(communities, communities.estimatedPopulation);
            await m.addColumn(communities, communities.accessibilityStatus);
            await m.addColumn(communities, communities.flaggedDuplicate);
          }
          if (from < 3) {
            // v3 (Phase 5): the sync engine needs durable backoff state and
            // somewhere to put a rejection's detail. Upgrading a device that
            // already has queued captures must not disturb them — every
            // addition is nullable or defaulted, and the outbox keeps its
            // rows (and therefore its place in line).
            await m.addColumn(outboxEntries, outboxEntries.nextAttemptAt);
            await m.addColumn(submissions, submissions.attentionCode);
            await m.addColumn(submissions, submissions.attentionDetailJson);
            await m.createTable(diagEntries);
          }
          if (from < 4) {
            // v4 (Phase 6): the stakeholder mirror MOB-05's per-community
            // list reads. A new table only — no existing row is touched, so
            // a device mid-visit with queued captures upgrades without
            // noticing. Rows for stakeholders captured *before* this upgrade
            // are not backfilled: their submissions are already on their way
            // to the server, and inventing mirror rows from payloads would
            // guess at communities the worker may since have renamed.
            await m.createTable(stakeholders);
          }
          if (from < 5) {
            // v5 (Phase 9): three tables that have existed since v1 and never
            // been written get their first reader, and each was missing the
            // one column its job needs.
            //
            // Every addition is nullable or defaulted, so a handset upgrading
            // mid-visit keeps its drafts, its outbox and its place in line.
            // Nothing is backfilled and nothing needs to be: all three tables
            // are empty on every device in existence, because no code has ever
            // inserted a row into them.
            await m.addColumn(trackerRows, trackerRows.trackerId);
            await m.addColumn(trackerRows, trackerRows.pendingSubmissionId);

            await m.addColumn(dipDays, dipDays.planId);
            await m.addColumn(dipDays, dipDays.projectId);
            await m.addColumn(dipDays, dipDays.distanceFromMeetingPoint);
            await m.addColumn(dipDays, dipDays.estimatedTravelTime);
            await m.addColumn(dipDays, dipDays.payloadJson);

            await m.addColumn(mediaIndexEntries, mediaIndexEntries.serverMediaId);
            await m.addColumn(mediaIndexEntries, mediaIndexEntries.parkedRecordId);
            await m.addColumn(mediaIndexEntries, mediaIndexEntries.contextJson);
            await m.addColumn(mediaIndexEntries, mediaIndexEntries.attemptCount);
            await m.addColumn(mediaIndexEntries, mediaIndexEntries.lastError);
            await m.addColumn(mediaIndexEntries, mediaIndexEntries.nextAttemptAt);
          }
          if (from < 6) {
            // v6 (Phase 11.5): the organisation's own MOB-03 profile, mirrored
            // for offline read. A brand-new table holding nothing but a cache,
            // so there is nothing to migrate and nothing to backfill — the next
            // pull fills it, and a handset that never pulls simply shows the
            // empty state.
            await m.createTable(orgProfile);
          }
          if (from < 7) {
            // v7 (project scoping): the handset learns which projects its user
            // is assigned to, and stops showing the rest.
            //
            // Both additions are defaulted or nullable, so drafts, the outbox
            // and its queue order are untouched — a device upgrading mid-round
            // keeps every queued capture and its position.
            //
            // `assigned` defaults **true** and `projectId` starts null on
            // purpose. An upgraded device has never been told its assignments,
            // and the rule throughout this feature is that not-yet-known fails
            // open: it keeps showing everything until a reference pull replaces
            // that with fact. The alternative — defaulting closed — blanks a
            // handset at upgrade and leaves it blank until it finds signal,
            // which is the one outcome worth engineering against.
            await m.addColumn(refProjects, refProjects.assigned);
            await m.addColumn(trackerRows, trackerRows.projectId);
          }
          if (from < 8) {
            // v8 (MON-03 on the handset): a second living tracker shares the
            // mirror, so a row has to say which one it belongs to.
            //
            // Defaulted `implementation`, not nullable: every row already in the
            // table is MON-01's, so the default states a fact about them rather
            // than leaving one to be inferred. A nullable column would have made
            // every reader answer "and what does null mean here" — and the honest
            // answer would have been "MON-01", which is what the default says.
            await m.addColumn(trackerRows, trackerRows.trackerKind);
          }
          if (from < 9) {
            // v9 (MOB-13 day plan on the handset): the DIP *headers* in scope
            // arrive on their own inbox key and need a mirror of their own —
            // `dip_days` is the approved schedule and must stay exactly that.
            // A new table, so nothing already on the device is touched.
            await m.createTable(dipPlans);
          }
          if (from < 10) {
            // v10 (MOB-13 day outcome): the one unsent edit a day can carry. The
            // recorded outcome rides `payload_json` like every other new server
            // key, so two columns are all the schema needs (mobile phase 24).
            await m.addColumn(dipDays, dipDays.pendingOutcomeJson);
            await m.addColumn(dipDays, dipDays.pendingSubmissionId);
          }
        },
      );

  /// Durable key-value read ([KvStore]) — device id, seq counter,
  /// active project, storage bookkeeping.
  Future<String?> kvGet(String key) async {
    final row = await (select(kvStore)..where((t) => t.k.equals(key)))
        .getSingleOrNull();
    return row?.v;
  }

  Future<void> kvPut(String key, String value) =>
      into(kvStore).insertOnConflictUpdate(
        KvStoreCompanion(k: Value(key), v: Value(value)),
      );

  /// Forgets a key. For a stored choice that has stopped being valid — a
  /// dangling entry read back as null is two facts that disagree, and one of
  /// them wins silently.
  Future<void> kvDelete(String key) =>
      (delete(kvStore)..where((t) => t.k.equals(key))).go();

  /// Remote wipe / logout (M-SYS-003): clear rows but keep the handle valid.
  /// Full wipe additionally destroys the key via [DbKeyManager.destroyKey]
  /// and deletes the file.
  Future<void> wipeAllTables() async {
    await transaction(() async {
      for (final table in allTables) {
        await delete(table).go();
      }
    });
  }
}

QueryExecutor _openEncrypted() {
  return LazyDatabase(() async {
    final dir = await getApplicationSupportDirectory();
    final file = File(p.join(dir.path, 'smart_commr.db'));
    final key = await const DbKeyManager().getOrCreateKey();

    return NativeDatabase.createInBackground(
      file,
      // The database lives in its own isolate — the SQLCipher lib wiring
      // must happen THERE, not in the UI isolate, or sqlite3 tries the
      // stock libsqlite3.so and crashes at first open.
      isolateSetup: () async {
        await applyWorkaroundToOpenSqlCipherOnOldAndroidVersions();
        open.overrideFor(OperatingSystem.android, openCipherOnAndroid);
      },
      setup: (db) {
        // Keyed before any other statement; key never appears in logs.
        db.execute("PRAGMA key = '$key';");
        db.execute('PRAGMA foreign_keys = ON;');
      },
    );
  });
}
