import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/media/media_vault.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/sync/pull_service.dart';
import 'package:smart_commr/features/communities/data/community_repository.dart';
import 'package:smart_commr/features/settings/data/org_profile_repository.dart';

import '../helpers/fake_http.dart';

/// The organisation's MOB-03 profile mirror (M-MOB03-010, BUILD_PLAN 11.5).
///
/// The interesting behaviour is all in the logo, because its url dies in fifteen
/// minutes and the mirror has to survive that without lying.
void main() {
  late AppDatabase db;
  late FakeHttp http;
  late Directory tmp;
  late MediaVault vault;
  late OrgProfileRepository repo;
  late PullService pull;

  const profilePath = 'GET /api/v1/organization/profile';
  const logoUrl = 'https://storage.test.local/logo.png?X-Amz-Expires=900';

  Map<String, dynamic> payload({
    String name = 'eHealth Africa',
    String? logoMediaId = 'logo-1',
    String? url = logoUrl,
    int supplied = 2,
  }) =>
      {
        'org_name': name,
        'logo_media_id': logoMediaId,
        'logo_url': url,
        'profile': {
          'org_name': name,
          'mandate': 'Community mobilization in northern Nigeria',
          'thematic_areas': ['health', 'wash'],
        },
        'compliance': {
          'supplied': supplied,
          'total': 18,
          'percent': (supplied / 18 * 100).round(),
          'elements': [
            {'key': 'org_name', 'label': 'Organization name', 'supplied': true},
            {'key': 'mandate', 'label': 'Mandate', 'supplied': true},
            {'key': 'org_logo', 'label': 'Organization logo', 'supplied': false},
          ],
        },
      };

  setUp(() async {
    db = AppDatabase.forTesting();
    http = FakeHttp();
    tmp = await Directory.systemTemp.createTemp('commr_org_test');
    vault = MediaVault(storage: InMemorySecretStore(), root: tmp);
    repo = OrgProfileRepository(db, vault);
    pull = PullService(
      fakeApiClient(http),
      db,
      CommunityRepository(db),
      DiagLog(db),
      orgProfile: repo,
      vault: vault,
    );
  });

  tearDown(() async {
    await db.close();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Uint8List logoBytes([int seed = 3]) =>
      Uint8List.fromList(List<int>.generate(512, (i) => (i * seed) % 256));

  test('a pull mirrors the profile and caches the logo into the vault', () async {
    http.ok(profilePath, payload());
    http.bytes('GET $logoUrl', logoBytes());

    final report = await pull.pullOrgProfile();
    expect(report.orgProfile, 1);
    // Deliberately outside `total`: the org's letterhead is not an item the
    // worker received.
    expect(report.total, 0);

    final view = await repo.current();
    expect(view!.orgName, 'eHealth Africa');
    expect(view.supplied, 2);
    expect(view.total, 18);
    // The server's own percentage, not one recomputed here.
    expect(view.percent, 11);
    expect(view.elements, hasLength(3));
    expect(view.elements.first.label, 'Organization name');
    expect(view.elements[1].text, contains('northern Nigeria'));
    expect(view.elements[2].supplied, isFalse);
    expect(view.elements[2].text, isNull);

    // The bytes are in the vault, encrypted, and readable back through it.
    expect(view.logoPath, isNotNull);
    expect(await repo.logoBytes(), logoBytes());
    final onDisk = await File(view.logoPath!).readAsBytes();
    expect(onDisk, isNot(equals(logoBytes())));

    // And NOT in the upload backlog — that table is for things going out.
    expect(await db.select(db.mediaIndexEntries).get(), isEmpty);
  });

  test('a later pull that cannot fetch the logo KEEPS the cached one', () async {
    // The case that makes this worth testing: `logo_url` lives ≤15 minutes, so a
    // pull arriving on a poor link routinely fails to fetch bytes. Overwriting the
    // row wholesale would blank the path, and the logo would flicker in and out of
    // existence across pulls.
    http.ok(profilePath, payload());
    http.bytes('GET $logoUrl', logoBytes());
    await pull.pullOrgProfile();
    final firstPath = (await repo.current())!.logoPath;
    expect(firstPath, isNotNull);

    // Second pull: same logo id, but the download fails.
    http.ok(profilePath, payload(name: 'eHealth Africa Nigeria'));
    http.failBytes('GET $logoUrl');
    await pull.pullOrgProfile();

    final view = await repo.current();
    expect(view!.orgName, 'eHealth Africa Nigeria'); // the profile did update
    expect(view.logoPath, firstPath); // and the logo survived
    expect(await repo.logoBytes(), logoBytes());
  });

  test('a logo removed server-side drops the cached copy', () async {
    http.ok(profilePath, payload());
    http.bytes('GET $logoUrl', logoBytes());
    await pull.pullOrgProfile();
    expect((await repo.current())!.logoPath, isNotNull);

    // The organisation retired its logo. Keeping the cached bytes would show a
    // mark they have deliberately withdrawn.
    http.ok(profilePath, payload(logoMediaId: null, url: null));
    await pull.pullOrgProfile();

    final view = await repo.current();
    expect(view!.hasLogo, isFalse);
    expect(view.logoPath, isNull);
    expect(await repo.logoBytes(), isNull);
  });

  test('a replaced logo is fetched fresh rather than reusing the old bytes',
      () async {
    http.ok(profilePath, payload());
    http.bytes('GET $logoUrl', logoBytes());
    await pull.pullOrgProfile();

    http.ok(profilePath, payload(logoMediaId: 'logo-2'));
    http.bytes('GET $logoUrl', logoBytes(7));
    await pull.pullOrgProfile();

    expect(await repo.logoBytes(), logoBytes(7));
  });

  test('a failing profile endpoint is skipped, never fatal', () async {
    http.fail(profilePath, status: 500, errorCode: 'SERVER_ERROR');

    // No throw, no mirror, and a warning on the record.
    expect((await pull.pullOrgProfile()).orgProfile, 0);
    expect(await repo.current(), isNull);
    final log = await db.select(db.diagEntries).get();
    expect(log.map((e) => e.detailJson).join(), contains('organization'));
  });

  test('an oversized logo is refused rather than loaded into memory', () async {
    // The server caps a logo at 2 MB, but a device must not depend on a promise
    // it cannot check.
    http.ok(profilePath, payload());
    http.bytes('GET $logoUrl',
        Uint8List.fromList(List<int>.filled(3 * 1024 * 1024, 7)));

    await pull.pullOrgProfile();

    final view = await repo.current();
    // The profile still mirrors — only the logo is absent.
    expect(view!.orgName, 'eHealth Africa');
    expect(view.hasLogo, isTrue); // the server says there is one…
    expect(view.logoPath, isNull); // …but this handset does not hold it
  });

  test('the profile round-trips through JSON without losing the element order',
      () async {
    http.ok(profilePath, payload());
    http.bytes('GET $logoUrl', logoBytes());
    await pull.pullOrgProfile();

    final row = await db.select(db.orgProfile).getSingle();
    final stored = jsonDecode(row.complianceJson) as Map<String, dynamic>;
    expect(
      (stored['elements'] as List).map((e) => (e as Map)['key']),
      ['org_name', 'mandate', 'org_logo'],
    );
  });
}
