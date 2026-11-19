import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/db/tables.dart';
import 'package:smart_commr/core/l10n/hausa_fallback_delegates.dart';
import 'package:smart_commr/core/theme/app_theme.dart';
import 'package:smart_commr/features/problems/domain/problem_tree.dart';
import 'package:smart_commr/features/problems/presentation/problem_tree_screen.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

import '../helpers/boot.dart';

/// Hausa layout guard (BUILD_PLAN 6.6, M-SYS-040/041).
///
/// Hausa runs roughly 20% longer than English, and some of the app's shortest
/// strings are its worst offenders — "Sent" is "An aika" (175%), "LGA" is
/// "Ƙaramar hukuma" (467%). Those live in tab labels, status chips and
/// segmented controls, the three places with the least room. Phase 12 is far
/// too late to find that out, which is why this checkpoint exists now that
/// the reusable strings have stabilized.
///
/// **What this test can and cannot do.** It renders every screen the build
/// has, in Hausa, on the narrowest handset in the target range, and fails on
/// a `RenderFlex` overflow. That is a real gate and it catches the clipping
/// class of breakage. It is **not** a translation review: whether "A Lura da
/// Su" is what a mobilizer in Kano would actually say is a question only a
/// first-language speaker can answer, and the packet for that is
/// `docs/l10n/hausa_review.csv` (see `tool/l10n/review_packet.py`). Nor does
/// it see the device's own font metrics — widget-test text is measured with a
/// test font, so a 5 px clip can still hide until an attached `flutter run`
/// (Phase 3B gotcha 4).
///
/// The floor is 360 × 640 logical pixels: an Infinix Smart / Tecno Spark at
/// its narrowest, which is the low end of the deployment fleet.
const _phone = Size(360, 640);

Future<void> _boot(WidgetTester tester) async {
  tester.view.physicalSize = _phone;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice(locale: 'ha');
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
        // Fixed so the date test can name the month it expects.
        capturedAt: DateTime.utc(2026, 3, 15),
      ));
  // A DIP day so My Schedule has something to lay out (Phase 9, MOB-13). The
  // labels are the long ones on purpose — "Nisa daga wurin taro" and "Kiyasin
  // lokacin tafiya" sit beside free-text values a planner typed, on the
  // narrowest screen in the fleet, and the date goes through the Hausa month
  // names rather than `intl` (which has no `ha` symbols at all).
  await db.into(db.dipDays).insert(DipDaysCompanion.insert(
        id: 'day-1',
        teamId: 'TEAM-04',
        dayDate: DateTime.utc(2026, 3, 20),
        settlement: 'Unguwar Sarki Dawakin Kudu',
        transport: const Value('motorcycle'),
        meetingPoint: const Value('Gidan mai unguwa'),
        distanceFromMeetingPoint: const Value('3 km'),
        estimatedTravelTime: const Value('45 minutes'),
        landmarksJson: Value(jsonEncode({
          'start_point': 'Babbar bishiyar mangoro',
          'via_midpoint': 'Wajen asibiti',
          'end_point': 'Kasuwa',
          'important_places': [
            {'type': 'school', 'details': 'Islamiyya, da safe'}
          ],
        })),
        targetsJson: Value(jsonEncode({
          'households_planned': 120,
          'vaccine_doses_required': 300,
          'vials_given': 15,
          'safety_boxes': 2,
        })),
        planId: const Value('plan-1'),
        payloadJson: Value(jsonEncode({
          'high_risk': true,
          'plan': {'round_type': 'ipd', 'year': 2026, 'settlement_head': 'Alhaji Musa'},
        })),
      ));
  // A tracker row with an unsent change, so the Implementation Plan lays out its status
  // chip and its "Ana jiran aikawa" notice chip side by side at full Hausa
  // length — two translated chips on one line is precisely where the schedule
  // card overflowed.
  await db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
        rowId: 'row-1',
        communityId: 'community-1',
        rowVersion: 3,
        fieldsJson: jsonEncode({
          'row_id': 'row-1',
          'row_version': 3,
          'activity': 'Tattaunawa da shugabannin al’umma',
          'status': 'planned',
          'responsible': 'Amina Bello',
          'objective': 'Ƙara yawan masu karɓar rigakafi',
          'mov': 'Takardar halarta',
          'frequency_of_reporting': 'Kowane wata',
        }),
        updatedAt: DateTime.utc(2026, 3, 18),
        trackerId: const Value('tracker-1'),
        pendingDeltaJson: Value(jsonEncode({'status': 'ongoing'})),
      ));
  // Both levels of both axes, so the widest quadrant name ("A Gamsar da Su")
  // and the longest reason prompt are on screen at their real length.
  for (final list in ['influence_level', 'interest_level']) {
    for (final (code, label) in [('high', 'High'), ('low', 'Low')]) {
      await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
            listCode: list,
            optionCode: code,
            labelEn: label,
          ));
    }
  }
  // The Implementation Plan's statuses, in Hausa and **four of them**, because that is
  // where this screen is now widest: at four options the row-update sheet drops
  // `BigSegmented` for a tile list (its 2-3 assert is the guard against exactly the
  // clip this walk exists to catch), and the labels come from the option mirror rather
  // than from ARB since W-SYS-013.
  var statusOrder = 0;
  for (final (code, en, ha) in const [
    ('planned', 'Planned', 'An shirya'),
    ('ongoing', 'Ongoing', 'Ana ci gaba'),
    ('completed', 'Completed', 'An kammala'),
    ('blocked', 'Blocked', 'An toshe saboda karancin kayan aiki'),
  ]) {
    await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
          listCode: 'plan_activity_status',
          optionCode: code,
          labelEn: en,
          labelHa: Value(ha),
          sortOrder: Value(statusOrder++),
        ));
  }

  // 11.5: the org profile mirror, so `/settings/organization` lays out its real
  // compliance line and element rows rather than its empty state. Without this the
  // walk would visit the screen and prove nothing about the one row that puts a
  // figure, a total and a translated noun phrase together.
  await db.into(db.orgProfile).insert(OrgProfileCompanion.insert(
        id: kOrgProfileSingleton,
        orgName: 'eHealth Africa Nigeria',
        profileJson: jsonEncode({
          'mandate': 'Tattara al’umma a jihohin arewacin Najeriya',
          'thematic_areas': ['health', 'wash', 'nutrition'],
        }),
        complianceJson: jsonEncode({
          'supplied': 14,
          'total': 18,
          'percent': 78,
          'elements': [
            {'key': 'mandate', 'label': 'Mandate and thematic focus', 'supplied': true},
            {'key': 'thematic_areas', 'label': 'Thematic areas', 'supplied': true},
            {'key': 'org_logo', 'label': 'Organization logo', 'supplied': false},
          ],
        }),
        fetchedAt: DateTime.utc(2026, 8, 3),
      ));

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
}

/// Taps something that may be below the fold, then fails on any overflow the
/// resulting screen causes.
///
/// Scrolls with `scrollUntilVisible` rather than `ensureVisible`: at a real
/// 640 dp height the lists here are lazy, so a row further down has not been
/// built yet and `ensureVisible` has nothing to reveal. Which is the point of
/// testing at the narrow floor — the widget tests that give themselves a tall
/// surface never meet this.
Future<void> _tap(WidgetTester tester, Finder target) async {
  if (target.evaluate().isEmpty) {
    // The raw finder, not `target.first`: `.first` on a finder that matches
    // nothing yet throws `Bad state: No element` the moment it is evaluated,
    // which is exactly the case this branch exists to handle.
    await tester.scrollUntilVisible(
      target,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

/// Visits a location and fails on any layout overflow it causes.
Future<void> _visit(WidgetTester tester, String location) async {
  unawaited(getIt<GoRouter>().push(location));
  await tester.pumpAndSettle();
  expect(
    tester.takeException(),
    isNull,
    reason: '$location overflows in Hausa at ${_phone.width.toInt()} dp wide',
  );
}

void main() {
  setUp(() => getIt.reset());

  testWidgets('the shell tabs hold their Hausa labels on a 360 dp screen',
      (tester) async {
    await _boot(tester);

    // The bottom nav is the tightest row in the app: five labels, no scroll.
    // "Ƙari" also exercises a hooked consonant in the nav, which is the row
    // most likely to clip one.
    expect(find.text('Tattara'), findsOneWidget);
    expect(find.text('Gida'), findsOneWidget);
    expect(find.text('Ƙari'), findsOneWidget);
    expect(find.text("Al'ummomi"), findsOneWidget);
    expect(find.text('Ayyukana'), findsOneWidget);
    expect(tester.takeException(), isNull);

    for (final tab in ['Ayyukana', "Al'ummomi", 'Ƙari', 'Gida']) {
      await tester.tap(find.text(tab));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '$tab overflows');
    }
  });

  testWidgets('every built screen survives Hausa at the narrow floor',
      (tester) async {
    await _boot(tester);

    for (final location in [
      '/schedule',
      '/tool/mon-01',
      // Scoped to one community: the clearable chip carries a settlement name beside
      // the Mine chip in a Row, which is the shape that clips.
      '/tool/mon-01?community=community-1',
      // MON-03's own title and empty state, which are longer words in Hausa than
      // MON-01's and sit in the same filter row.
      '/tool/mon-03',
      '/communities/community-1',
      '/communities/community-1/stakeholders',
      '/tool/mob-05',
      '/tool/mob-07',
      '/tool/mob-09',
      '/tool/mob-10',
      '/tool/mob-11',
      '/tool/mob-12',
      // MOB-18's timeline is the app's only `date_range`: two month rows and a
      // helper line, and Hausa's month names are longer than English's.
      '/tool/mob-18',
      // REP-01 prefills this week and shows it as "Mako 36 · 31 Agusta – 6 Satumba
      // 2026" — the longest date string in the app, on one row with an icon.
      '/tool/rep-01',
      // REP-05's hub: ten section titles, several longer in Hausa.
      '/tool/rep-05',
      '/tool/mob-02',
      '/settings/diagnostics',
      // Phase 11.3. Worth being in this walk rather than trusted: the usage card
      // puts a figure, a unit and a total on one line ("An yi amfani da X MB
      // daga 500 MB"), and the breakdown rows put a label and a value on one row
      // with the label free to grow — which is the shape the 62 px `SyncStatusChip`
      // break took in Phase 6.
      '/settings/storage',
      // 11.6. The About screen puts a label above a value in a Row, and the
      // Settings tile beneath it concatenates a label with the version — both the
      // shape that clips when Hausa runs 20% longer.
      '/settings/about',
      // 11.5. The compliance line is "An bayar da N daga 18 na abubuwan rajista"
      // on one row, and every element puts a server-supplied English label above
      // free text a person typed — the longest strings on the screen are not ours.
      '/settings/organization',
    ]) {
      await _visit(tester, location);
      // Popped through the router, not with `pageBack()`: a `wizard` document
      // (MOB-10) has a close button and a `PopScope` that intercepts, so there
      // is no back button to find — and the walk must not care which shell a
      // document chose.
      getIt<GoRouter>().pop();
      await tester.pumpAndSettle();
    }
  });

  testWidgets("MOB-09's Section H fits its Hausa notice cards and drag rows",
      (tester) async {
    await _boot(tester);
    await _visit(tester, '/tool/mob-09');

    // Section H is where Phase 7 puts its longest strings: two notice cards
    // whose bodies are full sentences, five score bars each carrying a
    // pictogram, a label and a percentage on one line, and five drag rows with
    // a 32 dp badge, a pictogram, a label and a 48 dp handle. Every one of
    // those is a Row on a 360 dp screen.
    // Section and question labels are the DOCUMENT's, and MOB-09 publishes
    // every `ha` label as an empty string, so they fall back to English even
    // here — that is the open M-SYS-040 data gap, not a bug in this screen
    // (`docs/l10n/README.md`). What must be Hausa is everything the app itself
    // says, which is what the assertions below check.
    await _tap(tester, find.text('Priority ranking'));
    expect(tester.takeException(), isNull);

    // With nothing answered it shows the "answer the sections first" card.
    expect(find.text('Babu maki tukuna'), findsOneWidget);

    // Answer one question so the bars, the confirm card and then the drag list
    // are all on screen at their real Hausa length.
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Protection'));
    await _tap(tester, find.text('Yes').first);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await _tap(tester, find.text('Priority ranking'));
    expect(find.text('Tabbatar da fifiko'), findsWidgets);
    expect(tester.takeException(), isNull);

    // The button, not the notice card that says nearly the same thing: the two
    // are distinct strings in both languages, and tapping the wrong one would
    // pass silently.
    await _tap(
      tester,
      find.descendant(
        of: find.byType(FilledButton),
        matching: find.text('Tabbatar da fifiko'),
      ),
    );

    // Five reorderable rows, each a 32 dp badge + pictogram + Hausa sector
    // label + 48 dp handle on a 360 dp screen.
    expect(find.byIcon(Icons.drag_handle_rounded), findsNWidgets(5));
    expect(tester.takeException(), isNull);

    // The confirmed card is above the fold now — scrolling back to it is the
    // point, because that is where its Hausa body has to fit.
    //
    // `.first` is the section's own ListView. `.last` is the reorderable list's
    // inner scrollable, which has `NeverScrollableScrollPhysics` and cannot be
    // dragged — a nested scroller is the trap here, not the strings.
    await tester.scrollUntilVisible(
      find.text('An tabbatar da fifiko'),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('An tabbatar da fifiko'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets("MOB-11's tree holds three Hausa headings and a deep node",
      (tester) async {
    tester.view.physicalSize = _phone;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // The view directly, with the longest realistic content: the app-level walk
    // above already renders MOB-11's form. Hausa headings here are full
    // sentences ("Abin da wannan ke haifarwa"), and a cause carries a
    // sub-cause, which is the one place the layout indents.
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      locale: const Locale('ha'),
      supportedLocales: AppLocalizations.supportedLocales,
      // The app's own list, including the two fallback delegates that stop
      // Hausa crashing on framework chrome (Flutter ships no `ha`
      // MaterialLocalizations).
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        HausaMaterialLocalizationsDelegate(),
        HausaCupertinoLocalizationsDelegate(),
      ],
      home: ProblemTreeScreen(
        tree: ProblemTree.fromPayload(const {
          'core_problem':
              'Yaran da ba a yi wa allurar rigakafi ba a garin Dawakin Kudu',
          'root_causes': [
            {
              'text': 'Iyaye ba su amince da allurar rigakafi ba',
              'children': [
                {'text': 'Jita-jita game da illolin allurar rigakafi'},
              ],
            },
          ],
          'effects': [
            {'text': 'Barkewar cutar shan inna a cikin al’umma'},
          ],
        }),
      ),
    ));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Babbar matsala'), findsOneWidget);
    expect(find.text('Abin da wannan ke haifarwa'), findsOneWidget);
    expect(find.text('Abin da ke haifar da shi'), findsOneWidget);
  });

  testWidgets('a date renders in Hausa instead of throwing', (tester) async {
    await _boot(tester);

    // `intl` 0.20 ships no `ha` date symbols, and `DateFormat` does not fall
    // back for an unknown tag — it throws. Before Phase 6 this screen (and
    // every `date` field, and the wizard review step) raised
    // `ArgumentError: Invalid locale "ha"` mid-build. See `AppDates`.
    await _visit(tester, '/communities/community-1');
    expect(find.textContaining('15 Maris 2026'), findsOneWidget);
  });

  testWidgets('the quadrant card fits its longest Hausa name', (tester) async {
    await _boot(tester);
    await _visit(tester, '/tool/mob-05');

    // At a real phone height the two level controls are three screens down,
    // so this scrolls the way a thumb does rather than pretending the form
    // fits.
    Future<void> scrollTo(String label) async {
      await tester.scrollUntilVisible(
        find.text(label),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
    }

    // "A Gamsar da Su" beside a 32 dp pictogram, inside a 360 dp screen: the
    // card is the widest thing Phase 6 adds. Influence comes first in the
    // document, so its options are the earlier pair in tree order and
    // Interest's the later one.
    await scrollTo('Influence');
    await tester.tap(find.text('High').first);
    await tester.pumpAndSettle();

    await scrollTo('Interest');
    await tester.tap(find.text('Low').last);
    await tester.pumpAndSettle();

    expect(find.text('A Gamsar da Su'), findsOneWidget);
    expect(find.text('Rukuninsu'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
