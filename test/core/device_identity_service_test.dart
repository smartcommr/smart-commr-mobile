import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';

void main() {
  late AppDatabase db;
  late DeviceIdentityService service;

  setUp(() {
    db = AppDatabase.forTesting();
    service = DeviceIdentityService(db);
  });

  tearDown(() => db.close());

  test('device id is minted once and stays stable', () async {
    final first = await service.deviceId();
    final second = await service.deviceId();
    expect(first, isNotEmpty);
    expect(second, first);
    expect(await db.kvGet(DeviceIdentityService.deviceIdKey), first);
  });

  test('seq starts at 1 and is strictly monotonic', () async {
    expect(await service.currentSeq(), 0);
    expect(await service.nextSeq(), 1);
    expect(await service.nextSeq(), 2);
    expect(await service.nextSeq(), 3);
    expect(await service.currentSeq(), 3);
  });

  test('concurrent nextSeq calls never hand out duplicates', () async {
    final results =
        await Future.wait(List.generate(50, (_) => service.nextSeq()));
    expect(results.toSet().length, 50);
    expect(results.reduce((a, b) => a > b ? a : b), 50);
  });

  test('seq survives a service re-instantiation (same DB)', () async {
    await service.nextSeq();
    await service.nextSeq();
    final reopened = DeviceIdentityService(db);
    expect(await reopened.nextSeq(), 3);
  });
}
