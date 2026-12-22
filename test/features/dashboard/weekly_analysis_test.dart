import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/domain/entities/weekly_analysis.dart';

/// Wednesday. The week of Mon 21 Dec 2026 – Sun 27 Dec 2026.
final wed = DateTime(2026, 12, 23, 18, 30);

DateTime day(int month, int d) => DateTime(2026, month, d);

/// [days] maps a date to (sessions, focus minutes); 30 days ending [today].
ProgressStats stats(
  Map<DateTime, (int, int)> days, {
  DateTime? weekStart,
  DateTime? today,
}) {
  final end = today ?? wed;
  return ProgressStats(
    currentStreak: 0,
    tasksCompletedThisWeek: 0,
    tasksPlannedThisWeek: 0,
    focusSecondsThisSemester: 0,
    focusSecondsThisWeek: 0,
    focusSecondsToday: 0,
    weekStart: weekStart,
    dailyCompletions: [
      for (var i = 29; i >= 0; i--)
        () {
          final d = DateTime(end.year, end.month, end.day - i);
          final v = days[d];
          return DailyCompletion(
            date: d,
            sessionCount: v?.$1 ?? 0,
            focusSeconds: (v?.$2 ?? 0) * 60,
          );
        }(),
    ],
  );
}

void main() {
  const focus = FocusTimeMetric();
  const sessions = SessionsMetric();

  test('the week starts on the configured week start', () {
    final sun = DateTime(2026, 12, 20);
    final s = buildWeeklySeries(focus, stats({}, weekStart: sun), wed);
    expect(s.days.first, sun);
    expect(s.days.last, DateTime(2026, 12, 26));
    expect(s.todayIndex, 3);
  });

  test('Monday when the week start is unknown', () {
    final s = buildWeeklySeries(focus, stats({}), wed);
    expect(s.days.first, DateTime(2026, 12, 21));
    expect(s.todayIndex, 2);
  });

  test('mid-week: past days have values, future days are blank', () {
    final s = buildWeeklySeries(
      focus,
      stats({day(12, 21): (2, 90), day(12, 23): (1, 30)}),
      wed,
    );
    expect(s.values, [1.5, 0.0, 0.5, null, null, null, null]);
    expect(s.summary, '2 h this week');
    expect(s.bestIndex, 0);
    expect(s.isEmpty, isFalse);
  });

  test('sessions use the same week', () {
    final s = buildWeeklySeries(
      sessions,
      stats({day(12, 22): (3, 75), day(12, 23): (1, 20)}),
      wed,
    );
    expect(s.values.take(3), [0.0, 3.0, 1.0]);
    expect(s.summary, '4 sessions this week');
    expect(s.bestIndex, 1);
  });

  test('nothing logged: empty, no best day', () {
    final s = buildWeeklySeries(focus, stats({}), wed);
    expect(s.isEmpty, isTrue);
    expect(s.bestIndex, isNull);
    expect(s.summary, '0 min this week');
  });

  test('formatting', () {
    expect(focus.format(0.75), '45 min');
    expect(focus.format(1), '1 h');
    expect(focus.format(2.5), '2 h 30 min');
    expect(sessions.format(1), '1 session');
    expect(sessions.format(4), '4 sessions');
  });
}
