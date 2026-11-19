import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/network/api_client.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/security/token_store.dart';
import 'package:smart_commr/core/sync/pull_service.dart';
import 'package:smart_commr/features/auth/data/initial_sync_service.dart';
import 'package:smart_commr/features/auth/presentation/session_cubit.dart';
import 'package:smart_commr/features/auth/presentation/sync_gate_screen.dart';
import 'package:smart_commr/features/communities/data/community_repository.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

/// The first-run sync gate (FR-M-001 alt flows).
///
/// **Why this file exists.** Found on hardware 2026-07-28, provisioning a
/// handset to test Phase 6: the gate screen drove the streams from its own
/// copy of the sequence, and that copy had three of the four. Communities was
/// never pulled on a first run, so a freshly provisioned worker reached the
/// capture grid with an empty community mirror and a blank community picker
/// in all seven tools that ask for one — until the app happened to be
/// relaunched, when a background `pullAll()` quietly fixed it. Nothing was
/// broken enough to notice, which is what made it survive.
///
/// The bug was a second copy of a list. The fix is that the screen renders
/// from `InitialSyncService.steps`, and the guard is the first test below:
/// every stage the enum declares must have a step, so adding a stream and
/// forgetting to run it stops compiling or stops passing.
class _FakeAdapter implements HttpClientAdapter {
  final List<String> seen = [];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    seen.add(options.path);
    // Streams answer empty; the project list answers with one project,
    // because the communities pull is per assigned project and `pullProjects`
    // replaces the table wholesale — a project seeded into the DB beforehand
    // is deleted before communities is ever reached.
    final Object data = options.path.endsWith('/communities')
        ? <dynamic>[]
        : options.path.endsWith('/projects/')
            ? [
                {'id': 'project-1', 'name': 'Kano Outreach', 'status': 'active'}
              ]
            : <String, dynamic>{'items': <dynamic>[], 'next_cursor': null};
    return ResponseBody.fromString(
      jsonEncode({'status': true, 'message': '', 'data': data}),
      200,
      headers: {
        'content-type': ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late AppDatabase db;
  late _FakeAdapter adapter;
  late InitialSyncService service;

  setUp(() {
    db = AppDatabase.forTesting();
    adapter = _FakeAdapter();
    final client = ApiClient(TokenStore(InMemorySecretStore()),
        baseUrl: 'https://test.local');
    client.dio.httpClientAdapter = adapter;
    service = InitialSyncService(
      PullService(client, db, CommunityRepository(db), DiagLog(db)),
    );
  });

  tearDown(() => db.close());

  test('every declared stage has a step to run', () {
    // The guard against the original bug: a stage that exists but nothing
    // runs is exactly what shipped. The screen's label switch is exhaustive
    // over the same enum, so a new stage also cannot render unlabelled.
    expect(
      service.steps.map((s) => s.stage).toSet(),
      InitialSyncStage.values.toSet(),
    );
  });

  test('communities are part of the first run, not of the second', () async {
    // The specific regression, stated as the thing a worker cares about: a
    // handset that has *only* been through the gate can already offer the
    // communities someone else mapped.
    await service.run();

    expect(
      adapter.seen.where((p) => p.endsWith('/communities')),
      isNotEmpty,
      reason: 'the first run never asked for project communities — every '
          'community picker will be empty until a later sync',
    );
  });

  test('the org profile is NOT part of the first run, and that is deliberate',
      () async {
    // The mirror image of the test above, and it exists because the absence
    // started as an oversight (11.5 added `pullOrgProfile` to `pullAll()` and not
    // to the gate, so a freshly provisioned handset read "Not received yet").
    // Kept out on the merits: no capture depends on the organisation's letterhead,
    // the screen says the details arrive on the next sync, and first run is the
    // worst possible place to add a round trip that can fail.
    //
    // Asserting the absence turns that from a thing nobody thought about into a
    // decision — and stops the next person "completing" the list.
    await service.run();

    expect(
      adapter.seen.where((p) => p.contains('/organization/')),
      isEmpty,
      reason: 'the first-run gate now fetches the organisation profile. If that '
          'is intended, delete this test and say why in InitialSyncService — but '
          'note it makes reaching Home depend on a request no capture needs.',
    );
  });

  testWidgets('the gate shows a row per stream and ticks them all off',
      (tester) async {
    await tester.pumpWidget(
      BlocProvider<SessionCubit>(
        create: (_) => _SilentSessionCubit(),
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SyncGateScreen(service: service),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // One row per step, communities included — the screen holds no list of
    // its own to drift.
    expect(find.text('Form templates'), findsOneWidget);
    expect(find.text('Places and option lists'), findsOneWidget);
    expect(find.text('Your projects'), findsOneWidget);
    expect(find.text('Communities already mapped'), findsOneWidget);

    // …and all four actually ran.
    expect(
      adapter.seen.where((p) => p.endsWith('/communities')),
      isNotEmpty,
    );
  });
}

/// A session cubit that accepts `markInitialSyncDone` without a real auth
/// repository behind it — the gate only calls that one method.
class _SilentSessionCubit extends Cubit<SessionState>
    implements SessionCubit {
  _SilentSessionCubit() : super(const SessionState());

  var markedDone = false;

  @override
  Future<void> markInitialSyncDone() async => markedDone = true;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}
