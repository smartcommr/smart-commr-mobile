import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/db/tables.dart';

import '../helpers/boot.dart';

/// The accessibility audit (BUILD_PLAN 12.4, M-SYS-041).
///
/// Three of the four things that task asks for are machine-checkable, and
/// Flutter ships the checks: a touch-target sweep, a TalkBack-label sweep and a
/// text-contrast sweep. This walks the real app over the real routes and runs
/// all three on every screen.
///
/// **Why it evaluates rather than expects.** `expectLater(tester,
/// meetsGuideline(...))` stops at the first screen that fails, which turns an
/// audit into a single bug report and hides how much there is. These guidelines
/// expose `evaluate()`, so the walk collects every finding and fails once with
/// the whole list. An audit's output is a census.
///
/// **What this cannot see, stated so nobody reads a green as more than it is:**
///
/// * **Real font metrics.** Widget tests measure text with a test font, so this
///   catches the class of contrast and clipping problem that survives a font
///   swap and not the marginal one (the same limit `hausa_layout_test.dart`
///   carries, and Phase 3B's gotcha 4).
/// * **Whether a label makes sense.** `labeledTapTargetGuideline` asks whether a
///   tappable node has *a* label. Whether "Aika" is what a screen reader should
///   say at that moment is a human question, and for Hausa it is the same
///   first-language question that 12.3 is blocked on.
/// * **TalkBack itself.** These are semantics-tree assertions. Android's screen
///   reader has its own focus order and its own idea of what a merged node
///   announces, and the only way to know is to switch it on — which is why the
///   on-device leg of 12.4 exists beside this file.
///
/// **All three guidelines were proved able to fail before this file was
/// believed** (Phase 12.4), because a sweep that cannot fail is worth nothing
/// and this one passes on the app as it ships:
///
/// * *touch target* needed no mutation — it found the real thing, two 40 dp
///   chips on the capture grid (`AppSpacing.touchMin` is 56).
/// * *TalkBack label* fires on an `IconButton` with no tooltip. Note what did
///   **not** fire: stripping `Semantics.label` off the project chip changed
///   nothing, because the `Text` inside still supplies one to the merged node.
///   The guideline asks whether a node has *a* label, not whether it has the
///   right one — so a wrong label is a human finding, and only a bare icon is a
///   machine one.
/// * *text contrast* fires at 1.16:1 when `inkMuted` is dropped to near-white,
///   against thresholds of 4.5:1 for body text and 3.0:1 at 18 px and above.
///
/// **The merged-semantics history is why the label sweep is the valuable one.**
/// A merged node has cost this project three runs (Phase 6's contract groups,
/// Phase 7's ranking rows, Phase 8's chip strip) and the Phase 8 case *was* a
/// real TalkBack defect, not merely a harness one: with one chip left, the
/// strip's heading and the chip became a single node, so a tap in its upper half
/// hit the heading and the last cause silently could not be taken. A screen
/// reader would have read heading and chip as one utterance. That is exactly the
/// shape a label sweep sees.
const _phone = Size(360, 640);

/// Every finding from one guideline on one screen.
typedef Finding = ({String screen, String guideline, String reason});

/// Answers the two platform channels this walk reaches, so the sweep can get as
/// far as the Settings tab.
///
/// Neither has a test implementation and both are consulted during startup or
/// first build: `SecretStore` is registered as `KeystoreSecretStore` in DI with
/// no seam to replace it, so `AppLockCubit.init` asks the keystore whether a PIN
/// exists, and Settings' biometric tile asks `local_auth` whether the handset
/// has a fingerprint reader. An unanswered channel throws
/// `MissingPluginException` into the zone, which fails the test with a plugin
/// message rather than an accessibility finding.
///
/// Answered as **an unarmed device with no biometric hardware** — no PIN set, so
/// the app opens on the capture grid rather than the lock screen, which is the
/// state that puts the most screens in reach.
void _answerPlatformChannels() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final (channel, answer) in <(String, Object?)>[
    ('plugins.it_nomads.com/flutter_secure_storage', null),
    ('plugins.flutter.io/local_auth', false),
  ]) {
    messenger.setMockMethodCallHandler(
      MethodChannel(channel),
      (call) async => answer,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(
          MethodChannel(channel),
          null,
        ));
  }
}

Future<void> _boot(WidgetTester tester) async {
  tester.view.physicalSize = _phone;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  _answerPlatformChannels();
  await configureReadyDevice();
  final db = getIt<AppDatabase>();

  for (final code in [
    'mob05_stakeholder',
    'mob07_resource',
    'mob09_needs',
    'mob10_prioritization',
    'mob11_problem_tree',
    'mob12_problem_analysis',
    'mob02_screening',
    // Phase 19: the two field reports whose controls are new — REP-01's week
    // picker and REP-05's plan-row card.
    'rep01_weekly',
    'rep05_activity',
  ]) {
    await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
          code: code,
          version: 1,
          schemaJson: File(
            'test/golden/rendering/documents/$code.v1.json',
          ).readAsStringSync(),
          receivedAt: DateTime.now(),
        ));
  }
  await db.into(db.refProjects).insert(RefProjectsCompanion.insert(
        id: 'project-1',
        name: 'Polio Outreach Kano',
      ));
  await db.into(db.communities).insert(CommunitiesCompanion.insert(
        id: 'community-1',
        serverId: const Value('community-1'),
        projectId: 'project-1',
        settlementName: 'Dawakin Kudu',
        payloadJson: '{}',
        syncState: SubmissionState.queued.name,
        capturedAt: DateTime.utc(2026, 3, 15),
      ));
  // A DIP day and a tracker row with an unsent change, so My Schedule and My
  // Activities lay out their status chips rather than their empty states — the
  // chips are small, coloured and tappable, which is all three guidelines at
  // once.
  await db.into(db.dipDays).insert(DipDaysCompanion.insert(
        id: 'day-1',
        teamId: 'TEAM-04',
        dayDate: DateTime.utc(2026, 3, 20),
        settlement: 'Unguwar Sarki',
        transport: const Value('motorcycle'),
        meetingPoint: const Value('Gidan mai unguwa'),
        planId: const Value('plan-1'),
        payloadJson: Value(jsonEncode({
          'high_risk': true,
          'plan': {'round_type': 'ipd', 'year': 2026},
        })),
      ));
  await db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
        rowId: 'row-1',
        communityId: 'community-1',
        rowVersion: 3,
        fieldsJson: jsonEncode({
          'row_id': 'row-1',
          'row_version': 3,
          'activity': 'Community leader engagement',
          'status': 'planned',
          'responsible': 'Amina Bello',
        }),
        updatedAt: DateTime.utc(2026, 3, 18),
        trackerId: const Value('tracker-1'),
        pendingDeltaJson: Value(jsonEncode({'status': 'ongoing'})),
      ));
  for (final list in ['influence_level', 'interest_level']) {
    for (final (code, label) in [('high', 'High'), ('low', 'Low')]) {
      await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
            listCode: list,
            optionCode: code,
            labelEn: label,
          ));
    }
  }
  await db.into(db.orgProfile).insert(OrgProfileCompanion.insert(
        id: kOrgProfileSingleton,
        orgName: 'eHealth Africa Nigeria',
        profileJson: jsonEncode({
          'mandate': 'Community mobilization in northern Nigeria',
          'thematic_areas': ['health', 'wash'],
        }),
        complianceJson: jsonEncode({
          'supplied': 14,
          'total': 18,
          'percent': 78,
          'elements': [
            {'key': 'mandate', 'label': 'Mandate', 'supplied': true},
            {'key': 'org_logo', 'label': 'Organization logo', 'supplied': false},
          ],
        }),
        fetchedAt: DateTime.utc(2026, 8, 3),
      ));

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
}

/// Every screen the walk actually reached, in order.
///
/// Kept because the failure mode of a sweep is silence: a walk that stops after
/// two screens reports no findings, and no findings reads exactly like a clean
/// app. This project has been fooled by a vacuous green more than once (Phase
/// 11's storage test that passed because a 20 KB ceiling renders as "0.0 MB of
/// 0 MB"), so the count is asserted at the end.
final _swept = <String>[];

/// Runs all three guidelines on whatever is on screen and returns the findings.
Future<List<Finding>> _sweep(WidgetTester tester, String screen) async {
  _swept.add(screen);
  final found = <Finding>[];
  for (final (name, guideline) in <(String, AccessibilityGuideline)>[
    ('touch target', androidTapTargetGuideline),
    ('TalkBack label', labeledTapTargetGuideline),
    ('text contrast', textContrastGuideline),
  ]) {
    final evaluation = await guideline.evaluate(tester);
    if (!evaluation.passed) {
      found.add((
        screen: screen,
        guideline: name,
        // A failed evaluation always carries a reason; the type does not say so.
        reason: evaluation.reason ?? '(no reason given)',
      ));
    }
  }
  return found;
}

/// Pushes a route, sweeps it, pops back.
///
/// Popped through the router rather than with `pageBack()`: a `wizard` document
/// has a close button and a `PopScope` that intercepts, so there is no back
/// button to find, and the walk must not care which shell a document chose.
Future<List<Finding>> _visit(WidgetTester tester, String location) async {
  unawaited(getIt<GoRouter>().push(location));
  await tester.pumpAndSettle();
  final found = await _sweep(tester, location);
  getIt<GoRouter>().pop();
  await tester.pumpAndSettle();
  return found;
}

String _report(List<Finding> findings) => findings
    .map((f) => '── ${f.screen}  [${f.guideline}]\n${f.reason}')
    .join('\n\n');

void main() {
  // `getIt.reset()` is asynchronous, so the future has to be awaited — a block
  // body that merely calls it lets the reset race the test's own
  // `configureDependencies`, and the symptom is an unregistered SyncEngine
  // rather than anything that points at the setUp.
  setUp(() async {
    await getIt.reset();
    _swept.clear();
  });

  testWidgets('every tappable is reachable, labelled and legible', (
    tester,
  ) async {
    await _boot(tester);

    final findings = <Finding>[];

    // The five shell tabs first: the bottom nav is the densest row in the app,
    // and every screen behind it is one a worker sees on every round.
    findings.addAll(await _sweep(tester, '/ (home)'));
    for (final tab in ['Capture', 'My Work', 'Communities', 'More']) {
      await tester.tap(find.text(tab));
      await tester.pumpAndSettle();
      findings.addAll(await _sweep(tester, 'tab: $tab'));
    }
    // Back to the grid so pushes start from a known place.
    await tester.tap(find.text('Capture'));
    await tester.pumpAndSettle();

    const routes = [
      '/schedule',
      // Settings left the bottom nav with the navigation change, so it is swept
      // here as a pushed route rather than as a tab.
      '/settings',
      '/tool/mon-01',
      // The second living tracker. Same screen, different columns, so the sweep is
      // about the sheet's controls being labelled for a kind whose fields differ.
      '/tool/mon-03',
      '/communities/community-1',
      '/tool/mob-05',
      '/tool/mob-07',
      '/tool/mob-09',
      '/tool/mob-10',
      '/tool/mob-11',
      '/tool/mob-12',
      '/tool/mob-18',
      // Phase 19's two new controls: the week field and the section hub of the
      // activity report.
      '/tool/rep-01',
      '/tool/rep-05',
      '/tool/mob-02',
      '/settings/diagnostics',
      '/settings/storage',
      '/settings/about',
      '/settings/organization',
    ];
    for (final location in routes) {
      findings.addAll(await _visit(tester, location));
    }

    // Five shell screens (home plus four tabs) and every route above.
    expect(
      _swept,
      hasLength(5 + routes.length),
      reason: 'The walk stopped early, so a clean result would mean nothing. '
          'Reached: ${_swept.join(', ')}',
    );

    expect(
      findings,
      isEmpty,
      reason: 'Accessibility findings (M-SYS-041). A touch target below 48 dp '
          'is one a thumb misses in a compound; an unlabelled tappable is one '
          'TalkBack cannot announce; low contrast is unreadable in sunlight, '
          'which is where this app is used.\n\n${_report(findings)}',
    );
  });
}
