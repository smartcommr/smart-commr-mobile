import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/db/db_key_manager.dart';
import 'package:smart_commr/core/security/pin_service.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/security/session_vault.dart';
import 'package:smart_commr/core/security/token_store.dart';

void main() {
  late Directory dir;
  late InMemorySecretStore store;
  late PinService pins;
  late SessionVault vault;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('vault_test');
    store = InMemorySecretStore();
    pins = PinService(store, iterations: 10);
    vault = SessionVault(store, directory: () async => dir);
  });

  tearDown(() => dir.delete(recursive: true));

  Future<List<int>> kekFor(String pin) async => (await pins.deriveKek(pin))!;

  test('keystore loss → PIN unlock restores refresh token and DB key',
      () async {
    await pins.setPin('4321');
    await store.write(TokenStore.refreshKey, 'refresh-abc');
    await store.write(DbKeyManager.keyName, 'dbkey-hex');

    await vault.onKekAvailable(await kekFor('4321'));
    expect(await vault.backupExists(), isTrue);

    // OEM wipes the keystore (but not the PIN record, which we re-add —
    // in production the PIN verifier lives in the same store; the backup
    // matters precisely when secrets vanish).
    final pinRecord = await store.read('app_lock_pin_v1');
    await store.delete(TokenStore.refreshKey);
    await store.delete(DbKeyManager.keyName);
    await store.write('app_lock_pin_v1', pinRecord!);

    // Next unlock: KEK available again → secrets restored.
    final freshVault = SessionVault(store, directory: () async => dir);
    final restored =
        await freshVault.onKekAvailable(await kekFor('4321'));
    expect(restored, containsAll([TokenStore.refreshKey, DbKeyManager.keyName]));
    expect(await store.read(TokenStore.refreshKey), 'refresh-abc');
    expect(await store.read(DbKeyManager.keyName), 'dbkey-hex');
  });

  test('a wrong KEK cannot restore or corrupt anything', () async {
    await pins.setPin('4321');
    await store.write(TokenStore.refreshKey, 'refresh-abc');
    await vault.onKekAvailable(await kekFor('4321'));

    await store.delete(TokenStore.refreshKey);
    await pins.setPin('9999'); // different PIN → different KEK
    final wrong = SessionVault(store, directory: () async => dir);
    final restored =
        await wrong.onKekAvailable(await kekFor('9999'));
    expect(restored, isEmpty);
    expect(await store.read(TokenStore.refreshKey), isNull);
  });

  test('backup refreshes when secrets rotate', () async {
    await pins.setPin('4321');
    await store.write(TokenStore.refreshKey, 'refresh-1');
    await vault.onKekAvailable(await kekFor('4321'));

    await store.write(TokenStore.refreshKey, 'refresh-2');
    await vault.writeBackup();

    await store.delete(TokenStore.refreshKey);
    await vault.restoreMissingSecrets();
    expect(await store.read(TokenStore.refreshKey), 'refresh-2');
  });

  test('destroy removes the backup (remote wipe path)', () async {
    await pins.setPin('4321');
    await store.write(TokenStore.refreshKey, 'x');
    await vault.onKekAvailable(await kekFor('4321'));
    expect(await vault.backupExists(), isTrue);

    await vault.destroy();
    expect(await vault.backupExists(), isFalse);
  });
}
