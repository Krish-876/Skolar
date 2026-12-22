import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../study_setup/presentation/providers/study_setup_provider.dart';
import '../../domain/entities/weekly_analysis.dart';
import 'dashboard_provider.dart';

/// What the "Weekly analysis" card can chart. Overridable in tests.
final weeklyMetricsProvider = Provider<List<WeeklyMetric>>(
  (ref) => weeklyMetrics,
);

/// The chosen metric's id; null means the first in [weeklyMetricsProvider].
final selectedWeeklyMetricProvider = StateProvider<String?>((ref) => null);

/// Device clock for "today". Overridable in tests.
final weeklyAnalysisClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

final selectedWeeklyMetric = Provider<WeeklyMetric>((ref) {
  final metrics = ref.watch(weeklyMetricsProvider);
  final id = ref.watch(selectedWeeklyMetricProvider);
  return metrics.firstWhere((m) => m.id == id, orElse: () => metrics.first);
});

/// What the card shows once the stats are in.
class WeeklyAnalysis {
  final WeeklySeries series;
  final String insight;

  /// Nothing logged in any loaded day: the card shows "no data yet"
  /// instead of a flat line.
  final bool hasAnyData;

  const WeeklyAnalysis({
    required this.series,
    required this.insight,
    required this.hasAnyData,
  });
}

/// From the progress stats the dashboard already loads (no extra request);
/// reloads with them. Targets come from the saved study hours, and appear
/// once those have loaded.
final weeklyAnalysisProvider = Provider<AsyncValue<WeeklyAnalysis>>((ref) {
  final metric = ref.watch(selectedWeeklyMetric);
  final now = ref.watch(weeklyAnalysisClockProvider)();
  final minutes = ref.watch(studyMinutesProvider).valueOrNull;
  return ref.watch(progressStatsProvider).whenData((stats) {
    final series = buildWeeklySeries(
      metric: metric,
      stats: stats,
      today: now,
      studyMinutes: minutes,
    );
    return WeeklyAnalysis(
      series: series,
      insight: weeklyInsight(series, stats, now),
      hasAnyData: stats.dailyCompletions.any(
        (d) => d.sessionCount > 0 || d.focusSeconds > 0,
      ),
    );
  });
});

/// The one suggested next step. Unknown inputs (still loading or failed)
/// never trigger a rule.
final weeklyActionProvider = Provider<WeeklyActionId>((ref) {
  final minutes = ref.watch(studyMinutesProvider);
  final plan = ref.watch(dashboardPlanProvider);
  return chooseWeeklyAction(
    WeeklyActionInputs(
      hasStudyHours: minutes.hasValue
          ? (minutes.value?.values.any((m) => m > 0) ?? false)
          : null,
      tasksToday: plan.valueOrNull?.tasks.length,
    ),
  );
});
