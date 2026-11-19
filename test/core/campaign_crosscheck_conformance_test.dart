import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/services/campaign_crosschecks.dart';

/// Campaign cross-check conformance harness (BUILD_PLAN 10.7, M-REP-002).
///
/// `test/golden/campaign_crosschecks/` is the backend's corpus, vendored verbatim
/// by `tool/sync_campaign_corpus.sh` — one fixture set, two implementations
/// (`modules/monitoring/crosschecks.py` and
/// `lib/core/services/campaign_crosschecks.dart`).
///
/// **Why a failure here is not a test problem.** The server runs these same rules
/// at ingest (§7.4). If this file drifts laxer than the server, a worker's
/// finished tally comes back `rejected` for something the device could have
/// caught while they were still standing in the settlement. If it drifts
/// stricter, submit is blocked on a record the server would have accepted. So a
/// red test here means live records would misbehave — not that a fixture went
/// stale.
///
/// Never hand-edit a fixture. Re-vendor, then fix what this reports.
void main() {
  final dir = Directory('test/golden/campaign_crosschecks');
  final files = dir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.json'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  test('the corpus is present', () {
    // A floor, not a fixed count — the backend adds fixtures for new edges. A
    // *shrinking* corpus means a vendored fixture was lost, which would let a
    // rule regress in silence.
    expect(files, hasLength(greaterThanOrEqualTo(10)));
  });

  test('every rule in the contract is exercised by at least one fixture', () {
    // Guards the harness itself. Every assertion below is per-fixture, so a
    // corpus that quietly stopped covering a code would still be all green — the
    // failure mode where a passing suite means less than it appears to.
    final covered = <String>{};
    for (final file in files) {
      final fixture =
          jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      for (final v in (fixture['expected']['violations'] as List? ?? const [])) {
        covered.add((v as Map)['code'] as String);
      }
    }
    expect(
      covered,
      containsAll(<String>{
        CrossCheckCode.noHouseholds,
        CrossCheckCode.negativeCount,
        CrossCheckCode.immunizedExceedsU5,
        CrossCheckCode.vialsExceedReceived,
        CrossCheckCode.unknownVaccine,
        CrossCheckCode.revisitFieldsWithoutRevisit,
        CrossCheckCode.revisitDateRequired,
        // REP-07 v2 (backend phase 47), fixtures 07–12.
        CrossCheckCode.zeroDoseExceedsImmunized,
        CrossCheckCode.missedExceedsUnimmunized,
        CrossCheckCode.missedReasonRequired,
        CrossCheckCode.unknownSiteType,
        CrossCheckCode.revisitUnknownHousehold,
      }),
      reason: 'the vendored corpus no longer covers every rule the UI switches '
          'on — re-vendor before trusting this suite',
    );
  });

  group('every fixture reproduces the backend exactly', () {
    for (final file in files) {
      final name = file.uri.pathSegments.last;

      test(name, () {
        final fixture =
            jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        final tool = fixture['tool'] as String;
        final payload = (fixture['payload'] as Map).cast<String, Object?>();
        final expected = (fixture['expected'] as Map).cast<String, Object?>();

        final actual = switch (tool) {
          'rep07_tally' => checkTally(payload),
          'rep06_noncompliance' => checkNoncompliance(payload),
          _ => fail('fixture $name names an unknown tool "$tool"'),
        };

        // Compared as a list, not a set: order is the contract. It decides which
        // problem the worker is sent to first, and the server orders the same way
        // — a record whose first violation differs between the two would send the
        // worker and the reviewer to different fields.
        final want = [
          for (final v in (expected['violations'] as List? ?? const []))
            CrossCheckViolation(
              code: (v as Map)['code'] as String,
              path: v['path'] as String,
              message: v['message'] as String,
            ),
        ];

        expect(actual, equals(want),
            reason: 'code, path, message and order must all match '
                '${file.path}\n  ours:   $actual\n  theirs: $want');

        // Asserted separately from the list so an empty-vs-absent mistake in a
        // fixture cannot make a "valid" case pass by accident.
        expect(actual.isEmpty, expected['valid'],
            reason: '`valid` disagrees with the violation list');
      });
    }
  });

  group('cases the corpus does not pin, held to the server\'s own code', () {
    // The corpus is the contract for what it covers. These are branches
    // `crosschecks.py` has that no fixture reaches — they are ported from the
    // reference implementation, so they are pinned here rather than left to be
    // discovered by a rejection in the field.

    test('a bool is not a counter — guinea_worm_seen must not read as 1', () {
      // `surveillance` carries a checkbox beside a counter, and Python's
      // `int(True)` is 1. A port that used a permissive numeric coercion would
      // silently treat the checkbox as a count and never fail a fixture,
      // because no fixture sets it negative.
      final violations = checkTally({
        'households': [
          {'n': 1, 'children_u5': 1, 'children_immunized': 1}
        ],
        'surveillance': {'afp_cases_seen': 0, 'guinea_worm_seen': true},
      });
      expect(violations, isEmpty);
    });

    test('a negative revisit counter is caught, with its own label', () {
      final violations = checkNoncompliance({
        'rows': [
          {
            'household_number': '12',
            'revisited': 'yes',
            'revisit_date': '2026-08-04',
            'children_not_immunized': -1,
          }
        ],
      });
      expect(violations, [
        const CrossCheckViolation(
          code: CrossCheckCode.negativeCount,
          path: 'rows/0/children_not_immunized',
          message: 'Children not immunized cannot be negative in household 12.',
        ),
      ]);
    });

    test('an unnumbered row falls back to its position, but "0" does not', () {
      // Mirrors Python's `or`: `""` is falsy so the label becomes the position,
      // while the *string* "0" is truthy and keeps itself. Converting to a
      // string before testing falsiness — the obvious way to write it — would
      // collapse these two into one answer.
      final blank = checkNoncompliance({
        'rows': [
          {'household_number': '', 'revisited': 'yes'}
        ],
      });
      expect(blank.single.message, contains('household 1 '));

      final zero = checkNoncompliance({
        'rows': [
          {'household_number': '0', 'revisited': 'yes'}
        ],
      });
      expect(zero.single.message, contains('household 0 '));
    });

    test('a revisit field set to zero still counts as a revisit detail', () {
      // `_answered` treats 0 as answered. A worker who typed 0 and then set
      // Revisited back to No has left a revisit detail behind, and the server
      // will say so — M-REP-003's "locked fields must be cleared, not hidden".
      final violations = checkNoncompliance({
        'rows': [
          {
            'household_number': '5',
            'revisited': 'no',
            'children_immunized_on_revisit': 0,
          }
        ],
      });
      expect(violations.single.code,
          CrossCheckCode.revisitFieldsWithoutRevisit);
      expect(violations.single.path, 'rows/0/children_immunized_on_revisit');
    });

    test('`revisited` is accepted as an option code or as a bool', () {
      Map<String, Object?> rowWith(Object? revisited) => {
            'rows': [
              {'household_number': '9', 'revisited': revisited}
            ],
          };
      // Every truthy spelling must demand a revisit date…
      for (final yes in <Object?>[true, 'yes', 'YES', ' Yes ', 'y', 'true']) {
        expect(checkNoncompliance(rowWith(yes)).single.code,
            CrossCheckCode.revisitDateRequired,
            reason: 'revisited=$yes should read as yes');
      }
      // …and every falsy one must not.
      for (final no in <Object?>[false, 'no', '', null, 'maybe']) {
        expect(checkNoncompliance(rowWith(no)), isEmpty,
            reason: 'revisited=$no should not read as yes');
      }
    });

    test('a blank vaccine code is neither unknown nor named in a message', () {
      // An empty row is the schema's problem, not this engine's: it must not
      // raise UNKNOWN_VACCINE for a box nobody filled. If a *different* rule
      // fires on the same row, the vaccine is called "this vaccine".
      final violations = checkTally({
        'households': [
          {'n': 1, 'children_u5': 1, 'children_immunized': 1}
        ],
        'vaccine_accountability': [
          {'vaccine': '', 'vials_received': 1, 'vials_used': -1}
        ],
      });
      expect(violations.map((v) => v.code),
          isNot(contains(CrossCheckCode.unknownVaccine)));
      expect(violations.single.message,
          'Vials used cannot be negative for this vaccine.');
    });

    test('an absent vials figure reads as zero rather than skipping the check',
        () {
      // Half-filled rows still have to balance: 5 used against 4 received is a
      // violation even though `vials_returned` was never typed.
      final violations = checkTally({
        'households': [
          {'n': 1, 'children_u5': 1, 'children_immunized': 1}
        ],
        'vaccine_accountability': [
          {'vaccine': 'bopv', 'vials_received': 4, 'vials_used': 5}
        ],
      });
      expect(violations.single.code, CrossCheckCode.vialsExceedReceived);
      expect(violations.single.message,
          'Vials used plus returned (5 + 0) cannot exceed vials received (4) for bOPV.');
    });

    test('an empty payload is refused the same way on both sides', () {
      expect(checkTally(const {}).single.code, CrossCheckCode.noHouseholds);
      expect(checkNoncompliance(const {}).single.code,
          CrossCheckCode.noHouseholds);
    });

    test('the end-of-day groups come out in their own declared order', () {
      // The sibling of the gap below, found the same way: reversing
      // `_tallyGroupCounters` changed no fixture, because none has negatives in
      // both `out_of_house` and `zero_dose`. Order across the whole tail —
      // out_of_house → zero_dose → surveillance — was therefore unpinned.
      //
      // Expected output taken by running `crosschecks.py` on this payload.
      expect(
        checkTally(const {
          'households': [
            {'n': 1, 'children_u5': 1, 'children_immunized': 1}
          ],
          'out_of_house': {'streets': -1, 'social_events': -2},
          'zero_dose': {'months_0_11': -3, 'months_12_59': -4},
          'surveillance': {'afp_cases_seen': -5},
        }).map((v) => v.path),
        const [
          'out_of_house/streets',
          'out_of_house/social_events',
          'zero_dose/months_0_11',
          'zero_dose/months_12_59',
          'surveillance/afp_cases_seen',
        ],
      );
    });

    test('two negative counters in one household come out in field order', () {
      // A gap the corpus leaves open, found by mutation-testing the harness:
      // reversing `_tallyHouseholdCounters` changed nothing, because no fixture
      // has both counters negative in the same household. So sibling order
      // inside a household was unpinned — the corpus only pins order *across*
      // sections.
      //
      // Expected output taken by running `crosschecks.py` on this exact payload,
      // not by reading it.
      expect(
        checkTally(const {
          'households': [
            {'n': 7, 'children_u5': -2, 'children_immunized': -3}
          ]
        }),
        const [
          CrossCheckViolation(
            code: CrossCheckCode.negativeCount,
            path: 'households/0/children_u5',
            message: 'Children under 5 cannot be negative in household 7.',
          ),
          CrossCheckViolation(
            code: CrossCheckCode.negativeCount,
            path: 'households/0/children_immunized',
            message: 'Immunized children cannot be negative in household 7.',
          ),
        ],
      );
    });
  });

  group('the one deliberate divergence: this engine is total', () {
    // Verified against `crosschecks.py` directly: on a structurally wrong
    // payload — `households` a string, or a list holding a string — the
    // reference raises `AttributeError`. This port coerces instead and returns
    // violations.
    //
    // Kept rather than matched, because matching would mean throwing out of the
    // submit path. On the server an unhandled raise is a 500 the reviewer never
    // sees; on the device it would be an exception between a worker and the
    // Submit button, with a finished day's work behind it. Neither platform can
    // actually reach these inputs — the JSON Schema validates before either
    // engine runs, and on device the payload comes from our own renderer, whose
    // repeatable groups only ever produce maps — so this is a guard on an
    // unreachable branch, not a difference in the rules.
    //
    // It is asserted anyway, in its own group and under its own name, because
    // the moment it sat inside "held to the server's own code" the group title
    // was a false claim.

    test('a wrongly-typed container reads as absent instead of throwing', () {
      expect(
          checkTally(const {
            'households': 'not a list',
            'out_of_house': 'not a map',
          }).single.code,
          CrossCheckCode.noHouseholds);
    });

    test('unusable household entries are skipped, not fatal', () {
      // Returns *no* violations, which is worth stating plainly: a payload this
      // shape would be accepted here and then break the server. That is
      // tolerable only because the schema gate makes it unreachable — if a
      // future change lets unvalidated payloads reach this engine, this is the
      // assertion that has to be revisited first.
      expect(
          checkTally(const {
            'households': [null, 'not a map']
          }),
          isEmpty);
    });
  });
}
