import 'package:flutter/material.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/focus_session/widgets/task_break_view.dart'
    show taskProgressLabel;

/// Renders a single remaining task: status circle, title, subject, and the
/// timer duration attached to it.
///
/// Tapping the tile starts the task's timer ([onStart]); there is no manual
/// check-off, a task is completed only by its timer running to the end.
class TaskListTile extends StatelessWidget {
  final DashboardTask task;
  final ValueChanged<DashboardTask>? onStart;

  /// The timer finished on this device and the completion is waiting to sync.
  final bool syncing;

  /// Saved timer blocks of this task on this device, in seconds. When above
  /// 0 the tile shows "25 of 45 min" and tapping it resumes from there.
  final int savedSeconds;

  /// Saved blocks the server refused, in seconds: kept on the device and
  /// shown, but not counted toward the task.
  final int refusedSeconds;
  final bool showDivider; // kept for signature compatibility, unused here

  const TaskListTile({
    super.key,
    required this.task,
    this.onStart,
    this.syncing = false,
    this.savedSeconds = 0,
    this.refusedSeconds = 0,
    this.showDivider = false,
  });

  String get _formattedDuration {
    if (savedSeconds > 0 && !task.completed) {
      return taskProgressLabel(savedSeconds, task.timerDuration.inSeconds);
    }
    final d = task.timerDuration;
    if (d.inHours > 0) {
      final mins = d.inMinutes % 60;
      return mins == 0 ? '${d.inHours}h' : '${d.inHours}h ${mins}m';
    }
    return '${d.inMinutes}m';
  }

  @override
  Widget build(BuildContext context) {
    final onStart = this.onStart;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onStart == null || task.completed || syncing
          ? null
          : () => onStart(task),
      child: _buildCard(context),
    );
  }

  Widget _buildCard(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.white.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppTheme.white.withValues(alpha: 0.05),
          width: 1,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _CircleCheckbox(checked: task.completed),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  task.title,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textPrimary,
                    fontWeight: FontWeight.w600,
                    decoration: task.completed
                        ? TextDecoration.lineThrough
                        : null,
                  ),
                ),
                const SizedBox(height: 6),
                if (task.carriedOver && !syncing) ...[
                  Text(
                    'From an earlier day',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontFamily: 'GoogleSans',
                      color: AppTheme.textSecondary,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
                if (refusedSeconds > 0 && !task.completed) ...[
                  Text(
                    '${(refusedSeconds / 60).round()} min not counted',
                    key: const Key('task-refused-blocks'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontFamily: 'GoogleSans',
                      color: AppTheme.wishlist,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
                if (syncing) ...[
                  Text(
                    'Saved, will sync',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontFamily: 'GoogleSans',
                      color: AppTheme.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
                Text(
                  task.subject,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.timer_outlined,
                size: 14,
                color: AppTheme.textSecondary,
              ),
              const SizedBox(width: 4),
              Text(
                _formattedDuration,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontFamily: 'GoogleSans',
                  color: AppTheme.textSecondary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Status indicator only: a task is never checked off by tapping this.
class _CircleCheckbox extends StatelessWidget {
  final bool checked;

  const _CircleCheckbox({required this.checked});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: checked ? AppTheme.accent : AppTheme.transparent,
          border: Border.all(
            color: checked ? AppTheme.accent : AppTheme.textSecondary,
            width: 1.5,
          ),
        ),
        child: checked
            ? const Icon(Icons.check, size: 14, color: AppTheme.onPrimary)
            : null,
      ),
    );
  }
}
