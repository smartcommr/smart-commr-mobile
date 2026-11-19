import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/constants/tools.dart';
import 'package:smart_commr/core/data/project_repository.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/features/capture/data/draft_repository.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

import '../helpers/boot.dart';

/// The MOB-04 vertical slice (BUILD_PLAN 4.1/4.3/4.4/4.5), driven through the
/// REAL composition root against the **production document** from the golden
/// corpus — seven sections, three repeatable groups, a geo cascade and a
/// geo_point, exactly as `/sync/schemas` ships it.
///
/// What the phase promises and this test holds to: a field worker maps a
/// community offline, it becomes a community on the device immediately, and
/// mapping the same settlement twice warns rather than blocks.
Future<void> _boot(
  WidgetTester tester, {
  bool withProject = true,
  bool assignedButUnchosen = false,
}) async {
  await configureReadyDevice();
  final db = getIt<AppDatabase>();

  // v2, because the highest version per code is what a handset renders — v1 is
  // kept on the device only so a capture made under it still validates.
  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'mob04_community',
        version: 2,
        schemaJson: File(
          'test/golden/rendering/documents/mob04_community.v2.json',
        ).readAsStringSync(),
        receivedAt: DateTime.now(),
      ));

  // One assigned project is selected silently (the common CSO case) — unless
  // the test is about what happens when a worker has none.
  if (withProject) {
    await db.into(db.refProjects).insert(RefProjectsCompanion.insert(
          id: 'project-1',
          name: 'Polio Outreach Kano',
        ));
  } else if (assignedButUnchosen) {
    // **Two**, and that is not padding. The cubit silently selects a lone
    // assigned project, so seeding one would produce the opposite of the state
    // under test — a worker with a project chosen for them. Two is the smallest
    // number that leaves the choice genuinely open.
    for (final (id, name) in [
      ('project-1', 'Polio Outreach Kano'),
      ('project-2', 'Measles Campaign Jigawa'),
    ]) {
      await db
          .into(db.refProjects)
          .insert(RefProjectsCompanion.insert(id: id, name: name));
    }
  }

  await db.into(db.refStates).insert(RefStatesCompanion.insert(
        id: const Value('state-uuid'),
        code: 'NG-KN',
        name: 'Kano',
      ));
  await db.into(db.refLgas).insert(RefLgasCompanion.insert(
        id: const Value('lga-uuid'),
        code: 'KN-RANO',
        stateCode: 'NG-KN',
        name: 'Rano',
      ));
  await db.into(db.refWards).insert(RefWardsCompanion.insert(
        id: const Value('ward-uuid'),
        code: 'KN-RANO-01',
        lgaCode: 'KN-RANO',
        name: 'Rano Central',
      ));
  for (final code in ['hard_to_reach', 'easy_access']) {
    await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
          listCode: 'accessibility_status',
          optionCode: code,
          labelEn: code == 'hard_to_reach' ? 'Hard to reach' : 'Easy access',
        ));
  }
  // Security situation is a coded choice as of 2026-08-07. Without these rows the
  // tiles render empty and the section can never be completed — the same dead end
  // a handset hits if the option list has not reached it.
  for (final (code, label) in [
    ('stable', 'Stable'),
    ('tense', 'Tense / watchful'),
    ('conflict_prone', 'Conflict-prone'),
  ]) {
    await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
          listCode: 'security_situation',
          optionCode: code,
          labelEn: label,
        ));
  }
  // Road access is yes/no as of mob04 v2 — the shared `yes_no` list, not the
  // five-code `road_accessibility` one v1 binds. Transport was free text until
  // 2026-08-11 and is now several codes at once.
  for (final (code, label) in [('yes', 'Yes'), ('no', 'No')]) {
    await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
          listCode: 'yes_no',
          optionCode: code,
          labelEn: label,
        ));
  }
  for (final (code, label) in [
    ('walk', 'Walk'),
    ('motorcycle', 'Motorcycle'),
    ('boat', 'Boat'),
  ]) {
    await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
          listCode: 'transport_type',
          optionCode: code,
          labelEn: label,
        ));
  }

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
}

Future<void> _openTool(WidgetTester tester) async {
  unawaited(getIt<GoRouter>().push('/tool/mob-04'));
  await tester.pumpAndSettle();
}

/// The production profile section is longer than a phone screen, so every
/// interaction scrolls its target into view first — the way a thumb does.
Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

/// Picks a row in the cascading geo picker: tap the row, then the option.
Future<void> _pick(WidgetTester tester, String row, String option) async {
  await _tap(tester, find.text(row));
  // The sheet is its own scrollable; options are near the top.
  await tester.tap(find.text(option).last);
  await tester.pumpAndSettle();
}

Future<void> _type(WidgetTester tester, Finder field, String text) async {
  await tester.ensureVisible(field);
  await tester.pumpAndSettle();
  await tester.enterText(field, text);
  await tester.pumpAndSettle();
}

/// Taps Send and lets the confirmation snackbar run its course, so a pending
/// timer does not outlive the test.
Future<void> _send(WidgetTester tester) async {
  await tester.tap(find.text('Send'));
  await tester.pumpAndSettle();
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

/// Fills the profile section of the production document to the point where
/// nothing required is outstanding.
Future<void> _fillProfile(
  WidgetTester tester, {
  required String settlementName,
}) async {
  await _tap(tester, find.text('Community profile'));

  await _pick(tester, 'State', 'Kano');
  await _pick(tester, 'LGA', 'Rano');
  await _pick(tester, 'Ward', 'Rano Central');

  await _type(tester, find.byType(TextFormField).first, settlementName);
  await _tap(tester, find.text('Hard to reach'));
  // Security situation is a tile, not a text box, as of 2026-08-07. It used to be
  // filled with `find.byType(TextFormField).last` — which, the moment the widget
  // changed, would have resolved to *estimated population* and typed "Stable" into
  // a numeric field without failing. Anchored on the label it taps instead.
  await _tap(tester, find.text('Stable'));

  // The first section's primary action is now Next (the flow walks on to the
  // second section); Back returns to the hub, which is where these tests continue.
  await _tap(tester, find.text('Next'));
  await tester.pageBack();
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => getIt.reset());

  testWidgets('mapping refuses to start with no project, and says so',
      (tester) async {
    // The defect this closes, reported from the field: every community a worker
    // mapped was missing — from the Communities list AND from the picker in all
    // seven tools that ask for one. A submission is stamped with whatever
    // project was active when its draft was created, and the communities mirror
    // is keyed on a project (NOT NULL), so a capture made with none was queued,
    // pushed, and then dropped on the way to the mirror without a word.
    //
    // Refusing here is what makes it visible, and it is the only point at which
    // the worker can still act on it.
    // Assigned to projects but not currently on one — which is what "choose
    // your project" is advice for. A device assigned to *nothing* is a
    // different state with a different sentence; see the next test.
    await _boot(tester, withProject: false, assignedButUnchosen: true);
    await _openTool(tester);

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.projectNone), findsOneWidget);
    expect(find.text(l10n.captureNeedsProjectBody), findsOneWidget);
    // Refused at the door: no form, and no draft left behind to resume into.
    expect(find.text('Community profile'), findsNothing);
    expect(await getIt<AppDatabase>().select(getIt<AppDatabase>().submissions).get(),
        isEmpty);
  });

  testWidgets('a worker on no project at all is told that, not told to choose',
      (tester) async {
    // Two different problems wearing one empty chip. "Choose your project"
    // is unfollowable advice for a worker who has not been assigned to one —
    // they would go looking for a switcher with nothing in it and conclude the
    // app is broken. The fix is administrative and belongs to somebody else,
    // so the sentence has to say so.
    await _boot(tester, withProject: false);
    await _openTool(tester);

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.captureNeedsProjectNoneAssigned), findsOneWidget);
    expect(find.text(l10n.captureNeedsProjectBody), findsNothing);
  });

  testWidgets('a second project-scoped tool refuses without a project too',
      (tester) async {
    // The gate used to name MOB-04 alone. Every tool carrying
    // `ToolDef.projectScoped` now goes through it, and this pins that the flag
    // is what is read — not the tool code — so adding a tool cannot quietly
    // reopen the hole.
    await _boot(tester, withProject: false);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    // A second tool, rendered from MOB-04's own document under a different
    // code. What is being tested is the gate, not the form — and reusing the
    // document keeps this test from breaking every time another tool's schema
    // changes shape.
    final scoped = kTools.firstWhere(
        (t) => t.projectScoped && t.code != 'MOB-04' && t.schemaCode != null);
    final db = getIt<AppDatabase>();
    await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
          code: scoped.schemaCode!,
          version: 1,
          schemaJson: File(
            'test/golden/rendering/documents/mob04_community.v2.json',
          ).readAsStringSync(),
          receivedAt: DateTime.now(),
        ));

    getIt<GoRouter>().go('/tool/${scoped.routeCode}');
    await tester.pumpAndSettle();

    expect(find.text(l10n.projectNone), findsOneWidget);
    expect(await getIt<AppDatabase>().select(getIt<AppDatabase>().submissions).get(),
        isEmpty);
  });

  testWidgets('a draft started before a project was chosen adopts it',
      (tester) async {
    // The other half, and the reason the gate alone is not enough. There is one
    // open draft per tool, so a project-less MOB-04 draft made before this fix
    // is what every later mapping resumes into — it would still submit with no
    // project, and still vanish, on a device that now has one selected.
    await _boot(tester, withProject: false);
    final db = getIt<AppDatabase>();
    final drafts = getIt<DraftRepository>();

    final stranded = await drafts.resumeOrCreate(
      toolCode: 'mob04_community',
      formVersion: 1,
      projectId: null,
    );
    expect(stranded.projectId, isNull);

    await getIt<ProjectRepository>()
        .setActive((id: 'project-1', name: 'Polio Outreach Kano'));
    final resumed = await drafts.resumeOrCreate(
      toolCode: 'mob04_community',
      formVersion: 1,
      projectId: 'project-1',
    );

    expect(resumed.id, stranded.id, reason: 'the same draft, not a new one');
    expect(resumed.projectId, 'project-1');
    final stored =
        await (db.select(db.submissions)..where((t) => t.id.equals(stranded.id)))
            .getSingle();
    expect(stored.projectId, 'project-1', reason: 'and it was written down');
  });

  testWidgets('a draft is never moved into a different project',
      (tester) async {
    // Only a *blank* project is filled in. Re-stamping a draft that already
    // carries one would silently move a half-finished capture between projects,
    // which is an M-SYS-010 isolation break and a correction nobody asked for.
    await _boot(tester, withProject: false);
    final drafts = getIt<DraftRepository>();

    final started = await drafts.resumeOrCreate(
      toolCode: 'mob04_community',
      formVersion: 1,
      projectId: 'project-1',
    );
    final resumed = await drafts.resumeOrCreate(
      toolCode: 'mob04_community',
      formVersion: 1,
      projectId: 'project-2',
    );

    expect(resumed.id, started.id);
    expect(resumed.projectId, 'project-1');
  });

  testWidgets('road access is a yes/no dropdown and transport takes several',
      (tester) async {
    // Both answers were free text until 2026-08-11, and road access carried five
    // codes about *how* a community is reached until v2 narrowed it to *whether*
    // it is reachable by road at all.
    //
    // The two-step tap is the assertion for the dropdown: a picker opens a sheet
    // and the option is chosen inside it, where a tile would have been one tap on
    // a label already on screen. Transport is the opposite — every option visible,
    // and more than one of them selectable, which is what a community reached by
    // motorcycle in the dry season and by boat in the wet actually needs.
    await _boot(tester);
    await _openTool(tester);
    await _fillProfile(tester, settlementName: 'Dawakin Kudu');

    await _tap(tester, find.text('Accessibility & transport'));
    await _pick(tester, 'Road accessibility', 'Yes');
    await _tap(tester, find.text('Motorcycle'));
    await _tap(tester, find.text('Boat'));
    await _tap(tester, find.text('Next')); // not the last section
    await tester.pageBack();
    await tester.pumpAndSettle();

    await _send(tester);

    final db = getIt<AppDatabase>();
    final submission = await (db.select(db.submissions)..limit(1)).getSingle();
    final payload = jsonDecode(submission.payloadJson) as Map<String, dynamic>;
    // Codes, never labels (M-SYS-011) — a relabel must not rewrite an answer.
    expect(payload['road_accessibility'], 'yes');
    expect(payload['transport_means'], ['motorcycle', 'boat']);
  });

  testWidgets('a worker maps a community offline and it exists on the device',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);

    // The production document opens as a hub of its seven sections.
    expect(find.text('Community profile'), findsOneWidget);
    expect(find.text('Gatekeepers & influencers'), findsOneWidget);
    // Nothing has been entered, so nothing is done. This line used to assert
    // the opposite — `findsNothing` — and the one below it used to expect
    // "7 of 7" after a worker had filled the *profile* section alone, because
    // MOB-04 keeps all six of its required properties in Section 1 and "done"
    // meant "raises no issue". The hub therefore congratulated a worker on six
    // sections of community mapping they had never opened, and this test said
    // that was correct. Reported from a handset 2026-08-06.
    expect(find.text('0 of 7 sections done'), findsOneWidget);

    await _fillProfile(tester, settlementName: 'Dawakin Kudu');
    expect(find.text('1 of 7 sections done'), findsOneWidget);

    // And the count is progress, never a gate: the six untouched sections are
    // all optional, so Send below still goes through at 1 of 7.

    await _send(tester);

    final db = getIt<AppDatabase>();
    final submission = await (db.select(db.submissions)..limit(1)).getSingle();
    expect(submission.state, SubmissionState.queued.name);
    expect(submission.projectId, 'project-1');

    // References travel as entity ids, which is what the server resolves.
    final payload =
        jsonDecode(submission.payloadJson) as Map<String, dynamic>;
    expect(payload['state'], 'state-uuid');
    expect(payload['lga'], 'lga-uuid');
    expect(payload['ward'], 'ward-uuid');
    expect(payload['settlement_name'], 'Dawakin Kudu');
    expect(payload['accessibility_status'], 'hard_to_reach');
    // The code, never the label the worker tapped: "Stable" would be refused by
    // the server's enum, and codes are what a dashboard can count.
    expect(payload['security_situation'], 'stable');

    // Materialized in the same transaction: the community exists now, not
    // after a round trip the worker may not get for days.
    final community = await (db.select(db.communities)..limit(1)).getSingle();
    expect(community.id, submission.id); // client_uuid keyed
    expect(community.settlementName, 'Dawakin Kudu');
    expect(community.wardRef, 'ward-uuid');
    expect(community.accessibilityStatus, 'hard_to_reach');
    expect(community.syncState, SubmissionState.queued.name);
    expect(community.flaggedDuplicate, isFalse);

    // …and one outbox row waits for the sync engine (Phase 5).
    expect((await db.select(db.outboxEntries).get()).single.submissionId,
        submission.id);
  });

  testWidgets('the community appears in the list and opens its detail',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);
    await _fillProfile(tester, settlementName: 'Dawakin Kudu');
    await _send(tester);

    await tester.tap(find.text('Communities'));
    await tester.pumpAndSettle();
    expect(find.text('Dawakin Kudu'), findsOneWidget);
    expect(find.text('Hard to reach'), findsOneWidget);
    // Captured but not yet pushed.
    expect(find.text('Waiting to send'), findsWidgets);

    await tester.tap(find.text('Dawakin Kudu'));
    await tester.pumpAndSettle();
    expect(find.text('Continue with this community'), findsOneWidget);
    expect(find.text('Stakeholder Mapping'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Leave the list and let drift finish tearing its live query down:
    // unsubscribing schedules a zero-duration timer, which has to fire
    // before the tree is disposed or the test framework flags it.
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Capture'));
    await tester.pumpAndSettle();
    await tester.pump(Duration.zero);
  });

  testWidgets('mapping the same settlement twice warns, and never blocks',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);
    await _fillProfile(tester, settlementName: 'Dawakin Kudu');
    await _send(tester);

    // Same ward, same name, different case and padding — the server's rule.
    await _openTool(tester);
    await _fillProfile(tester, settlementName: '  dawakin kudu ');
    await _send(tester);

    expect(find.text('This community may already be mapped'), findsOneWidget);
    expect(
      find.text(
        'Dawakin Kudu in this ward is already on this device. Open it, or '
        'continue and a supervisor will check.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Continue anyway'));
    await tester.pumpAndSettle();

    final db = getIt<AppDatabase>();
    final communities = await db.select(db.communities).get();
    expect(communities, hasLength(2));
    // The second carries the flag a supervisor resolves on review.
    expect(communities.where((c) => c.flaggedDuplicate), hasLength(1));
    expect(
      (await db.select(db.submissions).get())
          .where((s) => s.state == SubmissionState.queued.name),
      hasLength(2),
    );
  });

  testWidgets('choosing the existing community leaves the capture a draft',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);
    await _fillProfile(tester, settlementName: 'Dawakin Kudu');
    await _send(tester);

    await _openTool(tester);
    await _fillProfile(tester, settlementName: 'Dawakin Kudu');
    await _send(tester);

    await tester.tap(find.text('Open the existing one'));
    await tester.pumpAndSettle();

    final db = getIt<AppDatabase>();
    // Nothing new was queued, and the worker's work is still there to return
    // to — the second capture stays a draft.
    expect(await db.select(db.communities).get(), hasLength(1));
    final drafts = (await db.select(db.submissions).get())
        .where((s) => s.state == SubmissionState.draft.name);
    expect(drafts, hasLength(1));
  });
}
