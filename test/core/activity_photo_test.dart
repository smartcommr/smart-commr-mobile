import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/media/activity_photo_queue.dart';
import 'package:smart_commr/core/media/attendance_sheet_queue.dart';
import 'package:smart_commr/core/media/attendance_sheet_uploader.dart';
import 'package:smart_commr/core/media/media_budget.dart';
import 'package:smart_commr/core/media/media_vault.dart';
import 'package:smart_commr/core/network/api_client.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/security/token_store.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/features/capture/data/draft_repository.dart';

/// Phase 27 — an Activity Report's pictures (contract §7.18).
///
/// What is pinned: a picture is held against the report's id, waits while the
/// report is a draft, goes up after it has been pushed with the anchor read from
/// the report's payload, and disappears with a discarded draft.
class _Adapter implements HttpClientAdapter {
  final List<String> calls = [];
  final Map<String, Map<String, dynamic>> bodies = {};
  var _media = 0;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final key = '${options.method} ${options.path}';
    calls.add(key);
    if (options.data case final Map<String, dynamic> body) bodies[key] = body;
    Map<String, dynamic> data = const {};
    if (options.method == 'PUT') {
      return ResponseBody.fromString('', 200, headers: {'content-type': ['text/plain']});
    }
    if (options.path == '/api/v1/media/uploads') {
      _media++;
      data = {'id': 'media-$_media', 'upload_url': 'https://storage.test.local/o$_media'};
    } else if (options.path == kParkActivityPhotos) {
      data = {'created': 2};
    }
    return ResponseBody.fromString(jsonEncode({'status': true, 'message': '', 'data': data}), 200, headers: {'content-type': ['application/json']});
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late AppDatabase db;
  late Directory tmp;
  late ActivityPhotoQueue queue;
  late AttendanceSheetUploader uploader;
  late _Adapter adapter;

  setUp(() async {
    db = AppDatabase.forTesting();
    tmp = await Directory.systemTemp.createTemp('commr_activity_photos');
    final vault = MediaVault(storage: InMemorySecretStore(), root: tmp);
    queue = ActivityPhotoQueue(db, vault, DiagLog(db), MediaBudget(db, vault, DiagLog(db)));
    adapter = _Adapter();
    final client = ApiClient(TokenStore(InMemorySecretStore()), baseUrl: 'https://test.local');
    client.dio.httpClientAdapter = adapter;
    uploader = AttendanceSheetUploader(db, client, vault, DiagLog(db));
  });

  tearDown(() async {
    await db.close();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Uint8List picture(int seed) => Uint8List.fromList(List<int>.generate(64, (i) => (i * seed + seed) % 256));

  Future<void> report(String id, SubmissionState state) async {
    final now = DateTime.utc(2026, 10, 9);
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: id,
          toolCode: 'rep05_activity',
          formVersion: 1,
          payloadJson: jsonEncode({
            'community': 'community-1',
            'activity_title': 'Community dialogue',
            'activity_source_kind': 'action_plan',
            'activity_source_id': 'row-1',
          }),
          state: state.name,
          capturedAt: now,
          seq: 1,
          updatedAt: now,
          projectId: const Value('project-1'),
          communityId: const Value('community-1'),
        ));
  }

  Future<void> setState(String id, SubmissionState state) =>
      (db.update(db.submissions)..where((t) => t.id.equals(id))).write(SubmissionsCompanion(state: Value(state.name)));

  test('pictures are held in order with their captions; a duplicate is refused', () async {
    await report('r1', SubmissionState.draft);
    expect((await queue.add('r1', picture(1), caption: ' The venue ')).outcome, QueueOutcome.stored);
    expect((await queue.add('r1', picture(2))).outcome, QueueOutcome.stored);
    expect((await queue.add('r1', picture(1))).outcome, QueueOutcome.duplicate);

    final held = await queue.photosFor('r1');
    expect(held.map(positionOf), [0, 1]);
    expect(captionOf(held.first), 'The venue');
    expect(held.every((row) => row.kind == kMediaKindActivityPhoto), isTrue);
  });

  test('a draft report holds its pictures back; once pushed they go up with its anchor', () async {
    await report('r1', SubmissionState.draft);
    await queue.add('r1', picture(1), caption: 'Opening');
    await queue.add('r1', picture(2));

    expect(await uploader.dueCount(), 0);
    await uploader.drain();
    expect(adapter.calls, isEmpty);

    await setState('r1', SubmissionState.synced);
    expect(await uploader.dueCount(), 2);
    await uploader.drain();

    final body = adapter.bodies['POST $kParkActivityPhotos']!;
    expect(body['report_client_uuid'], 'r1');
    expect(body['media_ids'], ['media-1', 'media-2']);
    expect(body['captions'], ['Opening', '']);
    expect(body['community'], 'community-1');
    expect(body['project'], 'project-1');
    expect(body['activity_source'], 'action_plan');
    expect(body['activity_row_id'], 'row-1');
    expect((await queue.photosFor('r1')).every((row) => row.uploadState == MediaUploadState.parked), isTrue);

    // Handed in once: a second drain sends nothing more.
    final before = adapter.calls.length;
    await uploader.drain();
    expect(adapter.calls.length, before);
  });

  test('a sent picture can no longer be removed or re-captioned', () async {
    await report('r1', SubmissionState.synced);
    await queue.add('r1', picture(1));
    await uploader.drain();
    final sha = (await queue.photosFor('r1')).single.sha256;
    expect(await queue.remove(sha), isFalse);
    expect(await queue.setCaption(sha, 'late'), isFalse);
  });

  test('a discarded draft takes its pictures with it', () async {
    await report('r1', SubmissionState.draft);
    await queue.add('r1', picture(1));
    final drafts = DraftRepository(db, DeviceIdentityService(db), cleanups: [queue.purgeFor]);
    expect(await drafts.discard('r1'), isTrue);
    expect(await queue.photosFor('r1'), isEmpty);
    expect(await db.select(db.mediaIndexEntries).get(), isEmpty);
  });

  test('activity pictures are not photographed sheets', () async {
    await report('r1', SubmissionState.draft);
    await queue.add('r1', picture(1));
    final sheets = AttendanceSheetQueue(db, MediaVault(storage: InMemorySecretStore(), root: tmp), DiagLog(db),
        MediaBudget(db, MediaVault(storage: InMemorySecretStore(), root: tmp), DiagLog(db)));
    expect(await sheets.allSheets(), isEmpty);
  });
}
