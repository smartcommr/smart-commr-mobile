import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/features/capture/domain/form_schema_doc.dart';
import 'package:smart_commr/features/capture/presentation/capture_augmentation.dart';
import 'package:smart_commr/features/capture/presentation/form_session.dart';

import '../helpers/boot.dart';

/// Section Hub + add-card, driven through the REAL composition root
/// (BUILD_PLAN 3.3 / 3.7): a `sectioned` document opens as a hub, sections
/// open full-screen and save on back, and a repeatable group is a card list.
const _sectionedDocument = '''
{"type":"object","title":"Community Mapping",
 "required":["settlement_name"],
 "properties":{
   "settlement_name":{"type":"string","minLength":1},
   "population":{"type":"integer","minimum":0,"maximum":500},
   "influencers":{"type":"array","items":{
      "type":"object","required":["name"],
      "properties":{"name":{"type":"string","minLength":1},
                    "title_role":{"type":"string"}}}}},
 "render":{"contract":"rendering-v1","tool":"MOB-04","mode":"sectioned",
  "title":{"en":"Community Mapping","ha":""},
  "sections":[
   {"id":"profile","label":{"en":"Community profile","ha":""},
    "pictogram":"village",
    "fields":[
     {"id":"settlement_name","widget":"text",
      "label":{"en":"Settlement name","ha":""}},
     {"id":"population","widget":"integer","keyboard":"numeric",
      "label":{"en":"Estimated population","ha":""}}]},
   {"id":"influencers","label":{"en":"Gatekeepers & influencers","ha":""},
    "pictogram":"leader",
    "fields":[
     {"id":"influencers","widget":"repeatable_group","appearance":"card_list",
      "item_label_field":"name","label":{"en":"Influencers","ha":""},
      "fields":[
        {"id":"name","widget":"text","label":{"en":"Name","ha":""}},
        {"id":"title_role","widget":"text","label":{"en":"Title / role","ha":""}}
      ]}]}]}}
''';

/// Counts the section-completion hook without doing anything with it.
///
/// `extend`s the real base class rather than faking one, so it inherits every
/// other hook as a no-op — the same reason concrete augmentations do.
class _HookSpy extends CaptureAugmentation {
  int calls = 0;
  final sections = <String>[];

  @override
  bool handles(String toolCode) => true;

  @override
  void onSectionComplete(SectionSpec section, FormSession session) {
    calls++;
    sections.add(section.id);
  }
}

Future<void> _openTool(
  WidgetTester tester,
  String json,
  String route, {
  CaptureAugmentation? augmentation,
}) async {
  await configureReadyDevice(withProject: true);
  if (augmentation != null) {
    // Overridden after boot rather than through a parameter on the helper: the
    // point of this suite is that it drives the REAL composition root, and a
    // seam that only tests use would prove less than replacing one registration.
    getIt.unregister<CaptureAugmentations>();
    getIt.registerFactory<CaptureAugmentations>(
        () => CaptureAugmentations([augmentation]));
  }
  final db = getIt<AppDatabase>();
  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'mob04_community',
        version: 1,
        schemaJson: json,
        receivedAt: DateTime.now(),
      ));

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  unawaited(getIt<GoRouter>().push(route));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => getIt.reset());

  testWidgets('a sectioned tool opens as a hub with per-section status',
      (tester) async {
    await _openTool(tester, _sectionedDocument, '/tool/mob-04');

    expect(find.text('Community profile'), findsOneWidget);
    expect(find.text('Gatekeepers & influencers'), findsOneWidget);
    // Neither section has been opened, so neither is done — including the
    // influencers card list, which asks nothing mandatory and therefore has no
    // outstanding answers to count.
    //
    // This used to read "Not started" once, "Complete" once and "1 of 2
    // sections done", on the reasoning that the header counts what blocks
    // Submit while the tiles say what the worker has done. Two rules for one
    // fact, and the tile lost: an untouched card list was ticked *Complete*.
    // On the production MOB-04 — six of seven sections optional — that
    // arithmetic reported "6 of 7 sections done" for a capture with nothing in
    // it (2026-08-06). Submit is still gated by outstanding *answers*, which
    // the Send below proves; the count is progress, and now says so.
    expect(find.text('Not started'), findsNWidgets(2));
    expect(find.text('Complete'), findsNothing);
    expect(find.text('0 of 2 sections done'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Submit is gated: the required answer is missing, so the hub reveals it
    // rather than queueing an incomplete record.
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(await _queuedCount(), 0);

    // A section opens full-screen…
    await tester.tap(find.text('Community profile'));
    await tester.pumpAndSettle();
    expect(find.text('Settlement name'), findsOneWidget);
    expect(find.text('Estimated population'), findsOneWidget);

    await tester.enterText(
        find.byType(TextFormField).first, 'Dawakin Kudu');
    await tester.pumpAndSettle();

    // …and Done returns to the hub, where the tick has appeared.
    // The first of two sections: its primary action is Next, and Back
    // returns to the hub (the walk is what the MON-02 slice test covers).
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Complete'), findsOneWidget);
    expect(find.text('1 of 2 sections done'), findsOneWidget);

    // The answer is in the draft already — autosave, not save-on-done.
    final draft = await _draft();
    expect(draft.payloadJson, contains('Dawakin Kudu'));
    expect(draft.state, SubmissionState.draft.name);
  });

  testWidgets('sectioned mode never fires onSectionComplete — a documented limit',
      (tester) async {
    // Pins the limit documented on `CaptureAugmentation.onSectionComplete`.
    //
    // A wizard has a gate — `WizardShell.validate` runs once, at the moment the
    // worker commits to leaving a step — so "finished and moving on" is a real
    // event there. A hub has no such moment: sections open in any order, leave by
    // BACK, and may be reopened as often as the worker likes. The only signal on
    // return is `FormSession.touch`, and firing on that would make the hook mean
    // "was looked at", so a seeding tool like MOB-10 would seed on every visit.
    //
    // Asserted rather than merely written down, because a comment saying "this
    // does not fire" is indistinguishable from a hook that broke. If someone
    // gives the hub a real completion edge, this test fails and says so — which
    // is the point: MOB-10's behaviour changes with it, so it needs deciding.
    final spy = _HookSpy();
    await _openTool(tester, _sectionedDocument, '/tool/mob-04',
        augmentation: spy);

    // Complete a section properly and leave it the way the shell intends.
    await tester.tap(find.text('Community profile'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'Dawakin Kudu');
    await tester.pumpAndSettle();
    // The first of two sections: its primary action is Next, and Back
    // returns to the hub (the walk is what the MON-02 slice test covers).
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    // The section really is finished — otherwise this would pass for the boring
    // reason that nothing was completed at all. One of two, not two of two: the
    // influencers card list is still empty and no longer counts itself done.
    expect(find.text('1 of 2 sections done'), findsOneWidget);
    expect(spy.calls, 0,
        reason: 'sectioned mode has no completion edge, so the hook must not '
            'fire — see CaptureAugmentation.onSectionComplete. If this now '
            'fires, MOB-10 seeds on every section visit.');

    // Nor on a second visit, which is the case that would bite hardest.
    await tester.tap(find.text('Community profile'));
    await tester.pumpAndSettle();
    // The first of two sections: its primary action is Next, and Back
    // returns to the hub (the walk is what the MON-02 slice test covers).
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(spy.calls, 0);
  });

  testWidgets('a repeatable group is an add-card list: add, title, delete',
      (tester) async {
    await _openTool(tester, _sectionedDocument, '/tool/mob-04');

    await tester.tap(find.text('Gatekeepers & influencers'));
    await tester.pumpAndSettle();

    // Empty state, not a bare zero.
    expect(find.text('Nothing added yet'), findsOneWidget);
    expect(find.text('None yet'), findsOneWidget);

    // Add → the entry opens on its own screen (one concern per screen).
    await tester.tap(find.text('Add Influencers'));
    await tester.pumpAndSettle();
    expect(find.text('Entry 1'), findsOneWidget);
    expect(find.text('Name'), findsOneWidget);
    expect(find.text('Title / role'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField).first, 'Amina Yusuf');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    // The card is titled by item_label_field.
    expect(find.text('Amina Yusuf'), findsOneWidget);
    expect(find.text('1 entry'), findsOneWidget);
    expect((await _draft()).payloadJson, contains('Amina Yusuf'));

    // Swipe-delete asks first, and Cancel keeps the entry.
    await tester.drag(find.text('Amina Yusuf'), const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(find.text('Delete this entry?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Amina Yusuf'), findsOneWidget);

    // Confirmed, it goes — from the screen and from the draft.
    await tester.drag(find.text('Amina Yusuf'), const Offset(-400, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Amina Yusuf'), findsNothing);
    expect(find.text('Nothing added yet'), findsOneWidget);
    expect((await _draft()).payloadJson, isNot(contains('Amina Yusuf')));
  });

  testWidgets('an entry opened and left blank does not become a card',
      (tester) async {
    await _openTool(tester, _sectionedDocument, '/tool/mob-04');
    await tester.tap(find.text('Gatekeepers & influencers'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add Influencers'));
    await tester.pumpAndSettle();
    // The card's own required field blocks Done…
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Entry 1'), findsOneWidget);

    // …but backing out of an untouched entry leaves nothing behind.
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Nothing added yet'), findsOneWidget);
  });

  testWidgets('a preset_items repeatable arrives pre-filled, with no Add',
      (tester) async {
    await configureReadyDevice(withProject: true);
    final db = getIt<AppDatabase>();
    await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
          code: 'mob04_community',
          version: 1,
          schemaJson: _presetDocument,
          receivedAt: DateTime.now(),
        ));
    // The 13 focus areas live in refdata, not in the document (contract §5).
    for (final row in [
      ('supervision_focus_areas', 'microplanning', 'Microplanning'),
      ('supervision_focus_areas', 'house_marking', 'House marking'),
      ('supervision_focus_areas', 'team_conduct', 'Team conduct'),
    ]) {
      await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
            listCode: row.$1,
            optionCode: row.$2,
            labelEn: row.$3,
          ));
    }

    await tester.pumpWidget(const SmartCommrApp());
    await tester.pumpAndSettle();
    await landOnCapture(tester);
    unawaited(getIt<GoRouter>().push('/tool/mob-04'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Supervision'));
    await tester.pumpAndSettle();

    // One row per option code, titled by its label — nothing to add, and
    // rows are not deletable.
    expect(find.text('Microplanning'), findsOneWidget);
    expect(find.text('House marking'), findsOneWidget);
    expect(find.text('Team conduct'), findsOneWidget);
    // A fixed grid reports **progress**, not a count (Phase 9, M-MON02-010).
    // "3 entries" is true and useless here: a preset list pre-creates every card,
    // so the number a supervisor needs is how many they have answered. A growing
    // `card_list` still reports its count, which is MON-04's running badge.
    expect(find.text('0 of 3 done'), findsOneWidget);
    expect(find.textContaining('Add '), findsNothing);
    expect((await _draft()).payloadJson, contains('microplanning'));
  });

  testWidgets('a document from an unknown contract is refused, not guessed',
      (tester) async {
    await _openTool(
      tester,
      '{"type":"object","properties":{"a":{"type":"string"}},'
          '"render":{"contract":"rendering-v9","mode":"form","sections":[]}}',
      '/tool/mob-04',
    );

    expect(find.text('This form needs a newer app'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// MON-02-shaped: a `preset_items` repeatable over an option list.
const _presetDocument = '''
{"type":"object","title":"Supervision",
 "properties":{
   "focus_areas":{"type":"array","items":{"type":"object","properties":{
      "area":{"type":"string"},
      "observations":{"type":"string"}}}}},
 "render":{"contract":"rendering-v1","tool":"MON-02","mode":"sectioned",
  "title":{"en":"Supervision visit","ha":""},
  "sections":[
   {"id":"areas","label":{"en":"Supervision","ha":""},"pictogram":"checklist",
    "fields":[
     {"id":"focus_areas","widget":"repeatable_group",
      "appearance":"preset_items","item_label_field":"area",
      "label":{"en":"Focus areas","ha":""},
      "options":{"source":"option_list","code":"supervision_focus_areas"},
      "fields":[
        {"id":"area","widget":"select_one","appearance":"dropdown",
         "label":{"en":"Focus area","ha":""},
         "options":{"source":"option_list","code":"supervision_focus_areas"}},
        {"id":"observations","widget":"longtext",
         "label":{"en":"Observations","ha":""}}]}]}]}}
''';

Future<Submission> _draft() async {
  final db = getIt<AppDatabase>();
  return (db.select(db.submissions)..limit(1)).getSingle();
}

Future<int> _queuedCount() async {
  final db = getIt<AppDatabase>();
  final rows = await (db.select(db.submissions)
        ..where((t) => t.state.equals(SubmissionState.queued.name)))
      .get();
  return rows.length;
}
