import 'dart:io';

import 'package:crypto/crypto.dart';

/// Optional certificate pinning for the instance this build points at
/// (BUILD_PLAN 12.5, M-NFR-005, SAD §2).
///
/// ## Off by default, and that is a decision rather than an omission
///
/// SMART CoMM-R is self-hosted: every deploying organization builds this app
/// against its own Platform instance (P-ADR-002), so there is no certificate
/// this project could ship a pin for. Pinning is therefore per-instance
/// configuration like [BuildConfig.instanceUrl] — a `--dart-define` an
/// organization sets if it wants it:
///
///     flutter build apk \
///       --dart-define=INSTANCE_URL=https://commr.myorg.ng \
///       --dart-define=CERT_SHA256_PINS=<hex>,<hex>
///
/// With no pins configured, the app validates certificates exactly as it always
/// has — the platform trust store, no more and no less. **An empty pin set means
/// "trust the CAs", never "trust anything".**
///
/// ## Pinning here can only narrow trust
///
/// This hangs off dio's `validateCertificate`, which the adapter calls **only
/// after** the SecurityContext and `badCertificateCallback` have already
/// accepted the chain — it evaluates the leaf once the chain is known good. So a
/// pin is a second gate in series with CA validation, and a misconfigured pin
/// can only ever refuse a connection the app would otherwise have made. It
/// cannot be used, by accident or by design, to accept a certificate the
/// platform rejected. That property is why this is wired to
/// `validateCertificate` rather than to `badCertificateCallback`, which is the
/// hook that *can* widen trust and is the usual way pinning gets implemented
/// backwards.
///
/// ## What is pinned, and the operational cost of it
///
/// The **leaf certificate**, as the SHA-256 of its DER encoding — the only
/// identity Dart's `X509Certificate` exposes (there is no public-key/SPKI
/// accessor, so SPKI pinning, which would survive renewal, is not available
/// without a DER parser this app is not going to carry).
///
/// The consequence has to be said plainly, because it is the reason pinning is a
/// choice and not a default: **a leaf pin breaks when the certificate is
/// renewed.** On a 90-day Let's Encrypt certificate that is four planned
/// outages a year, and the failure lands on handsets in the field that cannot be
/// rebuilt quickly. Hence:
///
/// * **more than one pin is allowed** — configure the current certificate *and*
///   its replacement before rotating, and the fleet rides through the change;
/// * a rejection is a **transport** failure, so the outbox keeps its records and
///   drains once trust is restored. Nothing is lost by a mis-rotation; sync
///   simply stops, which is the correct choice for a possible interception.
///
/// Compute a pin from the deployed certificate with:
///
///     openssl s_client -connect commr.myorg.ng:443 -servername commr.myorg.ng \
///       </dev/null 2>/dev/null | openssl x509 -outform der | shasum -a 256
/// ## The pin applies to the instance host only, and that is deliberate
///
/// `ApiClient.putBytesToUrl` deliberately shares the API client's transport
/// adapter, so whatever validation is configured here also governs media
/// uploads. Those go to a **presigned object-storage URL**, which on many
/// deployments is a different host with a different certificate — MinIO on its
/// own name, or S3 outright. A pin that applied to every host would therefore
/// break every photograph upload the first time it was switched on, and it would
/// break it *silently from the worker's point of view*: the form is already
/// safely queued, so the only symptom is attendance sheets that never leave.
///
/// So the pin is scoped to [host], the instance's own hostname. Other hosts get
/// ordinary CA validation. What that gives up is worth naming: an attacker who
/// could return a presigned URL pointing at a host they hold a valid CA
/// certificate for is not stopped by this. They would first have to get that URL
/// past the pinned API connection, which is the link the pin exists to protect.
///
/// ## The host is resolved per connection, not captured
///
/// [host] is a callback rather than a stored string, and that is load-bearing on
/// any build with no preset `INSTANCE_URL`. `ApiClient` is a lazy singleton, and
/// `SessionCubit` — built at app start — reaches it through `AuthRepository`, so
/// the client (and this object with it) exists **before** the worker has typed a
/// server on the setup screen. A host captured at construction would therefore be
/// null for the whole of that first session, which per [host] means *enforce the
/// pins on every host* — so the pins would be applied to object storage, and the
/// symptom would be the worst-shaped one this class already warns about: forms
/// sync, sheets never leave.
///
/// `SessionCubit.setServer` writes the url and then calls the DI hook that points
/// the client at it, but that hook sets the **base url** only; nothing rebuilt the
/// pinning, so the stale null survived until the app was next launched. Reading
/// the host through a callback removes the possibility of the two disagreeing
/// rather than adding a second thing to keep in step.
class CertificatePinning {
  CertificatePinning(
    Iterable<String> pins, {
    String? Function()? host,
    this.onRejected,
  })  : pins = {
          for (final pin in pins)
            if (_normalize(pin).isNotEmpty) _normalize(pin),
        },
        _host = host;

  /// Reads the pins from a `--dart-define` value: a comma-separated list of
  /// SHA-256 hex digests. Whitespace, colons and case are all forgiven, because
  /// every tool that prints a digest formats it differently and a build that
  /// silently ignores a pasted `AA:BB:CC` pin would be pinning nothing while
  /// looking configured.
  ///
  /// [instanceUrl] is read **each time** a certificate is checked, so a server
  /// configured after this object was built scopes the pins correctly without a
  /// restart. See the class note on per-connection resolution.
  factory CertificatePinning.fromConfig(
    String configured, {
    String? Function()? instanceUrl,
    void Function(String host, int port)? onRejected,
  }) =>
      CertificatePinning(
        configured.split(','),
        host: instanceUrl == null ? null : () => _hostOf(instanceUrl()),
        onRejected: onRejected,
      );

  /// Lower-case hex SHA-256 digests of accepted leaf certificates (DER).
  final Set<String> pins;

  final String? Function()? _host;

  /// The host the pins apply to **as it stands now**; null means "apply to every
  /// host".
  ///
  /// Null is reachable when an instance URL is unset or unparseable, and the
  /// choice there is deliberate: pins were configured, so the safe reading of an
  /// unknown host is to enforce them rather than to quietly enforce nothing. It
  /// is no longer a *lasting* state on a build that is provisioned at first run —
  /// see the class note.
  String? get host => _host?.call();

  /// Called when a certificate is refused. Wired to the diagnostics log in DI,
  /// with the host and port only — a refused certificate's bytes are not a
  /// measurement, and this buffer takes measurements.
  final void Function(String host, int port)? onRejected;

  bool get isEnabled => pins.isNotEmpty;

  /// dio's `ValidateCertificate`. True = accept.
  bool allows(X509Certificate? certificate, String host, int port) {
    if (!isEnabled) return true;

    // Another host — object storage, most likely. Ordinary CA validation has
    // already passed by the time this is called, so returning true here is
    // "no *additional* gate", not "no gate".
    final pinned = this.host;
    if (pinned != null && host.toLowerCase() != pinned) return true;

    // No certificate to inspect and pinning switched on: refuse. This is the
    // one branch where the safe answer and the convenient answer differ, and a
    // pinned build that accepts an unreadable certificate is not pinned.
    if (certificate == null) {
      onRejected?.call(host, port);
      return false;
    }

    final digest = sha256.convert(certificate.der).toString();
    if (pins.contains(digest)) return true;

    onRejected?.call(host, port);
    return false;
  }

  static String _normalize(String pin) =>
      pin.replaceAll(':', '').replaceAll(' ', '').trim().toLowerCase();

  static String? _hostOf(String? url) {
    if (url == null || url.isEmpty) return null;
    final host = Uri.tryParse(url)?.host;
    return (host == null || host.isEmpty) ? null : host.toLowerCase();
  }
}
