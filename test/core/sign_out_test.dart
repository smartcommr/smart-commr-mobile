import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/media/attendance_sheet_queue.dart';
import 'package:smart_commr/core/network/api_client.dart';
import 'package:smart_commr/core/security/pin_service.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/security/token_store.dart';
import 'package:smart_commr/features/auth/data/auth_repository.dart';
import 'package:smart_commr/features/auth/data/sign_out_service.dart';

/// Signing out (FR-M-001).
///
/// The behaviour worth pinning is not "the token is gone" — it is the refusal.
/// The encrypted database is the only copy of anything captured since the last
/// sync, and these handsets are shared between workers, so a sign-out that wiped
/// unsent work would destroy a day's walking and one that kept it would hand one
/// worker's households to the next person and let the outbox push them under the
/// wrong credentials.
class _FakeAdapter implements HttpClientAdapter {
  final List<String> calls = [];
  bool fail = false;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? stream,
      Future<void>? cancelFuture) async {
    calls.add('${options.method} ${options.path}');
    if (fail) throw DioException(requestOptions: options, message: 'offline');
    return ResponseBody.fromString(
      jsonEncode({'status': true, 'message': '', 'data': null}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType]
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late AppDatabase db;
  late _FakeAdapter adapter;
  late TokenStore tokens;
  late PinService pins;
  late SignOutService signOut;

  setUp(() async {
    db = AppDatabase.forTesting();
    adapter = _FakeAdapter();
    final secrets = InMemorySecretStore();
    tokens = TokenStore(secrets);
    pins = PinService(secrets);
    final client =
        ApiClient(tokens, baseUrl: 'https://test.local');
    client.dio.httpClientAdapter = adapter;
    signOut = SignOutService(client, tokens, pins, db);

    // A provisioned device: a session, a PIN, and the flag that says the app is
    // past first-run.
    await tokens.setRefreshToken('refresh-token');
    await pins.setPin('4321');
    await db.kvPut(AuthRepository.sessionUserKey, '{"email":"a@b.ng"}');
    await db.kvPut(AuthRepository.permissionsKey, '["x"]');
    await db.kvPut(AuthRepository.initialSyncDoneKey, '1');
  });

  tearDown(() => db.close());

  Future<void> addSubmission(SubmissionState state) =>
      db.into(db.submissions).insert(SubmissionsCompanion.insert(
            id: 'sub-${state.name}-${DateTime.now().microsecondsSinceEpoch}',
            toolCode: 'mob04_community',
            formVersion: 1,
            payloadJson: '{}',
            state: state.name,
            capturedAt: DateTime.now(),
            seq: 0,
            updatedAt: DateTime.now(),
          ));

  Future<void> addPhoto(String state) =>
      db.into(db.mediaIndexEntries).insert(MediaIndexEntriesCompanion.insert(
            sha256: 'sha-${DateTime.now().microsecondsSinceEpoch}',
            path: '/tmp/x.jpg',
            kind: kMediaKindPhoto,
            uploadState: state,
            bytes: 10,
            createdAt: DateTime.now(),
          ));

  group('it refuses while the phone still holds the only copy', () {
    test('a draft stops it', () async {
      await addSubmission(SubmissionState.draft);

      expect(await signOut.signOut(), SignOutOutcome.refusedUnsentWork);
      // And nothing was touched on the way to saying no.
      expect(await tokens.hasSession(), isTrue);
      expect(await pins.isSet(), isTrue);
      expect(await db.kvGet(AuthRepository.initialSyncDoneKey), '1');
      expect(await db.select(db.submissions).get(), hasLength(1));
      expect(adapter.calls, isEmpty, reason: 'no revoke on a refusal');
    });

    test('a queued record stops it', () async {
      await addSubmission(SubmissionState.queued);
      expect(await signOut.signOut(), SignOutOutcome.refusedUnsentWork);
    });

    test('a record needing a fix stops it', () async {
      await addSubmission(SubmissionState.needsAttention);
      expect(await signOut.signOut(), SignOutOutcome.refusedUnsentWork);
    });

    test('an unsent photograph stops it, though it rides no submission',
        () async {
      // The case every part of this media path has had to learn separately: a
      // photograph is not a submission, so anything counting submissions alone
      // reports an empty phone that is not empty.
      await addPhoto(MediaUploadState.pending);

      expect(await signOut.signOut(), SignOutOutcome.refusedUnsentWork);
      final unsent = await signOut.unsentWork();
      expect(unsent.photographs, 1);
      expect(unsent.drafts + unsent.queued + unsent.needsAttention, 0);
    });

    test('a delivered photograph does not', () async {
      // `parked` means the server has it and gave back a record id.
      await addPhoto(MediaUploadState.parked);
      expect(await signOut.unsentWork(), isA<UnsentWork>()
          .having((u) => u.isEmpty, 'isEmpty', isTrue));
      expect(await signOut.signOut(), SignOutOutcome.signedOut);
    });

    test('a sent record does not', () async {
      await addSubmission(SubmissionState.synced);
      expect(await signOut.signOut(), SignOutOutcome.signedOut);
    });

    test('it counts each kind separately, so the refusal can say what to do',
        () async {
      await addSubmission(SubmissionState.draft);
      await addSubmission(SubmissionState.queued);
      await addSubmission(SubmissionState.queued);
      await addSubmission(SubmissionState.needsAttention);
      await addPhoto(MediaUploadState.needsAttention);

      final unsent = await signOut.unsentWork();
      expect(unsent.drafts, 1);
      expect(unsent.queued, 2);
      expect(unsent.needsAttention, 1);
      expect(unsent.photographs, 1);
      expect(unsent.total, 5);
    });
  });

  group('when the phone is clean', () {
    test('it revokes, forgets the session, and empties the device', () async {
      await addSubmission(SubmissionState.synced);

      expect(await signOut.signOut(), SignOutOutcome.signedOut);

      expect(adapter.calls, contains('POST /api/v1/auth/logout'),
          reason: 'the refresh token is revoked server-side, not left live');
      expect(await tokens.hasSession(), isFalse);
      expect(await pins.isSet(), isFalse);
      expect(await db.kvGet(AuthRepository.sessionUserKey), isNull);
      expect(await db.kvGet(AuthRepository.permissionsKey), isNull);
      expect(await db.select(db.submissions).get(), isEmpty,
          reason: 'the next worker inherits nothing');
    });

    test('the initial-sync flag goes, or the app walks straight back in',
        () async {
      // `SessionCubit.recompute` tests `isInitialSyncDone` *before*
      // `hasSession`, so a device that kept this flag resolves to `ready` with
      // no session at all — signed out and still inside the app. This is the
      // assertion that stops that regression.
      expect(await signOut.signOut(), SignOutOutcome.signedOut);
      expect(await db.kvGet(AuthRepository.initialSyncDoneKey), isNull);
    });

    test('an unreachable server does not trap the worker on the device',
        () async {
      // Sign-out has to work offline: a worker handing a handset back at the
      // end of a round has no more signal than they had all day. The cost is
      // named rather than hidden — the refresh token stays alive until it
      // expires, and the local wipe is what stops *this* device using it.
      adapter.fail = true;

      expect(await signOut.signOut(), SignOutOutcome.signedOut);
      expect(await tokens.hasSession(), isFalse);
      expect(await pins.isSet(), isFalse);
      expect(await db.kvGet(AuthRepository.initialSyncDoneKey), isNull);
    });
  });
}
