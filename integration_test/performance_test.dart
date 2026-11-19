import 'package:drift/drift.dart' show InsertMode;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/features/auth/data/auth_repository.dart';

/// M-NFR-002's frame budget, measured (BUILD_PLAN 12.2).
///
///     flutter test integration_test/performance_test.dart --profile -d <device>
///
/// **`--profile` is not optional.** A debug build runs Dart from an interpreter
/// with no AOT and every assert live; this project has already measured debug
/// cold start at 2–4× release (8.1 s against 2.2 s on the API-35 AVD, Phase 3B
/// gotcha 9). A frame budget judged on a debug build is a number about a build
/// nobody installs. The test refuses to run in debug rather than print a
/// misleading figure.
///
/// **What "60 fps at 1 000 communities" actually asks.** The requirement names a
/// 2 GB reference device, which in this project's fleet is the
/// `commr_api30_lowram` AVD (2048 MB) — *not* the physical Infinix X6837, which
/// has 7.8 GB and is therefore the comfortable case rather than the specified
/// one. Run it on both: the AVD is the requirement, the handset is reality.
///
/// **What it measures.** Real `FrameTiming`s from the engine, collected through
/// `SchedulerBinding.addTimingsCallback` while the list is flung the way a thumb
/// flings it. Both halves of a frame are reported, because they fail
/// differently: `buildDuration` is Dart doing too much per row, and
/// `rasterDuration` is the GPU drawing too much — a list that is cheap to build
/// and expensive to raster looks fine in a widget test and janks on a handset.
///
/// A widget test cannot do any of this. `pumpAndSettle` advances a fake clock, so
/// every frame is free and the numbers are all zero.
///
/// ## An emulator's raster timings are not about this app
///
/// Measured three ways on 2026-08-03/04, same build, same thousand rows:
///
/// | target | RAM | build p90 | raster p50 | raster p90 | over budget |
/// |---|---|---|---|---|---|
/// | Infinix X6837, physical, Android 13 | 7.8 GB | 2.9 ms | 2.2 ms | 3.4 ms | **0 / 250** |
/// | `commr_api30_lowram` AVD | 2.0 GB | 3.0 ms | 29.5 ms | 41.6 ms | 141 / 206 |
/// | `commr_api35` AVD | 2.5 GB | 6.0 ms | 10.9 ms | 20.5 ms | 63 / 249 |
///
/// **`build` is inside budget on all three, and near-identical on the handset and
/// the 2 GB AVD (2.9 ms against 3.0 ms).** That is the half this app controls: if
/// there were a per-row Dart cost, low RAM is where it would show, and there is
/// not one.
///
/// `raster` is where they diverge, and RAM is demonstrably not the variable — the
/// two AVDs sit 2× apart on raster with 0.5 GB between them, while the physical
/// device doing identical Dart work is 12× faster than either. An Android
/// emulator rasters through a host-GL translation pipe (this project has already
/// had a run stall inside it: a raster thread blocked in `qemu_pipe_read` in the
/// GLES encoder, Phase 7). So an AVD's raster figure describes the developer's Mac
/// and the emulator's API level, not the handset a worker holds.
///
/// Hence `--dart-define=PERF_EMULATED_GPU=true`, which downgrades the raster
/// assertion to a report. **Strict is the default** — a gate you have to remember
/// to switch on is off. An emulator run has to declare itself.
///
/// **What is therefore NOT verified, said plainly:** M-NFR-002 names a *2 GB
/// reference device*, and this project has no physical 2 GB handset. The 2 GB
/// evidence is an emulator's, so the requirement's raster half is confirmed on
/// 7.8 GB hardware and inferred — not measured — at 2 GB. Buying one cheap
/// handset closes that gap and nothing else does.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  /// 60 fps is one frame every 16.67 ms. Both phases have to fit inside it, and
  /// they run on different threads — so the budget applies to each, not to the
  /// sum.
  const budget = Duration(microseconds: 16667);

  /// How many communities the requirement names.
  const communityCount = 1000;

  /// Set on an emulator run, where the raster figure is about the host's GL
  /// translation rather than about this app. Off by default on purpose.
  const emulatedGpu = bool.fromEnvironment('PERF_EMULATED_GPU');

  setUpAll(() {
    // A release/profile build has asserts compiled out, so this cannot be an
    // `assert`. It has to be a real check that stops the run.
    if (kDebugMode) {
      throw StateError(
        'Run this with --profile. A frame budget measured on a debug build is a '
        'number about a build nobody installs (BUILD_PLAN 12.2).',
      );
    }
  });

  testWidgets('a thousand communities scroll inside the frame budget',
      (tester) async {
    // Provisioned enough to land on the shell rather than the first-run flow.
    // The instance URL is the half that is easy to forget and lands you on the
    // server-setup screen instead, where the list under test does not exist.
    // It is never contacted — nothing here syncs.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('instance_url', 'https://perf.invalid');

    await configureDependencies();
    final db = getIt<AppDatabase>();
    await db.kvPut(AuthRepository.initialSyncDoneKey, '1');

    // One project and a thousand communities in it. Batched: a thousand
    // individual inserts through SQLCipher is slow enough to look like the
    // thing being measured.
    await db.into(db.refProjects).insert(
          RefProjectsCompanion.insert(id: 'perf-project', name: 'Performance'),
          mode: InsertMode.insertOrReplace,
        );
    await db.batch((batch) {
      for (var i = 0; i < communityCount; i++) {
        batch.insert(
          db.communities,
          CommunitiesCompanion.insert(
            id: 'perf-$i',
            projectId: 'perf-project',
            // Names of realistic length and variety: a card whose text always
            // fits on one line is not the card the fleet renders.
            settlementName: 'Unguwar ${_names[i % _names.length]} $i',
            payloadJson: '{}',
            syncState: i.isEven
                ? SubmissionState.synced.name
                : SubmissionState.queued.name,
            capturedAt: DateTime.utc(2026, 3, 1 + (i % 28)),
          ),
          mode: InsertMode.insertOrReplace,
        );
      }
    });

    final rows = await db.select(db.communities).get();
    expect(
      rows.length,
      greaterThanOrEqualTo(communityCount),
      reason: 'The seed did not land, so anything measured below is about an '
          'empty list — which would pass the budget effortlessly and mean '
          'nothing.',
    );

    await tester.pumpWidget(const SmartCommrApp());
    await tester.pumpAndSettle();

    // The *outlined* icon: `holiday_village_rounded` is only the destination's
    // `selectedIcon`, so it does not exist until after the tap. Addressed by icon
    // rather than by label so the run does not depend on which language the
    // handset was left in — a lesson from the Hausa scenarios, where a tab is
    // labelled in the language you are trying to leave.
    await tester.tap(find.byIcon(Icons.holiday_village_outlined));
    await tester.pumpAndSettle();

    // The list is on screen and actually holding the seeded rows. Asserted
    // before measuring, because a spinner also scrolls smoothly, and because a
    // wrong tap lands somewhere that has a ListView of its own.
    expect(find.byType(ListView), findsWidgets);
    expect(
      find.textContaining('Unguwar '),
      findsWidgets,
      reason: 'The communities list is not showing the seeded rows, so whatever '
          'is being flung below is not the list under test.',
    );

    final timings = <FrameTiming>[];
    void collect(List<FrameTiming> batch) => timings.addAll(batch);
    binding.addTimingsCallback(collect);
    addTearDown(() => binding.removeTimingsCallback(collect));

    // Eight flings down and back, settling between them — long enough for the
    // list to build and discard several screens' worth of cards, which is where
    // a per-row cost shows up.
    final list = find.byType(ListView).first;
    for (var i = 0; i < 8; i++) {
      await tester.fling(list, Offset(0, i.isEven ? -600 : 600), 3000);
      await tester.pumpAndSettle();
    }

    // The engine reports timings asynchronously; without this the last flings
    // are missing from the sample.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(
      timings.length,
      greaterThan(30),
      reason: 'Too few frames were recorded to say anything about jank '
          '(${timings.length}). Either the flings did not move the list or the '
          'timings callback was not receiving.',
    );

    final builds = timings.map((t) => t.buildDuration).toList()..sort();
    final rasters = timings.map((t) => t.rasterDuration).toList()..sort();

    Duration percentile(List<Duration> sorted, double p) =>
        sorted[((sorted.length - 1) * p).round()];

    String us(Duration d) => '${(d.inMicroseconds / 1000).toStringAsFixed(1)} ms';

    final report = StringBuffer()
      ..writeln('frames: ${timings.length}, communities: $communityCount')
      ..writeln('build   p50 ${us(percentile(builds, 0.50))}  '
          'p90 ${us(percentile(builds, 0.90))}  '
          'p99 ${us(percentile(builds, 0.99))}  '
          'worst ${us(builds.last)}')
      ..writeln('raster  p50 ${us(percentile(rasters, 0.50))}  '
          'p90 ${us(percentile(rasters, 0.90))}  '
          'p99 ${us(percentile(rasters, 0.99))}  '
          'worst ${us(rasters.last)}');

    final janky = timings
        .where((t) => t.buildDuration > budget || t.rasterDuration > budget)
        .length;
    report.writeln('over 16.67 ms: $janky of ${timings.length} '
        '(${(100 * janky / timings.length).toStringAsFixed(1)}%)');

    // Printed unconditionally: the figures are the deliverable of task 12.2,
    // and a release decision needs the numbers whether or not they passed.
    // ignore: avoid_print
    print('\n=== M-NFR-002 frame budget ===\n$report');
    binding.reportData = <String, dynamic>{
      'frames': timings.length,
      'communities': communityCount,
      'build_p90_us': percentile(builds, 0.90).inMicroseconds,
      'raster_p90_us': percentile(rasters, 0.90).inMicroseconds,
      'janky_frames': janky,
    };

    // **The 90th percentile, not the worst frame.** A fling's first frame
    // carries the cost of building a screenful of cards that were not there a
    // moment ago, and one long frame at the start of a gesture is not what "60
    // fps" is asking about — sustained smoothness is. Pinning the maximum would
    // make this a flake generator, which is how a performance gate ends up
    // deleted rather than fixed.
    expect(
      percentile(builds, 0.90),
      lessThan(budget),
      reason: 'Building a frame costs more than 16.67 ms at the 90th '
          'percentile, so scrolling a thousand communities drops frames on the '
          'reference device (M-NFR-002).\n\n$report',
    );
    if (emulatedGpu) {
      // Reported, never asserted. See the table in the class doc: two AVDs with
      // 0.5 GB between them sit 2× apart on raster, so the number is about the
      // host's GL translation and asserting on it would be gating this app's
      // release on the developer's Mac.
      // ignore: avoid_print
      print('raster budget NOT asserted (PERF_EMULATED_GPU=true). '
          'p90 ${us(percentile(rasters, 0.90))} — an emulator rasters through a '
          'host-GL pipe, so this figure is not about the app.');
    } else {
      expect(
        percentile(rasters, 0.90),
        lessThan(budget),
        reason: 'Rastering a frame costs more than 16.67 ms at the 90th '
            'percentile — the GPU, not Dart, is the limit here (M-NFR-002). If '
            'this is an emulator, pass --dart-define=PERF_EMULATED_GPU=true and '
            'read the table in this file before believing the number.'
            '\n\n$report',
      );
    }
  });
}

/// Ward and settlement names of the kind the fleet actually holds, so card
/// layout is measured against realistic text lengths rather than 'Community 1'.
const _names = [
  'Sarki',
  'Dawakin Kudu',
  'Gwale',
  'Tarauni',
  'Kumbotso',
  'Ungogo',
  'Rijiyar Zaki',
  'Sabon Gari',
  'Yalwa Zaza',
  'Bompai',
];
