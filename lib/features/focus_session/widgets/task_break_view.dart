import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../dashboard/domain/entities/dashboard_entity.dart';

/// "25 of 45 min": saved minutes of a task out of its timer.
String taskProgressLabel(int savedSeconds, int plannedSeconds) =>
    '${savedSeconds ~/ 60} of ${(plannedSeconds / 60).ceil()} min';

/// Shown between two blocks of a task timer. The block is already saved, so
/// leaving the app or this screen loses nothing; the next block starts only
/// when [onNextBlock] is tapped.
class TaskBreakView extends StatelessWidget {
  const TaskBreakView({
    super.key,
    required this.taskTitle,
    required this.savedSeconds,
    required this.plannedSeconds,
    required this.nextBlockSeconds,
    required this.breakSecondsLeft,
    required this.onNextBlock,
    required this.onStop,
    this.suggestion,
    this.onSwitch,
    this.onDismissSuggestion,
  });

  final String? taskTitle;
  final int savedSeconds;
  final int plannedSeconds;
  final int nextBlockSeconds;

  /// Seconds left of the 5-minute break; 0 once it is over.
  final int breakSecondsLeft;
  final VoidCallback onNextBlock;

  /// "Stop here": closes the timer, the saved blocks stay.
  final VoidCallback onStop;

  /// A pending task on another topic, offered after two blocks in a row on
  /// one topic.
  final DashboardTask? suggestion;
  final VoidCallback? onSwitch;
  final VoidCallback? onDismissSuggestion;

  static String _clock(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final onBreak = breakSecondsLeft > 0;
    final progress = plannedSeconds <= 0
        ? 0.0
        : (savedSeconds / plannedSeconds).clamp(0.0, 1.0);
    return _ScrollableScreen(
      children: [
        Text(
          'Block saved',
          key: const Key('task-break-title'),
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
            fontFamily: 'GoogleSans',
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.w700,
          ),
        ),
        if (taskTitle != null) ...[
          const SizedBox(height: 6),
          Text(
            taskTitle!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              fontFamily: 'GoogleSans',
              color: AppTheme.textSecondary,
            ),
          ),
        ],
        const SizedBox(height: 20),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: progress,
            minHeight: 8,
            backgroundColor: AppTheme.white.withValues(alpha: 0.08),
            color: AppTheme.accentPurple,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          taskProgressLabel(savedSeconds, plannedSeconds),
          key: const Key('task-break-progress'),
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            fontFamily: 'GoogleSans',
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.w600,
          ),
        ),
        const Spacer(),
        Center(
          child: Text(
            onBreak ? _clock(breakSecondsLeft) : 'Break over',
            style: Theme.of(context).textTheme.displaySmall?.copyWith(
              fontFamily: 'GoogleSans',
              color: AppTheme.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Center(
          child: Text(
            onBreak
                ? 'Take a break. You can leave the app; your progress '
                      'is saved.'
                : 'Start the next block when you are ready.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              fontFamily: 'GoogleSans',
              color: AppTheme.textSecondary,
            ),
          ),
        ),
        const Spacer(),
        if (suggestion != null) ...[
          _SuggestionCard(
            task: suggestion!,
            onSwitch: onSwitch,
            onDismiss: onDismissSuggestion,
          ),
          const SizedBox(height: 16),
        ],
        ElevatedButton(
          key: const Key('task-break-next'),
          onPressed: onNextBlock,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.accentPurple,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(28),
            ),
          ),
          child: Text(
            'Start next block (${(nextBlockSeconds / 60).ceil()} min)',
            style: const TextStyle(
              fontFamily: 'GoogleSans',
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(height: 8),
        TextButton(
          key: const Key('task-break-stop'),
          onPressed: onStop,
          child: const Text(
            'Stop here',
            style: TextStyle(
              fontFamily: 'GoogleSans',
              color: AppTheme.textSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

/// A full screen whose content scrolls when it does not fit (long titles,
/// small screens, large text), so its buttons stay reachable. [Spacer]s in
/// [children] share out any extra height.
class _ScrollableScreen extends StatelessWidget {
  const _ScrollableScreen({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.background,
      child: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shown instead of the timer when a task's saved blocks could not be read,
/// or a finished block could not be saved: nothing is presented as saved,
/// and the student can try again or leave.
class TaskTimerProblemView extends StatelessWidget {
  const TaskTimerProblemView({
    super.key,
    required this.title,
    required this.message,
    required this.retryLabel,
    required this.onRetry,
    required this.leaveLabel,
    required this.onLeave,
    this.busy = false,
  });

  final String title;
  final String message;
  final String retryLabel;
  final VoidCallback onRetry;
  final String leaveLabel;
  final VoidCallback onLeave;

  /// A retry is in progress: both buttons are disabled.
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return _ScrollableScreen(
      children: [
        Text(
          title,
          key: const Key('task-problem-title'),
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
            fontFamily: 'GoogleSans',
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          message,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            fontFamily: 'GoogleSans',
            color: AppTheme.textSecondary,
          ),
        ),
        const Spacer(),
        ElevatedButton(
          key: const Key('task-problem-retry'),
          onPressed: busy ? null : onRetry,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.accentPurple,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(28),
            ),
          ),
          child: Text(
            retryLabel,
            style: const TextStyle(
              fontFamily: 'GoogleSans',
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(height: 8),
        TextButton(
          key: const Key('task-problem-leave'),
          onPressed: busy ? null : onLeave,
          child: Text(
            leaveLabel,
            style: const TextStyle(
              fontFamily: 'GoogleSans',
              color: AppTheme.textSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _SuggestionCard extends StatelessWidget {
  const _SuggestionCard({required this.task, this.onSwitch, this.onDismiss});

  final DashboardTask task;
  final VoidCallback? onSwitch;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final topic = task.studyTopicName ?? task.subject;
    return Container(
      key: const Key('task-break-suggestion'),
      padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
      decoration: BoxDecoration(
        color: AppTheme.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.white.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Two blocks on one topic. Switch for a change?',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textSecondary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  task.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  topic,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            key: const Key('task-break-switch'),
            onPressed: onSwitch,
            child: const Text(
              'Switch',
              style: TextStyle(
                fontFamily: 'GoogleSans',
                color: AppTheme.accentPurple,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          IconButton(
            key: const Key('task-break-dismiss'),
            tooltip: 'Dismiss',
            onPressed: onDismiss,
            icon: const Icon(
              Icons.close_rounded,
              size: 18,
              color: AppTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}
