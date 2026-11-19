import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/features/schedule/data/dip_day_repository.dart';
import 'package:smart_commr/features/schedule/domain/dip_day_view.dart';

/// My Schedule shows the signed-in worker's own days, not the team's whole
/// plan (asked for 2026-09-19), and can be narrowed to one date.
///
/// One header carries a day per field user per date (contract §7.15) and the
/// inbox delivers all of them, so the narrowing is a read-time filter in the
/// repository — like the assignment scope, and for the same reason never a
/// delete.
///
/// **A day naming nobody is nobody's.** This suite used to assert the opposite
/// — an ownerless day was read as the team's and shown to all of them — and
/// that is the assertion that held the leak in place: the server's
/// `assigned_to` migration leaves every pre-rule web day null on purpose, and
/// an approved plan's day list can never be re-saved, so a freshly created
/// field user opened My Schedule onto the whole ward's round.
void main() {
  late AppDatabase db;
  late DipDayRepository days;

  setUp(() {
    db = AppDatabase.forTesting();
    days = DipDayRepository(db);
  });
  tearDown(() => db.close());

  Future<void> seed(
    String id, {
    required DateTime date,
    String? ownerId,
    String settlement = 'Kofar Mata',
  }) =>
      db.into(db.dipDays).insert(DipDaysCompanion.insert(
            id: id,
            teamId: 'T-04',
            dayDate: date,
            settlement: settlement,
            planId: const Value('plan-1'),
            payloadJson: Value(jsonEncode({
              'id': id,
              'settlement_name': settlement,
              'source': ownerId == null ? 'web' : 'field',
              'captured_by':
                  ownerId == null ? null : {'id': ownerId, 'name': 'Someone'},
            })),
          ));

  final tomorrow = DateTime.now().add(const Duration(days: 1));
  final yesterday = DateTime.now().subtract(const Duration(days: 1));

  test('the view carries the owner id and answers "is this mine"', () async {
    await seed('team', date: tomorrow);
    await seed('mine', date: tomorrow, ownerId: 'u-me');
    final rows = await db.select(db.dipDays).get();
    final views = {for (final r in rows) r.id: DipDayView.fromRow(r)};

    expect(views['team']!.capturedById, isNull);
    expect(views['mine']!.capturedById, 'u-me');

    expect(views['mine']!.isOwnedBy('u-me'), isTrue);
    expect(views['mine']!.isOwnedBy('u-other'), isFalse);
    // A day the server could not put a name to is shown to nobody — it is a
    // day a planner still has to assign, not a day the ward shares.
    expect(views['team']!.isOwnedBy('u-me'), isFalse);
    expect(views['team']!.isOwnedBy('u-other'), isFalse);
    // No session user known → nothing is hidden. The device has lost track of
    // who it belongs to; blanking the plan would read as the plan vanishing.
    expect(views['mine']!.isOwnedBy(null), isTrue);
    expect(views['team']!.isOwnedBy(null), isTrue);
  });

  test('assigned_to is read first, captured_by is the fallback (§7.17)', () {
    // A server after the change sends both; a web day carries only the new key
    // in spirit, and an old server only the old one. All three name one owner.
    expect(
      DipDayView.capturedByIdOf({
        'assigned_to': {'id': 'u-new', 'name': 'New'},
        'captured_by': {'id': 'u-new', 'name': 'New'},
      }),
      'u-new',
    );
    expect(
      DipDayView.capturedByIdOf({
        'assigned_to': {'id': 'u-web', 'name': 'W'}
      }),
      'u-web',
    );
    expect(
      DipDayView.capturedByName({
        'captured_by': {'id': 'u-old', 'name': 'Old'}
      }),
      'Old',
    );
    expect(
        DipDayView.capturedByIdOf({'assigned_to': null, 'captured_by': null}),
        isNull);
  });

  test('upcoming and past show my days only — not a colleague\'s, not an '
      'unassigned one', () async {
    await seed('team-up', date: tomorrow);
    await seed('mine-up', date: tomorrow, ownerId: 'u-me');
    await seed('theirs-up', date: tomorrow, ownerId: 'u-other');
    await seed('team-past', date: yesterday);
    await seed('mine-past', date: yesterday, ownerId: 'u-me');
    await seed('theirs-past', date: yesterday, ownerId: 'u-other');

    expect((await days.upcoming(ownerId: 'u-me')).map((d) => d.id).toSet(),
        {'mine-up'});
    expect((await days.past(ownerId: 'u-me')).map((d) => d.id).toSet(),
        {'mine-past'});

    // Without an owner the reads are what they always were: everything in
    // scope. A device that has lost its session user must not lose the plan.
    expect((await days.upcoming()).length, 3);
    expect((await days.past()).length, 3);
  });

  test('the campaign gate asks the same question as the lists', () async {
    // If the two disagree the worker gets a REP-06/07 tile that opens onto an
    // empty day picker, or no tile while their own day is sitting right there.
    await seed('theirs', date: tomorrow, ownerId: 'u-other');
    await seed('unassigned', date: tomorrow);
    expect(await days.hasAnyDay(ownerId: 'u-me'), isFalse);
    expect(await days.hasAnyDay(), isTrue, reason: 'no session user hides nothing');

    await seed('mine', date: tomorrow, ownerId: 'u-me');
    expect(await days.hasAnyDay(ownerId: 'u-me'), isTrue);
  });

  test('onDate narrows to one calendar day, owner-filtered the same way',
      () async {
    final target = DateTime(2026, 10, 5);
    // Two of mine at the same instant, so the settlement tie-break is exercised.
    await seed('d5-zango', date: target, ownerId: 'u-me', settlement: 'Zango');
    await seed('d5-kofar', date: target, ownerId: 'u-me');
    await seed('d5-team', date: target, settlement: 'Unassigned village');
    await seed('d5-theirs', date: target, ownerId: 'u-other');
    // Stored at UTC midnight, as the inbox delivers dates — still the 5th.
    await seed('d5-utc', date: DateTime.utc(2026, 10, 5), ownerId: 'u-me');
    await seed('d6-mine', date: DateTime(2026, 10, 6), ownerId: 'u-me');

    final onDate = await days.onDate(target, ownerId: 'u-me');
    expect(onDate.map((d) => d.id).toSet(), {'d5-zango', 'd5-kofar', 'd5-utc'});
    // Sorted by settlement within the day, like the other lists.
    expect(onDate.first.settlement, 'Kofar Mata');

    expect(await days.onDate(DateTime(2026, 10, 7), ownerId: 'u-me'), isEmpty);
  });
}
