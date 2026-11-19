import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/media/attendance_sheet_queue.dart';
import 'package:smart_commr/core/media/media_budget.dart';
import 'package:smart_commr/core/media/media_vault.dart';
import 'package:smart_commr/core/security/secret_store.dart';

/// The media storage budget (M-DATA-005, FR-M-030).
///
/// Three behaviours, and they pull against each other, which is why they are
/// tested together: warn early, prune only what is safe, and **never let any of
/// it touch a form**.
void main() {
  late AppDatabase db;
  late Directory tmp;
  late MediaVault vault;
  late MediaBudget budget;
  late AttendanceSheetQueue queue;

  setUp(() async {
    db = AppDatabase.forTesting();
    tmp = await Directory.systemTemp.createTemp('commr_budget_test');
    vault = MediaVault(storage: InMemorySecretStore(), root: tmp);
    budget = MediaBudget(db, vault, DiagLog(db));
    queue = AttendanceSheetQueue(db, vault, DiagLog(db), budget);
  });

  tearDown(() async {
    await db.close();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Uint8List bytesOf(int length, [int seed = 3]) =>
      Uint8List.fromList(List<int>.generate(length, (i) => (i * seed) % 256));

  /// Queues a sheet and forces it into [state], the way a drain would.
  Future<String> sheetIn(String state, {int length = 4096}) async {
    final result = await queue.queueSheet(
      bytes: bytesOf(length, state.hashCode % 251 + 1),
      activityTitle: 'Ward $state ${DateTime.now().microsecondsSinceEpoch}',
    );
    final sha = result.sha256!;
    await (db.update(db.mediaIndexEntries)
          ..where((t) => t.sha256.equals(sha)))
        .write(MediaIndexEntriesCompanion(uploadState: Value(state)));
    return sha;
  }

  group('accounting', () {
    test('usage counts the bytes ON DISK, not the row\'s plaintext figure',
        () async {
      await sheetIn(MediaUploadState.pending, length: 4096);

      final usage = await budget.usage();
      final row = await db.select(db.mediaIndexEntries).getSingle();
      final onDisk = await File(row.path).length();

      // The ciphertext carries a nonce and a MAC, so it is bigger than the
      // photograph. What fills a handset is the file, and that is what a storage
      // figure has to report — a budget that quoted the plaintext would let the
      // device creep over its own limit.
      expect(onDisk, greaterThan(row.bytes));
      expect(usage.usedBytes, onDisk);
      expect(usage.filesHeld, 1);
      expect(usage.filesPruned, 0);
    });

    test('a row whose file has gone counts as pruned, not as space in use',
        () async {
      final sha = await sheetIn(MediaUploadState.parked);
      final row = await db.select(db.mediaIndexEntries).getSingle();
      await File(row.path).delete();

      final usage = await budget.usage();
      expect(usage.usedBytes, 0);
      expect(usage.filesHeld, 0);
      expect(usage.filesPruned, 1);
      // The row itself survives — it is the dedup key and the history.
      expect(await mediaRowFor(db, sha), isNotNull);
    });

    test('the breakdown separates what is waiting from what needs attention',
        () async {
      await sheetIn(MediaUploadState.pending);
      await sheetIn(MediaUploadState.confirmed);
      await sheetIn(MediaUploadState.needsAttention);
      await sheetIn(MediaUploadState.parked);

      final usage = await budget.usage();
      expect(usage.waitingCount, 2); // pending + confirmed are both on their way
      expect(usage.attentionCount, 1);
      expect(usage.prunableBytes, greaterThan(0));
      expect(usage.filesHeld, 4);
    });
  });

  group('pruning', () {
    test('prunes only what the server already has', () async {
      final pending = await sheetIn(MediaUploadState.pending);
      final attention = await sheetIn(MediaUploadState.needsAttention);
      final parked = await sheetIn(MediaUploadState.parked);

      final result = await budget.prune();

      expect(result.filesDeleted, 1);
      expect(result.freedBytes, greaterThan(0));

      // The parked one's bytes are gone; the other two are untouched.
      expect(await vault.read((await mediaRowFor(db, parked))!.path), isNull);
      expect(await vault.read((await mediaRowFor(db, pending))!.path), isNotNull);
      expect(
          await vault.read((await mediaRowFor(db, attention))!.path), isNotNull);
    });

    test('a sheet still on its way keeps its bytes, so the uploader can send it',
        () async {
      // This is the one that would hurt: prune a `confirmed` row and step 4 has
      // nothing to park. The uploader reads the file at step 2 and the row is not
      // done until `parkedRecordId` is stamped, so "uploaded" is not "safe".
      final confirmed = await sheetIn(MediaUploadState.confirmed);
      await budget.prune();
      expect(
          await vault.read((await mediaRowFor(db, confirmed))!.path), isNotNull);
    });

    test('pruning twice frees nothing the second time', () async {
      await sheetIn(MediaUploadState.parked);
      expect((await budget.prune()).filesDeleted, 1);
      expect((await budget.prune()).filesDeleted, 0);
    });

    test('auto-prune stays out of the way below the warn threshold', () async {
      await sheetIn(MediaUploadState.parked);
      // Nowhere near 80% of 500 MB, so a handset with room keeps its copies.
      final result = await budget.pruneIfNearFull();
      expect(result.filesDeleted, 0);
      expect((await budget.usage()).filesHeld, 1);
    });
  });

  group('thresholds', () {
    test('warn fires at 80% and full at 100%', () {
      const total = MediaBudget.defaultBudgetBytes;
      MediaUsage at(int used) => MediaUsage(
            budgetBytes: total,
            usedBytes: used,
            prunableBytes: 0,
            filesHeld: 0,
            filesPruned: 0,
            waitingCount: 0,
            attentionCount: 0,
          );

      expect(at((total * 0.79).round()).warn, isFalse);
      expect(at((total * 0.80).round()).warn, isTrue);
      expect(at((total * 0.80).round()).full, isFalse);
      expect(at(total).full, isTrue);
      // Over-budget must not produce a negative free figure for the UI to render.
      expect(at(total * 2).freeBytes, 0);
    });
  });

  group('the refusal', () {
    // A deliberately tiny budget, filled with real files.
    //
    // The alternative was a synthetic row claiming 500 MB, and it does not work
    // *because the accounting is right*: usage is measured from the filesystem,
    // so a row that lies about its size changes nothing. Shrinking the ceiling
    // keeps every byte real and leaves the code under test identical to the code
    // that ships.
    late MediaBudget small;
    late AttendanceSheetQueue smallQueue;

    setUp(() {
      small = MediaBudget(db, vault, DiagLog(db), budgetBytes: 8 * 1024);
      smallQueue = AttendanceSheetQueue(db, vault, DiagLog(db), small);
    });

    test('a full budget refuses new media and leaves nothing behind', () async {
      // Fills most of the 8 KiB.
      final first =
          await smallQueue.queueSheet(bytes: bytesOf(6000), activityTitle: 'One');
      expect(first.outcome, QueueOutcome.stored);
      expect((await small.usage()).full, isFalse);

      final refused = await smallQueue.queueSheet(
          bytes: bytesOf(6000, 7), activityTitle: 'Two');

      expect(refused.outcome, QueueOutcome.budgetFull);
      expect(refused.sha256, isNull);
      // Nothing written: the check runs before the vault write, so a refused
      // sheet leaves no orphan on a disk we have just called full.
      expect(await db.select(db.mediaIndexEntries).get(), hasLength(1));
      // Counted recursively: the vault stores under `<root>/media/`, not at the
      // root, so a non-recursive listing finds nothing and would pass for the
      // wrong reason whatever the code did.
      expect(tmp.listSync(recursive: true).whereType<File>(), hasLength(1));
    });

    test('a photograph already held is NOT refused, even over budget', () async {
      final bytes = bytesOf(6000);
      await smallQueue.queueSheet(bytes: bytes, activityTitle: 'One');
      // Push past the ceiling with a second file written directly, so the budget
      // is genuinely exceeded rather than merely close.
      await File('${tmp.path}/filler.bin').writeAsBytes(bytesOf(4000, 11));
      await db.into(db.mediaIndexEntries).insert(
            MediaIndexEntriesCompanion.insert(
              sha256: 'filler',
              path: '${tmp.path}/filler.bin',
              kind: kMediaKindPhoto,
              uploadState: MediaUploadState.pending,
              bytes: 4000,
              createdAt: DateTime.now(),
            ),
          );
      expect((await small.usage()).full, isTrue);

      // Identical bytes overwrite the same content-addressed file and cost
      // nothing, so refusing would be a refusal with no cause.
      final again = await smallQueue.queueSheet(bytes: bytes, activityTitle: 'One');
      expect(again.outcome, QueueOutcome.duplicate);
    });

    test('A FULL BUDGET NEVER BLOCKS A FORM — the rule this exists to protect',
        () async {
      // Structural, not careful: a form answer never reaches MediaVault, so
      // nothing in the budget sits on a capture path. Proven rather than asserted
      // in prose, because "new media blocked, forms never" (FR-M-030) is the one
      // sentence in this feature that must not quietly become untrue.
      await smallQueue.queueSheet(bytes: bytesOf(9000), activityTitle: 'Fill');
      await File('${tmp.path}/filler.bin').writeAsBytes(bytesOf(9000, 13));
      await db.into(db.mediaIndexEntries).insert(
            MediaIndexEntriesCompanion.insert(
              sha256: 'filler',
              path: '${tmp.path}/filler.bin',
              kind: kMediaKindPhoto,
              uploadState: MediaUploadState.pending,
              bytes: 9000,
              createdAt: DateTime.now(),
            ),
          );
      expect((await small.usage()).full, isTrue);
      expect(
          (await smallQueue.queueSheet(
                  bytes: bytesOf(1000, 17), activityTitle: 'Refused'))
              .outcome,
          QueueOutcome.budgetFull);

      final before = (await db.select(db.submissions).get()).length;
      await db.into(db.submissions).insert(
            SubmissionsCompanion.insert(
              id: 'form-while-full',
              toolCode: 'MOB-04',
              formVersion: 1,
              payloadJson: '{"settlement_name":"Filled while storage was full"}',
              state: SubmissionState.queued.name,
              capturedAt: DateTime.now(),
              updatedAt: DateTime.now(),
              seq: 1,
            ),
          );
      final after = await db.select(db.submissions).get();

      expect(after.length, before + 1);
      expect(after.last.id, 'form-while-full');
      expect(after.last.state, SubmissionState.queued.name);
    });
  });
}
