import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/features/stakeholders/domain/quadrant.dart';

/// The Influence–Interest derivation, against the **server's own truth table**
/// (BUILD_PLAN 6.5, M-MOB05 contract).
///
/// The cases below are `modules/mobilization/tests/test_quadrant.py` in the
/// backend repo, case for case, including its fallback test. Two clients
/// deriving the same stakeholder differently is the failure this guards: the
/// device files the person under one quadrant in the community list, the
/// server files them under another in the supervisor's matrix, and nothing
/// anywhere reports a conflict.
void main() {
  group('derive — the four combinations', () {
    const cases = <(String, String, Quadrant)>[
      ('high', 'high', Quadrant.q1KeyPlayers),
      ('high', 'low', Quadrant.q2KeepSatisfied),
      ('low', 'high', Quadrant.q3KeepInformed),
      ('low', 'low', Quadrant.q4Monitor),
    ];

    for (final (influence, interest, expected) in cases) {
      test('$influence influence × $interest interest → ${expected.code}', () {
        expect(Quadrant.derive(influence, interest), expected);
      });
    }
  });

  test('the codes are the ones the server stores', () {
    // Filter chips, exports and any future stakeholder stream all key off
    // these strings; a rename here is a silent data mismatch, not a compile
    // error, so they are pinned.
    expect(
      Quadrant.values.map((q) => q.code),
      ['q1_key_players', 'q2_keep_satisfied', 'q3_keep_informed', 'q4_monitor'],
    );
  });

  test('unknown levels fall back to Monitor, as the server does', () {
    expect(Quadrant.derive('bogus', 'bogus'), Quadrant.q4Monitor);
    expect(Quadrant.derive(null, null), Quadrant.q4Monitor);
    expect(Quadrant.derive('high', null), Quadrant.q4Monitor);
    // A level arriving as something other than a string (a boolean written by
    // a future document, say) must not throw mid-capture.
    expect(Quadrant.derive(true, 1), Quadrant.q4Monitor);
  });

  test('fromCode round-trips, and an unknown code is Monitor', () {
    for (final quadrant in Quadrant.values) {
      expect(Quadrant.fromCode(quadrant.code), quadrant);
    }
    expect(Quadrant.fromCode('q9_invented'), Quadrant.q4Monitor);
    expect(Quadrant.fromCode(null), Quadrant.q4Monitor);
  });

  group('maybeDerive — what the capture screen shows', () {
    test('says nothing until both levels are answered', () {
      // The total derivation answers "Monitor" for an empty form. Showing
      // that to a worker who has classified nobody would be a lie the screen
      // tells before they have said anything.
      expect(Quadrant.maybeDerive(null, null), isNull);
      expect(Quadrant.maybeDerive('high', null), isNull);
      expect(Quadrant.maybeDerive(null, 'low'), isNull);
    });

    test('agrees with derive once both are answered', () {
      expect(Quadrant.maybeDerive('high', 'high'), Quadrant.q1KeyPlayers);
      expect(Quadrant.maybeDerive('low', 'low'), Quadrant.q4Monitor);
    });
  });
}
