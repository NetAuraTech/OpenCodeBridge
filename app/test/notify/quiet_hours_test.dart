import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/notify/quiet_hours.dart';

void main() {
  QuietHours hours({
    bool enabled = true,
    String start = '22:00',
    String end = '07:00',
    String timezone = 'UTC',
  }) => QuietHours(
    enabled: enabled,
    startMinutes: QuietHours.parseTimeOfDay(start)!,
    endMinutes: QuietHours.parseTimeOfDay(end)!,
    timezone: timezone,
  );

  DateTime utc(int year, int month, int day, int hour, [int minute = 0]) =>
      DateTime.utc(year, month, day, hour, minute);

  group('QuietHours interval', () {
    test('disabled never suppresses', () {
      expect(hours(enabled: false).isQuietAt(utc(2026, 1, 15, 23)), isFalse);
    });

    test('overnight interval covers late night and early morning', () {
      final q = hours();
      expect(q.isQuietAt(utc(2026, 1, 15, 22)), isTrue); // start inclusive
      expect(q.isQuietAt(utc(2026, 1, 15, 23, 30)), isTrue);
      expect(q.isQuietAt(utc(2026, 1, 16, 0)), isTrue);
      expect(q.isQuietAt(utc(2026, 1, 16, 6, 59)), isTrue);
      expect(q.isQuietAt(utc(2026, 1, 16, 7)), isFalse); // end exclusive
      expect(q.isQuietAt(utc(2026, 1, 15, 21, 59)), isFalse);
      expect(q.isQuietAt(utc(2026, 1, 15, 12)), isFalse);
    });

    test('daytime interval does not wrap', () {
      final q = hours(start: '09:00', end: '17:00');
      expect(q.isQuietAt(utc(2026, 1, 15, 9)), isTrue);
      expect(q.isQuietAt(utc(2026, 1, 15, 16, 59)), isTrue);
      expect(q.isQuietAt(utc(2026, 1, 15, 17)), isFalse);
      expect(q.isQuietAt(utc(2026, 1, 15, 23)), isFalse);
    });

    test('start == end is empty, not all-day', () {
      final q = hours(start: '22:00', end: '22:00');
      expect(q.isQuietAt(utc(2026, 1, 15, 22)), isFalse);
      expect(q.isQuietAt(utc(2026, 1, 15, 12)), isFalse);
    });
  });

  group('QuietHours timezone / DST', () {
    test('Europe/Paris: winter is UTC+1, summer is UTC+2', () {
      final q = hours(timezone: 'Europe/Paris');
      // Winter: 21:00 UTC = 22:00 CET -> quiet; 20:30 UTC = 21:30 -> not.
      expect(q.isQuietAt(utc(2026, 1, 15, 21)), isTrue);
      expect(q.isQuietAt(utc(2026, 1, 15, 20, 30)), isFalse);
      // Summer: 20:00 UTC = 22:00 CEST -> quiet; 19:30 UTC = 21:30 -> not.
      expect(q.isQuietAt(utc(2026, 7, 15, 20)), isTrue);
      expect(q.isQuietAt(utc(2026, 7, 15, 19, 30)), isFalse);
      // End boundary shifts with DST: 06:00 UTC = 07:00 CET (not quiet),
      // 05:00 UTC = 07:00 CEST (not quiet), 05:30 UTC = 07:30 CEST.
      expect(q.isQuietAt(utc(2026, 1, 16, 6)), isFalse);
      expect(q.isQuietAt(utc(2026, 7, 16, 5)), isFalse);
      expect(q.isQuietAt(utc(2026, 7, 16, 5, 30)), isFalse);
      expect(q.isQuietAt(utc(2026, 7, 16, 4, 30)), isTrue); // 06:30 CEST
    });

    test('DST start day (last Sunday of March) uses the new offset', () {
      final q = hours(timezone: 'Europe/Paris');
      // 2026-03-29: clocks jump 02:00 -> 03:00 CEST at 01:00 UTC.
      expect(q.isQuietAt(utc(2026, 3, 28, 20, 30)), isFalse); // 21:30 CET
      expect(q.isQuietAt(utc(2026, 3, 29, 20, 30)), isTrue); // 22:30 CEST
    });

    test('America/New_York: winter UTC-5, summer UTC-4', () {
      final q = hours(timezone: 'America/New_York');
      expect(q.isQuietAt(utc(2026, 1, 16, 3)), isTrue); // 22:00 EST
      expect(q.isQuietAt(utc(2026, 1, 16, 2, 30)), isFalse); // 21:30 EST
      expect(q.isQuietAt(utc(2026, 7, 16, 2)), isTrue); // 22:00 EDT
      expect(q.isQuietAt(utc(2026, 7, 16, 1, 30)), isFalse); // 21:30 EDT
    });

    test('Australia/Sydney: DST spans the new year (southern hemisphere)', () {
      final q = hours(timezone: 'Australia/Sydney');
      // January: AEDT UTC+11, 11:00 UTC = 22:00 -> quiet.
      expect(q.isQuietAt(utc(2026, 1, 15, 11)), isTrue);
      expect(q.isQuietAt(utc(2026, 1, 15, 10, 30)), isFalse); // 21:30
      // July: AEST UTC+10, 11:00 UTC = 21:00 -> not quiet; 12:00 -> 22:00.
      expect(q.isQuietAt(utc(2026, 7, 15, 11)), isFalse);
      expect(q.isQuietAt(utc(2026, 7, 15, 12)), isTrue);
    });

    test('a fixed-offset zone has no DST shift', () {
      final q = hours(timezone: 'Asia/Tokyo');
      expect(q.isQuietAt(utc(2026, 1, 15, 13)), isTrue); // 22:00 JST
      expect(q.isQuietAt(utc(2026, 7, 15, 13)), isTrue);
    });
  });

  group('QuietHours parsing / JSON', () {
    test('parseTimeOfDay accepts HH:mm and rejects the rest', () {
      expect(QuietHours.parseTimeOfDay('22:00'), 1320);
      expect(QuietHours.parseTimeOfDay('07:05'), 425);
      expect(QuietHours.parseTimeOfDay('24:00'), isNull);
      expect(QuietHours.parseTimeOfDay('22:60'), isNull);
      expect(QuietHours.parseTimeOfDay('22'), isNull);
      expect(QuietHours.parseTimeOfDay('ab:cd'), isNull);
    });

    test('formatTimeOfDay round-trips', () {
      expect(QuietHours.formatTimeOfDay(1320), '22:00');
      expect(QuietHours.formatTimeOfDay(425), '07:05');
    });

    test('toJson/fromJson round-trip', () {
      final q = hours(timezone: 'Europe/Paris');
      expect(QuietHours.fromJson(q.toJson()), q);
    });

    test('fromJson rejects malformed shapes and unknown zones', () {
      expect(QuietHours.fromJson(null), isNull);
      expect(QuietHours.fromJson('22:00'), isNull);
      expect(
        QuietHours.fromJson({
          'enabled': true,
          'start': '22:00',
          'end': '07:00',
          'timezone': 'Mars/Olympus',
        }),
        isNull,
      );
      expect(
        QuietHours.fromJson({
          'enabled': true,
          'start': '25:00',
          'end': '07:00',
          'timezone': 'UTC',
        }),
        isNull,
      );
      expect(
        QuietHours.fromJson({
          'enabled': 'yes',
          'start': '22:00',
          'end': '07:00',
          'timezone': 'UTC',
        }),
        isNull,
      );
    });

    test('unknown timezones are not in the known list', () {
      expect(QuietHours.isKnownTimezone('Mars/Olympus'), isFalse);
      expect(QuietHours.isKnownTimezone('UTC'), isTrue);
      expect(QuietHours.isKnownTimezone('Europe/Paris'), isTrue);
    });
  });
}
