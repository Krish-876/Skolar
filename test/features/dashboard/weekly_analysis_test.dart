import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/domain/entities/weekly_analysis.dart';

final hours = weeklyMetrics.firstWhere((m) => m.id == 'hours');
final sessions = weeklyMetrics.firstWhere((m) => m.id == 'sessions');

/// Wednesday. The week of Mon 21 Dec 2026 – Sun 27 Dec 2026.
final wed = DateTime(2026, 12, 23, 18, 30);
final mon = DateTime(2026, 12, 21);

/// [days] maps a date to (sessions, focus minutes).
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

DateTime day(int month, int d) => DateTime(2026, month, d);

/// Every weekday 60 minutes, Sunday a rest day.
const studyWeek = {1: 60, 2: 60, 3: 60, 4: 60, 5: 60, 6: 60, 7: 0};

void main() {
  group('the week', () {
    test('starts on the configured week start', () {
      final sun = DateTime(2026, 12, 20);
      final s = buildWeeklySeries(
        metric: hours,
        stats: stats({}, weekStart: sun),
        today: wed,
      );
      expect(s.days.first, sun);
      expect(s.days.last, DateTime(2026, 12, 26));
      expect(s.todayIndex, 3);
    });

    test('Monday when the week start is unknown', () {
      final s = buildWeeklySeries(metric: hours, stats: stats({}), today: wed);
      expect(s.days.first, mon);
      expect(s.todayIndex, 2);
    });

    test('a stale week start keeps its weekday but moves to this week', () {
      final s = buildWeeklySeries(
        metric: hours,
        stats: stats({}, weekStart: DateTime(2026, 12, 14)), // last Monday
        today: wed,
      );
      expect(s.days.first, mon);
    });

    test('mid-week: past days have values, future days are blank', () {
      final s = buildWeeklySeries(
        metric: hours,
        stats: stats({day(12, 21): (2, 90), day(12, 23): (1, 30)}),
        today: wed,
      );
      expect(s.values, [1.5, 0.0, 0.5, null, null, null, null]);
      expect(s.total, 2.0);
      expect(s.bestIndex, 0);
    });

    test('targets come from study hours; rest days have a 0 target', () {
      final s = buildWeeklySeries(
        metric: hours,
        stats: stats({}),
        today: wed,
        studyMinutes: studyWeek,
      );
      expect(s.hasTarget, isTrue);
      expect(s.targets, [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 0.0]);
      expect(s.targetSoFar, 3.0);
    });

    test('no hours saved: no target at all', () {
      for (final minutes in [
        null,
        {for (var d = 1; d <= 7; d++) d: 0},
      ]) {
        final s = buildWeeklySeries(
          metric: hours,
          stats: stats({}),
          today: wed,
          studyMinutes: minutes,
        );
        expect(s.hasTarget, isFalse);
        expect(s.targets, everyElement(isNull));
      }
    });

    test('a metric without targets never has one', () {
      final s = buildWeeklySeries(
        metric: sessions,
        stats: stats({day(12, 22): (3, 75)}),
        today: wed,
        studyMinutes: studyWeek,
      );
      expect(s.hasTarget, isFalse);
      expect(s.values.take(3), [0.0, 3.0, 0.0]);
    });
  });

  group('insight', () {
    String insight(
      Map<DateTime, (int, int)> days, {
      WeeklyMetric? metric,
      Map<int, int>? minutes,
    }) {
      final st = stats(days);
      final s = buildWeeklySeries(
        metric: metric ?? hours,
        stats: st,
        today: wed,
        studyMinutes: minutes,
      );
      return weeklyInsight(s, st, wed);
    }

    test('under 3 active days in the last 14: not enough data yet', () {
      expect(
        insight({day(12, 21): (1, 60), day(12, 15): (1, 60)}),
        kNotEnoughDataInsight,
      );
      expect(insight({}), kNotEnoughDataInsight);
      // Activity 15+ days ago does not count.
      expect(
        insight({
          day(12, 8): (1, 60),
          day(12, 7): (1, 60),
          day(12, 23): (1, 60),
          day(12, 22): (1, 60),
        }),
        kNotEnoughDataInsight,
      );
    });

    test('ahead of the target so far', () {
      final text = insight({
        day(12, 21): (2, 120),
        day(12, 22): (2, 90),
        day(12, 23): (1, 60),
      }, minutes: studyWeek);
      expect(
        text,
        startsWith("You're ahead of your target so far: 4 h 30 min of 3 h"),
      );
    });

    test('on track with the target', () {
      final text = insight({
        day(12, 21): (1, 60),
        day(12, 22): (1, 60),
        day(12, 23): (1, 60),
      }, minutes: studyWeek);
      expect(text, "You're right on track with your target so far.");
    });

    test('short of the target: kind, no guilt', () {
      final text = insight({
        day(12, 21): (1, 30),
        day(12, 22): (1, 30),
        day(12, 16): (1, 30),
      }, minutes: studyWeek);
      expect(text, startsWith('1 h of 3 h so far.'));
      expect(text, contains('bring you closer'));
      for (final word in ['behind', 'only', 'failed', 'missed', 'should']) {
        expect(text.toLowerCase(), isNot(contains(word)), reason: word);
      }
    });

    test('without a target: more than the same days last week', () {
      final text = insight({
        day(12, 21): (1, 90),
        day(12, 22): (1, 60),
        day(12, 14): (1, 60), // last Monday
        day(12, 25 - 7): (5, 600), // last Friday: not a "same day" yet
      });
      expect(
        text,
        '1 h 30 min more than the same days last week. Keep it going.',
      );
    });

    test('without a target: lighter than last week', () {
      final text = insight({
        day(12, 21): (1, 30),
        day(12, 14): (2, 120),
        day(12, 15): (1, 60),
      });
      expect(text, startsWith('A lighter start than the same days last week.'));
    });

    test('without a target: about the same', () {
      final text = insight({
        day(12, 21): (1, 60),
        day(12, 14): (1, 60),
        day(12, 16): (1, 0),
      });
      expect(text, startsWith('About the same as the same days last week.'));
    });

    test('works for any metric (sessions vs last week)', () {
      final text = insight({
        day(12, 21): (3, 60),
        day(12, 14): (1, 60),
        day(12, 15): (0, 30),
      }, metric: sessions);
      expect(
        text,
        '2 sessions more than the same days last week. Keep it going.',
      );
    });
  });

  group('action', () {
    WeeklyActionId pick({bool? hours, int? tasks}) => chooseWeeklyAction(
      WeeklyActionInputs(hasStudyHours: hours, tasksToday: tasks),
    );

    test('no hours saved comes first', () {
      expect(pick(hours: false, tasks: 0), WeeklyActionId.setStudyHours);
      expect(pick(hours: false, tasks: 3), WeeklyActionId.setStudyHours);
    });

    test('then no tasks today', () {
      expect(pick(hours: true, tasks: 0), WeeklyActionId.addTask);
    });

    test('otherwise a focus session', () {
      expect(pick(hours: true, tasks: 2), WeeklyActionId.startFocus);
    });

    test('unknown inputs never trigger a rule', () {
      expect(pick(), WeeklyActionId.startFocus);
      expect(pick(tasks: 0), WeeklyActionId.addTask);
      expect(pick(hours: true), WeeklyActionId.startFocus);
    });

    test('a new rule is one list entry', () {
      final rules = [
        WeeklyActionRule(WeeklyActionId.addTask, (i) => i.tasksToday == 7),
        ...weeklyActionRules,
      ];
      expect(
        chooseWeeklyAction(
          const WeeklyActionInputs(hasStudyHours: false, tasksToday: 7),
          rules: rules,
        ),
        WeeklyActionId.addTask,
      );
    });
  });

  test('a new metric is one list entry, and the series uses it', () {
    final focusMinutes = WeeklyMetric(
      id: 'minutes',
      label: 'Minutes',
      valueOf: (d) => d.focusSeconds / 60,
      format: (v) => '${v.round()} min',
    );
    final s = buildWeeklySeries(
      metric: [...weeklyMetrics, focusMinutes].last,
      stats: stats({day(12, 22): (1, 45)}),
      today: wed,
    );
    expect(s.values.take(3), [0.0, 45.0, 0.0]);
  });

  test('formatting', () {
    expect(formatHours(0), '0 min');
    expect(formatHours(0.75), '45 min');
    expect(formatHours(1), '1 h');
    expect(formatHours(2.5), '2 h 30 min');
    expect(formatSessions(1), '1 session');
    expect(formatSessions(4), '4 sessions');
  });

  test('screen-reader summary covers each past day, target and insight', () {
    final s = buildWeeklySeries(
      metric: hours,
      stats: stats({day(12, 21): (1, 60)}),
      today: wed,
      studyMinutes: studyWeek,
    );
    final text = weeklySpokenSummary(s, 'Nice.', (d) => 'D${d.day}');
    expect(
      text,
      'Weekly analysis, Hours. 1 h this week. D21: 1 h, target 1 h. '
      'D22: 0 min, target 1 h. D23: 0 min, target 1 h. Nice.',
    );
  });
}
