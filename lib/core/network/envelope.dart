import 'dart:io' show TlsException;

import 'package:dio/dio.dart';

import 'api_exception.dart';

/// The platform's standard response envelope (sync-contract v1):
///
///   { "status": true,  "message": "…", "data": { … } }
///   { "status": false, "message": "…", "data": null, "error_code": "…" }
class ApiEnvelope {
  const ApiEnvelope({
    required this.ok,
    required this.message,
    this.data,
    this.errorCode,
  });

  final bool ok;
  final String message;
  final dynamic data;
  final String? errorCode;

  static ApiEnvelope parse(dynamic body) {
    if (body is! Map<String, dynamic>) {
      return const ApiEnvelope(ok: false, message: 'Malformed response');
    }
    return ApiEnvelope(
      ok: body['status'] == true,
      message: body['message'] as String? ?? _frameworkMessage(body),
      data: body['data'],
      errorCode: body['error_code'] as String?,
    );
  }

  /// A message from a body that is **not** in this API's envelope shape.
  ///
  /// Every endpoint the app calls answers successes, and its own deliberate
  /// refusals, in the envelope. But the framework underneath it does not: DRF
  /// has no custom exception handler on this backend, so anything it rejects
  /// before reaching application code — a serializer that would not parse the
  /// batch, a permission class, an unhandled exception — comes back in DRF's own
  /// shape: `{"detail": "…"}`, or `{"field": ["…"]}` for validation.
  ///
  /// Reading only `message` gave those an **empty string**, and empty is not
  /// harmless here. `PushService._rejectWholeBatch` writes it onto the record as
  /// its `attentionReason`, so a batch refused this way put a capture into
  /// "Needs a fix" with a headline and *no reason underneath it* — the worker is
  /// told to fix something and not told what. Observed on a handset
  /// 2026-08-17: one MOB-04 community, refused, unexplained, and the only
  /// description of the fault was in a response body the app had discarded.
  ///
  /// So: fall back to whatever the body does carry. Never invents text — an
  /// unrecognised shape still yields '', which reads as "no reason given"
  /// rather than as a wrong one.
  static String _frameworkMessage(Map<String, dynamic> body) {
    // DRF's standard single-error key, used by permissions and by `APIException`.
    final detail = body['detail'];
    if (detail is String && detail.trim().isNotEmpty) return detail.trim();

    // Serializer validation: `{field: [messages]}`, possibly nested one level
    // for a list field like `records`. Field names are included because on a
    // refused batch they are the only clue to *which* value the server would
    // not take, and they are the server's own vocabulary, not a worker's.
    final parts = <String>[];
    for (final entry in body.entries) {
      final flattened = _flatten(entry.value);
      if (flattened.isEmpty) continue;
      parts.add('${entry.key}: $flattened');
      if (parts.length >= 3) break;
    }
    return parts.join('; ');
  }

  /// Depth-limited flatten of DRF's arbitrarily nested error values.
  static String _flatten(dynamic value, [int depth = 0]) {
    if (depth > 3) return '';
    if (value is String) return value.trim();
    if (value is List) {
      final parts = [
        for (final v in value)
          if (_flatten(v, depth + 1) case final s when s.isNotEmpty) s,
      ];
      return parts.take(3).join(', ');
    }
    if (value is Map) {
      final parts = [
        for (final e in value.entries)
          if (_flatten(e.value, depth + 1) case final s when s.isNotEmpty)
            '${e.key} $s',
      ];
      return parts.take(3).join(', ');
    }
    return '';
  }
}

/// Maps transport + envelope failures onto [ApiException] (FRD §6.3).
abstract final class ErrorMapper {
  static ApiErrorKind kindFor({String? errorCode, int? statusCode}) =>
      switch (errorCode) {
        'INVALID_CREDENTIALS' => ApiErrorKind.invalidCredentials,
        'ACCOUNT_LOCKED' => ApiErrorKind.accountLocked,
        'UNAUTHORIZED' => ApiErrorKind.sessionExpired,
        // Checked before the 401 fallthrough below, which would otherwise
        // classify it as an expired session and send the worker round a
        // sign-in loop that cannot succeed.
        'NO_PROJECT_ASSIGNED' => ApiErrorKind.noProjectAssigned,
        'FORBIDDEN' => ApiErrorKind.forbidden,
        'VALIDATION_ERROR' => ApiErrorKind.validation,
        'INTERNAL_ERROR' => ApiErrorKind.server,
        _ => switch (statusCode) {
            401 => ApiErrorKind.sessionExpired,
            403 => ApiErrorKind.forbidden,
            400 => ApiErrorKind.validation,
            final int code when code >= 500 => ApiErrorKind.server,
            _ => ApiErrorKind.unknown,
          },
      };

  /// Unwraps a Dio response body; throws [ApiException] when the envelope
  /// signals failure. Returns the envelope on success.
  static ApiEnvelope unwrap(Response<dynamic> response) {
    final envelope = ApiEnvelope.parse(response.data);
    if (envelope.ok) return envelope;
    throw ApiException(
      kindFor(
          errorCode: envelope.errorCode, statusCode: response.statusCode),
      serverMessage: envelope.message,
      errorCode: envelope.errorCode,
      statusCode: response.statusCode,
    );
  }

  static ApiException fromDio(DioException e) {
    // TLS first, because neither branch below would tell the truth about it.
    // A rejected chain surfaces as a `HandshakeException` that dio does not
    // classify — `io_adapter` catches `SocketException` only, so the failure
    // arrives as `DioExceptionType.unknown` and would fall to the `case _`
    // below and be reported as a server fault. A failed pin is dio's own
    // `badCertificate`. `TlsException` is the supertype of both
    // `HandshakeException` and `CertificateException`, and is checked
    // regardless of type because a platform that classifies TLS as a
    // connection error would otherwise report it as "you are offline".
    if (e.type == DioExceptionType.badCertificate || e.error is TlsException) {
      return const ApiException(ApiErrorKind.certificate);
    }
    switch (e.type) {
      case DioExceptionType.connectionTimeout ||
            DioExceptionType.sendTimeout ||
            DioExceptionType.receiveTimeout:
        return const ApiException(ApiErrorKind.timeout);
      case DioExceptionType.connectionError:
        return const ApiException(ApiErrorKind.offline);
      case DioExceptionType.badResponse:
        final envelope = ApiEnvelope.parse(e.response?.data);
        return ApiException(
          kindFor(
              errorCode: envelope.errorCode,
              statusCode: e.response?.statusCode),
          serverMessage:
              envelope.message.isEmpty ? null : envelope.message,
          errorCode: envelope.errorCode,
          statusCode: e.response?.statusCode,
          cause: '${e.type.name}/${e.response?.data.runtimeType}',
        );
      case _:
        if (e.error is ApiException) return e.error! as ApiException;
        // The catch-all, and the one branch where the kind alone is useless.
        // Both names are recorded so the next occurrence is diagnosable from
        // the sync log instead of from a live device.
        return ApiException(
          ApiErrorKind.unknown,
          cause: '${e.type.name}/${e.error.runtimeType}',
        );
    }
  }
}
