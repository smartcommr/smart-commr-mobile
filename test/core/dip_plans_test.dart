import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/tools.dart';
import 'package:smart_commr/core/data/geo_repository.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/features/auth/data/auth_repository.dart';
import 'package:smart_commr/features/capture/data/reference_repository.dart';
import 'package:smart_commr/features/capture/domain/form_schema_doc.dart';
import 'package:smart_commr/features/schedule/domain/dip_day_view.dart';

/// MOB-13's field leg (M-MOB13-020, BUILD_PLAN phase 23): the plan *headers*
/// the team files its days against.
///
/// Two facts worth pinning. The pick list is every header in scope **whatever
/// its status** — a team files days before the supervisor can approve the plan,
/// since a plan with no days cannot be approved — and it is narrowed to the
/// active project, because the tool is project-scoped and a day filed against
/// another project's plan is refused at push. And the tile is *not* DIP-gated:
/// it files the days the gate waits for.
Future<void> _insertPlan(
  AppDatabase db, {
  required String id,
  String? projectId = 'proj-a',
  String roundType = 'ipd',
  int year = 2026,
  String teamCode = 'T-04',
  String status = 'draft',
  String ward = 'Kabuga',
  String lga = 'Gwale',
}) =>
    db.into(db.dipPlans).insert(DipPlansCompanion.insert(
          id: id,
          projectId: Value(projectId),
          roundType: roundType,
          year: year,
          teamCode: Value(teamCode),
          status: status,
          wardName: Value(ward),
          lgaName: Value(lga),
        ));

void main() {
  late AppDatabase db;
  late ReferenceRepository refs;

  setUp(() {
    db = AppDatabase.forTesting();
    refs = ReferenceRepository(db, GeoRepository(db));
  });
  tearDown(() => db.close());

  test('the tile is project-scoped and never DIP-gated', () {
    final tool = kTools.singleWhere((t) => t.code == 'MOB-13');
    expect(tool.schemaCode, 'mob13_day_plan');
    expect(tool.category, ToolCategory.mobilization);
    expect(tool.projectScoped, isTrue);
    expect(tool.dipGated, isFalse,
        reason: 'this tool files the days the gate waits for');
    final withoutDay = visibleToolsIn(ToolCategory.mobilization,
        hasDipDay: false, showOptIn: false);
    expect(withoutDay.map((t) => t.code), contains('MOB-13'));
  });

  test('`dip` is a mirrored entity, so the picker is real and not "available soon"',
      () {
    expect(kMirroredEntities, contains('dip'));
  });

  test('the picker offers every header of the active project, whatever its status',
      () async {
    await _insertPlan(db, id: 'plan-draft', status: 'draft');
    await _insertPlan(db,
        id: 'plan-approved', status: 'approved', teamCode: 'T-05', year: 2025);
    await _insertPlan(db, id: 'plan-other', projectId: 'proj-b');
    await _insertPlan(db, id: 'plan-unanchored', projectId: null, teamCode: '');

    final options = await refs.optionsFor('dip', projectId: 'proj-a');

    expect(options.map((o) => o.value).toSet(),
        {'plan-draft', 'plan-unanchored', 'plan-approved'},
        reason: 'another project\'s plan is not offered; a header with no '
            'project is; status never hides one');
    expect(options.last.value, 'plan-approved',
        reason: 'newest round first, so the 2025 plan comes last');
    expect(options.map((o) => o.name),
        contains('IPD 2026 · T-04 · Kabuga (draft)'));
    expect(options.last.name, 'IPD 2025 · T-05 · Kabuga',
        reason: 'an approved plan needs no status suffix');
  });

  test('a mop-up round reads as words, and falls back to the LGA without a ward',
      () async {
    await _insertPlan(db,
        id: 'plan-mopup', roundType: 'mop_up', ward: '', lga: 'Gwale');
    final options = await refs.optionsFor('dip', projectId: 'proj-a');
    expect(options.single.name, 'Mop-up 2026 · T-04 · Gwale (draft)');
  });

  test('a resumed draft shows the header by the same label the picker used',
      () async {
    // The `dip_day` lesson (reference_repository.dart): adding an entity to the
    // picker without adding it to name resolution fails only on resume.
    await _insertPlan(db, id: 'plan-1', status: 'submitted');
    final options = await refs.optionsFor('dip', projectId: 'proj-a');
    expect(await refs.nameFor('dip', 'plan-1'), options.single.name);
    expect(await refs.nameFor('dip', 'plan-gone'), isNull);
  });
  group('a day carries its owner, so two days on one date read apart', () {
    Future<void> insertDay(String id, {String? owner, String ownerId = 'u-1'}) =>
        db.into(db.dipDays).insert(DipDaysCompanion.insert(
              id: id,
              teamId: 'T-04',
              dayDate: DateTime(2026, 10, 5),
              settlement: 'Kofar Mata',
              planId: const Value('plan-1'),
              payloadJson: Value(jsonEncode({
                'id': id,
                'day_date': '2026-10-05',
                'settlement_name': 'Kofar Mata',
                'source': owner == null ? 'web' : 'field',
                'captured_by':
                    owner == null ? null : {'id': ownerId, 'name': owner},
              })),
            ));

    test('the picker names the field user, and leaves a team day plain',
        () async {
      await insertDay('day-team');
      await insertDay('day-amina', owner: 'Amina Yusuf');
      final names = {
        for (final o in await refs.optionsFor('dip_day')) o.value: o.name
      };
      expect(names['day-team'], isNot(contains('Amina')));
      expect(names['day-amina'], endsWith(' · Kofar Mata · Amina Yusuf'));
      // …and a resumed draft resolves to the same string.
      expect(await refs.nameFor('dip_day', 'day-amina'), names['day-amina']);
    });

    test('the picker offers my days only, and a resumed draft still resolves '
        'one that is not mine', () async {
      // The gap this closes: My Schedule was narrowed to the signed-in worker a
      // phase before this picker was, so REP-06/07 went on asking "which day
      // are you reporting on?" over the whole team's round — by name. Two reads
      // of one table have to answer "which days are mine" the same way.
      await db.kvPut(AuthRepository.sessionUserKey,
          jsonEncode({'id': 'u-me', 'full_name': 'Amina Yusuf'}));
      await insertDay('day-mine', owner: 'Amina Yusuf', ownerId: 'u-me');
      await insertDay('day-theirs', owner: 'Sani Bello', ownerId: 'u-other');
      await insertDay('day-unassigned');

      expect((await refs.optionsFor('dip_day')).map((o) => o.value),
          ['day-mine']);
      // …but a draft captured before the day was reassigned still opens: the
      // resume path resolves any day, or a reopened tally shows a raw UUID.
      expect(await refs.nameFor('dip_day', 'day-theirs'),
          endsWith(' · Kofar Mata · Sani Bello'));
    });

    test('the schedule view exposes the owner from the cached payload', () async {
      await insertDay('day-team');
      await insertDay('day-sani', owner: 'Sani Bello');
      final rows = await db.select(db.dipDays).get();
      final views = {for (final r in rows) r.id: DipDayView.fromRow(r)};
      expect(views['day-team']!.capturedBy, isNull);
      expect(views['day-sani']!.capturedBy, 'Sani Bello');
    });
  });
}
