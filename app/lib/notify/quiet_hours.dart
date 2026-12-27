/// Quiet hours (issue #783, spec #765): a per-device daily interval during
/// which the bridge fan-out suppresses push, for **all** kinds including
/// `highPriority`. The schedule is explicit — an interval plus an IANA
/// timezone — so overnight intervals and DST are unambiguous: the bridge
/// evaluates the interval in the device's timezone at send time, never in
/// the host's local time.
///
/// Persisted client-side through the settings/device-registration path and
/// sent to the bridge on registration; the bridge decides delivery. A
/// suppressed event is not replayed later: quiet hours suppress only the
/// push attempt, before any `DeliveryPlan.attempt` is built.
class QuietHours {
  const QuietHours({
    required this.enabled,
    required this.startMinutes,
    required this.endMinutes,
    required this.timezone,
  });

  /// Whether the interval suppresses push at all (off by default).
  final bool enabled;

  /// Start of the interval, minutes since midnight in [timezone]
  /// (0–1439). Inclusive.
  final int startMinutes;

  /// End of the interval, minutes since midnight in [timezone]
  /// (0–1439). Exclusive. `startMinutes > endMinutes` is an overnight
  /// interval wrapping midnight; `startMinutes == endMinutes` is empty.
  final int endMinutes;

  /// The IANA timezone the interval is expressed in (one of
  /// [knownTimezones]).
  final String timezone;

  /// The default schedule: disabled, 22:00–07:00 UTC.
  static const QuietHours defaultQuietHours = QuietHours(
    enabled: false,
    startMinutes: 22 * 60,
    endMinutes: 7 * 60,
    timezone: 'UTC',
  );

  /// Timezones whose DST rules this module can evaluate without a tz
  /// database. Registration rejects anything else, so a schedule is never
  /// evaluated against a guessed offset.
  static const List<String> knownTimezones = [
    'UTC',
    'Europe/Paris',
    'Europe/London',
    'Europe/Berlin',
    'America/New_York',
    'America/Toronto',
    'America/Chicago',
    'America/Denver',
    'America/Los_Angeles',
    'America/Mexico_City',
    'Asia/Tokyo',
    'Asia/Shanghai',
    'Australia/Sydney',
    'Pacific/Auckland',
  ];

  static bool isKnownTimezone(String timezone) =>
      knownTimezones.contains(timezone);

  /// Parses `HH:mm` into minutes since midnight, or `null` when malformed.
  static int? parseTimeOfDay(String value) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(value.trim());
    if (match == null) return null;
    final hour = int.parse(match[1]!);
    final minute = int.parse(match[2]!);
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
    return hour * 60 + minute;
  }

  /// Formats minutes since midnight as `HH:mm`.
  static String formatTimeOfDay(int minutes) {
    final clamped = minutes % (24 * 60);
    final hour = clamped ~/ 60;
    final minute = clamped % 60;
    return '${hour.toString().padLeft(2, '0')}:'
        '${minute.toString().padLeft(2, '0')}';
  }

  /// Whether [instant] falls inside the interval in [timezone]. The
  /// instant is taken as UTC; the zone's offset (standard or DST) at that
  /// instant converts it to local wall-clock minutes.
  bool isQuietAt(DateTime instant) {
    if (!enabled || startMinutes == endMinutes) return false;
    final localMinutes = _localMinutesOfDay(instant.toUtc());
    if (startMinutes < endMinutes) {
      return localMinutes >= startMinutes && localMinutes < endMinutes;
    }
    // Overnight: from start through midnight to end.
    return localMinutes >= startMinutes || localMinutes < endMinutes;
  }

  int _localMinutesOfDay(DateTime utc) {
    final offset = _offsetMinutesAt(utc);
    final shifted = utc.add(Duration(minutes: offset));
    return shifted.hour * 60 + shifted.minute;
  }

  /// The zone's UTC offset (minutes) in force at [utc]: the offset of the
  /// most recent DST transition at or before [utc] (standard when there
  /// is none yet). Transitions are defined in local wall-clock time, so
  /// each is converted with the offset in force *before* it.
  int _offsetMinutesAt(DateTime utc) {
    final rule = _zoneRules[timezone];
    if (rule == null ||
        rule.dst == null ||
        rule.start == null ||
        rule.end == null) {
      return rule?.standard ?? 0;
    }
    final transitions = <(DateTime, bool)>[]; // (utc instant, isStart)
    for (final year in [utc.year - 1, utc.year, utc.year + 1]) {
      transitions.add((_transitionUtc(year, rule.start!, rule.standard), true));
      transitions.add((_transitionUtc(year, rule.end!, rule.dst!), false));
    }
    transitions.sort((a, b) => a.$1.compareTo(b.$1));
    var offset = rule.standard;
    for (final (instant, isStart) in transitions) {
      if (instant.isAfter(utc)) break;
      offset = isStart ? rule.dst! : rule.standard;
    }
    return offset;
  }

  /// The UTC instant of [rule]'s transition in [year], given the offset
  /// in force before it.
  static DateTime _transitionUtc(int year, _TransitionRule rule, int before) {
    final day = _nthWeekdayDay(year, rule.month, rule.nth, rule.weekday);
    return DateTime.utc(
      year,
      rule.month,
      day,
      rule.hour,
    ).subtract(Duration(minutes: before));
  }

  /// The day-of-month of the [nth] [weekday] (1=Mon … 7=Sun) of
  /// [month], or the last one when [nth] is -1.
  static int _nthWeekdayDay(int year, int month, int nth, int weekday) {
    if (nth == -1) {
      var day = DateTime.utc(year, month + 1, 0).day; // last day of month
      while (DateTime.utc(year, month, day).weekday != weekday) {
        day--;
      }
      return day;
    }
    var day = 1;
    while (DateTime.utc(year, month, day).weekday != weekday) {
      day++;
    }
    return day + (nth - 1) * 7;
  }

  /// Parses a wire shape `{"enabled":…, "start":"HH:mm", "end":"HH:mm",
  /// "timezone":…}`, or `null` when malformed (unknown timezone, bad
  /// times, non-bool enabled). Tolerant reads degrade to `null`.
  static QuietHours? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final enabled = raw['enabled'];
    final start = raw['start'];
    final end = raw['end'];
    final timezone = raw['timezone'];
    if (enabled is! bool || start is! String || end is! String) return null;
    if (timezone is! String || !isKnownTimezone(timezone)) return null;
    final startMinutes = parseTimeOfDay(start);
    final endMinutes = parseTimeOfDay(end);
    if (startMinutes == null || endMinutes == null) return null;
    return QuietHours(
      enabled: enabled,
      startMinutes: startMinutes,
      endMinutes: endMinutes,
      timezone: timezone,
    );
  }

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'start': formatTimeOfDay(startMinutes),
    'end': formatTimeOfDay(endMinutes),
    'timezone': timezone,
  };

  QuietHours copyWith({
    bool? enabled,
    int? startMinutes,
    int? endMinutes,
    String? timezone,
  }) => QuietHours(
    enabled: enabled ?? this.enabled,
    startMinutes: startMinutes ?? this.startMinutes,
    endMinutes: endMinutes ?? this.endMinutes,
    timezone: timezone ?? this.timezone,
  );

  @override
  bool operator ==(Object other) =>
      other is QuietHours &&
      other.enabled == enabled &&
      other.startMinutes == startMinutes &&
      other.endMinutes == endMinutes &&
      other.timezone == timezone;

  @override
  int get hashCode => Object.hash(enabled, startMinutes, endMinutes, timezone);

  @override
  String toString() =>
      'QuietHours(enabled: $enabled, ${formatTimeOfDay(startMinutes)}–'
      '${formatTimeOfDay(endMinutes)} $timezone)';
}

/// One DST transition rule: the [nth] occurrence of [weekday] (1=Mon …
/// 7=Sun, -1 = last) of [month], at local wall-clock [hour].
class _TransitionRule {
  const _TransitionRule(this.month, this.nth, this.weekday, this.hour);
  final int month;
  final int nth;
  final int weekday;
  final int hour;
}

class _ZoneRule {
  const _ZoneRule(this.standard, this.dst, this.start, this.end);
  final int standard;
  final int? dst;
  final _TransitionRule? start;
  final _TransitionRule? end;
}

const _usStart = _TransitionRule(3, 2, 7, 2); // second Sunday of March
const _usEnd = _TransitionRule(11, 1, 7, 2); // first Sunday of November
const _euStart = _TransitionRule(3, -1, 7, 2); // last Sunday of March
const _euEnd = _TransitionRule(10, -1, 7, 2); // last Sunday of October

final Map<String, _ZoneRule> _zoneRules = {
  'UTC': const _ZoneRule(0, null, null, null),
  'Europe/Paris': const _ZoneRule(60, 120, _euStart, _euEnd),
  'Europe/Berlin': const _ZoneRule(60, 120, _euStart, _euEnd),
  'Europe/London': const _ZoneRule(
    0,
    60,
    _TransitionRule(3, -1, 7, 1),
    _TransitionRule(10, -1, 7, 1),
  ),
  'America/New_York': const _ZoneRule(-300, -240, _usStart, _usEnd),
  'America/Toronto': const _ZoneRule(-300, -240, _usStart, _usEnd),
  'America/Chicago': const _ZoneRule(-360, -300, _usStart, _usEnd),
  'America/Denver': const _ZoneRule(-420, -360, _usStart, _usEnd),
  'America/Los_Angeles': const _ZoneRule(-480, -420, _usStart, _usEnd),
  'America/Mexico_City': const _ZoneRule(-360, null, null, null),
  'Asia/Tokyo': const _ZoneRule(540, null, null, null),
  'Asia/Shanghai': const _ZoneRule(480, null, null, null),
  'Australia/Sydney': const _ZoneRule(
    600,
    660,
    _TransitionRule(10, 1, 7, 2),
    _TransitionRule(4, 1, 7, 3),
  ),
  'Pacific/Auckland': const _ZoneRule(
    720,
    780,
    _TransitionRule(9, -1, 7, 2),
    _TransitionRule(4, 1, 7, 3),
  ),
};
