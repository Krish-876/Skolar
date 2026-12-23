import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/core/utils/local_time.dart';

void main() {
  const ist = Duration(hours: 5, minutes: 30);

  test('IST evening keeps its +05:30 offset', () {
    expect(
      isoWithOffset(DateTime(2026, 12, 22, 21, 5), offset: ist),
      '2026-12-22T21:05:00+05:30',
    );
  });

  test('IST just after midnight stays on its own local day', () {
    expect(
      isoWithOffset(DateTime(2026, 12, 23, 0, 0, 7, 999), offset: ist),
      '2026-12-23T00:00:07+05:30',
    );
  });

  test('differs from toIso8601String, which drops the offset', () {
    final local = DateTime(2026, 12, 22, 21, 5);
    expect(local.toIso8601String(), isNot(contains('+')));
    expect(isoWithOffset(local, offset: ist), endsWith('+05:30'));
  });

  test('negative and zero offsets', () {
    expect(
      isoWithOffset(
        DateTime(2026, 1, 2, 3, 4, 5),
        offset: const Duration(hours: -3, minutes: -30),
      ),
      '2026-01-02T03:04:05-03:30',
    );
    expect(
      isoWithOffset(DateTime.utc(2026, 1, 2, 3, 4, 5)),
      '2026-01-02T03:04:05+00:00',
    );
  });

  test("defaults to the time's own offset", () {
    final now = DateTime(2026, 6, 1, 12);
    final off = now.timeZoneOffset;
    final sign = off.isNegative ? '-' : '+';
    final h = (off.inMinutes.abs() ~/ 60).toString().padLeft(2, '0');
    final m = (off.inMinutes.abs() % 60).toString().padLeft(2, '0');
    expect(isoWithOffset(now), '2026-06-01T12:00:00$sign$h:$m');
  });
}
