import '../../../../core/utils/week_utils.dart';
import 'dashboard_entity.dart';

/// One thing the "Weekly analysis" card can chart, one value per day.
///
/// To chart something new (tasks done, mock-test scores, a goal line…), add
/// a subclass and list it in `weeklyMetricsProvider`: the card's picker,
/// line, tooltips and summary all come from these members. A metric that
/// needs data the dashboard does not load yet adds it to [DailyCompletion]
/// first.
abstract class WeeklyMetric {
  const WeeklyMetric();

  /// Stable key, used to remember the student's choice.
  String get id;

  /// Picker and summary label, e.g. "Focus time".
  String get label;

  /// This day's value, from what the dashboard loaded for it.
  double valueFor(DailyCompletion day);

  /// A single value as the student reads it, e.g. "1 h 20 min".
  String format(double value);

  /// The week's headline under the title. Defaults to the total.
  String summary(List<double> values) =>
      '${format(values.fold(0.0, (a, b) => a + b))} this week';

  /// The smallest top for the chart's axis, so a quiet week still has room.
  double get minAxisMax => 1;
}

/// Counted focus time: sessions long enough to count ("productive time").
class FocusTimeMetric extends WeeklyMetric {
  const FocusTimeMetric();

  @override
  String get id => 'focus_time';

  @override
  String get label => 'Focus time';

  /// In hours, so the axis reads naturally.
  @override
  double valueFor(DailyCompletion day) => day.focusSeconds / 3600;

  @override
  String format(double hours) {
    final minutes = (hours * 60).round();
    if (minutes < 60) return '$minutes min';
    final m = minutes % 60;
    return m == 0 ? '${minutes ~/ 60} h' : '${minutes ~/ 60} h $m min';
  }
}

/// Number of focus sessions logged.
class SessionsMetric extends WeeklyMetric {
  const SessionsMetric();

  @override
  String get id => 'sessions';

  @override
  String get label => 'Sessions';

  @override
  double valueFor(DailyCompletion day) => day.sessionCount.toDouble();

  @override
  String format(double value) {
    final n = value.round();
    return n == 1 ? '1 session' : '$n sessions';
  }

  @override
  double get minAxisMax => 2;
}

/// One metric over the current week, ready to chart.
class WeeklySeries {
  final WeeklyMetric metric;

  /// The 7 days of the week, first day first (local midnight).
  final List<DateTime> days;

  /// One per day; null for days still to come (no point is drawn).
  final List<double?> values;

  /// Index of today in [days], or null if today is outside the week.
  final int? todayIndex;

  const WeeklySeries({
    required this.metric,
    required this.days,
    required this.values,
    this.todayIndex,
  });

  List<double> get pastValues => values.whereType<double>().toList();

  bool get isEmpty => pastValues.every((v) => v == 0);

  String get summary => metric.summary(pastValues);

  /// The day with the highest value so far, or null when nothing is logged.
  int? get bestIndex {
    int? best;
    for (var i = 0; i < values.length; i++) {
      final v = values[i];
      if (v != null && v > 0 && (best == null || v > values[best]!)) best = i;
    }
    return best;
  }
}

/// Builds [metric] for the week containing [today]. Uses [stats.weekStart]
/// when known (the student's configured week), otherwise Monday. Days with
/// no loaded data count as 0; days after today are null.
WeeklySeries buildWeeklySeries(
  WeeklyMetric metric,
  ProgressStats stats,
  DateTime today,
) {
  final day0 = DateTime(today.year, today.month, today.day);
  final start = stats.weekStart != null
      ? DateTime(
          stats.weekStart!.year,
          stats.weekStart!.month,
          stats.weekStart!.day,
        )
      : weekStartFor(day0, DateTime.monday);
  final days = [
    for (var i = 0; i < 7; i++)
      DateTime(start.year, start.month, start.day + i),
  ];
  final byDay = <DateTime, DailyCompletion>{
    for (final d in stats.dailyCompletions)
      DateTime(d.date.year, d.date.month, d.date.day): d,
  };
  final values = [
    for (final d in days)
      if (d.isAfter(day0))
        null
      else
        byDay[d] == null ? 0.0 : metric.valueFor(byDay[d]!),
  ];
  final todayIndex = days.indexOf(day0);
  return WeeklySeries(
    metric: metric,
    days: days,
    values: values,
    todayIndex: todayIndex < 0 ? null : todayIndex,
  );
}
