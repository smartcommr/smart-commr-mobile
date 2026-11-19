import 'dart:math';

/// Retry spacing for the push path (BUILD_PLAN 5.2).
///
/// Shaped for the field, not for a data centre. A worker walking out of a dead
/// spot wants the first retry to be quick; a worker who is going to be offline
/// all afternoon wants the radio left alone. So the first step is seconds and
/// the ceiling is half an hour — long enough to be cheap, short enough that a
/// handset back on a network is never more than 30 minutes from draining.
///
/// Jitter matters here for a reason that is easy to miss: a whole team leaves
/// the same field site at the same time and hits the same tower. Without
/// jitter their retries line up forever.
class Backoff {
  const Backoff({
    this.first = const Duration(seconds: 15),
    this.factor = 4,
    this.ceiling = const Duration(minutes: 30),
    this.jitter = 0.25,
  });

  /// Delay after the first failure.
  final Duration first;

  /// Multiplier per additional failure.
  final int factor;

  /// Longest a retry is ever deferred.
  final Duration ceiling;

  /// Fraction of the delay randomised either way (0.25 = ±25%).
  final double jitter;

  /// Delay after [attempt] consecutive failures (1 = the first failure).
  Duration delayFor(int attempt, {Random? random}) {
    if (attempt < 1) return Duration.zero;

    // Grow by repeated multiplication rather than pow(): a device that has
    // been failing for days must not overflow its way to a negative delay.
    var micros = first.inMicroseconds;
    final ceilingMicros = ceiling.inMicroseconds;
    for (var i = 1; i < attempt && micros < ceilingMicros; i++) {
      micros *= factor;
    }
    if (micros > ceilingMicros) micros = ceilingMicros;

    final rng = random ?? Random();
    final spread = (micros * jitter).round();
    final offset = spread == 0 ? 0 : rng.nextInt(spread * 2 + 1) - spread;
    final jittered = micros + offset;
    return Duration(microseconds: jittered < 0 ? 0 : jittered);
  }
}
