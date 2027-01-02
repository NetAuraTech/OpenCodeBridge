/// Exponential reconnect backoff for the Path A SSE connection (issue #950):
/// the delay doubles per failed attempt (1s, 2s, 4s, ...) and is capped at
/// [max] (60s by default). [reset] returns the schedule to [base] once a
/// connection proved healthy — a failure storm escalates, a recovered
/// connection retries from the top.
///
/// Pure Dart — unit-tested in test/backoff_test.dart.
library;

class ExponentialBackoff {
  ExponentialBackoff({
    this.base = const Duration(seconds: 1),
    this.max = const Duration(seconds: 60),
  }) : assert(base > Duration.zero),
       assert(max >= base);

  /// The first (and post-reset) delay.
  final Duration base;

  /// The cap: no delay ever exceeds this.
  final Duration max;

  int _attempts = 0;

  /// The delay for the next failed attempt, then advances the schedule.
  Duration next() {
    // Cap the shift so a long failure storm cannot overflow the int.
    final shift = _attempts >= 32 ? 32 : _attempts;
    _attempts++;
    final scaled = base * (1 << shift);
    return scaled > max ? max : scaled;
  }

  /// Return the schedule to [base] after a healthy connection.
  void reset() => _attempts = 0;

  /// How many [next] calls have been made since the last [reset].
  int get attempts => _attempts;
}
