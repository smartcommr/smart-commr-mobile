import 'package:dio/dio.dart';

/// The backend delivers the rotating refresh token as an httpOnly cookie
/// (`commr_refresh`, path-scoped to /api/v1/auth — built for the web SPA).
/// Mobile has no browser cookie jar by design: the value is extracted here
/// and kept in the keystore-backed TokenStore instead, then replayed as a
/// `Cookie:` header on `/auth/refresh` and `/auth/logout`.
abstract final class RefreshCookie {
  static const name = 'commr_refresh';

  /// Extracts the refresh-token value from a login/refresh response's
  /// Set-Cookie headers; null when absent.
  static String? read(Response<dynamic> response) {
    final cookies = response.headers[HttpHeaders2.setCookie];
    if (cookies == null) return null;
    for (final cookie in cookies) {
      if (!cookie.startsWith('$name=')) continue;
      final value = cookie.substring(name.length + 1).split(';').first;
      if (value.isNotEmpty) return Uri.decodeComponent(value);
    }
    return null;
  }

  static String header(String refreshToken) => '$name=$refreshToken';
}

/// dart:io HttpHeaders constants without importing dart:io (keeps this file
/// usable in web-targeted tests).
abstract final class HttpHeaders2 {
  static const setCookie = 'set-cookie';
  static const cookie = 'cookie';
}
