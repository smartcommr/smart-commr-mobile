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
import 'package:smart_commr/features/auth/data/auth_repository.dart';

import '../helpers/boot.dart';

/// The MOB-07 slice (BUILD_PLAN 6.4), against the production document:
/// a community, a completed-by, and a repeatable `card_list` of resources.
///
/// The add-card pattern itself is Phase 3B's and is covered there; what this
/// phase owes MOB-07 is that the pattern carries a **resource** correctly and
/// that completed-by arrives already filled (M-MOB07-010/020).
Future<void> _boot(WidgetTester tester, {String? fullName = 'Amina Yusuf'}) async {
  tester.view.physicalSize = const Size(1200, 3000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();

  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'mob07_resource',
        version: 1,
        schemaJson: File(
          'test/golden/rendering/documents/mob07_resource.v1.json',
        ).readAsStringSync(),
        receivedAt: DateTime.now(),
      ));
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
        capturedAt: DateTime.now(),
      ));
  for (final (code, label) in [
    ('functional', 'Functional'),
    ('non_functional', 'Non-Functional'),
  ]) {
    await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
          listCode: 'resource_functional_status',
          optionCode: code,
          labelEn: label,
        ));
  }
  for (final (code, label) in [('yes', 'Yes'), ('no', 'No')]) {
    await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
          listCode: 'yes_no',
          optionCode: code,
          labelEn: label,
        ));
  }

  if (fullName != null) {
    await db.kvPut(
      AuthRepository.sessionUserKey,
      jsonEncode({'id': 'user-1', 'full_name': fullName}),
    );
  }

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
}

Future<void> _openTool(WidgetTester tester) async {
  unawaited(getIt<GoRouter>().push('/tool/mob-07'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

Finder _textField(String label) => find.descendant(
      of: find
          .ancestor(
            of: find.text(label),
            matching: find.byType(MergeSemantics),
          )
          .first,
      matching: find.byType(TextFormField),
    );

Future<void> _type(WidgetTester tester, Finder field, String text) async {
  await tester.ensureVisible(field.first);
  await tester.pumpAndSettle();
  await tester.enterText(field.first, text);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => getIt.reset());

  testWidgets('completed-by arrives filled from the session, and is editable',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);

    expect(find.text('Amina Yusuf'), findsOneWidget);

    // Editable, not read-only: a supervisor filling this on a worker's
    // handset has to be able to correct it (M-MOB07-020).
    await _type(tester, _textField('Completed by'), 'Sani Bala');
    final db = getIt<AppDatabase>();
    final draft = await (db.select(db.submissions)..limit(1)).getSingle();
    expect(
      (jsonDecode(draft.payloadJson) as Map<String, dynamic>)['completed_by'],
      'Sani Bala',
    );
  });

  testWidgets('a corrected completed-by survives resuming the draft',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);
    await _type(tester, _textField('Completed by'), 'Sani Bala');

    // Leave and come back: the prefill must not overwrite the correction.
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _openTool(tester);

    expect(find.text('Sani Bala'), findsOneWidget);
    expect(find.text('Amina Yusuf'), findsNothing);
  });

  testWidgets('no session user leaves the field blank rather than guessing',
      (tester) async {
    await _boot(tester, fullName: null);
    await _openTool(tester);

    final db = getIt<AppDatabase>();
    final draft = await (db.select(db.submissions)..limit(1)).getSingle();
    expect(
      (jsonDecode(draft.payloadJson) as Map<String, dynamic>)
          .containsKey('completed_by'),
      isFalse,
    );
  });

  testWidgets('a resource is captured through the add-card pattern',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);

    await _tap(tester, find.text('Community'));
    await tester.tap(find.text('Dawakin Kudu').last);
    await tester.pumpAndSettle();

    // Empty until something is added — a bare zero would read as "none here".
    expect(find.text('Nothing added yet'), findsOneWidget);
    await _tap(tester, find.text('Add Resources'));

    // Each card is its own screen (M-MOB07-010).
    await _type(tester, _textField('Resource type / name'), 'Borehole');
    await _tap(tester, find.text('Yes'));
    await _tap(tester, find.text('Functional'));
    await _type(tester, _textField('Location'), 'Beside the clinic');
    await _tap(tester, find.text('Done'));

    // The card is titled by its `item_label_field`.
    expect(find.text('Borehole'), findsOneWidget);

    await _tap(tester, find.text('Send'));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    final db = getIt<AppDatabase>();
    final submission = await (db.select(db.submissions)..limit(1)).getSingle();
    expect(submission.state, SubmissionState.queued.name);
    expect(submission.communityId, 'community-1');

    final payload = jsonDecode(submission.payloadJson) as Map<String, dynamic>;
    expect(payload['completed_by'], 'Amina Yusuf');
    expect(payload['resources'], [
      {
        'resource_type_name': 'Borehole',
        'available': true,
        'status': 'functional',
        'location': 'Beside the clinic',
      }
    ]);
  });

  testWidgets('a resource list is required — Send explains rather than fails',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);
    await _tap(tester, find.text('Send'));

    // `minItems: 1` on the document; nothing was queued.
    final db = getIt<AppDatabase>();
    final draft = await (db.select(db.submissions)..limit(1)).getSingle();
    expect(draft.state, SubmissionState.draft.name);
    expect(find.textContaining('still needed'), findsWidgets);
  });
}
