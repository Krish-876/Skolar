/// Device time as ISO 8601 WITH its UTC offset, e.g.
/// `2026-12-22T21:05:00+05:30`.
///
/// `DateTime.toIso8601String()` leaves the offset out for local times, which
/// a server reads as "no time zone". Whole seconds only.
///
/// [offset] defaults to [local]'s own offset; pass it to format a wall-clock
/// time for a given zone (tests use this for IST on any machine).
String isoWithOffset(DateTime local, {Duration? offset}) {
  final off = offset ?? local.timeZoneOffset;
  String two(int n) => n.toString().padLeft(2, '0');
  final sign = off.isNegative ? '-' : '+';
  final mins = off.inMinutes.abs();
  final y = local.year.toString().padLeft(4, '0');
  return '$y-${two(local.month)}-${two(local.day)}'
      'T${two(local.hour)}:${two(local.minute)}:${two(local.second)}'
      '$sign${two(mins ~/ 60)}:${two(mins % 60)}';
}
