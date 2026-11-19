import 'dart:convert';
import 'dart:io' show HandshakeException;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:smart_commr/core/network/api_client.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/security/token_store.dart';

/// Scriptable transport for sync tests: `METHOD path` → a queue of canned
/// responses, plus the request log so a test can assert on what went out.
///
/// The request log is the point for push tests — "the retry carried the same
/// batch_no" is a claim about the wire, and only the wire can settle it.
class FakeHttp implements HttpClientAdapter {
  final Map<String, List<ResponseBody>> scripts = {};
  final List<RequestOptions> seen = [];

  /// Requests that arrived, decoded, in order.
  List<Map<String, dynamic>> get bodies => [
        for (final options in seen)
          if (options.data is Map<String, dynamic>)
            options.data as Map<String, dynamic>,
      ];

  void ok(String key, Object? data) => _push(
        key,
        ResponseBody.fromString(
          jsonEncode({'status': true, 'message': '', 'data': data}),
          200,
          headers: _jsonHeaders,
        ),
      );

  void fail(
    String key, {
    required int status,
    required String errorCode,
    String message = 'boom',
  }) =>
      _push(
        key,
        ResponseBody.fromString(
          jsonEncode({
            'status': false,
            'message': message,
            'data': null,
            'error_code': errorCode,
          }),
          status,
          headers: _jsonHeaders,
        ),
      );

  /// Raw bytes, for the two legs that are not JSON envelopes: a presigned PUT of
  /// a photograph, and a presigned GET of the organisation's logo (11.5).
  void bytes(String key, List<int> body) => _push(
        key,
        ResponseBody.fromBytes(
          body,
          200,
          headers: const {
            'content-type': ['application/octet-stream']
          },
        ),
      );

  /// A presigned GET that does not answer. Distinct from [fail] because object
  /// storage does not speak this app's envelope — a 403 from MinIO is an expired
  /// signature, not a `VALIDATION_ERROR`.
  /// A response whose body is **not** this API's envelope — what DRF returns
  /// when a serializer or permission class refuses a request before it reaches
  /// application code. The backend has no custom exception handler, so this is
  /// the real shape of every framework-level 4xx.
  void raw(String key, {required int status, required String body}) => _push(
        key,
        ResponseBody.fromString(body, status, headers: _jsonHeaders),
      );

  void failBytes(String key) => _push(
        key,
        ResponseBody.fromBytes(
          const <int>[],
          403,
          headers: const {
            'content-type': ['application/xml']
          },
        ),
      );

  /// No route to the host — what a field device sees most of the time.
  void offline(String key) => _push(key, _offlineMarker);

  /// A transport failure dio cannot classify: `DioExceptionType.unknown`
  /// carrying an arbitrary error and **no response**. This is what the handset
  /// logged as `{"kind":"unknown","attempt":6}` with no `status` on 2026-08-17
  /// — the bytes never landed, so there is nothing to read a status from.
  void transportError(String key) => _push(key, _transportMarker);

  /// TLS refused: the instance's certificate did not verify. Reproduces what
  /// dio actually does with it — a `HandshakeException` is not a
  /// `SocketException`, so `io_adapter` never classifies it and it arrives as
  /// `DioExceptionType.unknown` carrying the original error. Distinct from
  /// [offline]: the handset reached the host and refused to talk to it.
  void badCertificate(String key) => _push(key, _certMarker);

  void _push(String key, ResponseBody body) =>
      scripts.putIfAbsent(key, () => []).add(body);

  static const _offlineSentinel = '__offline__';
  static final _offlineMarker =
      ResponseBody.fromString(_offlineSentinel, 599, headers: _jsonHeaders);

  static final _transportMarker =
      ResponseBody.fromString('__transport__', 599, headers: _jsonHeaders);

  static final _certMarker =
      ResponseBody.fromString('__bad_certificate__', 599, headers: _jsonHeaders);

  static const _jsonHeaders = {
    'content-type': ['application/json']
  };

  int callsTo(String key) =>
      seen.where((o) => '${o.method} ${o.path}' == key).length;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    seen.add(options);
    final key = '${options.method} ${options.path}';
    final queue = scripts[key];
    if (queue == null || queue.isEmpty) {
      throw StateError('no script for $key');
    }
    final body = queue.removeAt(0);
    if (body == _offlineMarker) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'test: no route to host',
      );
    }
    if (body == _transportMarker) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.unknown,
        error: 'test: socket closed before any response',
      );
    }
    if (body == _certMarker) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.unknown,
        error: const HandshakeException(
          'Handshake error in client (OS Error: '
          'CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate)',
        ),
      );
    }
    return body;
  }

  @override
  void close({bool force = false}) {}
}

/// An [ApiClient] wired to [FakeHttp], with a session already in place.
ApiClient fakeApiClient(FakeHttp adapter, {String? access = 'test-access'}) {
  final tokens = TokenStore(InMemorySecretStore());
  if (access != null) tokens.setAccess(access);
  final client = ApiClient(tokens, baseUrl: 'https://test.local');
  client.dio.httpClientAdapter = adapter;
  return client;
}
