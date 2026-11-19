/// The Influence–Interest quadrant (MOB-05, M-MOB05-020).
///
/// Derived, never captured. The published MOB-05 document is
/// `additionalProperties: false` and declares no `quadrant` property, so the
/// device must not put one in the payload — the server derives its own from
/// `influence_level` × `interest_level` when it materializes the stakeholder.
/// What this file decides is what the *worker* sees while capturing, and what
/// the local stakeholder mirror files the record under.
///
/// The derivation is therefore a copy of a server rule, and copies drift:
/// `test/core/quadrant_test.dart` holds the backend's own truth table
/// (`modules/mobilization/tests/test_quadrant.py`) verbatim so a change on
/// either side shows up as a red test rather than as two clients disagreeing
/// about the same stakeholder.
library;

enum Quadrant {
  /// High influence, high interest.
  q1KeyPlayers('q1_key_players'),

  /// High influence, low interest.
  q2KeepSatisfied('q2_keep_satisfied'),

  /// Low influence, high interest.
  q3KeepInformed('q3_keep_informed'),

  /// Low influence, low interest — and the fallback for anything unknown.
  q4Monitor('q4_monitor');

  const Quadrant(this.code);

  /// The server's `Quadrant.value`; what the mirror stores and filters on.
  final String code;

  static Quadrant fromCode(String? code) =>
      values.firstWhere((q) => q.code == code, orElse: () => q4Monitor);

  /// Total derivation, matching `QuadrantService.derive` including its
  /// fallback: a pair that is not one of the four High/Low combinations is
  /// Monitor, never an error.
  ///
  /// Use [maybeDerive] for anything the worker sees — a form with neither
  /// level answered yet must not claim the stakeholder is one to monitor.
  static Quadrant derive(Object? influence, Object? interest) =>
      switch ((influence, interest)) {
        ('high', 'high') => q1KeyPlayers,
        ('high', 'low') => q2KeepSatisfied,
        ('low', 'high') => q3KeepInformed,
        _ => q4Monitor,
      };

  /// The quadrant once both levels are answered, otherwise null.
  static Quadrant? maybeDerive(Object? influence, Object? interest) =>
      (influence == null || interest == null)
          ? null
          : derive(influence, interest);
}

/// The four levels of the two axes, as the option lists code them.
abstract final class InfluenceInterest {
  static const high = 'high';
  static const low = 'low';

  /// Payload properties the quadrant is derived from — named here so the
  /// capture augmentation and the mirror agree on one spelling.
  static const influenceProperty = 'influence_level';
  static const interestProperty = 'interest_level';
}
