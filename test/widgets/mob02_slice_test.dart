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
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/widgets/choice_tile.dart';
import 'package:smart_commr/features/auth/data/auth_repository.dart';
import 'package:smart_commr/features/capture/supervisor_only_screen.dart';

import '../helpers/boot.dart';

/// The MOB-02 vertical slice (BUILD_PLAN 8.3) against the **published
/// document**: a nine-step supervisor wizard whose checkbox sections are large
/// pictogram tiles, and whose two offline rules mirror the field contract
/// (M-MOB02-010/020/030/040).
///
/// The wizard shell, the progress dots and the review step are Phase 3B's and
/// are not re-proved here. What this holds is what Phase 8 added: the per-step
/// gate refusing a malformed phone and an under-age date of birth, a pictogram
/// on every option of the six tile lists, and the tile itself refusing to open
/// for a session that is not a supervisor's.
const _optionLists = <String, List<(String, String)>>{
  'qualifications': [
    ('ssce', 'SSCE'),
    ('nce_ond', 'NCE/OND'),
    ('hnd_bsc', 'HND/BSC'),
    ('post_graduate', 'Post Graduate'),
    ('others', 'Others'),
  ],
  'languages_spoken': [
    ('hausa', 'Hausa'),
    ('english', 'English'),
    ('pidgin', 'Pidgin English'),
  ],
  'it_skills': [
    ('ms_word', 'MS Word'),
    ('ms_excel', 'MS Excel'),
    ('ms_powerpoint', 'MS PowerPoint'),
  ],
  'experience_band': [
    ('1-5', '1-5 Years'),
    ('5-10', '5-10 Years'),
    ('10-15', '10-15 Years'),
  ],
};

Future<void> _boot(
  WidgetTester tester, {
  /// The permission the device reads as "this session may screen" — absent for
  /// a field worker's handset.
  bool supervisor = true,

  /// A handset provisioned before permissions were stored: the device knows
  /// nothing and must not take a tool away.
  bool permissionsUnknown = false,

  /// Seeds a resumable draft carrying a complete Bio-data step with this date
  /// of birth — the age rule's input, without driving a date picker.
  String? draftDateOfBirth,
}) async {
  tester.view.physicalSize = const Size(1200, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice(withProject: true);
  final db = getIt<AppDatabase>();

  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'mob02_screening',
        version: 1,
        schemaJson: File(
          'test/golden/rendering/documents/mob02_screening.v1.json',
        ).readAsStringSync(),
        receivedAt: DateTime.now(),
      ));

  for (final entry in _optionLists.entries) {
    var order = 0;
    for (final (code, label) in entry.value) {
      await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
            listCode: entry.key,
            optionCode: code,
            labelEn: label,
            sortOrder: Value(order++),
          ));
    }
  }

  if (!permissionsUnknown) {
    await db.kvPut(
      AuthRepository.permissionsKey,
      jsonEncode([
        'edit_community_mapping',
        if (supervisor) 'review_submissions',
      ]),
    );
  }

  if (draftDateOfBirth != null) {
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'screening-draft-1',
          toolCode: 'mob02_screening',
          formVersion: 1,
          payloadJson: jsonEncode({
            'name': 'Amina Bello',
            'phone': '08034567890',
            'date_of_birth': draftDateOfBirth,
            'qualifications': ['ssce'],
            'languages': ['hausa'],
            'experience_band': '1-5',
          }),
          state: SubmissionState.draft.name,
          capturedAt: DateTime.now(),
          seq: 1,
          updatedAt: DateTime.now(),
        ));
  }

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
}

/// An ISO date this many whole years before today, safely clear of a birthday
/// boundary so the test cannot fail once a year.
String _yearsAgo(int years) {
  final now = DateTime.now();
  return DateTime.utc(now.year - years, now.month, now.day)
      .add(const Duration(days: 1))
      .toIso8601String()
      .substring(0, 10);
}

Future<void> _openTool(WidgetTester tester) async {
  unawaited(getIt<GoRouter>().push('/tool/mob-02'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => getIt.reset());

  testWidgets('a phone number that is not eleven digits stops the step',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);

    // Bio-data is step 1. Name and phone are the two required answers on it.
    await tester.enterText(find.byType(TextField).at(0), 'Amina Bello');
    await tester.enterText(find.byType(TextField).at(2), '0803456');
    await tester.pumpAndSettle();

    await _tap(tester, find.text('Next'));

    // Still on Bio-data, with the rule in plain language. Before Phase 8 the
    // control drew this line and the gate let the record through anyway — and
    // the server stores `phone` as a plain CharField, so it stayed wrong.
    expect(find.text('Full name'), findsWidgets);
    expect(
      find.text('Phone number needs 11 digits, starting with 0'),
      findsWidgets,
    );

    await tester.enterText(find.byType(TextField).at(2), '08034567890');
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Next'));
    expect(find.text('State'), findsWidgets);
  });

  testWidgets('someone under eighteen cannot be screened', (tester) async {
    // Seeded as a draft the supervisor is resuming, because a date picker is
    // not the thing under test here — the *gate* is. The rule itself is pinned
    // against the published document in test/core/screening_rules_test.dart.
    await _boot(tester, draftDateOfBirth: _yearsAgo(13));
    await _openTool(tester);
    await _tap(tester, find.text('Next'));

    // No published bound could express this: the bound moves every night.
    expect(find.text('The person must be 18 or older'), findsWidgets);
    expect(find.text('State'), findsNothing);
  });

  testWidgets('an adult moves on', (tester) async {
    await _boot(tester, draftDateOfBirth: _yearsAgo(30));
    await _openTool(tester);
    await _tap(tester, find.text('Next'));

    expect(find.text('State'), findsWidgets);
  });

  testWidgets('every option of a tile list carries a pictogram',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);

    await tester.enterText(find.byType(TextField).at(0), 'Amina Bello');
    await tester.enterText(find.byType(TextField).at(2), '08034567890');
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Next')); // Location
    await _tap(tester, find.text('Next')); // Qualification

    final tiles = tester.widgetList<ChoiceTile>(find.byType(ChoiceTile));
    expect(tiles, isNotEmpty);
    // M-MOB02-020: one column, pictogram per option. Keyed on the refdata
    // code, so it survives translation and re-ordering.
    expect(tiles.every((t) => t.icon != null), isTrue);
    expect(tiles.every((t) => t.multiSelect), isTrue);
  });

  testWidgets('a field worker\'s handset shows the tool and refuses at the '
      'door', (tester) async {
    await _boot(tester, supervisor: false);

    // Still on the grid, badge and all: a tool that is simply absent is a tool
    // nobody can ask about.
    expect(find.text('Supervisor'), findsWidgets);

    await _openTool(tester);
    expect(find.byType(SupervisorOnlyScreen), findsOneWidget);
    expect(find.text('For supervisors'), findsOneWidget);
    // No draft was created for a capture that never opened.
    final db = getIt<AppDatabase>();
    expect(
      await (db.select(db.submissions)
            ..where((t) => t.toolCode.equals('mob02_screening')))
          .get(),
      isEmpty,
    );
  });

  testWidgets('a handset that does not know its permissions keeps the tool',
      (tester) async {
    // Fails open, deliberately: hiding a tool from somebody the server would
    // accept a record from is the worse mistake, and the server gates the
    // record itself either way.
    await _boot(tester, permissionsUnknown: true);
    await _openTool(tester);

    expect(find.byType(SupervisorOnlyScreen), findsNothing);
    expect(find.text('Full name'), findsWidgets);
  });
}
