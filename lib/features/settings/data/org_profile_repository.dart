import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';
import '../../../core/db/tables.dart';
import '../../../core/media/media_vault.dart';

/// The deploying organisation's MOB-03 profile, read from the local mirror
/// (M-MOB03-010).
///
/// Read-only by construction: there is no capture path into [OrgProfile] and no
/// push record for it. The only writer is [upsertFromServer], called by the pull.
class OrgProfileRepository {
  OrgProfileRepository(this._db, this._vault);

  final AppDatabase _db;
  final MediaVault _vault;

  /// The mirror, or null before the first successful pull.
  Future<OrgProfileView?> current() async {
    final row = await (_db.select(_db.orgProfile)
          ..where((t) => t.id.equals(kOrgProfileSingleton)))
        .getSingleOrNull();
    if (row == null) return null;
    return OrgProfileView(
      orgName: row.orgName,
      hasLogo: row.logoMediaId != null,
      logoPath: row.logoPath,
      profile: _decodeMap(row.profileJson),
      compliance: _decodeMap(row.complianceJson),
      fetchedAt: row.fetchedAt,
    );
  }

  /// The cached logo's bytes, or null when there is no readable copy.
  ///
  /// Read through [MediaVault] because that is where it was written: the logo is
  /// stored encrypted like everything else in that directory, so a wipe that
  /// destroys the media key takes it with it, and a rooted handset gains nothing
  /// by reading the file.
  Future<Uint8List?> logoBytes() async {
    final row = await (_db.select(_db.orgProfile)
          ..where((t) => t.id.equals(kOrgProfileSingleton)))
        .getSingleOrNull();
    final path = row?.logoPath;
    if (path == null) return null;
    return _vault.read(path);
  }

  /// Replaces the mirror from a `GET /api/v1/organization/profile` payload.
  ///
  /// **`logoPath` is preserved when this pull did not fetch bytes.** The obvious
  /// implementation overwrites the whole row, which would blank the path every
  /// time the org profile is pulled without a successful logo download — and
  /// since the presigned url lives ≤15 minutes, that is the *normal* case on a
  /// handset syncing over a poor link. The logo would then flicker in and out of
  /// existence across pulls.
  Future<void> upsertFromServer(
    Map<String, dynamic> payload, {
    String? logoPath,
  }) async {
    final existing = await (_db.select(_db.orgProfile)
          ..where((t) => t.id.equals(kOrgProfileSingleton)))
        .getSingleOrNull();
    final incomingLogoId = payload['logo_media_id'] as String?;
    // A logo that has been *removed* server-side must drop its cached bytes too,
    // otherwise the screen keeps showing a mark the organisation has retired.
    final keepCached = incomingLogoId != null && incomingLogoId == _logoIdOf(existing);

    await _db.into(_db.orgProfile).insertOnConflictUpdate(OrgProfileCompanion(
          id: const Value(kOrgProfileSingleton),
          orgName: Value((payload['org_name'] as String?) ?? ''),
          logoMediaId: Value(incomingLogoId),
          logoPath: Value(
            logoPath ?? (keepCached ? existing?.logoPath : null),
          ),
          profileJson: Value(jsonEncode(payload['profile'] ?? const {})),
          complianceJson: Value(jsonEncode(payload['compliance'] ?? const {})),
          fetchedAt: Value(DateTime.now()),
        ));
  }

  static String? _logoIdOf(OrgProfileData? row) => row?.logoMediaId;

  static Map<String, dynamic> _decodeMap(String source) {
    if (source.isEmpty) return const {};
    final decoded = jsonDecode(source);
    return decoded is Map<String, dynamic> ? decoded : const {};
  }
}

/// What the Org Profile screen renders.
class OrgProfileView {
  const OrgProfileView({
    required this.orgName,
    required this.hasLogo,
    required this.logoPath,
    required this.profile,
    required this.compliance,
    required this.fetchedAt,
  });

  final String orgName;

  /// The organisation has a logo on the server — whether or not this handset has
  /// the bytes for it yet.
  final bool hasLogo;
  final String? logoPath;

  /// The 18 elements' captured content, keyed by element.
  final Map<String, dynamic> profile;

  /// The server's computed block: `supplied`, `total`, `percent`, `elements`.
  final Map<String, dynamic> compliance;

  final DateTime fetchedAt;

  int get supplied => (compliance['supplied'] as num?)?.toInt() ?? 0;
  int get total => (compliance['total'] as num?)?.toInt() ?? 0;

  /// The server's own percentage, not a recomputed one.
  ///
  /// Deliberate: the figure a worker reads has to be the figure the office reads,
  /// and recomputing it here would be a second implementation free to drift —
  /// the mistake D1/D2 were made of, one layer down.
  int get percent => (compliance['percent'] as num?)?.toInt() ?? 0;

  /// One entry per compliance element, in the server's enum order — which is what
  /// drives the checklist layout, so it is not re-sorted here.
  List<OrgComplianceElement> get elements => [
        for (final raw in (compliance['elements'] as List?) ?? const [])
          if (raw is Map<String, dynamic>)
            OrgComplianceElement(
              key: (raw['key'] as String?) ?? '',
              label: (raw['label'] as String?) ?? '',
              supplied: raw['supplied'] == true,
              content: profile[raw['key']],
            ),
      ];
}

class OrgComplianceElement {
  const OrgComplianceElement({
    required this.key,
    required this.label,
    required this.supplied,
    required this.content,
  });

  final String key;

  /// The server's label. **Not localized, and it cannot be**: these come from a
  /// Python enum with no `label_ha`, the same gap M-SYS-040 has open for every
  /// document label. Showing the English is honest; inventing a Hausa label here
  /// would put a translation in the app that the office never wrote.
  final String label;

  final bool supplied;

  /// Whatever the organisation entered for this element, or null.
  final Object? content;

  String? get text {
    final value = content;
    if (value == null) return null;
    if (value is String) return value.trim().isEmpty ? null : value.trim();
    if (value is Map && value['content'] is String) {
      final inner = (value['content'] as String).trim();
      return inner.isEmpty ? null : inner;
    }
    if (value is List) {
      final joined = value.map((e) => e.toString()).join(', ').trim();
      return joined.isEmpty ? null : joined;
    }
    return value.toString();
  }
}
