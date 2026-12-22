import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/glass_background.dart';
import 'package:Skolar/features/dashboard/domain/entities/weekly_analysis.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/weekly_analysis_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/add_task_sheet.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_section_header.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/weekly_line_chart.dart';

/// Height under the header, the same as the radar chart this card replaced,
/// so the card keeps its closed height.
const double kWeeklyAnalysisBodyHeight = 260;

/// The body's height: [kWeeklyAnalysisBodyHeight] at normal text size,
/// growing with large text so the words and the chart both still fit.
double weeklyAnalysisBodyHeight(BuildContext context) =>
    kWeeklyAnalysisBodyHeight +
    MediaQuery.textScalerOf(context).scale(100) -
    100;

/// How each suggested action looks and what it does. A new
/// [WeeklyActionId] needs an entry here and a rule in `weeklyActionRules`.
final Map<
  WeeklyActionId,
  ({String label, IconData icon, void Function(BuildContext) run})
>
weeklyActionViews = {
  WeeklyActionId.setStudyHours: (
    label: 'Set your study hours',
    icon: Icons.edit_calendar_rounded,
    run: (c) => c.push(AppRoutes.studyHours),
  ),
  WeeklyActionId.addTask: (
    label: 'Add a task for today',
    icon: Icons.add_task_outlined,
    run: showAddTaskSheet,
  ),
  WeeklyActionId.startFocus: (
    label: 'Start a focus session',
    icon: Icons.hourglass_top_outlined,
    run: (c) => c.push(AppRoutes.focusSession),
  ),
};

/// "Weekly analysis": the chosen metric for each day of this week as a line,
/// the target as a dashed line, one short insight and one next step.
class WeeklyAnalysisCard extends ConsumerStatefulWidget {
  const WeeklyAnalysisCard({super.key});

  @override
  ConsumerState<WeeklyAnalysisCard> createState() => _WeeklyAnalysisCardState();
}

class _WeeklyAnalysisCardState extends ConsumerState<WeeklyAnalysisCard> {
  // The streak strip above this card animates its height when its
  // week/month toggle changes, moving this card every frame for ~400 ms.
  // Re-blurring the glass at each position is wasted work mid-motion, so
  // the blur is off for that time (as on the card this one replaced).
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
    final analysis = ref.watch(weeklyAnalysisProvider);
    return GlassCard(
      borderRadius: 24,
      enableBlur: !_suppressGlassBlur,
      child: Column(
        children: [
          const DashboardSectionHeader(
            title: 'Weekly analysis',
            trailing: _MetricPicker(),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
            child: SizedBox(
              height: weeklyAnalysisBodyHeight(context),
              child: analysis.when(
                // A refresh keeps the real data on screen; a retry after an
                // error shows the spinner.
                skipLoadingOnRefresh: analysis.hasValue && !analysis.hasError,
                data: (a) =>
                    a.hasAnyData ? _WeekView(analysis: a) : const _NoDataYet(),
                // A spinner only: never a placeholder or zero line.
                loading: () => const Center(
                  child: CircularProgressIndicator(color: AppTheme.accent),
                ),
                error: (_, _) => _ErrorState(
                  onRetry: () => ref.invalidate(progressStatsProvider),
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
    final current = ref.watch(selectedWeeklyMetric);
    const style = TextStyle(
      fontFamily: 'GoogleSans',
      color: AppTheme.accent,
      fontSize: 13,
    );
    if (metrics.length < 2) return Text(current.label, style: style);
    return MenuAnchor(
      style: const MenuStyle(
        backgroundColor: WidgetStatePropertyAll(AppTheme.surface),
      ),
      menuChildren: [
        for (final m in metrics)
          MenuItemButton(
            onPressed: () =>
                ref.read(selectedWeeklyMetricProvider.notifier).state = m.id,
            leadingIcon: Icon(
              m.id == current.id ? Icons.check_rounded : null,
              color: AppTheme.accent,
              size: 18,
            ),
            child: Text(
              m.label,
              style: const TextStyle(
                fontFamily: 'GoogleSans',
                color: AppTheme.onBackground,
              ),
            ),
          ),
      ],
      builder: (context, controller, _) => Semantics(
        label: 'Showing ${current.label}. Change what the chart shows.',
        button: true,
        excludeSemantics: true,
        child: TextButton.icon(
          onPressed: () =>
              controller.isOpen ? controller.close() : controller.open(),
          iconAlignment: IconAlignment.end,
          icon: const Icon(
            Icons.expand_more_rounded,
            color: AppTheme.accent,
            size: 16,
          ),
          label: Text(current.label, style: style),
        ),
      ),
    );
  }
}

String _dayName(DateTime d) => DateFormat('EEEE').format(d);

class _WeekView extends StatelessWidget {
  const _WeekView({required this.analysis});

  final WeeklyAnalysis analysis;

  @override
  Widget build(BuildContext context) {
    final series = analysis.series;
    final best = series.bestIndex;
    return Semantics(
      container: true,
      label: weeklySpokenSummary(series, analysis.insight, _dayName),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 12,
                    crossAxisAlignment: WrapCrossAlignment.end,
                    children: [
                      Text(
                        '${series.metric.format(series.total)} this week',
                        style: const TextStyle(
                          fontFamily: 'GoogleSans',
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.onBackground,
                        ),
                      ),
                      if (best != null)
                        Text(
                          'Best day: ${_dayName(series.days[best])}',
                          style: _muted,
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    analysis.insight,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: _muted,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                child: WeeklyLineChart(series: series),
              ),
            ),
          ),
          const _ActionButton(),
        ],
      ),
    );
  }
}

final _muted = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 12,
  color: AppTheme.textSecondary.withValues(alpha: 0.8),
);

class _ActionButton extends ConsumerWidget {
  const _ActionButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = weeklyActionViews[ref.watch(weeklyActionProvider)]!;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        style: TextButton.styleFrom(foregroundColor: AppTheme.accent),
        onPressed: () => view.run(context),
        icon: Icon(view.icon, size: 18),
        label: Text(
          view.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontFamily: 'GoogleSans', fontSize: 13),
        ),
      ),
    );
  }
}

/// Centres [child], scrolling if it is taller than the space (very large
/// text on a small screen).
class _CenteredScroll extends StatelessWidget {
  const _CenteredScroll({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: Center(child: child),
        ),
      ),
    );
  }
}

class _NoDataYet extends StatelessWidget {
  const _NoDataYet();

  @override
  Widget build(BuildContext context) {
    return _CenteredScroll(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.show_chart_rounded,
            color: AppTheme.textSecondary.withValues(alpha: 0.6),
            size: 32,
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              'No study logged yet. Your week will show up here after your '
              'first session.',
              textAlign: TextAlign.center,
              style: _muted.copyWith(fontSize: 13),
            ),
          ),
          const SizedBox(height: 4),
          const _ActionButton(),
        ],
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return _CenteredScroll(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              "We couldn't load your week.",
              textAlign: TextAlign.center,
              style: _muted.copyWith(fontSize: 13),
            ),
          ),
          const SizedBox(height: 4),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppTheme.accent),
            onPressed: onRetry,
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}
