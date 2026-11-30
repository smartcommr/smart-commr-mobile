import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show OrderingTerm, Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/data/project_repository.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/network/api_client.dart';
import 'package:smart_commr/core/network/api_exception.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/security/token_store.dart';
import 'package:smart_commr/core/sync/pull_service.dart';
import 'package:smart_commr/core/sync/sync_keys.dart';
import 'package:smart_commr/features/communities/data/community_repository.dart';

class _FakeAdapter implements HttpClientAdapter {
  final Map<String, List<ResponseBody>> scripts = {};
  final List<RequestOptions> seen = [];

  void script(String key, Map<String, dynamic> envelopeData,
      {bool ok = true, int status = 200}) {
    scripts.putIfAbsent(key, () => []).add(ResponseBody.fromString(
          jsonEncode(
              {'status': ok, 'message': '', 'data': envelopeData}),
          status,
          headers: {
            'content-type': ['application/json']
          },
        ));
  }

  /// A bare list envelope, as the project endpoints return.
  ResponseBody list(List<Map<String, dynamic>> data) => ResponseBody.fromString(
        jsonEncode({'status': true, 'message': '', 'data': data}),
        200,
        headers: {
          'content-type': ['application/json']
        },
      );

  void scriptError(String key) {
    scripts.putIfAbsent(key, () => []).add(ResponseBody.fromString(
          jsonEncode({
            'status': false,
            'message': 'boom',
            'data': null,
            'error_code': 'INTERNAL_ERROR'
          }),
          500,
          headers: {
            'content-type': ['application/json']
          },
        ));
  }

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    seen.add(options);
    final queue = scripts['${options.method} ${options.path}'];
    if (queue == null || queue.isEmpty) {
      throw StateError('no script for ${options.method} ${options.path}');
    }
    return queue.removeAt(0);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late AppDatabase db;
  late _FakeAdapter adapter;
  late PullService service;
  late ProjectRepository projects;

  setUp(() {
    db = AppDatabase.forTesting();
    adapter = _FakeAdapter();
    final client = ApiClient(TokenStore(InMemorySecretStore()),
        baseUrl: 'https://test.local');
    client.dio.httpClientAdapter = adapter;
    service = PullService(client, db, CommunityRepository(db), DiagLog(db));
    projects = ProjectRepository(db);
  });

  tearDown(() => db.close());

  Map<String, dynamic> schema(String code, int version, String id) => {
        'id': id,
        'code': code,
        'version': version,
        'title': code,
        'category': 'mobilization',
        'document': {'sections': []},
        'published': true,
        'published_at': '2026-01-01T00:00:00Z',
        'updated_at': '2026-01-01T00:00:00Z',
      };

  test('schemas: pages until empty, persists cursor, caches documents',
      () async {
    adapter.script('GET /api/v1/sync/schemas', {
      'items': [schema('mob04_community', 1, 's1')],
      'next_cursor': 'c1',
    });
    adapter.script('GET /api/v1/sync/schemas', {
      'items': [schema('mob05_stakeholder', 2, 's2')],
      'next_cursor': 'c2',
    });
    adapter.script(
        'GET /api/v1/sync/schemas', {'items': [], 'next_cursor': 'c2'});

    await service.pullSchemas();

    final rows = await db.select(db.formSchemas).get();
    expect(rows, hasLength(2));
    final cursorRow = await (db.select(db.syncCursors)
          ..where((t) => t.stream.equals('schemas')))
        .getSingle();
    expect(cursorRow.cursor, 'c2');
    // Second page request carried the first page's cursor.
    expect(adapter.seen[1].queryParameters['cursor'], 'c1');
  });

  test(
      'reference: applies geo snapshot with id→code parents, bilingual '
      'names, option lists; preserves local settlements', () async {
    // A field-added settlement that must survive the snapshot replace.
    await db.into(db.refSettlements).insert(RefSettlementsCompanion.insert(
        code: 'LOCAL-1',
        wardCode: 'W1',
        name: 'Sabon Gari (local)',
        isLocalAddition: const Value(true)));

    adapter.script('GET /api/v1/sync/reference', {
      'items': [
        {
          'kind': 'state',
          'id': 'uuid-state',
          'code': 'KN',
          'name_en': 'Kano',
          'name_ha': 'Kano',
          'active': true,
        },
        {
          'kind': 'lga',
          'id': 'uuid-lga',
          'code': 'KN-DALA',
          'name_en': 'Dala',
          'name_ha': 'Dala',
          'state': 'uuid-state',
          'active': true,
        },
        {
          'kind': 'ward',
          'id': 'uuid-ward',
          'code': 'W1',
          'name_en': 'Kofar Mazugal',
          'name_ha': 'Ƙofar Mazugal',
          'lga': 'uuid-lga',
          'active': true,
        },
        {
          'kind': 'settlement',
          'id': 'uuid-settle',
          'code': 'S1',
          'name_en': 'Yalwa',
          'name_ha': 'Yalwa',
          'ward': 'uuid-ward',
          'active': true,
        },
        {
          'kind': 'option_list',
          'id': 'uuid-ol',
          'code': 'yes_no',
          'name': 'Yes / No',
          'allows_other_text': false,
          'items': [
            {
              'id': 'i1',
              'code': 'yes',
              'label_en': 'Yes',
              'label_ha': 'Eh',
              'sort_order': 0,
              'active': true,
            },
          ],
        },
      ],
      'tombstones': [],
      'scoring_weights': [],
      'next_cursor': 'ref-c1',
    });

    await service.pullReference();

    final lga = await db.select(db.refLgas).getSingle();
    expect(lga.stateCode, 'KN'); // id mapped to code
    final ward = await db.select(db.refWards).getSingle();
    expect(ward.nameHa, 'Ƙofar Mazugal');

    final settlements = await db.select(db.refSettlements).get();
    expect(settlements.map((s) => s.code), containsAll(['S1', 'LOCAL-1']));

    final yes = await (db.select(db.optionItems)
          ..where((t) => t.optionCode.equals('yes')))
        .getSingle();
    expect(yes.labelHa, 'Eh');
  });

  test('projects land in RefProjects; archived marked inactive', () async {
    adapter.scripts['GET /api/v1/projects/'] = [
      ResponseBody.fromString(
        jsonEncode({
          'status': true,
          'message': '',
          'data': [
            {'id': 'p1', 'name': 'Polio Kano', 'status': 'active'},
            {'id': 'p2', 'name': 'Old WASH', 'status': 'archived'},
          ],
        }),
        200,
        headers: {
          'content-type': ['application/json']
        },
      ),
    ];

    await service.pullProjects();

    final rows = await db.select(db.refProjects).get();
    expect(rows, hasLength(2));
    expect(rows.singleWhere((p) => p.id == 'p2').active, isFalse);
  });

  group('assigned projects (contract §7.8)', () {
    test('a reference page WITHOUT a projects key changes nothing', () async {
      // The single most dangerous case in this feature, and the one no server
      // will ever show you in staging: an older backend that does not send the
      // key at all. Read as an empty list — which `as List? ?? const []` does,
      // and which is the idiom every other field in this method uses — it
      // un-assigns every project on every handset in the fleet at the next
      // sync. The symptom is blank lists everywhere with no error, which looks
      // exactly like an app that simply has no data.
      await db.into(db.refProjects).insert(
          RefProjectsCompanion.insert(id: 'p1', name: 'Polio Kano'));
      adapter.script('GET /api/v1/sync/reference', {
        'items': [],
        'next_cursor': 'c1',
      });

      await service.pullReference();

      final rows = await db.select(db.refProjects).get();
      expect(rows.single.assigned, isTrue);
      expect(await db.kvGet(SyncKeys.assignedProjectsSource), isNull,
          reason: 'never being told is not the same as being told nothing');
      expect((await projects.scope()).isKnown, isFalse);
    });

    test('a reference page WITH an empty projects list is authoritative',
        () async {
      // The other half of the pair above, and the reason `containsKey` is not
      // optional. Same wire shape to a careless reader; opposite meaning.
      await db.into(db.refProjects).insert(
          RefProjectsCompanion.insert(id: 'p1', name: 'Polio Kano'));
      adapter.script('GET /api/v1/sync/reference', {
        'items': [],
        'projects': [],
        'next_cursor': 'c1',
      });

      await service.pullReference();

      final scope = await projects.scope();
      expect(scope.isKnown, isTrue);
      expect(scope.isEmpty, isTrue);
      expect((await db.select(db.refProjects).getSingle()).assigned, isFalse);
      // Known-and-empty still hides nothing: it blocks new work, it does not
      // erase the record of work already done.
      expect(scope.visible('p1'), isTrue);
    });

    test('projects are applied on a page carrying no reference deltas at all',
        () async {
      // The steady state for any device that has been in the field a week:
      // items, tombstones and scoring_weights all empty, so `pullReference`
      // takes its early return. Handle `projects` after that return and the
      // assigned set freezes at whatever it was on first run — for the entire
      // life of the install, silently.
      adapter.script('GET /api/v1/sync/reference', {
        'items': [],
        'tombstones': [],
        'scoring_weights': [],
        'projects': [
          {'id': 'p1', 'name': 'Polio Kano', 'status': 'active'},
        ],
        'next_cursor': 'c9',
      });

      final report = await service.pullReference();

      expect(report.projects, 1);
      expect((await projects.scope()).ids, {'p1'});
      // And the cursor still advanced, as it did before.
      final cursor = await (db.select(db.syncCursors)
            ..where((t) => t.stream.equals('reference')))
          .getSingle();
      expect(cursor.cursor, 'c9');
    });

    test('the legacy /projects/ endpoint is not called once reference supplies',
        () async {
      adapter.script('GET /api/v1/sync/reference', {
        'items': [],
        'projects': [
          {'id': 'p1', 'name': 'Polio Kano'},
        ],
      });
      await service.pullReference();

      // No script for `GET /api/v1/projects/`, and the fake adapter throws on
      // an unscripted path — so this passing at all is the assertion.
      final report = await service.pullProjects();
      expect(report.projects, 0);
      expect(adapter.seen.where((r) => r.path == '/api/v1/projects/'), isEmpty);
    });

    test('the payload the live server actually sends parses whole', () async {
      // Captured from the dev instance on 2026-08-17, trimmed only in the
      // number of `states`. Written out rather than described because the one
      // thing unit tests cannot check against a shape they invented is whether
      // the shape is right — and this carries a `states` key the client has no
      // use for and must ignore rather than choke on (contract §7.8 assigns
      // that narrowing to the client; it is not built).
      adapter.script('GET /api/v1/sync/reference', {
        'items': [],
        'tombstones': [],
        'scoring_weights': [],
        'projects': [
          {
            'id': '019f8b79-3ac6-7e92-bb89-9fcc8b706aad',
            'name': 'EHA EBOLA',
            'status': 'active',
            'states': [
              {
                'id': '019f7dbe-d81b-7200-8a64-6a0b335bb70f',
                'code': 'NG001',
                'name': 'Abia',
              },
              {
                'id': '019f7dbe-d81c-76b1-aeaa-6c5bb0f2a3ce',
                'code': 'NG002',
                'name': 'Adamawa',
              },
            ],
          },
        ],
        'next_cursor': 'ref-live',
      });

      await service.pullReference();

      final row = await db.select(db.refProjects).getSingle();
      expect(row.id, '019f8b79-3ac6-7e92-bb89-9fcc8b706aad');
      expect(row.name, 'EHA EBOLA');
      expect(row.active, isTrue);
      expect(row.assigned, isTrue);
    });

    test('a project entry with only an id still lands, named by its id',
        () async {
      // `identity.services.assigned_projects` degrades to `[{"id": ...}]` when
      // the projects app has registered no resolver — the membership facts
      // survive where the display data cannot. A client that required `name`
      // would drop the assignment entirely and scope the worker out of their
      // own project.
      adapter.script('GET /api/v1/sync/reference', {
        'items': [],
        'projects': [
          {'id': 'p1'},
        ],
      });

      await service.pullReference();

      final row = await db.select(db.refProjects).getSingle();
      expect(row.id, 'p1');
      expect(row.name, 'p1');
      expect((await projects.scope()).ids, {'p1'});
    });

    test('an unassigned project loses its communities but keeps its own name',
        () async {
      // Pruning communities is safe *because* they are re-fetched in full on
      // every pullAll. Nothing else is pruned — see the DIP/tracker test below.
      await db.into(db.refProjects).insert(
          RefProjectsCompanion.insert(id: 'p1', name: 'Polio Kano'));
      await db.into(db.refProjects).insert(
          RefProjectsCompanion.insert(id: 'p2', name: 'Old WASH'));
      for (final (id, project) in [('c1', 'p1'), ('c2', 'p2')]) {
        await db.into(db.communities).insert(CommunitiesCompanion.insert(
              id: id,
              serverId: Value('srv-$id'),
              projectId: project,
              settlementName: 'Settlement $id',
              payloadJson: '{}',
              syncState: SubmissionState.synced.name,
              capturedAt: DateTime.utc(2026, 7, 1),
            ));
      }
      // A community this device captured and has not sent. Never pruned.
      await db.into(db.communities).insert(CommunitiesCompanion.insert(
            id: 'mine',
            projectId: 'p2',
            settlementName: 'Just mapped',
            payloadJson: '{}',
            syncState: SubmissionState.queued.name,
            capturedAt: DateTime.utc(2026, 7, 2),
          ));

      adapter.script('GET /api/v1/sync/reference', {
        'items': [],
        'projects': [
          {'id': 'p1', 'name': 'Polio Kano'},
        ],
      });
      await service.pullReference();

      final remaining =
          (await db.select(db.communities).get()).map((c) => c.id).toSet();
      expect(remaining, {'c1', 'mine'});
      // p2 is still in the mirror, unassigned, and still has a readable name.
      final p2 = await (db.select(db.refProjects)
            ..where((t) => t.id.equals('p2')))
          .getSingle();
      expect(p2.assigned, isFalse);
      expect(p2.name, 'Old WASH');
    });

    test('DIP days and tracker rows are NEVER pruned by an assignment change',
        () async {
      // The reason this is a hard rule rather than a preference: `inbox` is
      // deliberately absent from `refreshableStreams`, and the server sends
      // dip_schedule/tracker_rows as deltas keyed on `updated_at`. A row
      // deleted here is gone permanently — re-assign the worker tomorrow and
      // the plan's `updated_at` does not move, so it is never re-sent, and
      // `refetchReferenceData()` cannot reach it either.
      await db.into(db.refProjects).insert(
          RefProjectsCompanion.insert(id: 'p1', name: 'Polio Kano'));
      await db.into(db.dipDays).insert(DipDaysCompanion.insert(
            id: 'day-1',
            teamId: 'TEAM-1',
            dayDate: DateTime.utc(2026, 8, 20),
            settlement: 'Dawakin Kudu',
            projectId: const Value('p2'),
          ));
      await db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
            rowId: 'row-1',
            communityId: 'c-gone',
            rowVersion: 1,
            fieldsJson: '{}',
            updatedAt: DateTime.utc(2026, 8, 1),
            projectId: const Value('p2'),
          ));

      adapter.script('GET /api/v1/sync/reference', {
        'items': [],
        'projects': [
          {'id': 'p1', 'name': 'Polio Kano'},
        ],
      });
      await service.pullReference();

      expect(await db.select(db.dipDays).get(), hasLength(1));
      expect(await db.select(db.trackerRows).get(), hasLength(1));
    });

    test('queued work is never pruned, whatever the assignment says', () async {
      // The app's central promise. A server mirror can be rebuilt from the
      // server; a capture cannot be rebuilt from anywhere.
      await db.into(db.refProjects).insert(
          RefProjectsCompanion.insert(id: 'p1', name: 'Polio Kano'));
      await db.into(db.submissions).insert(SubmissionsCompanion.insert(
            id: 'queued-1',
            toolCode: 'mob04_community',
            formVersion: 1,
            payloadJson: '{}',
            state: SubmissionState.queued.name,
            capturedAt: DateTime.utc(2026, 8, 1),
            seq: 4,
            updatedAt: DateTime.utc(2026, 8, 1),
            projectId: const Value('p2'),
          ));
      await db.into(db.outboxEntries).insert(OutboxEntriesCompanion.insert(
            submissionId: 'queued-1',
            queuedAt: DateTime.utc(2026, 8, 1),
          ));

      adapter.script('GET /api/v1/sync/reference', {
        'items': [],
        'projects': [
          {'id': 'p1', 'name': 'Polio Kano'},
        ],
      });
      await service.pullReference();

      expect(await db.select(db.submissions).get(), hasLength(1));
      expect(await db.select(db.outboxEntries).get(), hasLength(1));
    });

    test('communities are fetched only for assigned projects', () async {
      await db.into(db.refProjects).insert(
          RefProjectsCompanion.insert(id: 'p1', name: 'Polio Kano'));
      await db.into(db.refProjects).insert(RefProjectsCompanion.insert(
            id: 'p2',
            name: 'Old WASH',
            assigned: const Value(false),
          ));
      adapter.scripts['GET /api/v1/projects/p1/communities'] = [
        adapter.list(const []),
      ];
      // p2 is not scripted; the adapter throws on an unscripted path, so a
      // request for it would fail this test rather than pass unnoticed.

      await service.pullCommunities();

      expect(
        adapter.seen.map((r) => r.path),
        isNot(contains('/api/v1/projects/p2/communities')),
      );
    });
  });

  test('communities: pulled per project into the mirror the pickers read',
      () async {
    // Communities are project-scoped captured data, so they are not in the
    // reference stream — without this pull every `entity: community` picker
    // is empty for a worker who joins an already-mapped project.
    await db.into(db.refProjects).insert(
        RefProjectsCompanion.insert(id: 'p1', name: 'Polio Outreach Kano'));
    await db.into(db.refProjects).insert(
        RefProjectsCompanion.insert(id: 'p2', name: 'Measles Katsina'));

    adapter.scripts['GET /api/v1/projects/p1/communities'] = [
      adapter.list([
        {
          'id': 'c1',
          'project': 'p1',
          'ward': 'ward-uuid',
          'settlement_name': 'Dawakin Kudu',
          'estimated_population': 4200,
          'accessibility_status': 'hard_to_reach',
          'created_at': '2026-07-20T10:00:00Z',
        },
      ]),
    ];
    // A project whose fetch fails must not strand the sync gate.
    adapter.scriptError('GET /api/v1/projects/p2/communities');

    await service.pullCommunities();

    final rows = await db.select(db.communities).get();
    expect(rows, hasLength(1));
    expect(rows.single.serverId, 'c1');
    expect(rows.single.settlementName, 'Dawakin Kudu');
    expect(rows.single.wardRef, 'ward-uuid');
    expect(rows.single.estimatedPopulation, 4200);
    expect(rows.single.syncState, 'synced');
  });

  test('a community the device mapped is updated, not duplicated, on pull',
      () async {
    await db.into(db.refProjects).insert(
        RefProjectsCompanion.insert(id: 'p1', name: 'Polio Outreach Kano'));
    final communities = CommunityRepository(db);
    await communities.materializeFromSubmission(
      submissionId: 'client-uuid-1',
      projectId: 'p1',
      payload: const {'settlement_name': 'Dawakin Kudu', 'ward': 'ward-uuid'},
      capturedAt: DateTime.utc(2026, 7, 25),
      syncState: 'queued',
    );

    // The server echoes it back under the id the device already owns
    // (server_id mapping lands with the sync engine in Phase 5).
    adapter.scripts['GET /api/v1/projects/p1/communities'] = [
      adapter.list([
        {
          'id': 'client-uuid-1',
          'project': 'p1',
          'ward': 'ward-uuid',
          'settlement_name': 'Dawakin Kudu',
          'created_at': '2026-07-25T10:00:00Z',
        },
      ]),
    ];

    await service.pullCommunities();

    final rows = await db.select(db.communities).get();
    expect(rows, hasLength(1));
    expect(rows.single.id, 'client-uuid-1');
    expect(rows.single.syncState, 'synced');
  });

  test('a failing step throws ApiException and keeps earlier cursors',
      () async {
    adapter.script(
        'GET /api/v1/sync/schemas', {'items': [], 'next_cursor': null});
    adapter.scriptError('GET /api/v1/sync/reference');

    await service.pullSchemas();
    await expectLater(service.pullReference(), throwsA(isA<ApiException>()));
  });

  test('reference tombstones drop deactivated rows the snapshot did not cover',
      () async {
    // The snapshot replace already omits inactive rows for any kind it
    // includes; a tombstone is the only signal for a kind that came back empty.
    await db.into(db.refWards).insert(RefWardsCompanion.insert(
          id: const Value('ward-gone'),
          code: 'W9',
          lgaCode: 'KN-DALA',
          name: 'Retired ward',
        ));
    adapter.script('GET /api/v1/sync/reference', {
      'items': <Map<String, dynamic>>[],
      'tombstones': [
        {'kind': 'ward', 'id': 'ward-gone'},
      ],
      'scoring_weights': <Map<String, dynamic>>[],
      'next_cursor': 'ref-c2',
    });

    await service.pullReference();

    expect(await db.select(db.refWards).get(), isEmpty);
  });

  test('a locally added settlement survives both the snapshot and tombstones',
      () async {
    // It has no server id, so it can never match a tombstone — the property
    // that keeps a field-added settlement alive until the server adopts it.
    await db.into(db.refSettlements).insert(RefSettlementsCompanion.insert(
          code: 'LOCAL-1',
          wardCode: 'W1',
          name: 'Sabon Gari (local)',
          isLocalAddition: const Value(true),
        ));
    adapter.script('GET /api/v1/sync/reference', {
      'items': <Map<String, dynamic>>[],
      'tombstones': [
        {'kind': 'settlement', 'id': 'anything'},
      ],
      'scoring_weights': <Map<String, dynamic>>[],
      'next_cursor': 'ref-c3',
    });

    await service.pullReference();

    final rows = await db.select(db.refSettlements).get();
    expect(rows.single.code, 'LOCAL-1');
  });

  group('settlements stream (contract §7.19)', () {
    Map<String, dynamic> settlement(String id, String code, String ward) => {
          'kind': 'settlement',
          'id': id,
          'code': code,
          'name_en': 'Settlement $code',
          'name_ha': null,
          'active': true,
          'ward': ward,
        };

    Future<void> seedWard() => db.into(db.refWards).insert(
        RefWardsCompanion.insert(
            id: const Value('w-uuid'),
            code: 'W1',
            lgaCode: 'L1',
            name: 'Ward One'));

    test('the reference pull asks for settlements on their own stream',
        () async {
      adapter.script('GET /api/v1/sync/reference', {
        'items': <Map<String, dynamic>>[],
        'tombstones': <Map<String, dynamic>>[],
        'scoring_weights': <Map<String, dynamic>>[],
        'next_cursor': 'ref-1',
      });

      await service.pullReference();

      expect(adapter.seen.single.queryParameters['settlements'], 'paged');
    });

    test('drains every page, resolving each ward id to the code the mirror '
        'is keyed by', () async {
      await seedWard();
      adapter.script('GET /api/v1/sync/settlements', {
        'items': [settlement('s1', 'MLOS-1', 'w-uuid')],
        'tombstones': <Map<String, dynamic>>[],
        'next_cursor': 'set-1',
        'complete': false,
        'reset': true,
      });
      adapter.script('GET /api/v1/sync/settlements', {
        'items': [settlement('s2', 'MLOS-2', 'w-uuid')],
        'tombstones': <Map<String, dynamic>>[],
        'next_cursor': 'set-2',
        'complete': true,
        'reset': false,
      });

      final report = await service.pullSettlements();

      final rows = await (db.select(db.refSettlements)
            ..orderBy([(t) => OrderingTerm(expression: t.code)]))
          .get();
      expect(rows.map((r) => r.code), ['MLOS-1', 'MLOS-2']);
      expect(rows.every((r) => r.wardCode == 'W1'), isTrue);
      expect(report.referenceItems, 2);
      expect(adapter.seen.first.queryParameters.containsKey('cursor'), isFalse);
      expect(adapter.seen.last.queryParameters['cursor'], 'set-1');
      expect(await service.cursorFor(PullStream.settlements), 'set-2');
    });

    test('a reset page replaces server rows and keeps field-added ones',
        () async {
      await seedWard();
      await db.into(db.refSettlements).insert(RefSettlementsCompanion.insert(
            id: const Value('old'),
            code: 'OUT-OF-SCOPE',
            wardCode: 'W9',
            name: 'Left over from the old scope',
          ));
      await db.into(db.refSettlements).insert(RefSettlementsCompanion.insert(
            code: 'LOCAL-1',
            wardCode: 'W1',
            name: 'Sabon Gari (local)',
            isLocalAddition: const Value(true),
          ));
      adapter.script('GET /api/v1/sync/settlements', {
        'items': [settlement('s1', 'MLOS-1', 'w-uuid')],
        'tombstones': <Map<String, dynamic>>[],
        'next_cursor': 'set-1',
        'complete': true,
        'reset': true,
      });

      await service.pullSettlements();

      final codes =
          (await db.select(db.refSettlements).get()).map((r) => r.code).toSet();
      expect(codes, {'MLOS-1', 'LOCAL-1'});
    });

    test('a delta page merges, and its tombstones drop rows by server id',
        () async {
      await seedWard();
      await db.into(db.refSettlements).insert(RefSettlementsCompanion.insert(
            id: const Value('s1'),
            code: 'MLOS-1',
            wardCode: 'W1',
            name: 'Kept',
          ));
      await db.into(db.refSettlements).insert(RefSettlementsCompanion.insert(
            id: const Value('s9'),
            code: 'MLOS-9',
            wardCode: 'W1',
            name: 'Retired',
          ));
      await db.into(db.syncCursors).insert(SyncCursorsCompanion.insert(
          stream: 'settlements', cursor: 'set-1', updatedAt: DateTime.now()));
      adapter.script('GET /api/v1/sync/settlements', {
        'items': [settlement('s2', 'MLOS-2', 'w-uuid')],
        'tombstones': [
          {'kind': 'settlement', 'id': 's9'},
        ],
        'next_cursor': 'set-2',
        'complete': true,
        'reset': false,
      });

      await service.pullSettlements();

      final codes =
          (await db.select(db.refSettlements).get()).map((r) => r.code).toSet();
      expect(codes, {'MLOS-1', 'MLOS-2'});
      expect(adapter.seen.single.queryParameters['cursor'], 'set-1');
    });

    test('a server without the stream (404) is not an error — it sent '
        'settlements inline', () async {
      adapter.scripts['GET /api/v1/sync/settlements'] = [
        ResponseBody.fromString(
          jsonEncode({
            'status': false,
            'message': 'Not found.',
            'data': null,
            'error_code': 'NOT_FOUND',
          }),
          404,
          headers: {
            'content-type': ['application/json']
          },
        ),
      ];

      final report = await service.pullSettlements();

      expect(report.referenceItems, 0);
      expect(await service.cursorFor(PullStream.settlements), isNull);
    });

    test('inline settlements from an older server still find their ward',
        () async {
      adapter.script('GET /api/v1/sync/reference', {
        'items': [
          {
            'kind': 'ward',
            'id': 'w-uuid',
            'code': 'W1',
            'name_en': 'Ward One',
            'lga': null,
          },
          settlement('s1', 'MLOS-1', 'w-uuid'),
        ],
        'tombstones': <Map<String, dynamic>>[],
        'scoring_weights': <Map<String, dynamic>>[],
        'next_cursor': 'ref-1',
      });

      await service.pullReference();

      final row = (await db.select(db.refSettlements).get()).single;
      expect(row.wardCode, 'W1');
    });
  });

  group('communities are paged (contract §7.19)', () {
    Map<String, dynamic> community(String id) => {
          'id': id,
          'project': 'p1',
          'ward': 'ward-uuid',
          'settlement_name': 'Community $id',
          'created_at': '2026-07-20T10:00:00Z',
        };

    setUp(() => db.into(db.refProjects).insert(RefProjectsCompanion.insert(
        id: 'p1', name: 'Polio Outreach Kano')));

    test('pages with limit/after until a short page', () async {
      const size = PullService.communityPageSize;
      adapter.scripts['GET /api/v1/projects/p1/communities'] = [
        adapter.list([for (var i = 0; i < size; i++) community('c$i')]),
        adapter.list([community('last')]),
      ];

      final report = await service.pullCommunities();

      expect(report.communities, size + 1);
      expect(await db.select(db.communities).get(), hasLength(size + 1));
      expect(adapter.seen.first.queryParameters['limit'], '$size');
      expect(adapter.seen.first.queryParameters.containsKey('after'), isFalse);
      expect(adapter.seen.last.queryParameters['after'], 'c${size - 1}');
    });

    test('an older server that ignores paging is read once, not looped',
        () async {
      const size = PullService.communityPageSize;
      final everything = [for (var i = 0; i < size; i++) community('c$i')];
      // It answers every request with the whole list, `after` or not.
      adapter.scripts['GET /api/v1/projects/p1/communities'] = [
        adapter.list(everything),
        adapter.list(everything),
        adapter.list(everything),
      ];

      final report = await service.pullCommunities();

      expect(report.communities, size);
      expect(
          adapter.seen
              .where((o) => o.path == '/api/v1/projects/p1/communities')
              .length,
          2);
    });
  });

  test('scoring weight-sets are cached for Phase 7 with their constants',
      () async {
    adapter.script('GET /api/v1/sync/reference', {
      'items': <Map<String, dynamic>>[],
      'tombstones': <Map<String, dynamic>>[],
      'scoring_weights': [
        {
          'version': 3,
          'weights': {'health': 5},
          'constants': {'max_per_sector': 20},
        },
      ],
      'next_cursor': 'ref-c4',
    });

    await service.pullReference();

    final row = await db.select(db.scoringWeights).getSingle();
    expect(row.version, 3);
    // The whole server object, because the MOB-09 parity contract is about
    // the weights AND the deficit constants.
    expect(row.weightsJson, contains('max_per_sector'));
  });

  test('an unchanged reference stream still advances its cursor', () async {
    adapter.script('GET /api/v1/sync/reference', {
      'items': <Map<String, dynamic>>[],
      'tombstones': <Map<String, dynamic>>[],
      'scoring_weights': <Map<String, dynamic>>[],
      'next_cursor': 'high-water-moved',
    });

    await service.pullReference();

    final cursor = await (db.select(db.syncCursors)
          ..where((t) => t.stream.equals('reference')))
        .getSingle();
    expect(cursor.cursor, 'high-water-moved');
  });

  // --------------------------------------------------------------- inbox ----

  Future<void> seedSubmission(String id, String state) =>
      db.into(db.submissions).insert(SubmissionsCompanion.insert(
            id: id,
            toolCode: 'mob04_community',
            formVersion: 1,
            payloadJson: '{}',
            state: state,
            capturedAt: DateTime.utc(2026, 7, 26),
            seq: 1,
            updatedAt: DateTime.utc(2026, 7, 26),
          ));

  test('an inbox rejection lands as needs-attention with the reviewer note',
      () async {
    await seedSubmission('c1', 'synced');
    adapter.script('GET /api/v1/sync/inbox', {
      'outcomes': [
        {
          'server_id': 'server-1',
          'client_uuid': 'c1',
          'tool_code': 'mob04_community',
          'state': 'rejected',
          'reason_code': 'incomplete',
          'reason': 'Please add the ward head’s phone number.',
          'reviewed_at': '2026-07-26T10:00:00Z',
          'updated_at': '2026-07-26T10:00:00Z',
          'id': 'server-1',
        }
      ],
      'wipe': false,
      'dip_schedule': <Map<String, dynamic>>[],
      'next_cursor': 'inbox-c1',
    });

    final report = await service.pullInbox();

    expect(report.outcomes, 1);
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, 'needsAttention');
    expect(row.serverId, 'server-1');
    expect(row.attentionReason, contains('phone number'));
    expect(row.attentionCode, 'incomplete');
  });

  test('redo_requested also asks the worker for something', () async {
    await seedSubmission('c1', 'underReview');
    adapter.script('GET /api/v1/sync/inbox', {
      'outcomes': [
        {
          'server_id': 's1',
          'client_uuid': 'c1',
          'state': 'redo_requested',
          'reason_code': 'recapture',
          'reason': 'Take the GPS position again.',
          'updated_at': '2026-07-26T10:00:00Z',
          'id': 's1',
        }
      ],
      'wipe': false,
      'next_cursor': 'inbox-c2',
    });

    await service.pullInbox();

    final row = await db.select(db.submissions).getSingle();
    expect(row.state, 'needsAttention');
  });

  test('a supersession is settled, not a request for a fix', () async {
    // Contract §7.6. This one used to fall through `fromServerState`'s
    // catch-all onto needsAttention, so a record the server had already
    // replaced came back to the worker under a red "Needs a fix" chip asking
    // them to repair something that was finished without them. The device's own
    // `_notSuperseded` predicate could not save it: that infers supersession
    // from a local `linkedTo` link, and a supersession decided server-side
    // leaves no such link on this handset.
    await seedSubmission('c1', 'underReview');
    adapter.script('GET /api/v1/sync/inbox', {
      'outcomes': [
        {
          'server_id': 's1',
          'client_uuid': 'c1',
          'state': 'superseded',
          'reason_code': '',
          'reason': '',
          'updated_at': '2026-07-26T10:00:00Z',
          'id': 's1',
        }
      ],
      'wipe': false,
      'next_cursor': 'inbox-superseded',
    });

    await service.pullInbox();

    final row = await db.select(db.submissions).getSingle();
    expect(row.state, 'superseded');
    expect(row.state, isNot('needsAttention'));
    // Nothing is being asked of the worker, so nothing is left to nag them.
    expect(row.attentionReason, isNull);
    expect(row.attentionCode, isNull);
  });

  test('an approval clears a previous rejection’s note', () async {
    // Otherwise My Work shows "needs a fix" text under an Approved chip.
    await seedSubmission('c1', 'needsAttention');
    await (db.update(db.submissions)..where((t) => t.id.equals('c1'))).write(
        const SubmissionsCompanion(
            attentionReason: Value('Old complaint'),
            attentionCode: Value('incomplete')));
    adapter.script('GET /api/v1/sync/inbox', {
      'outcomes': [
        {
          'server_id': 's1',
          'client_uuid': 'c1',
          'state': 'approved',
          'reason_code': '',
          'reason': '',
          'updated_at': '2026-07-26T11:00:00Z',
          'id': 's1',
        }
      ],
      'wipe': false,
      'next_cursor': 'inbox-c3',
    });

    await service.pullInbox();

    final row = await db.select(db.submissions).getSingle();
    expect(row.state, 'approved');
    expect(row.attentionReason, isNull);
    expect(row.attentionCode, isNull);
  });

  test('an outcome for a record this device does not have is ignored quietly',
      () async {
    // A re-provisioned handset under the same login sees other devices'
    // history; that is not an error.
    adapter.script('GET /api/v1/sync/inbox', {
      'outcomes': [
        {
          'server_id': 'other',
          'client_uuid': 'never-seen',
          'state': 'approved',
          'updated_at': '2026-07-26T11:00:00Z',
          'id': 'other',
        }
      ],
      'wipe': false,
      'next_cursor': 'inbox-c4',
    });

    final report = await service.pullInbox();

    expect(report.outcomes, 0);
    expect(await db.select(db.submissions).get(), isEmpty);
  });

  test('a wipe instruction is recorded durably, and nothing is deleted here',
      () async {
    await seedSubmission('c1', 'queued');
    adapter.script('GET /api/v1/sync/inbox', {
      'outcomes': <Map<String, dynamic>>[],
      'wipe': true,
      'next_cursor': 'inbox-c5',
    });

    final report = await service.pullInbox();

    expect(report.wipeRequested, isTrue);
    // Written inside the same transaction as the cursor: a kill before the
    // wipe runs must not lose the instruction (M-SYS-003).
    expect(await db.kvGet('sync_wipe_pending'), '1');
    // A pull must never delete the store it is writing to.
    expect(await db.select(db.submissions).get(), hasLength(1));
  });

  // ------------------------------------------------------------------------
  // dip_schedule (MOB-13) and tracker_rows (MON-01) — Phase 9. Both slots were
  // delivered by the server and dropped on the floor before this.
  // ------------------------------------------------------------------------

  Map<String, dynamic> planWith(List<Map<String, dynamic>> days,
          {String id = 'plan-1'}) =>
      {
        'id': id,
        'project': 'proj-1',
        'round_type': 'ipd',
        'year': 2026,
        'team_code': 'TEAM-04',
        'settlement_head': 'Alhaji Musa',
        'status': 'approved',
        'catchment_map_media_id': 'media-9',
        'days': days,
        'places': <Map<String, dynamic>>[],
        'kind': 'dip_schedule',
        'updated_at': '2026-08-01T09:00:00Z',
      };

  Map<String, dynamic> day(String id, String date, {String settlement = 'Kofar Gabas'}) => {
        'id': id,
        'day_date': date,
        'settlement_name': settlement,
        'transport': 'motorcycle',
        'distance_from_meeting_point': '3 km',
        'estimated_travel_time': '45 minutes',
        'start_point': 'Take-off: the big mango tree',
        'via_midpoint': 'Past the dispensary',
        'end_point': 'Ends at the market',
        'important_places': [
          {'type': 'school', 'details': 'Islamiyya, morning'}
        ],
        'team_meeting_point': 'Ward head’s compound',
        'households_planned': 120,
        'vaccine_doses_required': 300,
        'vials_given': 15,
        'safety_boxes': 2,
      };

  test('a DIP plan is flattened into one row per day, with both §7.5 fields',
      () async {
    adapter.script('GET /api/v1/sync/inbox', {
      'outcomes': <Map<String, dynamic>>[],
      'wipe': false,
      'dip_schedule': [
        planWith([day('day-1', '2026-08-03'), day('day-2', '2026-08-04', settlement: 'Unguwar Sarki')])
      ],
      'tracker_rows': <Map<String, dynamic>>[],
      'next_cursor': 'inbox-d1',
    });

    await service.pullInbox();

    final days = await db.select(db.dipDays).get()
      ..sort((a, b) => a.dayDate.compareTo(b.dayDate));
    expect(days, hasLength(2));
    expect(days.first.settlement, 'Kofar Gabas');
    expect(days.first.planId, 'plan-1');
    expect(days.first.teamId, 'TEAM-04');
    // Two fields, kept two fields — joining them would invent a format the
    // server does not specify (contract §7.5).
    expect(days.first.distanceFromMeetingPoint, '3 km');
    expect(days.first.estimatedTravelTime, '45 minutes');
    expect(days.last.settlement, 'Unguwar Sarki');

    final landmarks = jsonDecode(days.first.landmarksJson!) as Map<String, dynamic>;
    expect(landmarks['start_point'], contains('mango tree'));
    expect((landmarks['important_places'] as List).single['type'], 'school');
    final targets = jsonDecode(days.first.targetsJson!) as Map<String, dynamic>;
    expect(targets['households_planned'], 120);

    // The plan context rides along so a day can be read on its own, and the
    // map is a media id — never a URL, which would be dead in 15 minutes.
    final payload = jsonDecode(days.first.payloadJson!) as Map<String, dynamic>;
    expect((payload['plan'] as Map)['round_type'], 'ipd');
    expect((payload['plan'] as Map)['catchment_map_media_id'], 'media-9');
    expect(payload.containsKey('catchment_map_url'), isFalse);
  });

  test('a re-planned day list drops the days that went away — and only that plan’s',
      () async {
    adapter.script('GET /api/v1/sync/inbox', {
      'outcomes': <Map<String, dynamic>>[],
      'wipe': false,
      'dip_schedule': [
        planWith([day('day-1', '2026-08-03'), day('day-2', '2026-08-04')]),
        planWith([day('other-1', '2026-08-05')], id: 'plan-2'),
      ],
      'next_cursor': 'inbox-d2',
    });
    await service.pullInbox();
    expect(await db.select(db.dipDays).get(), hasLength(3));

    // The planner deletes day 2. The delta mentions plan-1 only.
    adapter.script('GET /api/v1/sync/inbox', {
      'outcomes': <Map<String, dynamic>>[],
      'wipe': false,
      'dip_schedule': [planWith([day('day-1', '2026-08-03')])],
      'next_cursor': 'inbox-d3',
    });
    await service.pullInbox();

    final ids = (await db.select(db.dipDays).get()).map((d) => d.id).toSet();
    // Gone from plan-1, but plan-2's day is untouched: a delta stream that
    // mentions one plan says nothing about any other.
    expect(ids, {'day-1', 'other-1'});
  });

  test('tracker rows mirror with the tracker id the delta payload needs',
      () async {
    adapter.script('GET /api/v1/sync/inbox', {
      'outcomes': <Map<String, dynamic>>[],
      'wipe': false,
      'tracker_rows': [
        {
          'kind': 'tracker_row',
          'tracker': 'tracker-1',
          'tool_code': 'mon01_row_update',
          'community': 'comm-1',
          'row_id': 'row-1',
          'row_version': 3,
          'row': {
            'row_id': 'row-1',
            'row_version': 3,
            'activity': 'Community dialogue',
            'status': 'planned',
            'responsible': 'Amina Bello',
          },
          'id': 'tracker-1',
          'updated_at': '2026-08-01T09:00:00Z',
        }
      ],
      'next_cursor': 'inbox-t1',
    });

    await service.pullInbox();

    final row = await db.select(db.trackerRows).getSingle();
    expect(row.rowId, 'row-1');
    expect(row.rowVersion, 3);
    expect(row.communityId, 'comm-1');
    // Without this the device cannot compose {tracker, row_id, row_version,
    // changes} at all, and no other table carries it.
    expect(row.trackerId, 'tracker-1');
    expect(jsonDecode(row.fieldsJson)['activity'], 'Community dialogue');
  });

  test('transition rows land as their own kind, from their own slot', () async {
    // Two slots, one table, and the *slot* decides the kind — not the `tracker_kind`
    // the server also sends. A row can then only ever be filed as the kind of the
    // key that carried it, which is what makes the shape safe for a handset that
    // reads only one of the two keys.
    adapter.script('GET /api/v1/sync/inbox', {
      'outcomes': <Map<String, dynamic>>[],
      'wipe': false,
      'tracker_rows': [
        {
          'tracker': 'itracker-1',
          'community': 'comm-1',
          'row_id': 'row-1',
          'row_version': 2,
          'row': {'row_id': 'row-1', 'row_version': 2, 'status': 'planned'},
          'id': 'itracker-1',
          'updated_at': '2026-08-01T09:00:00Z',
        }
      ],
      'transition_rows': [
        {
          'tracker': 'ttracker-1',
          'tracker_kind': 'transition',
          'tool_code': 'mon03_row_update',
          'community': 'comm-1',
          'row_id': 'trow-1',
          'row_version': 1,
          'row': {
            'row_id': 'trow-1',
            'row_version': 1,
            'activity': 'Hand over the register',
            'status': 'planned',
            'timeline': '2026-09',
          },
          'id': 'ttracker-1',
          'updated_at': '2026-08-02T09:00:00Z',
        }
      ],
      'next_cursor': 'inbox-t9',
    });

    await service.pullInbox();

    final rows = await db.select(db.trackerRows).get();
    expect(rows, hasLength(2));
    final byId = {for (final r in rows) r.rowId: r};
    expect(byId['row-1']!.trackerKind, 'implementation');
    expect(byId['trow-1']!.trackerKind, 'transition');
    expect(byId['trow-1']!.trackerId, 'ttracker-1');
    expect(jsonDecode(byId['trow-1']!.fieldsJson)['timeline'], '2026-09');
  });

  test('a pull never overwrites an unsent local edit to a tracker row', () async {
    await db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
          rowId: 'row-1',
          communityId: 'comm-1',
          rowVersion: 3,
          fieldsJson: jsonEncode({'row_id': 'row-1', 'row_version': 3, 'status': 'planned'}),
          updatedAt: DateTime(2026, 8, 1),
          trackerId: const Value('tracker-1'),
          pendingDeltaJson: Value(jsonEncode({'status': 'ongoing', 'comments': 'started'})),
          pendingSubmissionId: const Value('sub-1'),
        ));

    // Somebody edited the same row on the web in the meantime.
    adapter.script('GET /api/v1/sync/inbox', {
      'outcomes': <Map<String, dynamic>>[],
      'wipe': false,
      'tracker_rows': [
        {
          'tracker': 'tracker-1',
          'community': 'comm-1',
          'row_id': 'row-1',
          'row_version': 4,
          'row': {'row_id': 'row-1', 'row_version': 4, 'status': 'completed'},
          'id': 'tracker-1',
          'updated_at': '2026-08-02T09:00:00Z',
        }
      ],
      'next_cursor': 'inbox-t2',
    });

    await service.pullInbox();

    final row = await db.select(db.trackerRows).getSingle();
    // The server's row becomes the new base…
    expect(row.rowVersion, 4);
    expect(jsonDecode(row.fieldsJson)['status'], 'completed');
    // …but the worker's unsent typing is still theirs. Discarding it here is
    // the silent loss M-MON01-030 forbids; the push will come back
    // STALE_ROW_VERSION and the worker re-applies on the new base.
    expect(row.pendingDeltaJson, isNotNull);
    expect(jsonDecode(row.pendingDeltaJson!)['comments'], 'started');
    expect(row.pendingSubmissionId, 'sub-1');
  });

  test('a day with no id or no date is skipped rather than guessed at', () async {
    adapter.script('GET /api/v1/sync/inbox', {
      'outcomes': <Map<String, dynamic>>[],
      'wipe': false,
      'dip_schedule': [
        planWith([
          day('day-1', '2026-08-03'),
          {'day_date': '2026-08-04', 'settlement_name': 'No id'},
          {'id': 'day-3', 'settlement_name': 'No date'},
        ])
      ],
      'next_cursor': 'inbox-d4',
    });

    await service.pullInbox();

    // A day with no id cannot be referenced by a tally; a day with no date
    // cannot be placed in a schedule.
    expect((await db.select(db.dipDays).get()).map((d) => d.id), ['day-1']);
  });

  // ------------------------------------------------- forgetting the cursors --

  /// The manual "get forms and lists again" path (M-DATA-002): a server whose
  /// data changed in a way the delta cursor cannot see — rows corrected in
  /// place, a backend cursor reset, a mirror left partial. Ordinary edits need
  /// none of this; they arrive on the next run.
  group('forgetRefreshableCursors', () {
    Future<void> seedCursor(String stream, String cursor) =>
        db.into(db.syncCursors).insertOnConflictUpdate(SyncCursorsCompanion(
              stream: Value(stream),
              cursor: Value(cursor),
              updatedAt: Value(DateTime.now()),
            ));

    test('every stream is forgotten, the inbox included', () async {
      // The inbox was excluded here, on the grounds that re-reading it from a
      // null cursor "invites the server to re-send a wipe this device already
      // carried out". That reasoning does not hold: `wipe` is
      // `bool(device.wipe_requested)`, a live flag on the Device row that the
      // server sends on *every* inbox pull whatever the cursor says, and never
      // clears. The cursor was never what protected a wiped handset — the test
      // below is the honest version of the claim this one used to make.
      //
      // The exclusion had a cost: the MON-01 activity list and the DIP schedule
      // both ride the inbox, so "Get forms and lists again" could not refresh
      // the two mirrors a worker is most likely to press it for.
      await seedCursor('schemas', 'sch-9');
      await seedCursor('reference', 'ref-9');
      await seedCursor('inbox', 'inbox-9');

      await service.forgetRefreshableCursors();

      expect(await service.cursorFor(PullStream.schemas), isNull);
      expect(await service.cursorFor(PullStream.reference), isNull);
      expect(await service.cursorFor(PullStream.inbox), isNull);
    });

    /// One tracker-row page, cursored so the next call can be scripted after it.
    void scriptInboxPage(String rowId, String? next) =>
        adapter.script('GET /api/v1/sync/inbox', {
          'outcomes': const [],
          'dip_schedule': const [],
          'tracker_rows': [
            {
              'kind': 'tracker_row',
              'tracker': 'tracker-1',
              'community': 'comm-1',
              'row_id': rowId,
              'row_version': 1,
              'row': {'row_id': rowId, 'row_version': 1, 'activity': rowId},
            },
          ],
          'wipe': false,
          'next_cursor': next,
        });

    test('draining follows the cursor across pages until the stream goes quiet',
        () async {
      // What "get everything again" has to mean. The server caps a page at 100
      // trackers, so a worker who forgets the cursor and receives one page has
      // been told the wrong thing about what just happened.
      scriptInboxPage('row-1', 'inbox-2');
      scriptInboxPage('row-2', 'inbox-3');
      adapter.script('GET /api/v1/sync/inbox', {
        'outcomes': const [],
        'dip_schedule': const [],
        'tracker_rows': const [],
        'wipe': false,
        'next_cursor': 'inbox-3',
      });

      await service.pullInbox(drain: true);

      expect((await db.select(db.trackerRows).get()).map((r) => r.rowId),
          containsAll(['row-1', 'row-2']));
    });

    test('a page carrying only transition rows is not a quiet stream', () async {
      // The terminator is "an empty page", and the definition of empty had to grow
      // with the new slot. A page of nothing but MON-03 rows would otherwise read as
      // quiet, so Refresh would stop there and leave the rest of the transition rows
      // on the server — with nothing on the handset saying anything was missed.
      adapter.script('GET /api/v1/sync/inbox', {
        'outcomes': const [],
        'dip_schedule': const [],
        'tracker_rows': const [],
        'transition_rows': [
          {
            'tracker': 'ttracker-1',
            'community': 'comm-1',
            'row_id': 'trow-1',
            'row_version': 1,
            'row': {'row_id': 'trow-1', 'row_version': 1, 'activity': 'Hand over'},
          },
        ],
        'wipe': false,
        'next_cursor': 'inbox-2',
      });
      scriptInboxPage('row-2', 'inbox-3');
      adapter.script('GET /api/v1/sync/inbox', {
        'outcomes': const [],
        'dip_schedule': const [],
        'tracker_rows': const [],
        'wipe': false,
        'next_cursor': 'inbox-3',
      });

      await service.pullInbox(drain: true);

      // The second page was fetched, which is the assertion: an `empty` that ignored
      // the new slot would have stopped after the first.
      expect((await db.select(db.trackerRows).get()).map((r) => r.rowId),
          containsAll(['trow-1', 'row-2']));
    });

    test('an ordinary run still takes one page, and pays for no extra request',
        () async {
      // Draining is not the default: the only honest terminator is an empty
      // page, so every ordinary sync would spend a round trip being told what it
      // already believed. On a 2G handset that is not free.
      scriptInboxPage('row-1', 'inbox-2');

      await service.pullInbox();

      expect(
          adapter.seen.where((o) => o.path == '/api/v1/sync/inbox'), hasLength(1));
      expect((await db.select(db.trackerRows).get()).map((r) => r.rowId),
          ['row-1']);
    });

    test('a wipe still lands on a device whose inbox cursor was forgotten',
        () async {
      // What actually protects the handset, asserted where the old test only
      // asserted a cursor. The flag is not cursored, so forgetting the cursor
      // can neither cause a wipe nor prevent one.
      await seedCursor('inbox', 'inbox-9');
      await service.forgetRefreshableCursors();
      adapter.script('GET /api/v1/sync/inbox', {
        'outcomes': const [],
        'dip_schedule': const [],
        'tracker_rows': const [],
        'wipe': true,
        'next_cursor': 'inbox-10',
      });

      final report = await service.pullInbox();

      expect(report.wipeRequested, isTrue);
      expect(await db.kvGet(SyncKeys.wipePending), '1');
    });

    test('the next pull asks with no cursor, so the server re-sends everything',
        () async {
      await seedCursor('reference', 'ref-9');
      await service.forgetRefreshableCursors();

      adapter.script('GET /api/v1/sync/reference', {
        'items': <Map<String, dynamic>>[],
        'tombstones': <Map<String, dynamic>>[],
        'next_cursor': 'ref-10',
      });
      await service.pullReference();

      expect(adapter.seen.single.queryParameters.containsKey('cursor'), isFalse,
          reason: 'a cursor left on the request would fetch the same empty '
              'delta the worker pressed the button to escape');
    });

    test('the row is deleted, not blanked — freshness must not claim a time',
        () async {
      // `SyncDetailsSheet` reads `updatedAt` off the cursor row to say when the
      // data last changed hands. A row kept with a null cursor would keep its
      // old timestamp and report reference data as fresh from before the reset.
      await seedCursor('schemas', 'sch-9');

      await service.forgetRefreshableCursors();

      final rows = await (db.select(db.syncCursors)
            ..where((t) => t.stream.equals('schemas')))
          .get();
      expect(rows, isEmpty);
    });
  });
}
