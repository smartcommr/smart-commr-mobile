/// Typed API failure (FRD §6.3). The UI never sees a Dio error or raw
/// server payload — every failure surfaces as an [ApiException] whose
/// [kind] maps to a plain-language localized message; [serverMessage] and
/// [errorCode] stay available under a "details" affordance for supervisors.
enum ApiErrorKind {
  /// No usable connection / DNS / socket-level failure.
  offline,

  /// The request timed out (slow network — common in the field).
  timeout,

  /// INVALID_CREDENTIALS — wrong email or password.
  invalidCredentials,

  /// ACCOUNT_LOCKED — too many failed attempts.
  accountLocked,

  /// UNAUTHORIZED after a failed refresh — the session is gone.
  sessionExpired,

  /// FORBIDDEN — device binding or permission mismatch.
  forbidden,

  /// NO_PROJECT_ASSIGNED — the account is valid, the password is right, and the
  /// server refuses the mobile login because nobody has assigned this user to a
  /// project yet (contract §7.8).
  ///
  /// Its own kind rather than a message on [sessionExpired], because it arrives
  /// as a 401 and would otherwise fall through to "your session expired — sign
  /// in again". The worker signs in again. It works no better, and there is
  /// nothing on screen to suggest it never will: the fix is an administrative
  /// action by somebody else entirely. `SessionState.error` carries only an
  /// [ApiErrorKind], so a string threaded through the exception would be thrown
  /// away before any screen saw it — the distinction has to exist here.
  noProjectAssigned,

  /// VALIDATION_ERROR — the server rejected the payload.
  validation,

  /// TLS failed: the instance's certificate could not be verified, or a pin in
  /// [CertPinning] did not match. Distinct from [offline] and [server] because
  /// it is neither — the handset reached the address and refused to talk to it,
  /// and nothing on the device or in the field can fix it. It is the likeliest
  /// first-run failure for a self-hosted instance (an expired certificate, a
  /// Let's Encrypt *staging* certificate, a missing intermediate, a stale pin),
  /// so it gets its own message rather than being reported as a server fault
  /// that a worker is told to wait out.
  certificate,

  /// 5xx / INTERNAL_ERROR.
  server,

  unknown,
}

class ApiException implements Exception {
  const ApiException(
    this.kind, {
    this.serverMessage,
    this.errorCode,
    this.statusCode,
    this.cause,
  });

  final ApiErrorKind kind;

  /// Raw server `message` — shown only under "details" (never the primary
  /// error text; that comes from the localized [kind] mapping).
  final String? serverMessage;

  /// Machine-readable server `error_code`, e.g. `INVALID_CREDENTIALS`.
  final String? errorCode;

  final int? statusCode;

  /// What the transport actually threw, as **type names only** — e.g.
  /// `unknown/HandshakeException`. Never a message, a URL or a payload: this
  /// reaches the diagnostics buffer, which takes measurements, not content.
  ///
  /// Exists because [ApiErrorKind.unknown] is by definition the case where
  /// `kind`, `errorCode` and `statusCode` all say nothing, and that is exactly
  /// when somebody is trying to work out what went wrong. A handset spent three
  /// separate investigations logging `{"kind":"unknown"}` and nothing else —
  /// enough to know a push failed, never enough to know why, and each round
  /// ended in guesswork against a device that could ping the server and open
  /// port 443 to it.
  final String? cause;

  @override
  String toString() =>
      'ApiException($kind, code: $errorCode, http: $statusCode, '
      'cause: $cause)';
}
