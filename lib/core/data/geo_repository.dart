import 'package:drift/drift.dart';

import '../db/app_database.dart';

/// A row in any level of the geo hierarchy, as the pickers consume it.
///
/// Three identifiers, each with a job: [id] is the **server entity id** a
/// capture stores (the rendering contract's `reference` answer, and the
/// foreign key the server's materializer resolves); [code] is the natural
/// key the mirrors link parents and children by; [name] is what the worker
/// reads. A settlement added in the field has an empty [id] until the server
/// reconciles it.
typedef GeoOption = ({String id, String code, String name});

/// Offline-complete reads over the geo reference mirrors (M-SYS-011).
///
/// Server-authoritative: rows arrive via the reference sync stream (locally
/// added settlements excepted). Reads only — the sync engine owns writes.
class GeoRepository {
  GeoRepository(this._db);

  final AppDatabase _db;

  Future<List<GeoOption>> states() async {
    final rows = await (_db.select(_db.refStates)
          ..orderBy([(t) => OrderingTerm.asc(t.name)]))
        .get();
    return [for (final r in rows) (id: r.id ?? '', code: r.code, name: r.name)];
  }

  Future<List<GeoOption>> lgasOf(String stateCode) async {
    final rows = await (_db.select(_db.refLgas)
          ..where((t) => t.stateCode.equals(stateCode))
          ..orderBy([(t) => OrderingTerm.asc(t.name)]))
        .get();
    return [for (final r in rows) (id: r.id ?? '', code: r.code, name: r.name)];
  }

  Future<List<GeoOption>> wardsOf(String lgaCode) async {
    final rows = await (_db.select(_db.refWards)
          ..where((t) => t.lgaCode.equals(lgaCode))
          ..orderBy([(t) => OrderingTerm.asc(t.name)]))
        .get();
    return [for (final r in rows) (id: r.id ?? '', code: r.code, name: r.name)];
  }

  Future<List<GeoOption>> settlementsOf(String wardCode) async {
    final rows = await (_db.select(_db.refSettlements)
          ..where((t) => t.wardCode.equals(wardCode))
          ..orderBy([(t) => OrderingTerm.asc(t.name)]))
        .get();
    return [for (final r in rows) (id: r.id ?? '', code: r.code, name: r.name)];
  }

  /// Rebuilds a picker's selection from a stored answer (draft resume).
  ///
  /// Answers hold the server entity id; a draft written before the mirrors
  /// carried ids holds a code instead, so both are tried — a resumed draft
  /// must never come back blank (M-SYS-021).
  Future<GeoOption?> stateByRef(String? ref) async {
    if (ref == null || ref.isEmpty) return null;
    final r = await (_db.select(_db.refStates)
          ..where((t) => t.id.equals(ref) | t.code.equals(ref))
          ..limit(1))
        .getSingleOrNull();
    return r == null ? null : (id: r.id ?? '', code: r.code, name: r.name);
  }

  Future<GeoOption?> lgaByRef(String? ref) async {
    if (ref == null || ref.isEmpty) return null;
    final r = await (_db.select(_db.refLgas)
          ..where((t) => t.id.equals(ref) | t.code.equals(ref))
          ..limit(1))
        .getSingleOrNull();
    return r == null ? null : (id: r.id ?? '', code: r.code, name: r.name);
  }

  Future<GeoOption?> wardByRef(String? ref) async {
    if (ref == null || ref.isEmpty) return null;
    final r = await (_db.select(_db.refWards)
          ..where((t) => t.id.equals(ref) | t.code.equals(ref))
          ..limit(1))
        .getSingleOrNull();
    return r == null ? null : (id: r.id ?? '', code: r.code, name: r.name);
  }

  Future<GeoOption?> settlementByRef(String? ref) async {
    if (ref == null || ref.isEmpty) return null;
    final r = await (_db.select(_db.refSettlements)
          ..where((t) => t.id.equals(ref) | t.code.equals(ref))
          ..limit(1))
        .getSingleOrNull();
    return r == null ? null : (id: r.id ?? '', code: r.code, name: r.name);
  }
}
