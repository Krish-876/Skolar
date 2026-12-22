import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/glass_background.dart';
import 'package:Skolar/features/dashboard/domain/entities/weekly_analysis.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/weekly_analysis_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_section_header.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/weekly_line_chart.dart';

/// Height of the chart area, the same as the radar chart this card replaced,
/// so the card keeps its size.
const double kWeeklyAnalysisBodyHeight = 260;

/// "Weekly analysis": the chosen metric for each day of this week as a line
/// chart. The picker in the header lists [weeklyMetricsProvider]; it only
/// appears when there is more than one metric.
class WeeklyAnalysisCard extends ConsumerStatefulWidget {
  const WeeklyAnalysisCard({super.key});

  @override
  ConsumerState<WeeklyAnalysisCard> createState() => _WeeklyAnalysisCardState();
}

class _WeeklyAnalysisCardState extends ConsumerState<WeeklyAnalysisCard> {
  // The streak strip above this card animates its height when its
  // week/month toggle changes, moving this card every frame for ~400 ms.
  // Re-blurring the glass at each position is wasted work mid-motion, so the
  // blur is off for that time (same as the card this one replaced).
  bool _suppressGlassBlur = false;

  void _suppressGlassBlurBriefly() {
    setState(() => _suppressGlassBlur = true);
    Future.delayed(const Duration(milliseconds: 450), () {
      if (mounted) setState(() => _suppressGlassBlur = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<StreakViewMode>(streakViewModeProvider, (previous, next) {
      if (previous != next) _suppressGlassBlurBriefly();
    });
    final series = ref.watch(weeklySeriesProvider);
    return GlassCard(
      borderRadius: 24,
      enableBlur: !_suppressGlassBlur,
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
                loading: () => const Center(
                  child: CircularProgressIndicator(color: AppTheme.accent),
                ),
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
        color: AppTheme.accent,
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
            const Icon(Icons.expand_more_rounded, color: AppTheme.accent),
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
          child: Text(
            series.summary,
            style: const TextStyle(
              fontFamily: 'GoogleSans',
              fontSize: 16,
              color: AppTheme.onBackground,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  child: WeeklyLineChart(series: series),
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
