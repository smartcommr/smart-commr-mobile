import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/network/cert_pinning.dart';

/// A certificate whose DER bytes we control, so a digest can be computed by hand
/// and compared with what the pinning code derives.
///
/// `X509Certificate` cannot be constructed from Dart, and the parts of it this
/// code touches are `der` alone — so implementing the interface is both possible
/// and honest here. It would not be if the pin were over the public key, which
/// is exactly the accessor Dart does not expose (see the class doc).
class _FakeCert implements X509Certificate {
  _FakeCert(this.der);

  @override
  final Uint8List der;

  // Everything else on the interface is unreachable from the pinning code, so
  // reaching it in a test is a bug in the test, not a case to support.
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} is not used by pinning');
}

/// Shorthand so the cases below read as byte lists.
_FakeCert _cert(List<int> der) => _FakeCert(Uint8List.fromList(der));

void main() {
  // sha256 of the three bytes [1, 2, 3].
  const derBytes = [1, 2, 3];
  const digest =
      '039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81';

  group('a build with no pins', () {
    test('accepts whatever the platform trust store accepted', () {
      final pinning = CertificatePinning.fromConfig('');

      expect(pinning.isEnabled, isFalse);
      // An empty pin set means "trust the CAs", never "trust anything" — and
      // this callback only runs after CA validation has already passed, so
      // `true` here is the app's pre-12.5 behaviour exactly.
      expect(pinning.allows(_cert(derBytes), 'commr.myorg.ng', 443), isTrue);
      expect(pinning.allows(null, 'commr.myorg.ng', 443), isTrue);
    });
  });

  group('a build with pins', () {
    test('accepts the pinned certificate and refuses any other', () {
      final rejections = <String>[];
      final pinning = CertificatePinning.fromConfig(
        digest,
        instanceUrl: () => 'https://commr.myorg.ng',
        onRejected: (host, port) => rejections.add('$host:$port'),
      );

      expect(pinning.isEnabled, isTrue);
      expect(
        pinning.allows(_cert(derBytes), 'commr.myorg.ng', 443),
        isTrue,
      );
      expect(rejections, isEmpty);

      expect(
        pinning.allows(_cert([9, 9, 9]), 'commr.myorg.ng', 443),
        isFalse,
      );
      expect(rejections, ['commr.myorg.ng:443']);
    });

    test('refuses when there is no certificate to inspect', () {
      final pinning = CertificatePinning.fromConfig(
        digest,
        instanceUrl: () => 'https://commr.myorg.ng',
      );

      // The one branch where safe and convenient differ. A pinned build that
      // accepts an unreadable certificate is not pinned.
      expect(pinning.allows(null, 'commr.myorg.ng', 443), isFalse);
    });

    test('a rejection reports the host and port and nothing else', () {
      final calls = <(String, int)>[];
      final pinning = CertificatePinning.fromConfig(
        digest,
        instanceUrl: () => 'https://commr.myorg.ng',
        onRejected: (host, port) => calls.add((host, port)),
      );

      pinning.allows(_cert([4]), 'commr.myorg.ng', 8443);

      // The callback's signature is the guarantee: there is no parameter a
      // certificate's bytes could travel in, so the diagnostics buffer cannot
      // be handed content by this path even by mistake.
      expect(calls, [('commr.myorg.ng', 8443)]);
    });
  });

  group('the digest format a person will paste', () {
    test('colons, spaces and upper case are all forgiven', () {
      // Every tool prints a digest differently. A build that silently ignored a
      // pasted `AA:BB:CC` pin would be pinning nothing while looking configured,
      // which is the worst of the three possible outcomes.
      final pinning = CertificatePinning.fromConfig(
        ' ${digest.toUpperCase().replaceAllMapped(
              RegExp('(..)'),
              (m) => '${m[1]}:',
            )} ',
        instanceUrl: () => 'https://commr.myorg.ng',
      );

      expect(pinning.pins, {digest});
      expect(
        pinning.allows(_cert(derBytes), 'commr.myorg.ng', 443),
        isTrue,
      );
    });

    test('more than one pin is accepted, which is how a renewal is survived',
        () {
      // A leaf pin breaks when the certificate is renewed. Configuring the
      // current certificate and its replacement together is the whole mitigation
      // for that, so it has to work.
      const other =
          'aaaabbbbccccddddeeeeffff00001111222233334444555566667777888899990';
      final pinning = CertificatePinning.fromConfig(
        '$other,$digest',
        instanceUrl: () => 'https://commr.myorg.ng',
      );

      expect(pinning.pins, hasLength(2));
      expect(
        pinning.allows(_cert(derBytes), 'commr.myorg.ng', 443),
        isTrue,
      );
    });

    test('an empty entry from a trailing comma is dropped, not pinned', () {
      final pinning = CertificatePinning.fromConfig('$digest,');
      expect(pinning.pins, {digest});
    });
  });

  group('the pin is scoped to the instance host', () {
    test('object storage on another host keeps ordinary CA validation', () {
      final rejections = <String>[];
      final pinning = CertificatePinning.fromConfig(
        digest,
        instanceUrl: () => 'https://commr.myorg.ng',
        onRejected: (host, port) => rejections.add(host),
      );

      // This is the footgun the scoping exists to disarm. `putBytesToUrl`
      // shares the API client's adapter, so an unscoped pin would refuse every
      // presigned upload the first time pinning was switched on — and the
      // symptom is not an error a worker sees, it is attendance sheets that
      // quietly never leave the handset.
      expect(
        pinning.allows(_cert([7, 7, 7]), 'minio.myorg.ng', 443),
        isTrue,
      );
      expect(
        pinning.allows(_cert([7, 7, 7]), 's3.eu-west-1.amazonaws.com', 443),
        isTrue,
      );
      expect(rejections, isEmpty);

      // The instance host itself is still pinned.
      expect(
        pinning.allows(_cert([7, 7, 7]), 'commr.myorg.ng', 443),
        isFalse,
      );
    });

    test('host matching ignores case', () {
      final pinning = CertificatePinning.fromConfig(
        digest,
        instanceUrl: () => 'https://CoMMR.MyOrg.NG',
      );
      expect(
        pinning.allows(_cert(derBytes), 'commr.myorg.ng', 443),
        isTrue,
      );
      expect(
        pinning.allows(_cert([0]), 'commr.myorg.ng', 443),
        isFalse,
      );
    });

    test('a server configured after the client was built scopes the pins to it',
        () {
      // The case this shape exists for. `ApiClient` is a lazy singleton reached
      // through `AuthRepository` by `SessionCubit`, which is built at app start —
      // so on a build with no preset `INSTANCE_URL` the pinning exists before the
      // worker has typed a server. Captured, the host stayed null for that whole
      // session, and null means *enforce everywhere*: the pins were applied to
      // object storage and every attendance sheet stopped, silently, while forms
      // kept syncing. Only a restart cleared it.
      String? configured;
      final pinning = CertificatePinning.fromConfig(
        digest,
        instanceUrl: () => configured,
      );

      // Before provisioning: unknown host, so the pins are enforced. Unchanged,
      // and still the safe reading.
      expect(pinning.host, isNull);
      expect(pinning.allows(_cert([9]), 'media.myorg.ng', 443), isFalse);

      // The worker answers the setup screen. No rebuild, no restart.
      configured = 'https://commr.myorg.ng';

      expect(pinning.host, 'commr.myorg.ng');
      // Object storage is somebody else's host again: CA validation only.
      expect(pinning.allows(_cert([9]), 'media.myorg.ng', 443), isTrue);
      // And the instance itself is still pinned, both ways.
      expect(pinning.allows(_cert(derBytes), 'commr.myorg.ng', 443), isTrue);
      expect(pinning.allows(_cert([9]), 'commr.myorg.ng', 443), isFalse);
    });

    test('an unparseable instance url enforces the pins everywhere', () {
      // Pins were configured, so the safe reading of an unknown host is to
      // enforce them rather than to quietly enforce nothing.
      final pinning = CertificatePinning.fromConfig(digest, instanceUrl: () => '');

      expect(pinning.host, isNull);
      expect(pinning.allows(_cert([5]), 'anything.example', 443), isFalse);
      expect(pinning.allows(_cert(derBytes), 'anything.example', 443),
          isTrue);
    });
  });
}
