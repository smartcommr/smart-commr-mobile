import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/media/attendance_sheet_queue.dart';
import 'package:smart_commr/core/media/attendance_sheet_uploader.dart';
import 'package:smart_commr/core/media/media_budget.dart';
import 'package:smart_commr/core/media/media_vault.dart';
import 'package:smart_commr/core/network/api_client.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/security/token_store.dart';

/// MON-04's paper path (M-MON04-030, contract §7.7).
///
/// The interesting thing here is not the happy path but the **retry**: four
/// calls, none idempotent by content, and step 4 creates a row every time it
/// succeeds. So what is under test is that each step's result is written down
/// before the next is attempted, and that a resumed sheet never repeats a step
/// it already finished.
class _FakeAdapter implements HttpClientAdapter {
  final Map<String, List<ResponseBody>> scripts = {};
  final List<String> calls = [];
  /// The JSON body each call was made with, so a test can assert what actually
  /// left the device rather than what the queue meant to send.
  final Map<String, Map<String, dynamic>> bodies = {};
  int failPutTimes = 0;

  Map<String, dynamic> bodyFor(String key) =>
      bodies[key] ?? (throw StateError('no call recorded for $key'));

  void script(String key, Map<String, dynamic> data,
      {bool ok = true, int status = 200, String? errorCode}) {
    scripts.putIfAbsent(key, () => []).add(ResponseBody.fromString(
          jsonEncode({
            'status': ok,
            'message': ok ? '' : 'no',
            'data': data,
            if (errorCode != null) 'error_code': errorCode,
          }),
          status,
          headers: {
            'content-type': ['application/json']
          },
        ));
  }

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final key = '${options.method} ${options.path}';
    calls.add(key);
    if (options.data case final Map<String, dynamic> body) bodies[key] = body;
    // The presigned PUT goes to a different host entirely, with no bearer token.
    if (options.method == 'PUT') {
      if (failPutTimes > 0) {
        failPutTimes--;
        throw DioException.connectionError(
            requestOptions: options, reason: 'link dropped');
      }
      return ResponseBody.fromString('', 200, headers: {
        'content-type': ['text/plain']
      });
    }
    final queue = scripts[key];
    if (queue == null || queue.isEmpty) {
      throw StateError('no script for $key');
    }
    return queue.removeAt(0);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late AppDatabase db;
  late _FakeAdapter adapter;
  // The two halves of the paper path, wired as the app wires them. They share a
  // database and a vault and know nothing of each other: the queue writes a row,
  // the uploader picks it up on the next drain. Every test below that queues and
  // then drains is also a test that the handoff works through storage alone.
  late AttendanceSheetQueue sheets;
  late AttendanceSheetUploader uploader;
  late Directory tmp;

  const uploadUrl = 'https://storage.test.local/bucket/object?X-Amz-Expires=900';

  setUp(() async {
    db = AppDatabase.forTesting();
    adapter = _FakeAdapter();
    final client = ApiClient(TokenStore(InMemorySecretStore()),
        baseUrl: 'https://test.local');
    client.dio.httpClientAdapter = adapter;
    tmp = await Directory.systemTemp.createTemp('commr_media_test');
    final vault = MediaVault(storage: InMemorySecretStore(), root: tmp);
    sheets = AttendanceSheetQueue(
        db, vault, DiagLog(db), MediaBudget(db, vault, DiagLog(db)));
    uploader = AttendanceSheetUploader(db, client, vault, DiagLog(db));
  });

  tearDown(() async {
    await db.close();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Uint8List sheetBytes([int seed = 1]) =>
      Uint8List.fromList(List<int>.generate(64, (i) => (i * seed) % 256));

  void scriptHappyPath({String mediaId = 'media-1', String parkedId = 'extract-1'}) {
    adapter.script('POST /api/v1/media/uploads',
        {'id': mediaId, 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.script('POST /api/v1/media/uploads/$mediaId/confirm',
        {'id': mediaId, 'uploaded': true});
    adapter.script('POST /api/v1/attendance-sheets',
        {'id': parkedId, 'state': 'uploaded'});
  }

  test('the activity anchor travels with the photograph', () async {
    // MON-04 v2's anchor (W-MON-04-040, contract §7.7). The context map IS the
    // step-4 request body, so this is also the test that the REST names
    // (`activity_source` / `activity_row_id`) are what leave the device — the
    // form's own properties are `activity_source_kind` / `activity_source_id`, and
    // the queue is where the two vocabularies meet.
    scriptHappyPath();
    final queued = await sheets.queueSheet(
      bytes: sheetBytes(),
      activityTitle: 'Household sensitisation drive',
      communityId: 'community-1',
      projectId: 'project-1',
      activitySource: 'action_plan',
      activityRowId: 'row-1',
    );

    final row = await (db.select(db.mediaIndexEntries)
          ..where((t) => t.sha256.equals(queued.sha256!)))
        .getSingle();
    final context = jsonDecode(row.contextJson!) as Map<String, dynamic>;
    expect(context['activity_source'], 'action_plan');
    expect(context['activity_row_id'], 'row-1');

    // …and the server is sent exactly that, spread into the body.
    await uploader.drain();
    final body = adapter.bodyFor('POST /api/v1/attendance-sheets');
    expect(body['activity_source'], 'action_plan');
    expect(body['activity_row_id'], 'row-1');
    expect(body['activity_title'], 'Household sensitisation drive');
  });

  test('an unanchored sheet sends no anchor rather than an empty one', () async {
    // Absent, not blank: the server defaults a missing source to `unplanned`, and an
    // empty string is a code it does not publish.
    final queued = await sheets.queueSheet(
      bytes: sheetBytes(2),
      activityTitle: 'Ad-hoc dialogue',
      communityId: 'community-1',
    );

    final row = await (db.select(db.mediaIndexEntries)
          ..where((t) => t.sha256.equals(queued.sha256!)))
        .getSingle();
    final context = jsonDecode(row.contextJson!) as Map<String, dynamic>;
    expect(context.containsKey('activity_source'), isFalse);
    expect(context.containsKey('activity_row_id'), isFalse);
  });

  test('a payment sheet is handed to finance, not to the attendance queue', () async {
    // One queue, two kinds of paper (§7.7 and §7.14). The destination travels with
    // the row and is *removed* before the body is sent: the server never asked for a
    // routing hint, and a stray key is how a contract grows a field nobody wrote down.
    adapter.script('POST /api/v1/media/uploads', {'id': 'media-p', 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.script('POST /api/v1/media/uploads/media-p/confirm', {'id': 'media-p', 'uploaded': true});
    adapter.script('POST /api/v1/payment-sheets', {'id': 'pextract-1', 'state': 'uploaded'});

    await sheets.queueSheet(
      bytes: sheetBytes(3),
      activityTitle: 'Household sensitisation drive',
      communityId: 'community-1',
      projectId: 'project-1',
      activitySource: 'action_plan',
      activityRowId: 'row-1',
      parkPath: kParkPaymentSheet,
    );
    await uploader.drain();

    expect(adapter.calls, contains('POST /api/v1/payment-sheets'));
    expect(adapter.calls, isNot(contains('POST /api/v1/attendance-sheets')));
    final body = adapter.bodyFor('POST /api/v1/payment-sheets');
    expect(body['activity_row_id'], 'row-1');
    expect(body.containsKey(kParkPathKey), isFalse, reason: 'the routing hint must not reach the server');
  });

  test('a sheet queued before the destination existed is an attendance sheet', () async {
    // Rows already on a handset carry no `_park_path`. Defaulting to attendance is
    // what they are, and getting this wrong would post an old attendance photograph
    // to the payments endpoint.
    scriptHappyPath();
    await sheets.queueSheet(bytes: sheetBytes(4), activityTitle: 'Ward dialogue', communityId: 'community-1');
    final row = await (db.select(db.mediaIndexEntries)..where((t) => t.uploadState.equals(MediaUploadState.pending))).getSingle();
    await (db.update(db.mediaIndexEntries)..where((t) => t.sha256.equals(row.sha256)))
        .write(MediaIndexEntriesCompanion(contextJson: Value(jsonEncode({'activity_title': 'Ward dialogue'}))));

    await uploader.drain();

    expect(adapter.calls, contains('POST /api/v1/attendance-sheets'));
  });

  test('a queued sheet is encrypted, addressed by its plaintext digest', () async {
    final bytes = sheetBytes();
    final result = await sheets.queueSheet(
      bytes: bytes,
      activityTitle: 'Ward dialogue',
      communityId: 'comm-1',
    );
    expect(result.outcome, QueueOutcome.stored);
    final sha = result.sha256;

    final row = await db.select(db.mediaIndexEntries).getSingle();
    expect(row.sha256, sha);
    expect(row.uploadState, MediaUploadState.pending);
    expect(row.bytes, bytes.length);
    expect(row.parkedRecordId, isNull);

    // The file on disk is **not** the photograph.
    final onDisk = await File(row.path).readAsBytes();
    expect(onDisk, isNot(equals(bytes)));
    expect(onDisk.length, greaterThan(bytes.length)); // nonce + mac ride along

    // The header step 4 needs travels with it, because a photo rides no payload.
    final context = jsonDecode(row.contextJson!) as Map<String, dynamic>;
    expect(context['activity_title'], 'Ward dialogue');
    expect(context['community'], 'comm-1');
  });

  test('the same sheet photographed twice is one row and one upload', () async {
    final bytes = sheetBytes();
    final first = await sheets.queueSheet(bytes: bytes, activityTitle: 'Ward');
    final second = await sheets.queueSheet(bytes: bytes, activityTitle: 'Ward');

    expect(first.outcome, QueueOutcome.stored);
    // The second is *reported* as a duplicate rather than silently succeeding —
    // the screen has a different sentence for it, and a worker who photographed
    // the same page twice should be told so.
    expect(second.outcome, QueueOutcome.duplicate);
    expect(second.sha256, first.sha256);
    expect(await db.select(db.mediaIndexEntries).get(), hasLength(1));
  });

  test('a drain walks the four calls in order and records where it got to',
      () async {
    scriptHappyPath();
    await sheets.queueSheet(bytes: sheetBytes(), activityTitle: 'Ward dialogue');

    expect(await uploader.drain(), 1);

    expect(adapter.calls, [
      'POST /api/v1/media/uploads',
      'PUT $uploadUrl',
      'POST /api/v1/media/uploads/media-1/confirm',
      'POST /api/v1/attendance-sheets',
    ]);
    final row = await db.select(db.mediaIndexEntries).getSingle();
    expect(row.uploadState, MediaUploadState.parked);
    expect(row.serverMediaId, 'media-1');
    // The proof it landed. Step 4 is the one call that creates a row per success,
    // so losing this id means parking the same sheet twice.
    expect(row.parkedRecordId, 'extract-1');
    expect(row.nextAttemptAt, isNull);
  });

  test('a sheet already parked is never sent again', () async {
    scriptHappyPath();
    await sheets.queueSheet(bytes: sheetBytes(), activityTitle: 'Ward');
    await uploader.drain();
    final callsAfterFirst = adapter.calls.length;

    // Nothing scripted for a second run — a request would throw.
    expect(await uploader.drain(), 0);
    expect(adapter.calls.length, callsAfterFirst);
  });

  test('a dropped upload backs off, then completes in one further pass', () async {
    adapter.script('POST /api/v1/media/uploads',
        {'id': 'media-1', 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.failPutTimes = 1;
    await sheets.queueSheet(bytes: sheetBytes(), activityTitle: 'Ward');

    expect(await uploader.drain(), 0);
    var row = await db.select(db.mediaIndexEntries).getSingle();
    expect(row.attemptCount, 1);
    expect(row.serverMediaId, 'media-1');
    // Backed off rather than hammered — a whole team leaves one field site at
    // once and hits the same tower.
    expect(row.nextAttemptAt, isNotNull);
    expect(row.uploadState, MediaUploadState.pending);

    // The retry asks for a **new** upload, and that is correct rather than
    // wasteful: a presigned url cannot be renewed, and the object behind the
    // first one was never written. What must not happen is a second *parked
    // sheet*, which is why step 4's id is the thing guarded.
    adapter.script('POST /api/v1/media/uploads',
        {'id': 'media-2', 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.script('POST /api/v1/media/uploads/media-2/confirm',
        {'id': 'media-2', 'uploaded': true});
    adapter.script('POST /api/v1/attendance-sheets',
        {'id': 'extract-1'});
    // One further pass, not two: a handset syncs a couple of times a day, so a
    // step that costs a whole run is a sheet stuck for a day.
    expect(
        await uploader.drain(now: DateTime.now().add(const Duration(hours: 1))), 1);

    row = await db.select(db.mediaIndexEntries).getSingle();
    expect(row.parkedRecordId, 'extract-1');
    expect(row.serverMediaId, 'media-2');
  });

  test('a sheet inside its backoff window is left alone', () async {
    adapter.script('POST /api/v1/media/uploads',
        {'id': 'media-1', 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.failPutTimes = 1;
    await sheets.queueSheet(bytes: sheetBytes(), activityTitle: 'Ward');
    await uploader.drain();
    final callsSoFar = adapter.calls.length;

    // Immediately again: nothing is due, so nothing is attempted. Without the
    // gate this is a spin on a metered link.
    expect(await uploader.drain(), 0);
    expect(adapter.calls.length, callsSoFar);
  });

  test('a rejection the server will repeat stops rather than spinning', () async {
    adapter.script('POST /api/v1/media/uploads', const {},
        ok: false, status: 400, errorCode: 'VALIDATION_ERROR');
    await sheets.queueSheet(bytes: sheetBytes(), activityTitle: 'Ward');

    expect(await uploader.drain(), 0);

    final row = await db.select(db.mediaIndexEntries).getSingle();
    // Surfaced for a person immediately. Retrying identical bytes the server has
    // already refused is the poison-record shape Phase 5 spent a week on.
    expect(row.uploadState, MediaUploadState.needsAttention);
    expect(row.nextAttemptAt, isNull);
    expect(row.lastError, isNotNull);
  });

  test('a sheet whose file has gone is surfaced, not retried for ever', () async {
    adapter.script('POST /api/v1/media/uploads',
        {'id': 'media-1', 'upload_url': uploadUrl, 'expires_in': 900});
    await sheets.queueSheet(bytes: sheetBytes(), activityTitle: 'Ward');
    final row = await db.select(db.mediaIndexEntries).getSingle();
    await File(row.path).delete();

    expect(await uploader.drain(), 0);
    final after = await db.select(db.mediaIndexEntries).getSingle();
    expect(after.attemptCount, 1);
    expect(after.lastError, contains('no longer on the device'));
  });

  test('the vault round-trips, and a foreign key cannot read it', () async {
    final vault = MediaVault(storage: InMemorySecretStore(), root: tmp);
    final bytes = sheetBytes(3);
    final stored = await vault.store(bytes, kind: 'photo');

    expect(await vault.read(stored.path), equals(bytes));

    // A different install's key — the property remote wipe depends on: destroy
    // the key and every stored file is noise.
    final other = MediaVault(storage: InMemorySecretStore(), root: tmp);
    await expectLater(other.read(stored.path), throwsA(anything));
  });

  test('a missing file reads as absent rather than throwing into a run', () async {
    final vault = MediaVault(storage: InMemorySecretStore(), root: tmp);
    expect(await vault.read('${tmp.path}/not-here.bin'), isNull);
  });

  // ------------------------------------------------------------------------- //
  // Phase 41 — a sheet is a bundle of pages
  // ------------------------------------------------------------------------- //

  test('three pages of one sheet are handed in as one record', () async {
    // The claim the phase exists for. The real form is 160 payees over sixteen
    // continuation sheets of one activity; handed in as sixteen sheets it became
    // sixteen records on the server, and on the payment route fifteen of them were
    // then unpayable. So the pages go up separately and are handed in **together**.
    adapter.script('POST /api/v1/media/uploads', {'id': 'media-1', 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.script('POST /api/v1/media/uploads', {'id': 'media-2', 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.script('POST /api/v1/media/uploads', {'id': 'media-3', 'upload_url': uploadUrl, 'expires_in': 900});
    for (final id in ['media-1', 'media-2', 'media-3']) {
      adapter.script('POST /api/v1/media/uploads/$id/confirm', {'id': id, 'uploaded': true});
    }
    adapter.script('POST /api/v1/attendance-sheets', {'id': 'extract-1', 'state': 'uploaded'});

    final bundle = newBundleId();
    for (var page = 1; page <= 3; page++) {
      await sheets.queueSheet(
        bytes: sheetBytes(page + 10),
        activityTitle: 'Deployment of WDC',
        communityId: 'community-1',
        bundleId: bundle,
        pageNumber: page,
      );
    }

    // One record created, from one call — not three.
    expect(await uploader.drain(), 1);
    expect(adapter.calls.where((c) => c == 'POST /api/v1/attendance-sheets').length, 1);

    final body = adapter.bodyFor('POST /api/v1/attendance-sheets');
    // `source_images`, in page order, and no singular field left behind.
    expect(body['source_images'], ['media-1', 'media-2', 'media-3']);
    expect(body.containsKey('source_image'), isFalse);
    // The routing and bundle keys are removed rather than sent: the server never
    // asked for them, and a stray key is how a contract grows a field nobody wrote
    // down.
    expect(body.containsKey('_park_path'), isFalse);
    expect(body.containsKey('_bundle'), isFalse);
    expect(body.containsKey('_page'), isFalse);

    // Every page carries the record id, because that id is the state machine — a page
    // that lost it would hand the sheet in a second time.
    final rows = await sheets.allSheets();
    expect(rows.map((r) => r.parkedRecordId).toSet(), {'extract-1'});
    expect(rows.map((r) => r.uploadState).toSet(), {MediaUploadState.parked});
  });

  test('a page still on its way holds the sheet back rather than parking half of it',
      () async {
    // Parking half a sheet and appending the rest would work, but it would show a
    // reviewer a two-page disbursement that is silently still growing.
    adapter.script('POST /api/v1/media/uploads', {'id': 'media-1', 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.script('POST /api/v1/media/uploads/media-1/confirm', {'id': 'media-1', 'uploaded': true});
    // Page two gets no upload script at all, so its very first call fails.

    final bundle = newBundleId();
    await sheets.queueSheet(bytes: sheetBytes(21), activityTitle: 'Deployment of WDC', bundleId: bundle, pageNumber: 1);
    await sheets.queueSheet(bytes: sheetBytes(22), activityTitle: 'Deployment of WDC', bundleId: bundle, pageNumber: 2);

    expect(await uploader.drain(), 0);
    expect(adapter.calls.where((c) => c == 'POST /api/v1/attendance-sheets'), isEmpty);
  });

  test('a page that has run out of retries does not strand the pages beside it',
      () async {
    // The other half of the rule above, and the reason per-page upload exists: one
    // unreadable photograph must not keep the good pages off the server for ever. The
    // sheet goes in without it, and that page is surfaced for the worker to re-shoot.
    // Scripts are consumed in call order, so page one gets the upload url and page
    // two gets a refusal the server will repeat — `VALIDATION_ERROR` is permanent, so
    // its retries are spent on the first attempt rather than over six sync runs.
    adapter.script('POST /api/v1/media/uploads', {'id': 'media-1', 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.script('POST /api/v1/media/uploads', const {}, ok: false, status: 400, errorCode: 'VALIDATION_ERROR');
    adapter.script('POST /api/v1/media/uploads/media-1/confirm', {'id': 'media-1', 'uploaded': true});
    adapter.script('POST /api/v1/attendance-sheets', {'id': 'extract-1', 'state': 'uploaded'});

    final bundle = newBundleId();
    final good = await sheets.queueSheet(bytes: sheetBytes(31), activityTitle: 'Deployment of WDC', bundleId: bundle, pageNumber: 1);
    final bad = await sheets.queueSheet(bytes: sheetBytes(32), activityTitle: 'Deployment of WDC', bundleId: bundle, pageNumber: 2);

    // One pass: page two is out of retries, so it no longer holds the sheet back and
    // the sheet goes in with the page that made it.
    expect(await uploader.drain(), 1);

    expect((await mediaRowFor(db, bad.sha256!))!.uploadState, MediaUploadState.needsAttention);
    final body = adapter.bodyFor('POST /api/v1/attendance-sheets');
    expect(body['source_images'], ['media-1']);
    expect((await mediaRowFor(db, good.sha256!))!.uploadState, MediaUploadState.parked);
  });

  test('a page confirmed after the sheet was handed in is appended, not parked again',
      () async {
    // The offline ending: a handset that got the first pages up before the signal went
    // hands in the rest afterwards, and a re-shot page goes the same way. Parking it
    // again would be a second record for one sheet — the exact defect phase 41 fixed.
    adapter.script('POST /api/v1/media/uploads', {'id': 'media-1', 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.script('POST /api/v1/media/uploads/media-1/confirm', {'id': 'media-1', 'uploaded': true});
    adapter.script('POST /api/v1/attendance-sheets', {'id': 'extract-9', 'state': 'uploaded'});

    final bundle = newBundleId();
    await sheets.queueSheet(bytes: sheetBytes(41), activityTitle: 'Deployment of WDC', bundleId: bundle, pageNumber: 1);
    expect(await uploader.drain(), 1);

    // The sixteenth page turns up later.
    adapter.script('POST /api/v1/media/uploads', {'id': 'media-2', 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.script('POST /api/v1/media/uploads/media-2/confirm', {'id': 'media-2', 'uploaded': true});
    adapter.script('POST /api/v1/attendance-extracts/extract-9/pages', {'id': 'extract-9', 'page_count': 2});

    final late = await sheets.queueSheet(bytes: sheetBytes(42), activityTitle: 'Deployment of WDC', bundleId: bundle, pageNumber: 2);
    await uploader.drain();

    // Appended to the existing record; no second sheet was parked.
    expect(adapter.calls.where((c) => c == 'POST /api/v1/attendance-sheets').length, 1);
    final appended = adapter.bodyFor('POST /api/v1/attendance-extracts/extract-9/pages');
    expect(appended['source_images'], ['media-2']);
    final row = await mediaRowFor(db, late.sha256!);
    expect(row!.parkedRecordId, 'extract-9');
    expect(row.uploadState, MediaUploadState.parked);
  });

  test('a payment bundle appends to the payment extract, not the attendance one',
      () async {
    // The append path is derived from the park path, so the two kinds of paper cannot
    // cross over — a page of account numbers appended to an attendance sheet would be
    // a financial-PII leak into the wrong tool.
    adapter.script('POST /api/v1/media/uploads', {'id': 'media-p1', 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.script('POST /api/v1/media/uploads/media-p1/confirm', {'id': 'media-p1', 'uploaded': true});
    adapter.script('POST /api/v1/payment-sheets', {'id': 'pay-3', 'state': 'uploaded'});

    final bundle = newBundleId();
    await sheets.queueSheet(
      bytes: sheetBytes(51),
      activityTitle: 'Deployment of WDC',
      communityId: 'community-1',
      parkPath: kParkPaymentSheet,
      bundleId: bundle,
      pageNumber: 1,
    );
    await uploader.drain();

    adapter.script('POST /api/v1/media/uploads', {'id': 'media-p2', 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.script('POST /api/v1/media/uploads/media-p2/confirm', {'id': 'media-p2', 'uploaded': true});
    adapter.script('POST /api/v1/payment-extracts/pay-3/pages', {'id': 'pay-3', 'page_count': 2});

    await sheets.queueSheet(
      bytes: sheetBytes(52),
      activityTitle: 'Deployment of WDC',
      communityId: 'community-1',
      parkPath: kParkPaymentSheet,
      bundleId: bundle,
      pageNumber: 2,
    );
    await uploader.drain();

    expect(adapter.calls, contains('POST /api/v1/payment-extracts/pay-3/pages'));
    expect(adapter.calls.where((c) => c.contains('attendance')), isEmpty);
  });

  test('a sheet queued before phase 41 is a bundle of one, keyed by its digest',
      () async {
    // The compatibility claim in the other direction: rows already sitting on a
    // handset carry no bundle key, and their digest stands in for one. They must not
    // collapse into a single bundle keyed on null — that would hand two unrelated
    // sheets in as one record, which is the mirror of the defect this phase fixed.
    //
    // Written straight into the table, because `queueSheet` cannot produce a keyless
    // row any more — only the old build could, and that is the shape under test.
    for (final (sha, title) in [('old-sha-1', 'Sheet one'), ('old-sha-2', 'Sheet two')]) {
      await db.into(db.mediaIndexEntries).insert(MediaIndexEntriesCompanion.insert(
            sha256: sha,
            path: '${tmp.path}/$sha.bin',
            kind: kMediaKindPhoto,
            uploadState: MediaUploadState.pending,
            bytes: 64,
            createdAt: DateTime.now(),
            contextJson: Value(jsonEncode({'activity_title': title})),
          ));
    }

    final rows = await sheets.allSheets();
    final ids = {for (final row in rows) bundleIdOf(row)};
    expect(ids, {'old-sha-1', 'old-sha-2'});
    expect(rows.map(pageNumberOf).toSet(), {1});
  });

  test('two sheets photographed one after another stay two sheets', () async {
    // What the capture screen's "start a new sheet" is for. Without a fresh bundle id
    // the second register would join the first, and two registers merged into one
    // record is a worse error than two records for one register.
    final one = await sheets.queueSheet(bytes: sheetBytes(61), activityTitle: 'Sheet one', bundleId: newBundleId());
    final two = await sheets.queueSheet(bytes: sheetBytes(62), activityTitle: 'Sheet two', bundleId: newBundleId());

    final rows = await sheets.allSheets();
    final ids = {for (final row in rows) bundleIdOf(row)};
    expect(ids.length, 2);
    expect(one.sha256, isNot(two.sha256));
  });

  test('pages can be reordered until the sheet is handed in, and not after', () async {
    // The paper's own corner numbers are not trusted — the Dambam bundle's sixteenth
    // page is written "9" — so the order the worker confirms is the order that counts.
    // Once the sheet is in, the server's numbering is what the reviewer's rail counts.
    adapter.script('POST /api/v1/media/uploads', {'id': 'media-1', 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.script('POST /api/v1/media/uploads', {'id': 'media-2', 'upload_url': uploadUrl, 'expires_in': 900});
    adapter.script('POST /api/v1/media/uploads/media-1/confirm', {'id': 'media-1', 'uploaded': true});
    adapter.script('POST /api/v1/media/uploads/media-2/confirm', {'id': 'media-2', 'uploaded': true});
    adapter.script('POST /api/v1/attendance-sheets', {'id': 'extract-1', 'state': 'uploaded'});

    final bundle = newBundleId();
    final first = await sheets.queueSheet(bytes: sheetBytes(71), activityTitle: 'Deployment of WDC', bundleId: bundle, pageNumber: 1);
    final second = await sheets.queueSheet(bytes: sheetBytes(72), activityTitle: 'Deployment of WDC', bundleId: bundle, pageNumber: 2);

    expect(await sheets.reorderBundle(bundle, [second.sha256!, first.sha256!]), isTrue);
    final reordered = await sheets.pagesOfBundle(bundle);
    expect(reordered.map((r) => r.sha256), [second.sha256, first.sha256]);

    // The swapped order is what leaves the device.
    await uploader.drain();
    expect(adapter.bodyFor('POST /api/v1/attendance-sheets')['source_images'], ['media-2', 'media-1']);

    // And it is refused once the sheet is on the server.
    expect(await sheets.reorderBundle(bundle, [first.sha256!, second.sha256!]), isFalse);
  });

  test('the capture half cannot reach the network, by import rather than by promise',
      () {
    // The invariant this file's split exists to protect: "no capture flow gained
    // a network call" (BUILD_PLAN 5.4). It used to hold because of what the
    // methods happened to do — one service owned both halves, the screen only
    // called the local two, and re-checking that was a manual read every time
    // somebody added a method.
    //
    // Asserted on the source rather than through the type system because Dart has
    // no way to say "this library may not depend on that one". Matched against
    // the file's **import lines** and not its whole text: the first version of
    // this test searched the source for "api_client" and failed on the doc
    // comment that explains the rule — an assertion that a sentence about a
    // thing is the thing.
    List<String> importsOf(String path) => [
          for (final line in File(path).readAsLinesSync())
            if (RegExp(r'''^\s*import\s+['"]''').hasMatch(line)) line,
        ];

    final captureSide = importsOf('lib/core/media/attendance_sheet_queue.dart');

    expect(captureSide.where((i) => i.contains('api_client')), isEmpty,
        reason: 'AttendanceSheetQueue must not import ApiClient — a capture '
            'screen holds this class, and the split is what keeps the network '
            'out of reach rather than merely unused');
    expect(captureSide.where((i) => i.contains('package:dio')), isEmpty,
        reason: 'nor reach the network around ApiClient');

    // The other half is allowed to, and should — if this ever fails the two
    // files have been merged back and the assertions above are passing for the
    // wrong reason.
    expect(
        importsOf('lib/core/media/attendance_sheet_uploader.dart')
            .where((i) => i.contains('api_client')),
        isNotEmpty);
  });

  group('a stranded sheet can be sent again', () {
    // The gap this closes, reported from a handset: two photographs sat at
    // "waiting to send" against an object store they could not reach, exhausted
    // the ladder, and were then **unrecoverable** — `drain` skips an exhausted
    // row and nothing anywhere wrote one back to `pending`. Six failures is under
    // an hour on the backoff curve (15s, 1m, 4m, 16m, 30m), so an afternoon in a
    // dead spot was enough to lose a sheet for good.
    Future<MediaIndexEntry> strandOnePage() async {
      final queued = await sheets.queueSheet(
          bytes: sheetBytes(), activityTitle: 'Dambam WDC');
      // Step 1 refused, over and over, until the ladder runs out.
      adapter.script('POST /api/v1/media/uploads', const {},
          ok: false, status: 500);
      for (var i = 0; i < AttendanceSheetUploader.maxAttempts; i++) {
        await uploader.drain(now: DateTime.now().add(Duration(days: i + 1)));
      }
      final row = (await mediaRowFor(db, queued.sha256!))!;
      expect(row.uploadState, MediaUploadState.needsAttention,
          reason: 'the ladder is exhausted');
      return row;
    }

    test('drain alone never revives it — that is the bug', () async {
      final row = await strandOnePage();
      scriptHappyPath();

      // Even with a working server and all the time in the world.
      await uploader.drain(now: DateTime.now().add(const Duration(days: 30)));

      final after = (await mediaRowFor(db, row.sha256))!;
      expect(after.uploadState, MediaUploadState.needsAttention);
      expect(adapter.calls, isNot(contains('POST /api/v1/attendance-sheets')));
    });

    test('retryBundle puts it back and the next drain hands it in', () async {
      final row = await strandOnePage();
      scriptHappyPath();

      final revived = await sheets.retryBundle(bundleIdOf(row));
      expect(revived, 1);

      final queuedAgain = (await mediaRowFor(db, row.sha256))!;
      expect(queuedAgain.uploadState, MediaUploadState.pending);
      expect(queuedAgain.attemptCount, 0, reason: 'the ladder starts over');
      expect(queuedAgain.nextAttemptAt, isNull, reason: 'and is not deferred');

      await uploader.drain();
      final done = (await mediaRowFor(db, row.sha256))!;
      expect(done.uploadState, MediaUploadState.parked);
      expect(done.parkedRecordId, 'extract-1');
    });

    test('a revived page keeps its receipts but starts the upload again', () async {
      // Written after the first version of this test asserted a resumption that
      // does not happen, and should not have been claimed: marking a row
      // exhausted overwrites the state that recorded its progress, and a
      // presigned url is never persisted, so a revived page has to ask for a
      // fresh slot before it can prove anything. Pinned here so the cost is
      // visible rather than discovered on a metered link.
      final queued = await sheets.queueSheet(
          bytes: sheetBytes(2), activityTitle: 'Dambam WDC');
      adapter.script('POST /api/v1/media/uploads',
          {'id': 'media-9', 'upload_url': uploadUrl, 'expires_in': 900});
      // Bytes go up; the confirm is what fails, all the way out.
      adapter.script('POST /api/v1/media/uploads/media-9/confirm', const {},
          ok: false, status: 500);
      for (var i = 0; i < AttendanceSheetUploader.maxAttempts; i++) {
        await uploader.drain(now: DateTime.now().add(Duration(days: i + 1)));
      }
      final stranded = (await mediaRowFor(db, queued.sha256!))!;
      expect(stranded.uploadState, MediaUploadState.needsAttention);
      expect(stranded.serverMediaId, 'media-9');

      await sheets.retryBundle(bundleIdOf(stranded));
      final revived = (await mediaRowFor(db, stranded.sha256))!;
      expect(revived.uploadState, MediaUploadState.pending);
      expect(revived.serverMediaId, 'media-9',
          reason: 'the receipt is kept; `_putBytes` discards it if the url is stale');

      // And it does get there on the retry, which is the point of the button.
      adapter.calls.clear();
      scriptHappyPath(mediaId: 'media-10', parkedId: 'extract-9');
      await uploader.drain();
      expect((await mediaRowFor(db, stranded.sha256))!.uploadState,
          MediaUploadState.parked);
    });

    test('a delivered sheet is left alone', () async {
      // "Send again" on a parked sheet would mean a second record on the server —
      // step 4 has no client_uuid, so nothing would dedupe it.
      final queued = await sheets.queueSheet(
          bytes: sheetBytes(3), activityTitle: 'Dambam WDC');
      scriptHappyPath(mediaId: 'media-3', parkedId: 'extract-3');
      await uploader.drain();
      expect((await mediaRowFor(db, queued.sha256!))!.uploadState,
          MediaUploadState.parked);

      final revived = await sheets.retryBundle(bundleIdOf(
          (await mediaRowFor(db, queued.sha256!))!));
      expect(revived, 0);
      expect((await mediaRowFor(db, queued.sha256!))!.uploadState,
          MediaUploadState.parked);
    });

    test('retryAllStranded revives every dead sheet and nothing else', () async {
      final dead = await strandOnePage();
      final live = await sheets.queueSheet(
          bytes: sheetBytes(5), activityTitle: 'Another activity');

      final revived = await sheets.retryAllStranded();
      expect(revived, 1, reason: 'only the exhausted one needed reviving');
      expect((await mediaRowFor(db, dead.sha256))!.uploadState,
          MediaUploadState.pending);
      expect((await mediaRowFor(db, live.sha256!))!.uploadState,
          MediaUploadState.pending);
    });
  });

  group('a sheet can be discarded', () {
    // The way out for a sheet the server will never take: one filed as coming from
    // a plan with no row picked (norm-dev, 2026-09-23). The anchor is frozen into
    // the page, so "Send now" only asked the refused question again.
    test('its held pages and their files go', () async {
      final bundle = newBundleId();
      final first = await sheets.queueSheet(bytes: sheetBytes(1), activityTitle: 'Refused', bundleId: bundle);
      final second = await sheets.queueSheet(bytes: sheetBytes(2), activityTitle: 'Refused', bundleId: bundle, pageNumber: 2);
      final paths = [for (final q in [first, second]) (await mediaRowFor(db, q.sha256!))!.path];

      expect(await sheets.discardBundle(bundle), 2);

      expect(await sheets.pagesOfBundle(bundle), isEmpty);
      for (final path in paths) {
        expect(await File(path).exists(), isFalse, reason: 'no orphan the budget would count');
      }
    });

    test('a page already handed in stays — the server has it', () async {
      final bundle = newBundleId();
      final parked = await sheets.queueSheet(bytes: sheetBytes(3), activityTitle: 'Half in', bundleId: bundle);
      final late = await sheets.queueSheet(bytes: sheetBytes(4), activityTitle: 'Half in', bundleId: bundle, pageNumber: 2);
      await (db.update(db.mediaIndexEntries)..where((t) => t.sha256.equals(parked.sha256!)))
          .write(const MediaIndexEntriesCompanion(uploadState: Value(MediaUploadState.parked), parkedRecordId: Value('extract-1')));

      expect(await sheets.discardBundle(bundle), 1);

      expect(await mediaRowFor(db, parked.sha256!), isNotNull);
      expect(await mediaRowFor(db, late.sha256!), isNull);
    });
  });

  test('coming back online forgets the deferral', () async {
    // What "back online" has to mean for media. The engine already resets its own
    // ladder on a radio event — a worker walking into coverage should not wait out
    // a step earned in a dead spot — and the media rows carry a ladder of their
    // own, up to 30 minutes out, which that reset never reached.
    final waiting = await sheets.queueSheet(
        bytes: sheetBytes(7), activityTitle: 'Dambam WDC');
    adapter.script('POST /api/v1/media/uploads', const {}, ok: false, status: 500);
    await uploader.drain();

    final deferred = (await mediaRowFor(db, waiting.sha256!))!;
    expect(deferred.uploadState, MediaUploadState.pending);
    expect(deferred.nextAttemptAt, isNotNull, reason: 'the failure deferred it');

    expect(await uploader.clearDeferrals(), 1);
    expect((await mediaRowFor(db, waiting.sha256!))!.nextAttemptAt, isNull);

    // And the deferral being gone is what lets the very next run take it.
    adapter.calls.clear();
    scriptHappyPath(mediaId: 'media-7', parkedId: 'extract-7');
    await uploader.drain();
    expect((await mediaRowFor(db, waiting.sha256!))!.uploadState,
        MediaUploadState.parked);
  });

  test('coming back online does not revive what the server refused', () async {
    // A radio event is not new evidence about a sheet the server rejected, so an
    // exhausted page stays exhausted. Only the worker's "Send again" says
    // otherwise — which is why both exist.
    final dead = await sheets.queueSheet(
        bytes: sheetBytes(11), activityTitle: 'Dambam WDC');
    adapter.script('POST /api/v1/media/uploads', const {}, ok: false, status: 500);
    for (var i = 0; i < AttendanceSheetUploader.maxAttempts; i++) {
      await uploader.drain(now: DateTime.now().add(Duration(days: i + 1)));
    }
    expect((await mediaRowFor(db, dead.sha256!))!.uploadState,
        MediaUploadState.needsAttention);

    expect(await uploader.clearDeferrals(), 0);
    expect((await mediaRowFor(db, dead.sha256!))!.uploadState,
        MediaUploadState.needsAttention);
  });
}
