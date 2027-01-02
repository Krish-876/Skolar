import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/domain/entities/student_goal.dart';
import 'package:Skolar/features/dashboard/data/datasources/dsa_datasource.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart'
    show dashboardPlanProvider;
import 'package:Skolar/features/dashboard/presentation/providers/problem_answer_provider.dart'
    show dsaDataSourceProvider;
import 'package:Skolar/features/dashboard/presentation/providers/student_goals_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/task_list_tile.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart'
    show placementDataSourceProvider, placementErrorMessage;
import 'package:Skolar/features/placement/presentation/widgets/placement_widgets.dart'
    show openProblem, openStudyLink;

/// Label of the screen-reader action that opens a task's menu.
const taskOptionsActionLabel = 'Task options';

/// A to-do list row: tap starts the timer as before ([TaskListTile]); a long
/// press (or the screen-reader action "Task options") opens the task's menu.
class RemovableTaskTile extends ConsumerWidget {
  final DashboardTask task;
  final ValueChanged<DashboardTask>? onStart;
  final bool syncing;

  /// Saved timer blocks of this task, in seconds (0 when none).
  final int savedSeconds;

  /// Saved blocks the server refused, in seconds (0 when none).
  final int refusedSeconds;

  const RemovableTaskTile({
    super.key,
    required this.task,
    this.onStart,
    this.syncing = false,
    this.savedSeconds = 0,
    this.refusedSeconds = 0,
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
        child: TaskListTile(
          task: task,
          onStart: onStart,
          syncing: syncing,
          savedSeconds: savedSeconds,
          refusedSeconds: refusedSeconds,
        ),
      ),
    );
  }
}

/// Whether [task] is a weekly-goal task of one of [goals]: a Nova task with
/// no study topic whose title is a goal's title (trimmed, ignoring case), the
/// way the planner matches them.
bool isGoalTask(DashboardTask task, Iterable<StudentGoal> goals) {
  if (!task.fromNova || task.studyTopicId != null) return false;
  final key = task.title.trim().toLowerCase();
  return key.isNotEmpty &&
      goals.any((g) => g.title.trim().toLowerCase() == key);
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

class TaskOptionsSheet extends ConsumerStatefulWidget {
  final DashboardTask task;

  /// The page's messenger, captured before the sheet opened, for "Task
  /// deleted" after the sheet is gone.
  final ScaffoldMessengerState messenger;

  const TaskOptionsSheet({
    super.key,
    required this.task,
    required this.messenger,
  });

  @override
  ConsumerState<TaskOptionsSheet> createState() => _TaskOptionsSheetState();
}

class _TaskOptionsSheetState extends ConsumerState<TaskOptionsSheet> {
  /// Why the last choice was refused, when the rule changed between drawing
  /// the menu and the tap.
  String? _refused;

  DashboardTask get task => widget.task;

  void _choose(TaskRemovalKind kind) {
    final blocked = ref.read(taskRemovalProvider.notifier).remove(task, kind);
    if (blocked != null) {
      // The menu stays open and says why. "Task deleted" for other tasks is
      // left as it is.
      setState(() => _refused = blocked);
      return;
    }
    Navigator.of(context).pop();
    showRemovalUndo(widget.messenger, ref.read(taskRemovalDelayProvider));
  }

  /// The topic's primary link, else its backup. Loaded only when tapped.
  Future<void> _openLink() async {
    final id = task.studyTopicId;
    if (id == null) return;
    final messenger = widget.messenger;
    try {
      final links = await ref.read(placementDataSourceProvider).linksFor(id);
      if (!mounted) return;
      if (links.isEmpty) {
        messenger.showSnackBar(
          const SnackBar(content: Text('This topic has no study link yet.')),
        );
        return;
      }
      await openStudyLink(context, links.first);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(placementErrorMessage(e))));
    }
  }

  /// "I know this topic": checks the topic with 2 of its problems, today if
  /// today's new problems are not planned yet, else on the next study day.
  Future<void> _checkTopic() async {
    final messenger = widget.messenger;
    final topic = task.subject;
    final now = DateTime.now();
    // Read before the pop: the sheet (and its ref) is disposed once it closes,
    // which can happen before the request returns.
    final dsa = ref.read(dsaDataSourceProvider);
    final plan = ref.read(dashboardPlanProvider.notifier);
    Navigator.of(context).pop();
    String message;
    try {
      final outcome = await dsa.startTopicCheck(
        topic,
        DateTime(now.year, now.month, now.day),
      );
      message = switch (outcome) {
        TopicCheckOutcome.scheduledToday =>
          'Topic check added: 2 $topic problems are on today\'s list.',
        TopicCheckOutcome.queued =>
          'Topic check set: 2 $topic problems come on your next study day.',
        TopicCheckOutcome.alreadyPlanned =>
          'A topic check for $topic is already planned.',
        TopicCheckOutcome.notEnoughProblems =>
          '$topic has fewer than 2 new problems left to check with.',
      };
      if (outcome == TopicCheckOutcome.scheduledToday) {
        await plan.refresh();
      }
    } catch (_) {
      message = "Couldn't start the topic check. Please try again.";
    }
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final blocked = taskRemovalBlockedReason(ref.watch, task) ?? _refused;
    final topicName = task.studyTopicName;
    final linked = task.fromNova && task.studyTopicId != null;
    // Goals are read only for a task that could be a goal's. A paused goal
    // plans nothing, so its tasks do not come back.
    final goalTask =
        task.fromNova &&
        task.studyTopicId == null &&
        isGoalTask(
          task,
          (ref.watch(studentGoalsProvider).valueOrNull ?? const []).where(
            (g) => !g.paused,
          ),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(task.title, style: _titleStyle),
            const SizedBox(height: 8),
            if (task.studyTopicId != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.open_in_new_rounded),
                title: const Text('Open study link'),
                subtitle: const Text('Opens a free page outside the app.'),
                onTap: _openLink,
              ),
            if (task.isProblemTask && task.problemUrl != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.open_in_new_rounded),
                title: const Text('Open problem'),
                onTap: () => openProblem(context, task.problemUrl!),
              ),
            if (task.isProblemTask && !task.completed)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.fact_check_outlined),
                title: const Text('I know this topic'),
                subtitle: Text(
                  'Solve 2 ${task.subject} problems on your own and the rest '
                  'of the topic is skipped.',
                ),
                onTap: _checkTopic,
              ),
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
                subtitle: task.isProblemTask
                    ? const Text(
                        'The problem is marked skipped and does not come '
                        'back.',
                      )
                    : null,
                onTap: () => _choose(TaskRemovalKind.deleteTask),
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
                    : goalTask
                    ? const Text(
                        'It can come back in your next plan while its goal '
                        'is active.',
                      )
                    : null,
                onTap: () => _choose(TaskRemovalKind.removeJustThis),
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
                  onTap: () => _choose(TaskRemovalKind.skipTopic),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Shows the one "Task deleted" message for every removal still waiting out
/// its Undo time, in place of the current message: it counts them ("2 tasks
/// deleted"), its Undo brings all of them back, and it closes by itself when
/// none is left to undo. Called on each new removal, so it lasts until the
/// newest one's time is over.
void showRemovalUndo(ScaffoldMessengerState messenger, Duration duration) {
  messenger.removeCurrentSnackBar();
  var open = true;
  late final ScaffoldFeatureController<SnackBar, SnackBarClosedReason> shown;
  void close() {
    if (!open) return;
    open = false;
    shown.close();
  }

  shown = messenger.showSnackBar(
    SnackBar(
      content: _UndoMessage(onNothingLeft: close),
      duration: duration,
      persist: false,
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () {
          // The action closes the message itself.
          open = false;
          ProviderScope.containerOf(
            messenger.context,
            listen: false,
          ).read(taskRemovalProvider.notifier).undoAll();
        },
      ),
    ),
  );
  shown.closed.then((_) => open = false);
}

class _UndoMessage extends ConsumerWidget {
  final VoidCallback onNothingLeft;
  const _UndoMessage({required this.onNothingLeft});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final left = ref.watch(taskRemovalProvider.select((s) => s.unsent.length));
    if (left == 0) {
      // Everything was sent or undone, possibly before this was first drawn
      // (the app went to the background): nothing left to undo. Closed after
      // the frame, not while building.
      WidgetsBinding.instance.addPostFrameCallback((_) => onNothingLeft());
    }
    return Text(left <= 1 ? 'Task deleted' : '$left tasks deleted');
  }
}
