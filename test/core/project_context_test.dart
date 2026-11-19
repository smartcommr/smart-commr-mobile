import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/app/project_context_cubit.dart';
import 'package:smart_commr/core/data/project_repository.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/sync/sync_engine.dart';

void main() {
  late AppDatabase db;
  late ProjectRepository repo;

  setUp(() {
    db = AppDatabase.forTesting();
    repo = ProjectRepository(db);
  });
  tearDown(() => db.close());

  Future<void> addProject(String id, String name, {bool active = true}) =>
      db.into(db.refProjects).insert(RefProjectsCompanion.insert(
          id: id, name: name, active: Value(active)));

  test('load with no projects: empty state, nothing active', () async {
    final cubit = ProjectContextCubit(repo);
    await cubit.load();
    expect(cubit.state.active, isNull);
    expect(cubit.state.available, isEmpty);
  });

  test('a single assigned project self-selects and persists', () async {
    await addProject('p1', 'Polio Outreach Kano');
    final cubit = ProjectContextCubit(repo);
    await cubit.load();
    expect(cubit.state.active?.id, 'p1');
    expect(await db.kvGet(ProjectRepository.activeProjectKey), 'p1');
  });

  test('selection persists across cubit restarts (device restarts)',
      () async {
    await addProject('p1', 'Polio Outreach Kano');
    await addProject('p2', 'WASH Jigawa');

    final cubit = ProjectContextCubit(repo);
    await cubit.load();
    expect(cubit.state.active, isNull); // two options — user must choose

    await cubit.select((id: 'p2', name: 'WASH Jigawa'));
    expect(cubit.state.active?.id, 'p2');

    final rebooted = ProjectContextCubit(repo);
    await rebooted.load();
    expect(rebooted.state.active?.id, 'p2');
    expect(rebooted.state.available, hasLength(2));
  });

  test('inactive projects are not offered', () async {
    await addProject('p1', 'Old Campaign', active: false);
    await addProject('p2', 'Current Campaign');
    final cubit = ProjectContextCubit(repo);
    await cubit.load();
    expect(cubit.state.available.map((p) => p.id), ['p2']);
  });

  test('a stored project that no longer exists is forgotten, not read as null',
      () async {
    // A project recreated server-side gets a NEW id, the reference pull replaces
    // the mirror, and the stored choice stops resolving. Observed 2026-07-30:
    // the chip read "No project selected" for a worker who had selected one, and
    // captures made in between were stamped with a project the server rejects —
    // with a 500, which is how it became a stuck outbox. Two facts that disagree
    // (a stored id, and a mirror that lacks it) must collapse to one.
    await db.into(db.refProjects).insert(
        RefProjectsCompanion.insert(id: 'old-id', name: 'Dashboard Demo'));
    await repo.setActive((id: 'old-id', name: 'Dashboard Demo'));
    expect(await repo.activeProject(), isNotNull);

    // The project comes back under a new id — and two others alongside it, so
    // the lone-project adoption rule cannot fire and mask what is being tested.
    await db.delete(db.refProjects).go();
    for (final (id, name) in [
      ('new-id', 'Dashboard Demo'),
      ('other-id', 'Measles Campaign'),
    ]) {
      await db
          .into(db.refProjects)
          .insert(RefProjectsCompanion.insert(id: id, name: name));
    }

    expect(await repo.activeProject(), isNull);
    expect(
      await db.kvGet(ProjectRepository.activeProjectKey),
      isNull,
      reason: 'the dangling choice has to be cleared, not left to read as null',
    );
  });

  test('a dangling choice with only one project left adopts that one', () async {
    // The same collapse, in the case that is actually commonest: a single-project
    // CSO whose project was recreated. Leaving them with nothing selected would
    // be correct-but-useless — the app would auto-select on the next cubit load
    // anyway, so resolving it here just makes the answer the same at every
    // moment instead of only after that load has run.
    await db.into(db.refProjects).insert(
        RefProjectsCompanion.insert(id: 'old-id', name: 'Dashboard Demo'));
    await repo.setActive((id: 'old-id', name: 'Dashboard Demo'));

    await db.delete(db.refProjects).go();
    await db.into(db.refProjects).insert(
        RefProjectsCompanion.insert(id: 'new-id', name: 'Dashboard Demo'));

    expect((await repo.activeProject())?.id, 'new-id');
    expect(await db.kvGet(ProjectRepository.activeProjectKey), 'new-id');
  });

  test('a revoked assignment is dropped, and is not the same event as a vanish',
      () async {
    // Both clear the stored choice and both show an empty chip, but they point
    // at opposite ends of the wire: a vanished id means the project was
    // recreated (look at the reference stream), an unassigned one means the
    // person was removed (look at ProjectAssignment).
    //
    // Three projects, two of which survive the revocation — otherwise the
    // lone-project adoption rule fires and lands the worker somewhere new,
    // which is correct behaviour but would hide the drop being tested here.
    for (final (id, name) in [
      ('proj-a', 'Kano Round 3'),
      ('proj-b', 'Jigawa Round 1'),
      ('proj-c', 'Katsina Round 2'),
    ]) {
      await db
          .into(db.refProjects)
          .insert(RefProjectsCompanion.insert(id: id, name: name));
    }
    await repo.setActive((id: 'proj-a', name: 'Kano Round 3'));
    expect(await repo.activeProject(), isNotNull);

    // The pull says this user no longer holds proj-a.
    await repo.applyAssigned([
      {'id': 'proj-b', 'name': 'Jigawa Round 1'},
      {'id': 'proj-c', 'name': 'Katsina Round 2'},
    ]);

    expect(await repo.activeProject(), isNull);
    expect(await db.kvGet(ProjectRepository.activeProjectKey), isNull);
    // And proj-a is still *there*, so historical work can still name it —
    // a submission in Needs a fix that reads "project a1f3-…" helps nobody.
    final rows = await db.select(db.refProjects).get();
    expect(rows, hasLength(3));
    expect(rows.firstWhere((r) => r.id == 'proj-a').assigned, isFalse);
    expect(rows.firstWhere((r) => r.id == 'proj-a').name, 'Kano Round 3');
  });

  test('setActive refuses a project this user is not assigned to', () async {
    // The switch sheet is built from a list that may be seconds stale, and one
    // pull between the tap and the write is all it takes. An unvalidated write
    // is how a worker selects a project they have just lost and then spends a
    // round capturing into it.
    await db.into(db.refProjects).insert(
        RefProjectsCompanion.insert(id: 'proj-a', name: 'Kano Round 3'));
    await db.into(db.refProjects).insert(RefProjectsCompanion.insert(
          id: 'proj-gone',
          name: 'Old Round',
          assigned: const Value(false),
        ));

    expect(await repo.setActive((id: 'proj-gone', name: 'Old Round')), isFalse);
    expect(await db.kvGet(ProjectRepository.activeProjectKey), isNull);
    expect(await repo.setActive((id: 'proj-a', name: 'Kano Round 3')), isTrue);
  });

  test('available() offers only assigned, unarchived projects', () async {
    await db.into(db.refProjects).insert(
        RefProjectsCompanion.insert(id: 'proj-a', name: 'Kano Round 3'));
    await db.into(db.refProjects).insert(RefProjectsCompanion.insert(
          id: 'proj-archived',
          name: 'Finished Round',
          active: const Value(false),
        ));
    await db.into(db.refProjects).insert(RefProjectsCompanion.insert(
          id: 'proj-unassigned',
          name: 'Someone Else',
          assigned: const Value(false),
        ));

    expect(
        (await repo.available()).map((p) => p.id).toList(), ['proj-a']);
  });

  group('assignment scope', () {
    test('is unknown before any reference pull, and hides nothing', () async {
      // The state every upgraded device is in, and the one that must fail open:
      // it has never been told which projects its user holds. Reading that as
      // "assigned to nothing" would blank the fleet on the next sync.
      await db.into(db.refProjects).insert(
          RefProjectsCompanion.insert(id: 'proj-a', name: 'Kano Round 3'));

      final scope = await repo.scope();
      expect(scope.isKnown, isFalse);
      expect(scope.visible('anything-at-all'), isTrue);
      expect(scope.visible(null), isTrue);
    });

    test('an empty assigned set still hides nothing', () async {
      // Known and empty means "revoked from everything", which blocks *new*
      // work at the server. It must not blank the record of work already done.
      await repo.applyAssigned(const []);

      final scope = await repo.scope();
      expect(scope.isKnown, isTrue);
      expect(scope.isEmpty, isTrue);
      expect(scope.visible('proj-a'), isTrue);
    });

    test('a known, non-empty set filters — but never on a null project',
        () async {
      await repo.applyAssigned([
        {'id': 'proj-a', 'name': 'Kano Round 3'},
      ]);

      final scope = await repo.scope();
      expect(scope.visible('proj-a'), isTrue);
      expect(scope.visible('proj-b'), isFalse);
      // Null is "could not be resolved", not "resolved to something forbidden".
      expect(scope.visible(null), isTrue);
    });

    test('an archived-but-assigned project is still assigned', () async {
      // Two questions, two columns. Merging them would make a finished round
      // indistinguishable from a revoked one.
      await repo.applyAssigned([
        {'id': 'proj-a', 'name': 'Kano Round 3', 'status': 'archived'},
      ]);

      final row = await db.select(db.refProjects).getSingle();
      expect(row.assigned, isTrue);
      expect(row.active, isFalse);
      expect((await repo.scope()).visible('proj-a'), isTrue);
      expect(await repo.available(), isEmpty);
    });
  });
  group('the cubit reloads when a sync run finishes', () {
    test('a newly assigned project appears without an app restart', () async {
      // `load()` used to run exactly once, at app start, with nothing to re-run
      // it. That was survivable while ref_projects meant "every project on the
      // instance"; with assignments it is wrong in both directions — a newly
      // assigned worker could not see their project until they force-quit the
      // app, and a revoked one kept theirs selected and kept stamping captures.
      final engine = _StubEngine();
      addTearDown(engine.dispose);
      final cubit = ProjectContextCubit(repo, engine);
      addTearDown(cubit.close);

      await cubit.load();
      expect(cubit.state.available, isEmpty);

      // A pull lands.
      await repo.applyAssigned([
        {'id': 'proj-a', 'name': 'Kano Round 3'},
      ]);
      engine.finishRun();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.available.map((p) => p.id), ['proj-a']);
      expect(cubit.state.active?.id, 'proj-a');
    });

    test('a revoked project is dropped, and the loss is announced', () async {
      // Silently switching a worker from the project they chose to whatever is
      // left files their next capture somewhere they did not choose, and the
      // chip is small enough that nobody notices until a supervisor asks.
      for (final (id, name) in [
        ('proj-a', 'Kano Round 3'),
        ('proj-b', 'Jigawa Round 1'),
      ]) {
        await db
            .into(db.refProjects)
            .insert(RefProjectsCompanion.insert(id: id, name: name));
      }
      await repo.setActive((id: 'proj-a', name: 'Kano Round 3'));

      final engine = _StubEngine();
      addTearDown(engine.dispose);
      final cubit = ProjectContextCubit(repo, engine);
      addTearDown(cubit.close);
      await cubit.load();
      expect(cubit.state.active?.id, 'proj-a');

      await repo.applyAssigned([
        {'id': 'proj-b', 'name': 'Jigawa Round 1'},
      ]);
      engine.finishRun();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.lostProject, isTrue,
          reason: 'being moved without being told is the failure this flags');
      expect(cubit.state.available.map((p) => p.id), ['proj-b']);
      // Adopted, because it is now the only one — which is precisely why the
      // flag cannot be "active went null".
      expect(cubit.state.active?.id, 'proj-b');
    });

    test('select() refuses a project that is no longer assigned', () async {
      await db.into(db.refProjects).insert(
          RefProjectsCompanion.insert(id: 'proj-a', name: 'Kano Round 3'));
      await db.into(db.refProjects).insert(RefProjectsCompanion.insert(
            id: 'proj-gone',
            name: 'Old Round',
            assigned: const Value(false),
          ));

      final cubit = ProjectContextCubit(repo);
      addTearDown(cubit.close);
      await cubit.load();

      await cubit.select((id: 'proj-gone', name: 'Old Round'));
      expect(cubit.state.active?.id, isNot('proj-gone'));
    });
  });
}

/// A sync engine that emits run states on demand, so a test can say "a pull
/// just finished" without running one.
class _StubEngine implements SyncEngine {
  final _controller = StreamController<SyncRunState>.broadcast();

  void finishRun() => _controller.add(const SyncRunState());

  void dispose() => _controller.close();

  @override
  Stream<SyncRunState> get runs => _controller.stream;

  @override
  SyncRunState get state => const SyncRunState();

  @override
  Future<void> syncNow() async {}

  @override
  Future<void> refetchReferenceData() async {}

  @override
  Future<void> scheduleBackground() async {}

  @override
  void onAppForegrounded() {}

  @override
  void onAppBackgrounded() {}

}
