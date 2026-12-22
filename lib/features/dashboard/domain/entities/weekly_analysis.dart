import '../../../../core/utils/week_utils.dart';
import '../../../study_setup/domain/entities/study_setup.dart' show WeekMinutes;
import 'dashboard_entity.dart';

// ---------------------------------------------------------------------------
// Metrics
// ---------------------------------------------------------------------------

/// One thing the "Weekly analysis" card can chart, one value per day.
///
/// The chart, picker, tooltip, insight and screen-reader summary only use
/// these fields, so adding a metric is one new entry in [weeklyMetrics].
class WeeklyMetric {
  /// Stable key, used to remember the student's choice.
  final String id;

  /// Picker label, e.g. "Hours".
  final String label;

  /// This day's value, from what the dashboard loaded for it.
  final double Function(DailyCompletion day) valueOf;

  /// This day's target, or null for no target. Null [targetOf] means the
  /// metric never has one.
  final double? Function(DateTime day, WeekMinutes? studyMinutes)? targetOf;

  /// A value as the student reads it, e.g. "1 h 20 min".
  final String Function(double value) format;

  /// The smallest top for the chart's axis, so a quiet week still has room.
  final double minAxisMax;

  const WeeklyMetric({
    required this.id,
    required this.label,
    required this.valueOf,
    required this.format,
    this.targetOf,
    this.minAxisMax = 1,
  });
}

/// Every metric the card offers; the first is the default.
const List<WeeklyMetric> weeklyMetrics = [
  WeeklyMetric(
    id: 'hours',
    label: 'Hours',
    valueOf: focusHours,
    targetOf: studyHoursTarget,
    format: formatHours,
  ),
  WeeklyMetric(
    id: 'sessions',
    label: 'Sessions',
    valueOf: sessionCount,
    format: formatSessions,
    minAxisMax: 2,
  ),
];

/// Counted focus time ("productive time"), in hours.
double focusHours(DailyCompletion d) => d.focusSeconds / 3600;

double sessionCount(DailyCompletion d) => d.sessionCount.toDouble();

/// The saved study minutes for that weekday, in hours. Null when no hours
/// are saved at all; 0 on a rest day.
double? studyHoursTarget(DateTime day, WeekMinutes? minutes) {
  if (minutes == null || minutes.values.every((m) => m <= 0)) return null;
  return (minutes[day.weekday] ?? 0) / 60;
}

String formatHours(double hours) {
  final minutes = (hours * 60).round();
  if (minutes < 60) return '$minutes min';
  final m = minutes % 60;
  return m == 0 ? '${minutes ~/ 60} h' : '${minutes ~/ 60} h $m min';
}

String formatSessions(double value) {
  final n = value.round();
  return n == 1 ? '1 session' : '$n sessions';
}

// ---------------------------------------------------------------------------
// The week
// ---------------------------------------------------------------------------

/// One metric over the current week, ready to chart.
class WeeklySeries {
  final WeeklyMetric metric;

  /// The 7 days of the week, first day first (local midnight).
  final List<DateTime> days;

  /// One per day; null for days still to come (drawn blank, not as zero).
  final List<double?> values;

  /// One per day; all null when there is no target.
  final List<double?> targets;

  /// Index of today in [days].
  final int todayIndex;

  const WeeklySeries({
    required this.metric,
    required this.days,
    required this.values,
    required this.targets,
    required this.todayIndex,
  });

  bool get hasTarget => targets.any((t) => t != null);

  List<double> get pastValues => values.whereType<double>().toList();

  double get total => pastValues.fold(0.0, (a, b) => a + b);

  /// Sum of the targets from the first day to today.
  double get targetSoFar {
    var sum = 0.0;
    for (var i = 0; i <= todayIndex; i++) {
      sum += targets[i] ?? 0;
    }
    return sum;
  }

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

Map<DateTime, DailyCompletion> _byDay(ProgressStats stats) => {
  for (final d in stats.dailyCompletions)
    DateTime(d.date.year, d.date.month, d.date.day): d,
};

DateTime _date(DateTime d) => DateTime(d.year, d.month, d.day);

DateTime _plusDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);

/// [metric] for the week containing [today], starting on the configured
/// week start in [stats] (Monday if unknown). Days with no activity count
/// as 0; days after today are null.
WeeklySeries buildWeeklySeries({
  required WeeklyMetric metric,
  required ProgressStats stats,
  required DateTime today,
  WeekMinutes? studyMinutes,
}) {
  final day0 = _date(today);
  var start = stats.weekStart == null
      ? weekStartFor(day0, DateTime.monday)
      : _date(stats.weekStart!);
  // A stale week start (the app stayed open into a new week) is ignored.
  if (day0.isBefore(start) || !day0.isBefore(_plusDays(start, 7))) {
    start = weekStartFor(day0, start.weekday);
  }
  final days = [for (var i = 0; i < 7; i++) _plusDays(start, i)];
  final byDay = _byDay(stats);
  return WeeklySeries(
    metric: metric,
    days: days,
    values: [
      for (final d in days)
        if (d.isAfter(day0))
          null
        else
          byDay[d] == null ? 0.0 : metric.valueOf(byDay[d]!),
    ],
    targets: [for (final d in days) metric.targetOf?.call(d, studyMinutes)],
    todayIndex: days.indexOf(day0),
  );
}

// ---------------------------------------------------------------------------
// Insight
// ---------------------------------------------------------------------------

/// Fewer active days than this in the last 14 is "not enough data yet".
const int kMinActiveDaysForInsight = 3;

const String kNotEnoughDataInsight =
    "There isn't enough data yet. A few more sessions and we'll show how "
    'your weeks compare.';

/// One short, kind sentence about the week so far.
///
/// With a target: compares this week so far with the target so far.
/// Otherwise: compares with the same days of last week. Under
/// [kMinActiveDaysForInsight] active days in the last 14, says there isn't
/// enough data yet.
String weeklyInsight(WeeklySeries series, ProgressStats stats, DateTime today) {
  final day0 = _date(today);
  final byDay = _byDay(stats);
  var active = 0;
  for (var i = 0; i < 14; i++) {
    final d = byDay[_plusDays(day0, -i)];
    if (d != null && (d.sessionCount > 0 || d.focusSeconds > 0)) active++;
  }
  if (active < kMinActiveDaysForInsight) return kNotEnoughDataInsight;

  final m = series.metric;
  final done = series.total;
  final target = series.hasTarget ? series.targetSoFar : 0.0;
  if (target > 0) {
    final ratio = done / target;
    if (ratio >= 1.1) {
      return "You're ahead of your target so far: ${m.format(done)} of "
          '${m.format(target)}. Nice momentum.';
    }
    if (ratio >= 0.9) return "You're right on track with your target so far.";
    return '${m.format(done)} of ${m.format(target)} so far. A short session '
        'today would bring you closer.';
  }

  var lastWeek = 0.0;
  for (var i = 0; i <= series.todayIndex; i++) {
    final d = byDay[_plusDays(series.days[i], -7)];
    if (d != null) lastWeek += m.valueOf(d);
  }
  final diff = done - lastWeek;
  // "The same" means it would read the same, whatever the metric.
  if (m.format(diff.abs()) == m.format(0)) {
    return 'About the same as the same days last week. Nice and steady.';
  }
  if (diff > 0) {
    return '${m.format(diff)} more than the same days last week. Keep it going.';
  }
  return 'A lighter start than the same days last week. There is still time '
      'this week.';
}

// ---------------------------------------------------------------------------
// The one suggested action
// ---------------------------------------------------------------------------

enum WeeklyActionId { setStudyHours, addTask, startFocus }

/// What the action rules can see. Null means not known yet: a rule that
/// needs it does not apply.
class WeeklyActionInputs {
  final bool? hasStudyHours;
  final int? tasksToday;
  const WeeklyActionInputs({this.hasStudyHours, this.tasksToday});
}

class WeeklyActionRule {
  final WeeklyActionId id;
  final bool Function(WeeklyActionInputs inputs) applies;
  const WeeklyActionRule(this.id, this.applies);
}

bool _noStudyHours(WeeklyActionInputs i) => i.hasStudyHours == false;
bool _noTasksToday(WeeklyActionInputs i) => i.tasksToday == 0;
bool _always(WeeklyActionInputs i) => true;

/// Checked in order; the first that applies is shown. To add an action
/// (e.g. "Plan my week"), add its id and a rule at the right place here.
const List<WeeklyActionRule> weeklyActionRules = [
  WeeklyActionRule(WeeklyActionId.setStudyHours, _noStudyHours),
  WeeklyActionRule(WeeklyActionId.addTask, _noTasksToday),
  WeeklyActionRule(WeeklyActionId.startFocus, _always),
];

WeeklyActionId chooseWeeklyAction(
  WeeklyActionInputs inputs, {
  List<WeeklyActionRule> rules = weeklyActionRules,
}) => rules
    .firstWhere(
      (r) => r.applies(inputs),
      orElse: () => const WeeklyActionRule(WeeklyActionId.startFocus, _always),
    )
    .id;

// ---------------------------------------------------------------------------
// Screen reader
// ---------------------------------------------------------------------------

/// Everything the chart shows, as one sentence list for screen readers.
String weeklySpokenSummary(
  WeeklySeries series,
  String insight,
  String Function(DateTime day) dayName,
) {
  final m = series.metric;
  final parts = <String>[
    'Weekly analysis, ${m.label}. ${m.format(series.total)} this week.',
  ];
  for (var i = 0; i < series.days.length; i++) {
    final v = series.values[i];
    if (v == null) continue;
    final t = series.targets[i];
    parts.add(
      '${dayName(series.days[i])}: ${m.format(v)}'
      '${t == null ? '' : ', target ${m.format(t)}'}.',
    );
  }
  parts.add(insight);
  return parts.join(' ');
}
