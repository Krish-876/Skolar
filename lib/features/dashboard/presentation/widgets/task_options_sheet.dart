import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/task_list_tile.dart';

/// Label of the screen-reader action that opens a task's menu.
const taskOptionsActionLabel = 'Task options';

/// A to-do list row: tap starts the timer as before ([TaskListTile]); a long
/// press (or the screen-reader action "Task options") opens the task's menu.
class RemovableTaskTile extends ConsumerWidget {
  final DashboardTask task;
  final ValueChanged<DashboardTask>? onStart;
  final bool syncing;

  const RemovableTaskTile({
    super.key,
    required this.task,
    this.onStart,
    this.syncing = false,
  });

  void _open(BuildContext context) {
    HapticFeedback.lightImpact();
    showTaskOptionsSheet(context, task);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Semantics(
      container: true,
      customSemanticsActions: {
        const CustomSemanticsAction(label: taskOptionsActionLabel): () =>
            _open(context),
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: () => _open(context),
        child: TaskListTile(task: task, onStart: onStart, syncing: syncing),
      ),
    );
  }
}

/// The menu for [task]: what can be removed, or why nothing can.
Future<void> showTaskOptionsSheet(BuildContext context, DashboardTask task) {
  final messenger = ScaffoldMessenger.of(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: AppTheme.surface,
    builder: (_) => TaskOptionsSheet(task: task, messenger: messenger),
  );
}

const _titleStyle = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 18,
  fontWeight: FontWeight.w700,
  color: AppTheme.onBackground,
);

const _noteStyle = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 14,
  color: AppTheme.textSecondary,
);

class TaskOptionsSheet extends ConsumerWidget {
  final DashboardTask task;

  /// The page's messenger, captured before the sheet opened, for "Task
  /// deleted" after the sheet is gone.
  final ScaffoldMessengerState messenger;

  const TaskOptionsSheet({
    super.key,
    required this.task,
    required this.messenger,
  });

  void _choose(BuildContext context, WidgetRef ref, TaskRemovalKind kind) {
    Navigator.of(context).pop();
    final controller = ref.read(taskRemovalProvider.notifier);
    ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? shown;
    var closed = false;
    final blocked = controller.remove(
      task,
      kind,
      onSend: () {
        if (!closed) shown?.close();
      },
    );
    messenger.removeCurrentSnackBar();
    if (blocked != null) {
      messenger.showSnackBar(SnackBar(content: Text(blocked)));
      return;
    }
    shown = messenger.showSnackBar(
      SnackBar(
        content: const Text('Task deleted'),
        duration: ref.read(taskRemovalDelayProvider),
        persist: false,
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => controller.undo(task.id),
        ),
      ),
    );
    shown.closed.then((_) => closed = true);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final blocked = taskRemovalBlockedReason(ref.watch, task);
    final topicName = task.studyTopicName;
    final linked = task.fromNova && task.studyTopicId != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(task.title, style: _titleStyle),
            const SizedBox(height: 8),
            if (blocked != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(blocked, style: _noteStyle),
              )
            else if (!task.fromNova)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.delete_outline),
                title: const Text('Delete task'),
                onTap: () => _choose(context, ref, TaskRemovalKind.deleteTask),
              )
            else ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.remove_circle_outline),
                title: const Text('Remove just this task'),
                subtitle: linked
                    ? const Text(
                        'It can come back in your next plan, because its '
                        'topic is not finished yet.',
                      )
                    : null,
                onTap: () =>
                    _choose(context, ref, TaskRemovalKind.removeJustThis),
              ),
              if (linked)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.skip_next_outlined),
                  title: const Text('Skip this topic'),
                  subtitle: Text(
                    topicName == null
                        ? 'Nova stops planning this topic.'
                        : 'Nova stops planning $topicName.',
                  ),
                  onTap: () => _choose(context, ref, TaskRemovalKind.skipTopic),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
