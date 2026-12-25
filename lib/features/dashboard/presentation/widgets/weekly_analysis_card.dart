import 'package:Skolar/core/widgets/app_loader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/glass_background.dart';
import 'package:Skolar/features/dashboard/domain/entities/weekly_analysis.dart';
import 'package:Skolar/features/dashboard/presentation/providers/weekly_analysis_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_section_header.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/weekly_line_chart.dart';
import 'package:Skolar/features/profile/domain/cgpa_target.dart';
import 'package:Skolar/features/profile/presentation/providers/cgpa_target_provider.dart';

/// Height of the chart area, the same as the radar chart this card replaced,
/// so the card keeps its size.
const double kWeeklyAnalysisBodyHeight = 260;

/// "Weekly analysis": the chosen metric for each day of this week as a line
/// chart. The picker in the header lists [weeklyMetricsProvider]; it only
/// appears when there is more than one metric.
class WeeklyAnalysisCard extends ConsumerWidget {
  const WeeklyAnalysisCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final series = ref.watch(weeklySeriesProvider);
    // No blur: the page behind is plain black, so a blur would change nothing
    // and cost a pass every frame the card moves.
    return GlassCard(
      borderRadius: 24,
      enableBlur: false,
      child: Column(
        children: [
          const DashboardSectionHeader(
            title: 'Weekly analysis',
            titleFontSize: 20,
            titleFontWeight: FontWeight.w700,
            trailing: _MetricPicker(),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
            child: SizedBox(
              height: kWeeklyAnalysisBodyHeight,
              child: series.when(
                data: (s) => _WeekView(series: s),
                loading: () => const Center(child: AppLoader(size: 48)),
                error: (_, _) => const _Message(
                  "We couldn't load your week. Pull down to try again.",
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricPicker extends ConsumerWidget {
  const _MetricPicker();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final metrics = ref.watch(weeklyMetricsProvider);
    final id = ref.watch(selectedWeeklyMetricProvider);
    final current = metrics.firstWhere(
      (m) => m.id == id,
      orElse: () => metrics.first,
    );
    final label = Text(
      current.label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontFamily: 'GoogleSans',
        color: AppTheme.white,
        fontSize: 13,
      ),
    );
    if (metrics.length < 2) return label;
    return PopupMenuButton<String>(
      tooltip: 'Choose what to show',
      color: AppTheme.surface,
      initialValue: current.id,
      onSelected: (v) =>
          ref.read(selectedWeeklyMetricProvider.notifier).state = v,
      itemBuilder: (_) => [
        for (final m in metrics)
          PopupMenuItem(
            value: m.id,
            child: Text(
              m.label,
              style: const TextStyle(
                fontFamily: 'GoogleSans',
                color: AppTheme.onBackground,
              ),
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: label),
            const Icon(Icons.expand_more_rounded, color: AppTheme.white),
          ],
        ),
      ),
    );
  }
}

class _WeekView extends StatelessWidget {
  const _WeekView({required this.series});

  final WeeklySeries series;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          // One line, so the fixed-height body never overflows: with the
          // CGPA beside it, a long summary or large text shrinks to fit.
          child: Row(
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    series.summary,
                    maxLines: 1,
                    style: const TextStyle(
                      fontFamily: 'GoogleSans',
                      fontSize: 16,
                      color: AppTheme.onBackground,
                    ),
                  ),
                ),
              ),
              const _CurrentCgpa(),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  // Its own layer: the chart animates when the metric
                  // changes and redraws on touch, and neither should repaint
                  // the rest of the card.
                  child: RepaintBoundary(
                    child: WeeklyLineChart(series: series),
                  ),
                ),
              ),
              if (series.isEmpty)
                const _Message(
                  'Nothing logged yet this week. Your days will show up here.',
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The student's current CGPA (from the Profile page's CGPA target), at the
/// right edge of the summary line. Nothing while loading, on an error, or
/// when there is no CGPA yet (no target, or no credits completed).
class _CurrentCgpa extends ConsumerWidget {
  const _CurrentCgpa();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final target = ref.watch(cgpaCardProvider).valueOrNull?.target;
    final cgpa = target?.currentCgpa;
    if (target == null || cgpa == null || target.creditsCompleted == 0) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(left: 12),
      // "CGPA" in the app's sage green (the complement to its purple), the
      // value in white.
      child: Text.rich(
        TextSpan(
          children: [
            const TextSpan(
              text: 'CGPA ',
              style: TextStyle(color: AppTheme.progressRing),
            ),
            TextSpan(text: formatHundredths((cgpa * 100).round())),
          ],
        ),
        key: const ValueKey('weekly-analysis-cgpa'),
        maxLines: 1,
        style: const TextStyle(
          fontFamily: 'GoogleSans',
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: AppTheme.white,
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'GoogleSans',
            fontSize: 13,
            color: AppTheme.textSecondary.withValues(alpha: 0.8),
          ),
        ),
      ),
    );
  }
}
