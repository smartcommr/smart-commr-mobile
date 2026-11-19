import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/features/capture/domain/form_schema_doc.dart';
import 'package:smart_commr/features/reporting/data/tally_source.dart';
import 'package:smart_commr/features/reporting/presentation/campaign_augmentation.dart';
import 'package:smart_commr/features/schedule/data/dip_day_repository.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

/// Which field a cross-check violation lands on (BUILD_PLAN 10.4, M-REP-002).
///
/// The widget suite proves the journey for REP-07 — refused at Submit, sentence on
/// the offending household. This proves the *routing* underneath it, for both
/// tools and for every container shape, without pumping a screen: a violation must
/// reach the one field that broke it and no other, because that is what turns a
/// refusal into something a worker can act on.
void main() {
  late AppDatabase db;
  late CampaignAugmentation aug;
  late AppLocalizations l10n;

  setUp(() async {
    db = AppDatabase.forTesting();
    aug = CampaignAugmentation(DipDayRepository(db), DipGeoNames(db), TallySourceRepository(db));
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });
  tearDown(() => db.close());

  FieldSpec field(String property) => FieldSpec(
        id: property,
        property: property,
        widget: FieldWidget.integer,
        required: false,
      );

  String? blocker(String property, Map<String, dynamic> scope) =>
      aug.blocks(field(property), scope, l10n);

  group('REP-07', () {
    test('immunized exceeding under-5 lands on immunized, not on under-5', () {
      final household = <String, dynamic>{
        'n': 23,
        'children_u5': 4,
        'children_immunized': 5,
      };
      expect(blocker('children_immunized', household),
          'Immunized cannot exceed children under 5 in household 23.');
      // The other half, and the one that makes the message useful: the field that
      // is *fine* must stay silent, or both steppers wear the same complaint and
      // neither points anywhere.
      expect(blocker('children_u5', household), isNull);
    });

    test('an end-of-house counter is addressed inside its own group', () {
      // `out_of_house/streets` — a map container, not a list. Getting the wrapper
      // wrong here produces the right code against the wrong field.
      expect(blocker('streets', {'streets': -1}),
          'Children immunized on streets cannot be negative.');
      expect(blocker('parks', {'streets': -1, 'parks': 0}), isNull);
    });

    test('a vaccine row names the vaccine it is about', () {
      final row = <String, dynamic>{
        'vaccine': 'nopv2',
        'vials_received': 6,
        'vials_used': 5,
        'vials_returned': 3,
      };
      expect(
          blocker('vials_used', row),
          'Vials used plus returned (5 + 3) cannot exceed vials received (6) '
          'for nOPV2.');
      expect(blocker('vials_received', row), isNull);
      expect(blocker('vials_returned', row), isNull);
    });

    test('an empty tally is addressed at the repeatable itself', () {
      // `households` has no container: its scope *is* the payload, so the
      // emptiness rule is asked about the real thing rather than a slice.
      expect(blocker('households', {'households': const []}),
          'Record at least one household before submitting the tally.');
    });
  });

  group('REP-06', () {
    test('revisit details on a row never revisited are refused per field', () {
      final row = <String, dynamic>{
        'household_number': '12',
        'revisited': 'no',
        'revisit_date': '2026-08-04',
        'children_immunized_on_revisit': 2,
      };
      const expected =
          "Revisit details are only recorded once 'Revisited' is Yes — "
          'household 12.';
      // Each populated field reports separately, so a worker clearing them knows
      // which ones they are — that is what the corpus pins, not one summary.
      expect(blocker('revisit_date', row), expected);
      expect(blocker('children_immunized_on_revisit', row), expected);
      // Untouched revisit fields say nothing.
      expect(blocker('children_not_immunized', row), isNull);
      expect(blocker('who_intervened', row), isNull);
    });

    test('a revisited row with no date is asked for the date', () {
      expect(
          blocker('revisit_date',
              {'household_number': '7', 'revisited': 'yes', 'revisit_date': ''}),
          'Enter the revisit date for household 7 — it is marked revisited.');
    });

    test('an empty log is addressed at the rows repeatable', () {
      expect(blocker('rows', {'rows': const []}),
          'Add at least one household row before submitting.');
    });
  });

  test('a field no rule can name is declined without running the engine', () {
    // The cost gate. `blocks` is called for every field at every nesting level on
    // every rebuild, so the common answer has to be cheap.
    expect(blocker('recorder_name', {'recorder_name': 'M. Yusuf'}), isNull);
    expect(blocker('head_name', {'head_name': 'Sani Musa'}), isNull);
  });

  test('every addressable property is one a rule can actually reach', () {
    // Guards the gate against rot in the other direction: a property listed but
    // unreachable is harmless, one *missing* silently swallows a message. Checked
    // against the container map, which is derived from the same contract paths.
    for (final property in CampaignAugmentation.addressable) {
      if (property == 'households' || property == 'rows') continue;
      expect(CampaignAugmentation.containerOf.containsKey(property), isTrue,
          reason: '$property is addressable but belongs to no container, so '
              'blocks() can never build a payload the engine understands');
    }
  });
}
