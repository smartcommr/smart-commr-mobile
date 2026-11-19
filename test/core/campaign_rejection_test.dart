import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/data/geo_repository.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/campaign_crosschecks.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/features/capture/data/draft_repository.dart';
import 'package:smart_commr/features/capture/data/option_catalog.dart';
import 'package:smart_commr/features/capture/data/reference_repository.dart';
import 'package:smart_commr/features/capture/domain/form_schema_doc.dart';
import 'package:smart_commr/features/capture/presentation/form_session.dart';

import '../helpers/fake_location.dart';

/// The rejection path (BUILD_PLAN 10.8, M-DATA-003, §7.4).
///
/// Two halves, and the second is the one with teeth:
///
/// * a server error goes back **on the field it named**, so reopening a refused
///   record shows the worker where rather than handing them a list of paths;
/// * a rejection carrying a cross-check code the device also implements is a
///   **drift between two implementations of one rule**, and is written to
///   diagnostics at error level rather than forwarded and forgotten.
void main() {
  group('server errors are put back on the field they named', () {
    FieldSpec text(String p) => FieldSpec(
          id: p,
          property: p,
          widget: FieldWidget.integer,
          required: false,
        );

    late AppDatabase db;
    setUp(() => db = AppDatabase.forTesting());
    tearDown(() => db.close());

    Future<FormSession> sessionWith({
      required Map<String, dynamic> payload,
      required Map<String, String> serverErrors,
    }) async {
      final drafts = DraftRepository(db, DeviceIdentityService(db));
      final draft = await drafts.resumeOrCreate(
          toolCode: 'rep07_tally', formVersion: 1);
      final catalog = OptionCatalog(db);
      await catalog.warmUp();
      // A shape with the ambiguity that matters: `children_immunized` appears in
      // two different containers, so a property-only match would place a
      // household's error on a vaccine row.
      final households = FieldSpec(
        id: 'households',
        property: 'households',
        widget: FieldWidget.repeatableGroup,
        required: false,
        children: [text('n'), text('children_immunized')],
      );
      final vaccines = FieldSpec(
        id: 'vaccine_accountability',
        property: 'vaccine_accountability',
        widget: FieldWidget.repeatableGroup,
        required: false,
        children: [text('children_immunized'), text('vials_used')],
      );
      final group = FieldSpec(
        id: 'out_of_house',
        property: 'out_of_house',
        widget: FieldWidget.group,
        required: false,
        children: [text('streets')],
      );
      final section = SectionSpec(
        id: 'all',
        label: const Bilingual(en: 'All', ha: ''),
        fields: [households, vaccines, group],
      );
      return FormSession(
        doc: FormSchemaDoc(
          title: const Bilingual(en: 'T', ha: ''),
          mode: RenderMode.sectioned,
          sections: [section],
          hidden: const {},
        ),
        draftId: draft.id,
        payload: payload,
        drafts: drafts,
        catalog: catalog,
        references: ReferenceRepository(db, GeoRepository(db)),
        locations: const NoLocationService(),
        projectId: 'project-1',
        serverErrors: serverErrors,
      );
    }

    test('an error on one household reaches that household and no other', () async {
      final session = await sessionWith(
        payload: {
          'households': [
            {'n': 1, 'children_immunized': 1},
            {'n': 23, 'children_immunized': 5},
          ],
        },
        serverErrors: {
          'households/1/children_immunized':
              'Immunized cannot exceed children under 5 in household 23.',
        },
      );

      final issues = session.serverIssuesIn(session.doc.sections.single);
      expect(issues, hasLength(1));
      expect(issues.single.field.property, 'children_immunized');
      expect(issues.single.itemIndex, 1,
          reason: 'the card index the error belongs to, so it renders on it');
      expect(issues.single.message,
          'Immunized cannot exceed children under 5 in household 23.');
    });

    test('the same property under another container is not confused', () async {
      final session = await sessionWith(
        payload: {
          'households': [
            {'n': 1, 'children_immunized': 1}
          ],
          'vaccine_accountability': [
            {'children_immunized': 9, 'vials_used': 2}
          ],
        },
        serverErrors: {'vaccine_accountability/0/children_immunized': 'Wrong row.'},
      );

      final issues = session.serverIssuesIn(session.doc.sections.single);
      expect(issues, hasLength(1),
          reason: 'a property-only match would also hit the household');
      expect(issues.single.itemIndex, 0);
      expect(issues.single.message, 'Wrong row.');
    });

    test('a group child is addressed through its group', () async {
      final session = await sessionWith(
        payload: {
          'out_of_house': {'streets': -1}
        },
        serverErrors: {
          'out_of_house/streets': 'Children immunized on streets cannot be negative.',
        },
      );
      final issues = session.serverIssuesIn(session.doc.sections.single);
      expect(issues.single.field.property, 'streets');
      expect(issues.single.itemIndex, isNull);
    });

    test('a path naming nothing on this form is dropped, not guessed at', () async {
      // A newer server rule, or a field this build does not render. Placing it
      // somewhere plausible would point a worker at the wrong answer; My Work
      // still lists the whole array, so nothing is hidden by declining.
      final session = await sessionWith(
        payload: {
          'households': [
            {'n': 1}
          ]
        },
        serverErrors: {'surveillance/some_new_signal': 'Unknown to this build.'},
      );
      expect(session.serverIssuesIn(session.doc.sections.single), isEmpty);
    });

    test('a record that was never refused costs nothing', () async {
      final session = await sessionWith(payload: const {}, serverErrors: const {});
      expect(session.serverIssuesIn(session.doc.sections.single), isEmpty);
    });
  });

  group('the shared code set the divergence check compares against', () {
    // The divergence path itself is tested where it runs — see
    // push_service_test.dart, "a rejection on a cross-check the device also
    // implements". What belongs here is its one static input.
    //
    // An earlier version of this file wrote a diagnostics entry by hand and
    // asserted its shape, which proved the buffer works and nothing about the
    // rejection path. Deleted rather than kept: a test that cannot fail for the
    // reason it names is worse than no test, because it reads as coverage.
    test('is derived from the codes themselves, so a new rule cannot be missed',
        () {
      expect(kCampaignCrossCheckCodes, hasLength(12));
      expect(
          kCampaignCrossCheckCodes,
          containsAll(<String>[
            CrossCheckCode.noHouseholds,
            CrossCheckCode.negativeCount,
            CrossCheckCode.immunizedExceedsU5,
            CrossCheckCode.vialsExceedReceived,
            CrossCheckCode.unknownVaccine,
            CrossCheckCode.revisitFieldsWithoutRevisit,
            CrossCheckCode.revisitDateRequired,
            // REP-07 v2, backend phase 47 — the door-side card and the sites.
            CrossCheckCode.zeroDoseExceedsImmunized,
            CrossCheckCode.missedExceedsUnimmunized,
            CrossCheckCode.missedReasonRequired,
            CrossCheckCode.unknownSiteType,
            CrossCheckCode.revisitUnknownHousehold,
          ]));
    });
  });

  group('the stored rejection survives a round trip', () {
    test('errors[] as written by push is readable as path → message', () async {
      final db = AppDatabase.forTesting();
      addTearDown(db.close);
      final errors = [
        {
          'code': CrossCheckCode.immunizedExceedsU5,
          'path': 'households/22/children_immunized',
          'message': 'Immunized cannot exceed children under 5 in household 23.',
        },
        // No path: cannot be placed on a field, and must not become one.
        {'code': 'SCHEMA_UNKNOWN', 'message': 'This instance has no such form.'},
      ];
      await db.into(db.submissions).insert(SubmissionsCompanion.insert(
            id: 'sub-1',
            toolCode: 'rep07_tally',
            formVersion: 1,
            payloadJson: '{}',
            state: SubmissionState.needsAttention.name,
            capturedAt: DateTime.utc(2026, 8, 3),
            seq: 1,
            updatedAt: DateTime.utc(2026, 8, 3),
            attentionDetailJson: Value(jsonEncode(errors)),
          ));

      final row = await db.select(db.submissions).getSingle();
      final decoded = jsonDecode(row.attentionDetailJson!) as List;
      final placeable = {
        for (final e in decoded)
          if ((e as Map)['path'] != null) e['path'] as String: e['message'] as String,
      };
      expect(placeable.keys, ['households/22/children_immunized']);
    });
  });
}
