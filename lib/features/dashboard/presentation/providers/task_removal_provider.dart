import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/dashboard_entity.dart';
import '../../domain/usecases/dashboard_usecases.dart';
import 'dashboard_provider.dart';
import 'finished_topic_provider.dart';

/// What the student chose in a task's menu.
enum TaskRemovalKind {
  /// A task the student made: "Delete task".
  deleteTask,

  /// A Nova task: "Remove just this task". The topic stays in the plan.
  removeJustThis,

  /// A Nova task linked to a study topic: "Skip this topic". The task is
  /// removed and the topic's study_progress becomes skipped.
  skipTopic,
}

/// How long "Task deleted" offers Undo before the request is sent.
/// Overridable in tests.
final taskRemovalDelayProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 5),
);

/// Overridable in tests.
final removeTaskUseCaseProvider = Provider<RemoveTask>(
  (ref) => RemoveTask(ref.read(dashboardRepositoryProvider)),
);

/// Sets a study topic's progress to skipped. Overridable in tests.
final markTopicSkippedProvider = Provider<Future<void> Function(String)>(
  (ref) =>
      (id) => ref.read(studyProgressDataSourceProvider).markTopicSkipped(id),
);

/// Why [task] cannot be removed right now, or null when it can. [read] is
/// `ref.read` or `ref.watch` of a provider or a widget.
String? taskRemovalBlockedReason(
  T Function<T>(ProviderListenable<T>) read,
  DashboardTask task,
) {
  if (task.completed) return finishedTaskKeptMessage;
  if (read(activeTaskTimerProvider) == task.id) {
    return 'This task\'s timer is running. Stop it before deleting the task.';
  }
  if (read(pendingCompletionTaskIdsProvider).contains(task.id)) {
    return 'This task is finished and waiting to sync, so it can\'t be '
        'deleted.';
  }
  return null;
}

const finishedTaskKeptMessage =
    'This task is finished. Finished work is kept in your history.';

/// Ids of tasks hidden from today's list: those waiting out their Undo time,
/// those being sent, and those the server removed. A removed task is dropped
/// on the server, so a reload never brings it back; keeping it hidden avoids
/// a flash of the old list while the reload runs. A failed request takes the
/// id out again, which brings the task back.
final taskRemovalProvider =
    NotifierProvider<TaskRemovalController, Set<String>>(
      TaskRemovalController.new,
    );

class _Pending {
  final DashboardTask task;
  final TaskRemovalKind kind;
  final Timer timer;
  final VoidCallback? onSend;
  _Pending(this.task, this.kind, this.timer, this.onSend);
}

/// Removal with Undo: the task disappears at once, and the request goes out
/// only when the Undo time ends, or earlier when [flush] is called (the app
/// goes to the background, the list refreshes, a plan is previewed). Undo
/// before then sends nothing.
class TaskRemovalController extends Notifier<Set<String>> {
  final _pending = <String, _Pending>{};
  final _inFlight = <String, Future<void>>{};
  AppLifecycleListener? _lifecycle;

  @override
  Set<String> build() {
    ref.onDispose(() {
      for (final p in _pending.values) {
        p.timer.cancel();
      }
      _pending.clear();
      _lifecycle?.dispose();
    });
    return const {};
  }

  /// Whether [taskId] is waiting out its Undo time.
  bool isPending(String taskId) => _pending.containsKey(taskId);

  /// Hides [task] and starts its Undo time. Returns null when it started,
  /// otherwise why the task cannot be removed (nothing changes then).
  /// [onSend] runs when the Undo time is over and the request goes out, so
  /// the caller can close its "Task deleted" message.
  String? remove(
    DashboardTask task,
    TaskRemovalKind kind, {
    VoidCallback? onSend,
  }) {
    final blocked = taskRemovalBlockedReason(ref.read, task);
    if (blocked != null) return blocked;
    if (state.contains(task.id)) return null; // already on its way out
    _lifecycle ??= AppLifecycleListener(onStateChange: _onLifecycle);
    final timer = Timer(ref.read(taskRemovalDelayProvider), () {
      _send(task.id, reload: true);
    });
    _pending[task.id] = _Pending(task, kind, timer, onSend);
    state = {...state, task.id};
    return null;
  }

  /// Undo: the task comes back and nothing is sent. False when it is too
  /// late (the request already went out).
  bool undo(String taskId) {
    final p = _pending.remove(taskId);
    if (p == null) return false;
    p.timer.cancel();
    state = {...state}..remove(taskId);
    return true;
  }

  /// Sends every removal still waiting out its Undo time now, and waits for
  /// those already being sent. [reload] false when the caller reloads the
  /// list itself.
  Future<void> flush({bool reload = true}) async {
    final ids = _pending.keys.toList();
    for (final id in ids) {
      _send(id, reload: reload);
    }
    await Future.wait(_inFlight.values.toList());
  }

  void _onLifecycle(AppLifecycleState s) {
    if (s == AppLifecycleState.hidden ||
        s == AppLifecycleState.paused ||
        s == AppLifecycleState.detached) {
      flush();
    }
  }

  void _send(String taskId, {required bool reload}) {
    final p = _pending.remove(taskId);
    if (p == null) return;
    p.timer.cancel();
    p.onSend?.call();
    final future = _commit(p, reload: reload);
    _inFlight[taskId] = future;
    future.whenComplete(() => _inFlight.remove(taskId));
  }

  Future<void> _commit(_Pending p, {required bool reload}) async {
    final task = p.task;
    // A timer could have finished for this task while it was hidden (from
    // another screen): finished work is never removed.
    if (ref.read(pendingCompletionTaskIdsProvider).contains(task.id)) {
      _bringBack(task, 'It is finished and waiting to sync.');
      return;
    }
    final result = await ref.read(removeTaskUseCaseProvider)(task.id);
    final failure = result.leftToNullable();
    if (failure != null) {
      _bringBack(task, failure.message);
      return;
    }
    String? skipError;
    final topicId = task.studyTopicId;
    if (p.kind == TaskRemovalKind.skipTopic && topicId != null) {
      try {
        await ref.read(markTopicSkippedProvider)(topicId);
      } catch (_) {
        skipError =
            'The task was removed, but the topic could not be skipped. '
            'Try again from My topics.';
      }
    }
    ref.invalidate(progressStatsProvider);
    if (reload) {
      try {
        // Not through flush: that would wait for this very send.
        await ref
            .read(dashboardPlanProvider.notifier)
            .refresh(flushRemovals: false);
      } catch (_) {
        // The task list shows its own error.
      }
    }
    if (skipError != null) {
      ref.read(taskActionErrorProvider.notifier).state = skipError;
    }
  }

  void _bringBack(DashboardTask task, String reason) {
    state = {...state}..remove(task.id);
    ref.read(taskActionErrorProvider.notifier).state =
        '"${task.title}" was not deleted and is back in your list. $reason';
  }
}
