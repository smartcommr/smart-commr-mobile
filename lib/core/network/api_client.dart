import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import '../security/token_store.dart';
import 'cert_pinning.dart';
import 'envelope.dart';
import 'refresh_cookie.dart';

/// The app's single HTTP client (SAD §6.3: only `core/network` + `core/sync`
/// ever import dio). Owns the bearer header, the 401 → refresh → retry
/// cycle, and refresh-cookie custody.
///
/// Refresh is single-flight: concurrent 401s await one refresh call. A
/// request is retried at most once (`_retriedFlag` in RequestOptions.extra).
/// When refresh itself fails with an auth error, [onSessionExpired] fires —
/// the UI shows a "sign in again when online" chip; capture is never
/// blocked (AC-M-SYS-004-A).
class ApiClient {
  ApiClient(
    this._tokens, {
    String? baseUrl,
    this.onSessionExpired,
    Dio? dio,
    CertificatePinning? pinning,
  }) : dio = dio ?? Dio() {
    if (baseUrl != null) setBaseUrl(baseUrl);
    this.dio.options
      ..connectTimeout = const Duration(seconds: 20)
      ..receiveTimeout = const Duration(seconds: 40)
      ..headers['Accept'] = 'application/json';
    this.dio.interceptors.add(InterceptorsWrapper(
          onRequest: _onRequest,
          onError: _onError,
        ));

    // Only replaced when pins are actually configured (12.5). Two reasons this
    // is a conditional rather than an always-installed adapter with a
    // permissive callback: an unpinned build then provably has the transport it
    // always had, and every test that injects its own adapter — the fault
    // server, the scripted upload leg — keeps working untouched instead of
    // having it swapped out from underneath.
    if (pinning != null && pinning.isEnabled) {
      this.dio.httpClientAdapter =
          IOHttpClientAdapter(validateCertificate: pinning.allows);
    }
    _pinning = pinning;
  }

  CertificatePinning? _pinning;

  /// Throws away every pooled connection and starts fresh.
  ///
  /// Dart's `HttpClient` keeps connections alive and reuses them. When the
  /// radio moves — mobile to WiFi, one WiFi to another, or a weak link that
  /// drops and returns — the sockets in that pool are bound to an interface
  /// that is gone, and the next request goes out over a dead one. It fails in
  /// **single-digit milliseconds**, before any real network attempt, and Dart
  /// surfaces it as an unclassified error, so it arrives as
  /// `DioExceptionType.unknown` with no response and no status: the shape that
  /// told three separate investigations nothing at all.
  ///
  /// Dart retries a stale pooled connection by itself for idempotent verbs, and
  /// **deliberately not for POST** — which is every push this app makes. That is
  /// the right default in general and the wrong one here: a sync batch is
  /// idempotent *by contract*, keyed on `device_id + batch_no` against a 7-day
  /// replay cache, so re-sending one is structurally incapable of duplicating.
  ///
  /// The tell on a handset was unmistakable in hindsight: ping fine, TCP 443
  /// open, and the same capture sending the moment the app was restarted —
  /// because a restart is just the crudest possible way of emptying this pool.
  /// Only ever replaces an adapter of our own making. An injected one — the
  /// fault server, the scripted upload leg — is left exactly where it is, for
  /// the same reason the pinning adapter above is installed conditionally: a
  /// test that supplies its own transport must not have it swapped out from
  /// underneath. A scripted adapter has no connection pool to drain either, so
  /// there is nothing to do for one.
  void resetConnections() {
    final current = dio.httpClientAdapter;
    if (current is! IOHttpClientAdapter) return;
    current.close(force: true);
    final pinning = _pinning;
    dio.httpClientAdapter = pinning != null && pinning.isEnabled
        ? IOHttpClientAdapter(validateCertificate: pinning.allows)
        : IOHttpClientAdapter();
  }

  final Dio dio;
  final TokenStore _tokens;
  final void Function()? onSessionExpired;

  static const _retriedFlag = 'auth_retried';

  /// RequestOptions.extra flag: skip the bearer header and refresh-retry
  /// (login/refresh themselves).
  static const noAuthFlag = 'no_auth';
  static const _noAuthFlag = noAuthFlag;

  Future<void>? _refreshInFlight;

  void setBaseUrl(String url) {
    dio.options.baseUrl = url.endsWith('/')
        ? url.substring(0, url.length - 1)
        : url;
  }

  // Typed surface for feature code — no dio types escape core/network
  // (BUILD_PLAN invariant: only core/network + core/sync import dio).

  /// GET returning the success envelope; throws [ApiException] otherwise.
  Future<ApiEnvelope> getEnvelope(String path,
      {Map<String, dynamic>? query}) async {
    try {
      final response = await dio.get<dynamic>(path, queryParameters: query);
      return ErrorMapper.unwrap(response);
    } on DioException catch (e) {
      throw ErrorMapper.fromDio(e);
    }
  }

  /// Authenticated POST returning the success envelope; throws [ApiException]
  /// otherwise. [headers] carries per-request additions (the sync engine's
  /// `Idempotency-Key`).
  Future<ApiEnvelope> postEnvelope(
    String path,
    Object? body, {
    Map<String, String>? headers,
  }) async {
    try {
      final response = await dio.post<dynamic>(
        path,
        data: body,
        options: headers == null ? null : Options(headers: headers),
      );
      return ErrorMapper.unwrap(response);
    } on DioException catch (e) {
      throw ErrorMapper.fromDio(e);
    }
  }

  /// Uploads bytes to a **presigned URL on object storage**, not to the instance
  /// (contract §7.7, P-ADR-008).
  ///
  /// Deliberately a bare `Dio`, with no interceptors and **no bearer token**: the
  /// url already carries its own signature, and sending our access token to a
  /// third-party host would leak it for nothing. The base client's interceptors
  /// would also try to refresh a token against a storage 403, which is not an
  /// auth failure at all.
  ///
  /// This lives here because dio is confined to `core/network` by invariant, not
  /// because it belongs to the sync contract.
  Future<void> putBytesToUrl(
    String url,
    List<int> bytes, {
    required String contentType,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final bare = Dio(BaseOptions(
      connectTimeout: timeout,
      sendTimeout: timeout,
      receiveTimeout: timeout,
      // A presigned PUT answers 200 or it failed; anything else must throw
      // rather than be handed back as a success envelope.
      validateStatus: (status) => status != null && status >= 200 && status < 300,
    ));
    // The transport is shared, the *interceptors* are not — which is the whole
    // point. In production this is dio's default adapter; in a test it is the
    // scripted one, so the upload leg is drivable without a real object store.
    bare.httpClientAdapter = dio.httpClientAdapter;
    try {
      // The bytes go as a plain body, not as a `Stream` with a hand-set
      // `Content-Length`. The stream form is what the Dio docs show and it does
      // not survive contact with this: a single-subscription stream cannot be
      // re-listened to on a retry, and the transport error it produces arrives
      // as `DioExceptionType.unknown` with no response attached — which the app
      // then shows as the useless word "unknown". Proven on a handset, where the
      // identical presigned PUT succeeded from `curl` and failed from here.
      await bare.put<dynamic>(
        url,
        data: Uint8List.fromList(bytes),
        options: Options(
          contentType: contentType,
          headers: {Headers.contentLengthHeader: bytes.length},
        ),
      );
    } on DioException catch (e) {
      throw ErrorMapper.fromDio(e);
    }
    // No `bare.close()`: `Dio.close` closes its adapter, and the adapter is the
    // *shared* one above. Closing it force-closed the app's own HttpClient, so
    // after the first sheet page went up every later request in the process
    // failed as DioExceptionType.unknown ("unknown") until the app restarted —
    // the confirm never left the phone. `bare` holds nothing else to release.
  }

  /// Fetches bytes from a presigned GET url, with no bearer token.
  ///
  /// The download counterpart of [putBytesToUrl], and it exists for the same
  /// reason: the url already carries its own signature, so sending this app's
  /// token to object storage would leak it for nothing, and the base client's
  /// interceptors would read a storage 403 as an expired session and try to
  /// refresh against it.
  ///
  /// Used to cache the organisation's logo (11.5). Bounded and **capped**: the
  /// server enforces 2 MB (`MEDIA_LOGO_MAX_BYTES`) but a device must not depend on
  /// a promise it cannot check, and a handset that streams an unexpectedly huge
  /// object into memory is a crash rather than a missing logo.
  Future<Uint8List?> getBytesFromUrl(
    String url, {
    Duration timeout = const Duration(seconds: 30),
    int maxBytes = 2 * 1024 * 1024,
  }) async {
    final bare = Dio(BaseOptions(
      connectTimeout: timeout,
      receiveTimeout: timeout,
      responseType: ResponseType.bytes,
      validateStatus: (status) => status != null && status >= 200 && status < 300,
    ));
    bare.httpClientAdapter = dio.httpClientAdapter;
    try {
      final response = await bare.get<List<int>>(url);
      final bytes = response.data;
      if (bytes == null || bytes.isEmpty || bytes.length > maxBytes) return null;
      return Uint8List.fromList(bytes);
    } on DioException {
      // Null, not a throw: a logo that will not download is a cosmetic absence,
      // and the caller is a pull that must not fail over one.
      return null;
    }
    // No `bare.close()` — it would close the shared adapter; see [putBytesToUrl].
  }

  /// Reachability probe (BUILD_PLAN 5.1). Deliberately weak: **any** HTTP
  /// answer from the configured instance counts as reachable, including 401
  /// and 404. What the sync engine needs to know is "can bytes get to *our*
  /// server", not "is the session valid" — conflating the two would turn an
  /// expired login into "you are offline". It also defeats captive portals,
  /// which answer DNS and TCP but are not this instance.
  ///
  /// Never throws, never sends the bearer token, and uses a short timeout: a
  /// probe that hangs for 20 s is worse than one that says no.
  Future<bool> probe({Duration timeout = const Duration(seconds: 4)}) async {
    // `connectTimeout` is a BaseOptions-only setting, so the whole call is
    // bounded here instead — a slow DNS lookup must not stall a sync run.
    try {
      await dio
          .get<dynamic>(
            '/api/v1/',
            options: Options(
              extra: {noAuthFlag: true},
              sendTimeout: timeout,
              receiveTimeout: timeout,
              validateStatus: (_) => true,
            ),
          )
          .timeout(timeout);
      return true;
    } on Object {
      return false;
    }
  }

  /// Unauthenticated POST (login) returning the envelope plus any rotated
  /// refresh-cookie value from Set-Cookie.
  Future<(ApiEnvelope, String?)> postUnauthenticated(
      String path, Map<String, dynamic> body) async {
    try {
      final response = await dio.post<dynamic>(
        path,
        data: body,
        options: Options(extra: {noAuthFlag: true}),
      );
      return (ErrorMapper.unwrap(response), RefreshCookie.read(response));
    } on DioException catch (e) {
      throw ErrorMapper.fromDio(e);
    }
  }

  void _onRequest(
      RequestOptions options, RequestInterceptorHandler handler) {
    final access = _tokens.access;
    if (options.extra[_noAuthFlag] != true && access != null) {
      options.headers['Authorization'] = 'Bearer $access';
    }
    handler.next(options);
  }

  Future<void> _onError(
      DioException error, ErrorInterceptorHandler handler) async {
    final options = error.requestOptions;
    final is401 = error.response?.statusCode == 401;
    final retriable = options.extra[_retriedFlag] != true &&
        options.extra[_noAuthFlag] != true;

    if (!is401 || !retriable) {
      handler.next(error);
      return;
    }

    try {
      await (_refreshInFlight ??= _refreshAccessToken()
          .whenComplete(() => _refreshInFlight = null));
    } catch (_) {
      handler.next(error);
      return;
    }

    try {
      final response = await dio.fetch<dynamic>(
        options..extra[_retriedFlag] = true,
      );
      handler.resolve(response);
    } on DioException catch (retryError) {
      handler.next(retryError);
    }
  }

  /// POST /auth/logout with the stored refresh cookie, so the Platform revokes
  /// the token rather than leaving it live until it expires.
  ///
  /// **Best effort, and deliberately so.** This app signs out offline as
  /// readily as online — a worker handing a handset back at the end of a round
  /// has no more signal than they had all day — so a failure here must not
  /// block the local sign-out. What is given up is worth stating: an
  /// unreachable server means the refresh token stays valid until it expires on
  /// its own. The local half (tokens destroyed, database wiped) is what stops
  /// this device using it, and that half cannot fail.
  ///
  /// Sends the cookie by hand like [_refreshAccessToken] does, for the reason
  /// `RefreshCookie` exists: mobile keeps the token in the keystore rather than
  /// a cookie jar, so nothing replays it automatically. No access token is
  /// attached — the endpoint is `AllowAny` and reads the cookie alone.
  Future<void> postLogout() async {
    final refresh = await _tokens.refreshToken();
    if (refresh == null || refresh.isEmpty) return;
    await dio.post<dynamic>(
      '/api/v1/auth/logout',
      options: Options(
        headers: {HttpHeaders2.cookie: RefreshCookie.header(refresh)},
        extra: {_noAuthFlag: true},
      ),
    );
  }

  /// POST /auth/refresh with the stored cookie; stores the new access token
  /// and the rotated refresh cookie. Throws on failure (and fires
  /// [onSessionExpired] when the refresh token itself is rejected).
  Future<void> _refreshAccessToken() async {
    final refresh = await _tokens.refreshToken();
    if (refresh == null || refresh.isEmpty) {
      onSessionExpired?.call();
      throw StateError('no refresh token');
    }
    try {
      final response = await dio.post<dynamic>(
        '/api/v1/auth/refresh',
        options: Options(
          headers: {HttpHeaders2.cookie: RefreshCookie.header(refresh)},
          extra: {_noAuthFlag: true},
        ),
      );
      final envelope = ErrorMapper.unwrap(response);
      final access =
          (envelope.data as Map<String, dynamic>)['access'] as String;
      _tokens.setAccess(access);
      final rotated = RefreshCookie.read(response);
      if (rotated != null) await _tokens.setRefreshToken(rotated);
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        // Not every 401 here means the refresh token is dead. A user whose
        // last project assignment was revoked while the app was running gets
        // `NO_PROJECT_ASSIGNED` on the next refresh — a live token, a valid
        // account, and an administrative refusal.
        //
        // Clearing the session on that is the worst path in this feature: it
        // happens in the background, silently, possibly mid-round; the badge
        // starts saying "Sign in again to send"; the worker signs in and is
        // refused. Capture keeps working, so nothing is lost — but nothing
        // they have captured can leave the device and no screen explains why.
        // So the tokens are kept and the exception is rethrown for the caller
        // to classify: the session is not over, the assignment is.
        final code = ApiEnvelope.parse(e.response?.data).errorCode;
        if (code != 'NO_PROJECT_ASSIGNED') {
          // The refresh token is dead — session over, but never block capture.
          await _tokens.clear();
          onSessionExpired?.call();
        }
      }
      rethrow;
    }
  }
}
