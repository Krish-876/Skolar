import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/domain/entities/weekly_analysis.dart';

/// One week of a [WeeklySeries]: a curved line with a soft shaded area,
/// drawn up to today only, and the target as a dashed line when there is
/// one. Tapping a day shows its value and target.
///
/// Knows nothing about specific metrics: values, targets and text all come
/// from the series and its metric.
class WeeklyLineChart extends StatelessWidget {
  const WeeklyLineChart({super.key, required this.series});

  final WeeklySeries series;

  static const _valueColor = AppTheme.accent;
  static final _targetColor = Colors.white.withValues(alpha: 0.45);

  @override
  Widget build(BuildContext context) {
    final metric = series.metric;
    final valueSpots = [
      for (var i = 0; i < series.values.length; i++)
        if (series.values[i] != null) FlSpot(i.toDouble(), series.values[i]!),
    ];
    final targetSpots = [
      for (var i = 0; i < series.targets.length; i++)
        if (series.targets[i] != null) FlSpot(i.toDouble(), series.targets[i]!),
    ];
    final highest = [
      ...series.pastValues,
      ...series.targets.whereType<double>(),
    ].fold<double>(0, math.max);
    final maxY = math.max(metric.minAxisMax, highest) * 1.25;

    final bars = <LineChartBarData>[
      LineChartBarData(
        spots: valueSpots,
        isCurved: true,
        curveSmoothness: 0.3,
        // Keeps the curve between neighbouring points: never below zero,
        // never above the data.
        preventCurveOverShooting: true,
        color: _valueColor,
        barWidth: 2.5,
        isStrokeCapRound: true,
        dotData: FlDotData(
          getDotPainter: (spot, _, _, _) => FlDotCirclePainter(
            radius: spot.x.round() == series.todayIndex ? 4 : 2.5,
            color: _valueColor,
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
              _valueColor.withValues(alpha: 0.30),
              _valueColor.withValues(alpha: 0.0),
            ],
          ),
        ),
      ),
      if (targetSpots.isNotEmpty)
        LineChartBarData(
          spots: targetSpots,
          // A target belongs to its whole day, so it steps between days
          // instead of sloping (a rest day drops straight to 0).
          isStepLineChart: true,
          lineChartStepData: const LineChartStepData(
            stepDirection: LineChartStepData.stepDirectionMiddle,
          ),
          color: _targetColor,
          barWidth: 1.5,
          dashArray: const [6, 4],
          dotData: const FlDotData(show: false),
        ),
    ];

    return LineChart(
      duration: const Duration(milliseconds: 300),
      LineChartData(
        minX: 0,
        maxX: (series.days.length - 1).toDouble(),
        minY: 0,
        maxY: maxY,
        clipData: const FlClipData.all(),
        borderData: FlBorderData(show: false),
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
              getTitlesWidget: _dayTitle,
            ),
          ),
        ),
        lineTouchData: LineTouchData(
          touchTooltipData: LineTouchTooltipData(
            getTooltipColor: (_) => AppTheme.surface,
            fitInsideHorizontally: true,
            fitInsideVertically: true,
            // One tooltip per day, on the first touched line.
            getTooltipItems: (touched) => [
              for (var i = 0; i < touched.length; i++)
                i == 0 ? _tooltip(touched[i].x.round()) : null,
            ],
          ),
        ),
        lineBarsData: bars,
      ),
    );
  }

  LineTooltipItem _tooltip(int day) {
    final m = series.metric;
    final value = series.values[day];
    final target = series.targets[day];
    final lines = [
      DateFormat('EEE d MMM').format(series.days[day]),
      if (value != null) m.format(value),
      if (target != null) 'Target ${m.format(target)}',
    ];
    return LineTooltipItem(
      lines.join('\n'),
      const TextStyle(
        fontFamily: 'GoogleSans',
        fontSize: 12,
        color: AppTheme.onBackground,
      ),
    );
  }

  Widget _dayTitle(double value, TitleMeta meta) {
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
                ? AppTheme.accent
                : AppTheme.textSecondary.withValues(alpha: 0.7),
          ),
        ),
      ),
    );
  }
}
