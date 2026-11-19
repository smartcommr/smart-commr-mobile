import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/connectivity_service.dart';
import 'package:smart_commr/features/auth/data/auth_repository.dart';

/// AuthRepository stand-in for session-stage tests: durable facts come from
/// the real DB, session presence is scripted, and any network call is a
/// test failure by construction (login throws).
class FakeAuthFacts implements AuthRepository {
  FakeAuthFacts(this._db, {required this.hasSessionValue});

  final AppDatabase _db;
  final bool hasSessionValue;

  @override
  Future<bool> hasSession() async => hasSessionValue;

  @override
  Future<bool> isInitialSyncDone() async =>
      await _db.kvGet(AuthRepository.initialSyncDoneKey) == '1';

  @override
  Future<void> markInitialSyncDone() =>
      _db.kvPut(AuthRepository.initialSyncDoneKey, '1');

  @override
  Future<void> login({required String email, required String password}) {
    throw StateError('network in an offline test');
  }

  @override
  Future<Map<String, dynamic>?> sessionUser() async => null;

  /// Read from the real DB like [permissions] below, and unlike [sessionUser]:
  /// this one answers "which days are mine", so a test that seeds the session
  /// row must get the filtering it seeded, and one that seeds nothing must get
  /// the fail-open null.
  @override
  Future<String?> sessionUserId() => AuthRepository.idOf(_db);

  /// Read from the real DB like the genuine article, so a test that writes the
  /// KV row gets the gating it wrote (and one that writes nothing gets the
  /// fail-open empty set).
  @override
  Future<Set<String>> permissions() async {
    final raw = await _db.kvGet(AuthRepository.permissionsKey);
    return raw == null || !raw.contains('review_submissions')
        ? const {}
        : const {'review_submissions'};
  }
}

/// Scriptable connectivity for first-run-flow widget tests.
class FakeConnectivity implements ConnectivityService {
  FakeConnectivity({required bool online}) : _online = online;

  bool _online;
  final _changes = <void Function(bool)>[];

  void setOnline(bool value) {
    _online = value;
    for (final fn in _changes) {
      fn(value);
    }
  }

  @override
  Future<bool> isOnline() async => _online;

  /// "Cannot tell" — these tests are about the first-run flow, not about
  /// metering, and `null` is the value that lets the upload preference behave as
  /// though no preference were set.
  @override
  Future<bool?> isUnmetered() async => null;

  @override
  Stream<bool> get onlineChanges {
    late final Stream<bool> stream;
    stream = Stream<bool>.multi((controller) {
      void emit(bool v) => controller.add(v);
      _changes.add(emit);
      controller.onCancel = () => _changes.remove(emit);
    });
    return stream;
  }
}
