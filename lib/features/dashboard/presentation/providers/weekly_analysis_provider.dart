import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/weekly_analysis.dart';
import 'dashboard_provider.dart';

/// What the "Weekly analysis" card can chart, first is the default. Add a
/// [WeeklyMetric] here to offer it in the card's picker.
final weeklyMetricsProvider = Provider<List<WeeklyMetric>>(
  (ref) => const [FocusTimeMetric(), SessionsMetric()],
);

/// The chosen metric's id; null means the first in [weeklyMetricsProvider].
final selectedWeeklyMetricProvider = StateProvider<String?>((ref) => null);

/// Device clock for "today". Overridable in tests.
final weeklyAnalysisClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

/// The chosen metric over the current week, from the progress stats the
/// dashboard already loads (no extra request). Reloads with them.
final weeklySeriesProvider = Provider<AsyncValue<WeeklySeries>>((ref) {
  final metrics = ref.watch(weeklyMetricsProvider);
  final id = ref.watch(selectedWeeklyMetricProvider);
  final metric = metrics.firstWhere(
    (m) => m.id == id,
    orElse: () => metrics.first,
  );
  final now = ref.watch(weeklyAnalysisClockProvider)();
  return ref
      .watch(progressStatsProvider)
      .whenData((stats) => buildWeeklySeries(metric, stats, now));
});
