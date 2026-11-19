import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/features/auth/data/auth_repository.dart';

import '../helpers/boot.dart';

/// MOB-13 "My Schedule" (M-MOB13-010, FR-M-022) — read-only DIP day list.
///
/// The screen is a mirror of a plan authored, signed off and delivered
/// elsewhere, so what is worth testing is not "does a card render" but the four
/// judgements the screen makes about incomplete data: which days it shows, what
/// it does with a plan that has no numbers in it, that it keeps the two §7.5
/// fields apart, and that it never invents a geo name it does not hold.
Future<AppDatabase> _boot(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();
  await db.into(db.refProjects).insert(
      RefProjectsCompanion.insert(id: 'project-1', name: 'Dashboard Demo'));
  return db;
}

Future<void> _openSchedule(WidgetTester tester) async {
  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  unawaited(getIt<GoRouter>().push('/schedule'));
  await tester.pumpAndSettle();
}

Future<void> _insertDay(
  AppDatabase db, {
  required String id,
  required DateTime date,
  String settlement = 'Kofar Gabas',
  String? distance = '3 km',
  String? travelTime = '45 minutes',
  Map<String, Object?> targets = const {
    'households_planned': 120,
    'vaccine_doses_required': 300,
  },
  Map<String, Object?> payloadExtra = const {},
  String? wardId,
}) =>
    db.into(db.dipDays).insert(DipDaysCompanion.insert(
          id: id,
          teamId: 'TEAM-04',
          dayDate: date,
          settlement: settlement,
          transport: const Value('motorcycle'),
          meetingPoint: const Value('Ward head’s compound'),
          distanceFromMeetingPoint: Value(distance),
          estimatedTravelTime: Value(travelTime),
          landmarksJson: Value(jsonEncode({
            'start_point': 'The big mango tree',
            'end_point': 'The market',
            'important_places': const [],
          })),
          targetsJson: Value(jsonEncode(targets)),
          planId: const Value('plan-1'),
          payloadJson: Value(jsonEncode({
            ...payloadExtra,
            'plan': {'round_type': 'ipd', 'year': 2026, 'ward': wardId},
          })),
        ));

void main() {
  setUp(() => getIt.reset());

  testWidgets('with nothing cached the empty state names what will appear',
      (tester) async {
    await _boot(tester);
    await _openSchedule(tester);

    // M-UI-006: says what turns up here and when, never "you are offline".
    expect(find.textContaining('once the plan is approved'), findsOneWidget);
  });

  testWidgets('only my own days show — not a colleague\'s, not an unassigned '
      'one', (tester) async {
    // One header carries a day per field user per date (§7.15) and the inbox
    // delivers the team's. The schedule is *mine* (asked for 2026-09-19), and
    // a day the server named nobody on is nobody's: the planner has to assign
    // it. Showing it to the whole team is how a newly created field user came
    // to open this screen onto the entire ward's round.
    final db = await _boot(tester);
    await db.kvPut(AuthRepository.sessionUserKey,
        jsonEncode({'id': 'u-me', 'full_name': 'Amina Yusuf'}));
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    await _insertDay(db,
        id: 'mine',
        date: tomorrow,
        settlement: 'My village',
        payloadExtra: {
          'captured_by': {'id': 'u-me', 'name': 'Amina Yusuf'}
        });
    await _insertDay(db,
        id: 'theirs',
        date: tomorrow,
        settlement: 'Their village',
        payloadExtra: {
          'captured_by': {'id': 'u-other', 'name': 'Sani Bello'}
        });
    await _insertDay(db,
        id: 'team', date: tomorrow, settlement: 'Team village');
    await _openSchedule(tester);

    expect(find.text('My village'), findsOneWidget);
    expect(find.text('Team village'), findsNothing);
    expect(find.text('Their village'), findsNothing);
    // With the list already mine, "Planned by <me>" on my own card is noise.
    expect(find.textContaining('Planned by'), findsNothing);
  });

  testWidgets('the date filter narrows the list to one day, and clears',
      (tester) async {
    final db = await _boot(tester);
    await _insertDay(db,
        id: 'today', date: DateTime.now(), settlement: 'Today village');
    await _insertDay(db,
        id: 'tomorrow',
        date: DateTime.now().add(const Duration(days: 1)),
        settlement: 'Tomorrow village');
    await _openSchedule(tester);
    expect(find.text('Tomorrow village'), findsOneWidget);

    // The picker opens on today; accepting it filters to today.
    await tester.tap(find.byTooltip('Pick a date'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Showing '), findsOneWidget);
    expect(find.text('Today village'), findsOneWidget);
    expect(find.text('Tomorrow village'), findsNothing);

    // Clearing the chip brings the whole schedule back.
    await tester.tap(find.byTooltip('Show all days'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Showing '), findsNothing);
    expect(find.text('Tomorrow village'), findsOneWidget);
  });

  testWidgets('a day shows its settlement, meeting point and both §7.5 fields',
      (tester) async {
    final db = await _boot(tester);
    await _insertDay(db,
        id: 'day-1', date: DateTime.now().add(const Duration(days: 1)));
    await _openSchedule(tester);

    expect(find.text('Kofar Gabas'), findsOneWidget);
    expect(find.text('Ward head’s compound'), findsOneWidget);
    // Distance and travel time are two fields on the wire and stay two on
    // screen — a device that joined them would be inventing a separator the
    // plan never specified (contract §7.5).
    expect(find.text('3 km'), findsOneWidget);
    expect(find.text('45 minutes'), findsOneWidget);
    expect(find.text('Distance from meeting point'), findsOneWidget);
    expect(find.text('Estimated travel time'), findsOneWidget);
    // The route joins only the landmarks the planner actually filled in.
    expect(
        find.textContaining('The big mango tree → The market'), findsOneWidget);
  });

  testWidgets('today still counts as upcoming, and yesterday moves below',
      (tester) async {
    final db = await _boot(tester);
    await _insertDay(db,
        id: 'today', date: DateTime.now(), settlement: 'Today village');
    await _insertDay(db,
        id: 'yesterday',
        date: DateTime.now().subtract(const Duration(days: 1)),
        settlement: 'Yesterday village');
    await _openSchedule(tester);

    // A day is worked all day and its tally is captured that evening, so
    // "upcoming" is measured to midnight, not to the current minute.
    expect(find.text('Today village'), findsOneWidget);
    // The finished day is still readable, under its own heading.
    expect(find.text('Earlier days'), findsOneWidget);
    expect(find.text('Yesterday village'), findsOneWidget);
  });

  testWidgets(
      'a plan with no numbers shows no targets rather than a row of zeros',
      (tester) async {
    final db = await _boot(tester);
    await _insertDay(db, id: 'day-1', date: DateTime.now(), targets: const {
      'households_planned': 0,
      'vaccine_doses_required': 0,
      'vials_given': 0,
      'safety_boxes': 0,
    });
    await _openSchedule(tester);

    // Every day-plan counter defaults to 0 server-side, and "Households: 0"
    // reads as a plan for no work at all rather than as an unfilled field.
    expect(find.text('Targets for the day'), findsNothing);
    expect(find.textContaining('Households'), findsNothing);
  });

  testWidgets('an absent field is absent, not rendered blank', (tester) async {
    final db = await _boot(tester);
    await _insertDay(db,
        id: 'day-1', date: DateTime.now(), distance: null, travelTime: '');
    await _openSchedule(tester);

    // A planner who filled neither field gets neither label. An empty string is
    // treated the same as null: the server stores "" for an unfilled CharField,
    // so trusting nullability alone would print a label with nothing under it.
    expect(find.text('Distance from meeting point'), findsNothing);
    expect(find.text('Estimated travel time'), findsNothing);
  });

  testWidgets('a ward name is shown only when the reference mirror holds it',
      (tester) async {
    final db = await _boot(tester);
    await _insertDay(db,
        id: 'day-1', date: DateTime.now(), wardId: 'ward-uuid-1');
    await _openSchedule(tester);

    // Geo arrives as refdata uuids. Until the reference stream has delivered
    // that ward, showing the raw uuid would be worse than showing nothing.
    expect(find.textContaining('ward-uuid-1'), findsNothing);
    expect(find.textContaining('Team TEAM-04'), findsOneWidget);
  });

  testWidgets('a high-risk day is marked without borrowing a status colour',
      (tester) async {
    final db = await _boot(tester);
    await _insertDay(db,
        id: 'day-1',
        date: DateTime.now(),
        payloadExtra: const {'high_risk': true});
    await _openSchedule(tester);

    // M-UI-005 keeps the four sync colours meaning one thing each. "High risk"
    // is not a sync state, so it is an icon and a word.
    expect(find.text('High risk'), findsOneWidget);
    expect(find.byIcon(Icons.priority_high_rounded), findsOneWidget);
  });
}
