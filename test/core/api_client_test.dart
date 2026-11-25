import 'dart:io' show HandshakeException;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/network/api_client.dart';
import 'package:smart_commr/core/network/api_exception.dart';
import 'package:smart_commr/core/network/envelope.dart';
import 'package:smart_commr/core/network/refresh_cookie.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/security/token_store.dart';

/// Scriptable transport: maps `METHOD path` → a queue of canned responses.
class _FakeAdapter implements HttpClientAdapter {
  final Map<String, List<ResponseBody>> scripts = {};
  final List<RequestOptions> seen = [];

  void script(String key, ResponseBody response) =>
      scripts.putIfAbsent(key, () => []).add(response);

  static ResponseBody json(String body, int status,
          {Map<String, List<String>>? headers}) =>
      ResponseBody.fromString(body, status, headers: {
        'content-type': ['application/json'],
        ...?headers,
      });

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    seen.add(options);
    final key = '${options.method} ${options.path}';
    final queue = scripts[key];
    if (queue == null || queue.isEmpty) {
      throw StateError('no script for $key');
    }
    return queue.removeAt(0);
  }

  /// Set when someone closes this transport — which nobody but the app's own
  /// client should ever do (see the 'shared transport' group).
  bool closed = false;

  @override
  void close({bool force = false}) => closed = true;
}

void main() {
  late _FakeAdapter adapter;
  late TokenStore tokens;
  late ApiClient client;
  var sessionExpired = false;

  setUp(() {
    adapter = _FakeAdapter();
    tokens = TokenStore(InMemorySecretStore());
    sessionExpired = false;
    client = ApiClient(
      tokens,
      baseUrl: 'https://example.test',
      onSessionExpired: () => sessionExpired = true,
    );
    client.dio.httpClientAdapter = adapter;
  });

  group('envelope + ErrorMapper', () {
    test('failure envelope maps error_code to a typed kind', () {
      final envelope = ApiEnvelope.parse({
        'status': false,
        'message': 'Invalid email or password.',
        'data': null,
        'error_code': 'INVALID_CREDENTIALS',
      });
      expect(envelope.ok, isFalse);
      expect(
        ErrorMapper.kindFor(errorCode: envelope.errorCode),
        ApiErrorKind.invalidCredentials,
      );
    });

    // A staging or expired certificate is the likeliest first-run failure for a
    // self-hosted instance, and it used to reach the worker as "Something went
    // wrong on the server. Try again later." — advice to wait out a server that
    // is fine. Observed against a real instance serving a Let's Encrypt
    // *staging* certificate: sign-in failed with the server message and no way
    // to tell why. `unknown` shares that message, so `unknown` is not a
    // sufficient home for this; it needs its own kind.
    test('a rejected certificate chain is a certificate failure, not a server '
        'fault', () {
      final e = ErrorMapper.fromDio(DioException(
        requestOptions: RequestOptions(path: '/api/v1/auth/token'),
        type: DioExceptionType.unknown,
        error: const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
      ));
      expect(e.kind, ApiErrorKind.certificate);
    });

    test('a failed pin is a certificate failure', () {
      final e = ErrorMapper.fromDio(DioException(
        requestOptions: RequestOptions(path: '/api/v1/sync/batch'),
        type: DioExceptionType.badCertificate,
      ));
      expect(e.kind, ApiErrorKind.certificate);
    });

    // The distinction that earns the kind: TLS is not the field's ordinary
    // no-signal case, and must not be reported as one either.
    test('no route to the host stays offline', () {
      final e = ErrorMapper.fromDio(DioException.connectionError(
        requestOptions: RequestOptions(path: '/x'),
        reason: 'no route to host',
      ));
      expect(e.kind, ApiErrorKind.offline);
    });

    test('unwrap throws ApiException carrying server details', () {
      final response = Response<dynamic>(
        requestOptions: RequestOptions(path: '/x'),
        statusCode: 400,
        data: {
          'status': false,
          'message': 'Bad payload',
          'error_code': 'VALIDATION_ERROR'
        },
      );
      expect(
        () => ErrorMapper.unwrap(response),
        throwsA(isA<ApiException>()
            .having((e) => e.kind, 'kind', ApiErrorKind.validation)
            .having((e) => e.serverMessage, 'msg', 'Bad payload')),
      );
    });
  });

  test('NO_PROJECT_ASSIGNED is its own kind, not an expired session', () {
    // It arrives as a 401, so without an explicit case it falls through to
    // `sessionExpired` and renders "sign in again". The worker signs in again.
    // It works no better, and nothing on screen suggests it never will — the
    // fix is an administrative action by somebody else. `SessionState.error`
    // carries only an ApiErrorKind, so a message threaded through the exception
    // would be discarded before any screen saw it.
    expect(
      ErrorMapper.kindFor(errorCode: 'NO_PROJECT_ASSIGNED', statusCode: 401),
      ApiErrorKind.noProjectAssigned,
    );
    expect(
      ErrorMapper.kindFor(errorCode: 'UNAUTHORIZED', statusCode: 401),
      ApiErrorKind.sessionExpired,
    );
  });

  group('error bodies that are not this API\'s envelope', () {
    // The backend has no custom DRF exception handler, so anything the framework
    // refuses before reaching application code comes back in DRF's own shape.
    // Reading only `message` gave those an empty string, and empty is not
    // harmless: `PushService._rejectWholeBatch` writes it onto the record as its
    // attentionReason, so a refused batch put a capture into "Needs a fix" with
    // no reason underneath it. Seen on a handset 2026-08-17.
    test('a DRF {"detail": …} body carries its message through', () {
      final e = ApiEnvelope.parse(
          {'detail': 'Authentication credentials were not provided.'});
      expect(e.ok, isFalse);
      expect(e.message, 'Authentication credentials were not provided.');
    });

    test('serializer field errors name the field the server refused', () {
      final e = ApiEnvelope.parse({
        'records': [
          {'project': ['Must be a valid UUID.']}
        ]
      });
      expect(e.message, contains('project'));
      expect(e.message, contains('Must be a valid UUID.'));
    });

    test('a flat field error reads as field plus message', () {
      final e = ApiEnvelope.parse({'batch_no': ['A valid integer is required.']});
      expect(e.message, 'batch_no: A valid integer is required.');
    });

    test('an unrecognised shape yields no message rather than a wrong one', () {
      // "No reason given" is honest. Inventing one would be worse than empty.
      expect(ApiEnvelope.parse({'weird': 42}).message, '');
    });

    test('the envelope still wins when it is present', () {
      final e = ApiEnvelope.parse({
        'status': false,
        'message': 'You are not assigned to this project.',
        'data': null,
        'error_code': 'FORBIDDEN',
      });
      expect(e.message, 'You are not assigned to this project.');
      expect(e.errorCode, 'FORBIDDEN');
    });

    test('deep nesting cannot spin', () {
      // DRF nests arbitrarily; the flatten is depth-limited so a pathological
      // body cannot hang a push.
      dynamic body = 'leaf';
      for (var i = 0; i < 50; i++) {
        body = [body];
      }
      expect(() => ApiEnvelope.parse({'records': body}), returnsNormally);
    });
  });

  group('bearer + refresh-and-retry', () {
    test('access token rides every authorized request', () async {
      tokens.setAccess('tok-1');
      adapter.script('GET /data',
          _FakeAdapter.json('{"status":true,"message":"","data":[]}', 200));
      await client.dio.get<dynamic>('/data');
      expect(adapter.seen.single.headers['Authorization'], 'Bearer tok-1');
    });

    test('401 → refresh (cookie) → retry once with the new token',
        () async {
      tokens.setAccess('stale');
      await tokens.setRefreshToken('refresh-1');

      adapter.script('GET /data', _FakeAdapter.json('', 401));
      adapter.script(
        'POST /api/v1/auth/refresh',
        _FakeAdapter.json(
          '{"status":true,"message":"","data":{"access":"fresh"}}',
          200,
          headers: {
            'set-cookie': [
              '${RefreshCookie.name}=refresh-2; Path=/api/v1/auth; HttpOnly'
            ],
          },
        ),
      );
      adapter.script('GET /data',
          _FakeAdapter.json('{"status":true,"message":"","data":"ok"}', 200));

      final response = await client.dio.get<dynamic>('/data');

      expect(response.statusCode, 200);
      expect(tokens.access, 'fresh');
      expect(await tokens.refreshToken(), 'refresh-2'); // rotated
      final refreshCall = adapter.seen[1];
      expect(refreshCall.headers['cookie'],
          '${RefreshCookie.name}=refresh-1');
      expect(adapter.seen[2].headers['Authorization'], 'Bearer fresh');
      expect(sessionExpired, isFalse);
    });

    test('concurrent 401s share one refresh call', () async {
      tokens.setAccess('stale');
      await tokens.setRefreshToken('refresh-1');

      adapter.script('GET /a', _FakeAdapter.json('', 401));
      adapter.script('GET /a',
          _FakeAdapter.json('{"status":true,"message":"","data":1}', 200));
      adapter.script('GET /b', _FakeAdapter.json('', 401));
      adapter.script('GET /b',
          _FakeAdapter.json('{"status":true,"message":"","data":2}', 200));
      adapter.script(
        'POST /api/v1/auth/refresh',
        _FakeAdapter.json(
            '{"status":true,"message":"","data":{"access":"fresh"}}', 200),
      );

      final results = await Future.wait([
        client.dio.get<dynamic>('/a'),
        client.dio.get<dynamic>('/b'),
      ]);
      expect(results, hasLength(2));
      final refreshCalls = adapter.seen
          .where((o) => o.path == '/api/v1/auth/refresh')
          .length;
      expect(refreshCalls, 1);
    });

    test('dead refresh token → session-expired hook, tokens cleared, no loop',
        () async {
      tokens.setAccess('stale');
      await tokens.setRefreshToken('dead');

      adapter.script('GET /data', _FakeAdapter.json('', 401));
      adapter.script(
        'POST /api/v1/auth/refresh',
        _FakeAdapter.json(
            '{"status":false,"message":"expired","data":null,'
            '"error_code":"UNAUTHORIZED"}',
            401),
      );

      await expectLater(
          client.dio.get<dynamic>('/data'), throwsA(isA<DioException>()));
      expect(sessionExpired, isTrue);
      expect(await tokens.hasSession(), isFalse);
      // Original 401 + one refresh attempt — no retry storm.
      expect(adapter.seen, hasLength(2));
    });
    test('NO_PROJECT_ASSIGNED on refresh does not destroy the session',
        () async {
      // The worst path in project scoping, and the reason this branch cannot
      // just check the status code. A user whose last assignment is revoked
      // while the app is running gets a 401 here — with a live token, a valid
      // account, and an administrative refusal.
      //
      // Clearing the session on that happens in the background, silently,
      // possibly mid-round: the badge starts saying "Sign in again to send",
      // the worker signs in, and is refused. Capture keeps working, so nothing
      // is lost — but nothing they have captured can leave the device and no
      // screen explains why. The session is not over; the assignment is.
      tokens.setAccess('stale');
      await tokens.setRefreshToken('still-good');

      adapter.script('GET /data', _FakeAdapter.json('', 401));
      adapter.script(
        'POST /api/v1/auth/refresh',
        _FakeAdapter.json(
            '{"status":false,"message":"no project","data":null,'
            '"error_code":"NO_PROJECT_ASSIGNED"}',
            401),
      );

      await expectLater(
          client.dio.get<dynamic>('/data'), throwsA(isA<DioException>()));

      expect(sessionExpired, isFalse);
      expect(await tokens.refreshToken(), 'still-good',
          reason: 'a refusal to authorise is not a dead credential');
    });
  });

  // Regression, found on an Infinix X6837 against the local stack on 2026-11-23:
  // `putBytesToUrl` / `getBytesFromUrl` borrow the app client's adapter for a
  // bare Dio and then called `bare.close(force: true)` — which closes the
  // *adapter*. Every request after the first sheet page then failed as
  // "unknown" until the app was restarted, so the confirm never left the phone.
  group('shared transport', () {
    test('a presigned PUT leaves the app client usable', () async {
      adapter.script('PUT https://store.test/b/k?sig=1', ResponseBody.fromString('', 200));
      await client.putBytesToUrl('https://store.test/b/k?sig=1', [1, 2, 3], contentType: 'image/jpeg');
      expect(adapter.closed, isFalse);
    });

    test('a logo GET leaves the app client usable', () async {
      adapter.script('GET https://store.test/logo.png', ResponseBody.fromBytes([1, 2, 3], 200));
      await client.getBytesFromUrl('https://store.test/logo.png');
      expect(adapter.closed, isFalse);
    });
  });
}
