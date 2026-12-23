import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/domain/entities/weekly_analysis.dart';

/// One week of a [WeeklySeries] as a line with a soft shaded area under it.
/// Days still to come have no point. Everything shown (values, tooltip,
/// axis room) comes from the series' metric, so any metric fits.
class WeeklyLineChart extends StatelessWidget {
  const WeeklyLineChart({super.key, required this.series});

  final WeeklySeries series;

  @override
  Widget build(BuildContext context) {
    final metric = series.metric;
    final spots = [
      for (var i = 0; i < series.values.length; i++)
        if (series.values[i] != null) FlSpot(i.toDouble(), series.values[i]!),
    ];
    final highest = series.pastValues.fold<double>(0, math.max);
    final maxY = math.max(metric.minAxisMax, highest) * 1.25;
    final best = series.bestIndex;

    return LineChart(
      duration: const Duration(milliseconds: 300),
      LineChartData(
        minX: 0,
        maxX: (series.days.length - 1).toDouble(),
        minY: 0,
        maxY: maxY,
        borderData: FlBorderData(show: false),
        // The best day so far: a faint dashed guide from its point down to
        // the axis. Quiet on purpose; tapping the point says "Best day".
        extraLinesData: ExtraLinesData(
          extraLinesOnTop: false,
          verticalLines: [
            if (best != null)
              VerticalLine(
                x: best.toDouble(),
                color: Colors.white.withValues(alpha: 0.18),
                strokeWidth: 1,
                dashArray: const [3, 4],
              ),
          ],
        ),
        gridData: FlGridData(
          drawVerticalLine: false,
          horizontalInterval: maxY / 3,
          getDrawingHorizontalLine: (_) => FlLine(
            color: Colors.white.withValues(alpha: 0.06),
            strokeWidth: 1,
          ),
        ),
        titlesData: FlTitlesData(
          leftTitles: const AxisTitles(),
          rightTitles: const AxisTitles(),
          topTitles: const AxisTitles(),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              interval: 1,
              reservedSize: 28,
              getTitlesWidget: (value, meta) {
                final i = value.round();
                if (i != value || i < 0 || i >= series.days.length) {
                  return const SizedBox.shrink();
                }
                final isToday = i == series.todayIndex;
                return SideTitleWidget(
                  meta: meta,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      DateFormat('E').format(series.days[i]),
                      style: TextStyle(
                        fontFamily: 'GoogleSans',
                        fontSize: 11,
                        fontWeight: isToday ? FontWeight.w700 : FontWeight.w400,
                        color: isToday
                            ? AppTheme.onBackground
                            : AppTheme.textSecondary.withValues(alpha: 0.7),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        lineTouchData: LineTouchData(
          touchTooltipData: LineTouchTooltipData(
            getTooltipColor: (_) => AppTheme.surface,
            getTooltipItems: (touched) => [
              for (final s in touched)
                LineTooltipItem(
                  '${DateFormat('EEE').format(series.days[s.x.round()])}\n'
                  '${metric.format(s.y)}'
                  '${s.x.round() == best ? '\nBest day' : ''}',
                  const TextStyle(
                    fontFamily: 'GoogleSans',
                    fontSize: 12,
                    color: AppTheme.onBackground,
                  ),
                ),
            ],
          ),
        ),
        lineBarsData: [
          LineChartBarData(
            spots: spots,
            isCurved: true,
            curveSmoothness: 0.3,
            preventCurveOverShooting: true,
            color: AppTheme.accent,
            barWidth: 2.5,
            isStrokeCapRound: true,
            dotData: FlDotData(
              // Today's point gets a white ring, matching its white label.
              getDotPainter: (spot, _, _, _) =>
                  spot.x.round() == series.todayIndex
                  ? FlDotCirclePainter(
                      radius: 4.5,
                      color: AppTheme.accent,
                      strokeWidth: 2,
                      strokeColor: AppTheme.onBackground,
                    )
                  : FlDotCirclePainter(
                      radius: 2.5,
                      color: AppTheme.accent,
                      strokeWidth: 1.5,
                      strokeColor: AppTheme.pureBlack,
                    ),
            ),
            belowBarData: BarAreaData(
              show: true,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  AppTheme.accent.withValues(alpha: 0.30),
                  AppTheme.accent.withValues(alpha: 0.0),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
