import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/services/campaign_crosschecks.dart';

/// The derived household mark (backend phase 47) and the v2 rules' edges the
/// corpus does not need a fixture each for. The corpus (`campaign_crosscheck_
/// conformance_test.dart`) is the contract; this pins the handset-only surface
/// built on it — the badge on the card.
void main() {
  group('householdMark mirrors crosschecks.household_mark', () {
    test('√ when every under-5 was immunized', () {
      expect(householdMark({'children_u5': 3, 'children_immunized': 3}), ['√']);
    });
    test('— when the household had no under-5s', () {
      expect(householdMark({'children_u5': 0, 'children_immunized': 0}), ['—']);
    });
    test('nothing on a partly immunized v1 card that recorded no reason', () {
      expect(householdMark({'children_u5': 3, 'children_immunized': 2}), isEmpty);
    });
    test('R for a child absent, N for non-compliance, both when both', () {
      expect(householdMark({'children_u5': 3, 'children_immunized': 2, 'children_absent': 1}), ['R']);
      expect(householdMark({'children_u5': 3, 'children_immunized': 2, 'children_noncompliant': 1}), ['N']);
      expect(
        householdMark({'children_u5': 3, 'children_immunized': 1, 'children_absent': 1, 'children_noncompliant': 1}),
        ['N', 'R'],
      );
    });
    test('Rx once a revisit resolved it — and only then', () {
      const card = {'children_u5': 3, 'children_immunized': 2, 'children_absent': 1};
      expect(householdMark(card, {'revisited': 'yes', 'children_immunized_on_revisit': 1}), ['Rx']);
      expect(householdMark(card, {'revisited': 'yes', 'children_immunized_on_revisit': 0}), ['R']);
      expect(householdMark(card, {'revisited': 'no'}), ['R']);
    });
  });

  group('v2 rules skip a v1 card', () {
    test('a two-counter card raises none of the door-side rules', () {
      final violations = checkTally({
        'households': [
          {'n': 1, 'children_u5': 4, 'children_immunized': 2},
        ],
      });
      expect(violations, isEmpty);
    });
    test('a v2 card with the arithmetic right is clean', () {
      final violations = checkTally({
        'households': [
          {
            'n': 1, 'children_u5': 4, 'children_immunized': 2, 'zero_dose_0_11': 1, 'zero_dose_12_59': 1,
            'children_absent': 1, 'children_noncompliant': 1, 'absent_reason_code': 'farm', 'noncompliance_reason_code': 'child_sick',
          },
        ],
        'out_of_house_sites': [
          {'n': 1, 'site_type': 'school', 'children_immunized': 5},
        ],
        'revisits': [
          {'household_number': '1', 'revisited': 'yes', 'revisit_date': '2026-09-19', 'children_immunized_on_revisit': 1},
        ],
      });
      expect(violations, isEmpty);
    });
    test('the site codes are the option list\'s', () {
      expect(knownSiteTypeCodes, containsAll(['street', 'motor_park', 'playground', 'school', 'water_point', 'social_event', 'other']));
    });
  });
}
