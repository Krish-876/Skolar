import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/glass_background.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/study_setup/domain/entities/study_setup.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';

/// Today's focus time against today's target. Tapping starts a focus session.
class DashboardFocusTile extends ConsumerStatefulWidget {
  const DashboardFocusTile({super.key});

  @override
  ConsumerState<DashboardFocusTile> createState() => _DashboardFocusTileState();
}

class _DashboardFocusTileState extends ConsumerState<DashboardFocusTile> {
  bool _isPressed = false;

  /// True from a date change until the stats are reloaded, so yesterday's time
  /// is never shown as today's.
  bool _newDay = false;

  void _onTap() {
    HapticFeedback.lightImpact();
    context.push(AppRoutes.focusSession);
  }

  void _retry() {
    ref.invalidate(progressStatsProvider);
    ref.invalidate(studyMinutesProvider);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(todayProvider, (_, _) {
      setState(() => _newDay = true);
      ref.invalidate(progressStatsProvider);
    });
    ref.listen(progressStatsProvider, (_, next) {
      if (_newDay && !next.isLoading) setState(() => _newDay = false);
    });
    final today = ref.watch(todayProvider);
    final stats = ref.watch(progressStatsProvider);
    final minutes = ref.watch(studyMinutesProvider);

    final Widget progress;
    if ((stats.hasError && !stats.isLoading) ||
        (minutes.hasError && !minutes.isLoading)) {
      progress = _LoadError(onRetry: _retry);
    } else if (_newDay || !stats.hasValue || !minutes.hasValue) {
      progress = const _Placeholder();
    } else {
      final week = minutes.requireValue;
      progress = _Progress(
        completedSeconds: stats.requireValue.focusSecondsToday,
        targetMinutes: week == null ? null : week[today.weekday] ?? 0,
      );
    }

    return AnimatedScale(
      scale: _isPressed ? 0.98 : 1.0,
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOutCubic,
      child: Semantics(
        onTapHint: 'start a focus session',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _isPressed = true),
          onTapUp: (_) => setState(() => _isPressed = false),
          onTapCancel: () => setState(() => _isPressed = false),
          onTap: _onTap,
          // Same background as the All-Round Development card. The page
          // behind is plain black, so a blur would change nothing.
          child: GlassCard(
            borderRadius: 24,
            enableBlur: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              child: SizedBox(width: double.infinity, child: progress),
            ),
          ),
        ),
      ),
    );
  }
}

const _detailStyle = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 12,
  color: AppTheme.onBackground2,
);

/// Whole minutes, rounded down; "<1m" for a part of the first minute.
String _duration(int seconds) =>
    seconds > 0 && seconds < 60 ? '<1m' : formatMinutes(seconds ~/ 60);

class _Progress extends StatelessWidget {
  final int completedSeconds;

  /// Null when no study hours are saved; 0 is a rest day.
  final int? targetMinutes;

  const _Progress({
    required this.completedSeconds,
    required this.targetMinutes,
  });

  @override
  Widget build(BuildContext context) {
    final done = _duration(completedSeconds);
    final target = targetMinutes;

    if (target == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$done completed',
            semanticsLabel: "Today's focus: $done completed, no target set",
            style: _detailStyle,
          ),
          TextButton(
            onPressed: () => context.push(AppRoutes.studyHours),
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              foregroundColor: AppTheme.accentPurple,
            ),
            child: const Text('Set your daily target'),
          ),
        ],
      );
    }

    // A rest day shows no time, even if a session was done.
    if (target == 0) {
      return Center(
        child: Text(
          'Rest day!',
          semanticsLabel: "Today's focus: rest day",
          style: _detailStyle.copyWith(
            color: Colors.white,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }

    final goal = formatMinutes(target);
    final reached = completedSeconds >= target * 60;
    final String first;
    String? second;
    var status = '';
    if (reached) {
      first = 'Goal reached';
      status = ', goal reached';
      final extra = completedSeconds - target * 60;
      if (extra >= 60) second = '+${_duration(extra)}';
    } else {
      first = '$done of $goal';
      second = '${formatMinutes(target - completedSeconds ~/ 60)} left';
    }

    return Semantics(
      container: true,
      excludeSemantics: true,
      label: "Today's focus: $done completed, target $goal$status",
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: AppTheme.smd,
            children: [
              Text(first, style: _detailStyle),
              if (second != null) Text(second, style: _detailStyle),
            ],
          ),
          const SizedBox(height: AppTheme.sm),
          LinearProgressIndicator(
            value: (completedSeconds / (target * 60)).clamp(0.0, 1.0),
            minHeight: 6,
            color: AppTheme.accentPurple,
            backgroundColor: AppTheme.surfaceLight,
            borderRadius: BorderRadius.circular(AppTheme.radiusSm),
          ),
        ],
      ),
    );
  }
}

class _Placeholder extends StatelessWidget {
  const _Placeholder();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: "Loading today's progress",
      child: Container(
        height: 30,
        decoration: BoxDecoration(
          color: AppTheme.surfaceLight,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        ),
      ),
    );
  }
}

class _LoadError extends StatelessWidget {
  final VoidCallback onRetry;

  const _LoadError({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        const Text("Couldn't load today's progress", style: _detailStyle),
        TextButton(
          onPressed: onRetry,
          style: TextButton.styleFrom(foregroundColor: AppTheme.accentPurple),
          child: const Text('Retry'),
        ),
      ],
    );
  }
}
