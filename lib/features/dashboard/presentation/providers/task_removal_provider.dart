import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../study_topics/presentation/providers/study_topics_provider.dart';
import '../../domain/entities/dashboard_entity.dart';
import '../../domain/failures/removal_unconfirmed_failure.dart';
import '../../domain/usecases/dashboard_usecases.dart';
import 'dashboard_provider.dart';

/// What the student chose in a task's menu.
enum TaskRemovalKind {
  /// A task the student made: "Delete task".
  deleteTask,

  /// A Nova task: "Remove just this task". The topic stays in the plan.
  removeJustThis,

  /// A Nova task linked to a study topic: "Skip this topic". The task is
  /// removed and the topic's study_progress becomes skipped, in one call.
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

/// The signed-in user's id, null when signed out. Follows sign-in, sign-out
/// and a switch of account. Overridable in tests.
final signedInUserIdProvider = NotifierProvider<SignedInUserId, String?>(
  SignedInUserId.new,
);

class SignedInUserId extends Notifier<String?> {
  @override
  String? build() {
    final auth = Supabase.instance.client.auth;
    final sub = auth.onAuthStateChange.listen(
      (event) => state = event.session?.user.id,
    );
    ref.onDispose(sub.cancel);
    return auth.currentUser?.id;
  }

  /// A refreshed token keeps the same user: listeners hear only of a change.
  @override
  bool updateShouldNotify(String? previous, String? next) => previous != next;
}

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

/// The tasks on their way out of today's list.
class TaskRemovalState {
  /// Ids hidden from today's list: those waiting out their Undo time, those
  /// being sent, and those the server removed. A removed task is dropped on
  /// the server, so a reload never brings it back; keeping it hidden avoids a
  /// flash of the old list while the reload runs.
  final Set<String> hidden;

  /// The ids of [hidden] still waiting out their Undo time: what Undo brings
  /// back.
  final Set<String> unsent;

  const TaskRemovalState({this.hidden = const {}, this.unsent = const {}});

  /// Whether [taskId] is hidden from today's list.
  bool contains(String taskId) => hidden.contains(taskId);
}

final taskRemovalProvider =
    NotifierProvider<TaskRemovalController, TaskRemovalState>(
      TaskRemovalController.new,
    );

class _Pending {
  final DashboardTask task;
  final TaskRemovalKind kind;
  final Timer timer;
  _Pending(this.task, this.kind, this.timer);
}

/// Removal with Undo: the task disappears at once, and the request goes out
/// only when its Undo time ends, or earlier when [flush] is called (the app
/// goes to the background, the list refreshes, a plan is previewed). [undoAll]
/// before then brings back every task not sent yet, and sends nothing.
///
/// Everything here belongs to the user who was signed in when it started.
/// When the user signs out or another one signs in, unsent removals are
/// cancelled, the hidden ids cleared, and results that still arrive for the
/// previous user are ignored: no message, no reload.
class TaskRemovalController extends Notifier<TaskRemovalState> {
  final _pending = <String, _Pending>{};
  final _inFlight = <String, Future<void>>{};
  AppLifecycleListener? _lifecycle;
  ProviderSubscription<String?>? _userSub;
  bool _userBound = false;
  String? _user;

  /// Bumped when the user changes or this is disposed: a send that started
  /// under an older value is stale and changes nothing when it ends.
  int _generation = 0;

  @override
  TaskRemovalState build() {
    ref.onDispose(() {
      _generation++;
      _cancelUnsent();
      _lifecycle?.dispose();
    });
    return const TaskRemovalState();
  }

  /// Hides [task] and starts its Undo time. Returns null when it started,
  /// otherwise why the task cannot be removed (nothing changes then).
  String? remove(DashboardTask task, TaskRemovalKind kind) {
    final blocked = taskRemovalBlockedReason(ref.read, task);
    if (blocked != null) return blocked;
    _bindUser();
    if (state.hidden.contains(task.id)) return null; // already on its way out
    _lifecycle ??= AppLifecycleListener(onStateChange: _onLifecycle);
    final timer = Timer(ref.read(taskRemovalDelayProvider), () {
      _send(task.id, reload: true);
    });
    _pending[task.id] = _Pending(task, kind, timer);
    _emit(hidden: {...state.hidden, task.id});
    return null;
  }

  /// Undo: every task not sent yet comes back, and none of them is sent.
  /// Those already sent are not affected.
  void undoAll() {
    if (_pending.isEmpty) return;
    final back = _pending.keys.toSet();
    _cancelUnsent();
    _emit(hidden: state.hidden.difference(back));
  }

  /// Sends every removal still waiting out its Undo time now, and waits for
  /// those already being sent. [reload] false when the caller reloads the
  /// list itself.
  Future<void> flush({bool reload = true}) async {
    for (final id in _pending.keys.toList()) {
      _send(id, reload: reload);
    }
    await Future.wait(_inFlight.values.toList());
  }

  void _emit({required Set<String> hidden}) {
    state = TaskRemovalState(hidden: hidden, unsent: _pending.keys.toSet());
  }

  void _cancelUnsent() {
    for (final p in _pending.values) {
      p.timer.cancel();
    }
    _pending.clear();
  }

  /// Ties what happens from now on to the signed-in user. Read on the first
  /// removal only, so screens that never remove a task never touch auth.
  void _bindUser() {
    _userSub ??= ref.listen<String?>(
      signedInUserIdProvider,
      (_, next) => _onUser(next),
    );
    final now = ref.read(signedInUserIdProvider);
    if (!_userBound) {
      _userBound = true;
      _user = now;
    } else {
      _onUser(now);
    }
  }

  void _onUser(String? next) {
    if (next == _user) return;
    _user = next;
    _generation++;
    _cancelUnsent();
    state = const TaskRemovalState();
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
    _emit(hidden: state.hidden);
    final future = _commit(p, reload: reload);
    _inFlight[taskId] = future;
    future.whenComplete(() => _inFlight.remove(taskId));
  }

  Future<void> _commit(_Pending p, {required bool reload}) async {
    final generation = _generation;
    bool stale() => generation != _generation;
    final task = p.task;
    // A timer could have finished for this task while it was hidden (from
    // another screen): finished work is never removed.
    if (ref.read(pendingCompletionTaskIdsProvider).contains(task.id)) {
      _bringBack(task, 'It is finished and waiting to sync.');
      return;
    }
    final remove = ref.read(removeTaskUseCaseProvider);
    final params = (
      taskId: task.id,
      skipTopic: p.kind == TaskRemovalKind.skipTopic,
    );
    var failure = (await remove(params)).leftToNullable();
    if (stale()) return;
    if (failure is RemovalUnconfirmedFailure) {
      // The reply was lost: the call may have gone through. A repeated call
      // is harmless (an already dropped task is a success), so ask once more.
      failure = (await remove(params)).leftToNullable();
      if (stale()) return;
    }
    if (failure == null) {
      // The task is dropped: its saved timer blocks can never be used.
      try {
        await ref.read(taskTimerStoreProvider).removeProgress([task.id]);
      } catch (_) {
        // Forgotten on the next plan load instead.
      }
      if (stale()) return;
      await ref.read(dashboardPlanProvider.notifier).reloadSavedBlocks();
      if (stale()) return;
      _refreshAfterChange(p);
      if (reload) await _reload();
    } else if (failure is RemovalUnconfirmedFailure) {
      await _unconfirmed(p, stale);
    } else {
      // The server answered and refused: nothing changed.
      _bringBack(task, failure.message);
    }
  }

  /// The weekly counts, and My topics if it is open (autoDispose: a closed
  /// one is not loaded).
  void _refreshAfterChange(_Pending p) {
    ref.invalidate(progressStatsProvider);
    if (p.kind == TaskRemovalKind.skipTopic) ref.invalidate(myTopicsProvider);
  }

  /// Reloads today's list; false when that failed.
  Future<bool> _reload() async {
    try {
      // Not through flush: that would wait for this very send.
      await ref
          .read(dashboardPlanProvider.notifier)
          .refresh(flushRemovals: false);
      return true;
    } catch (_) {
      // The task list shows its own error.
      return false;
    }
  }

  /// Still no answer after the retry. The server may or may not have
  /// removed the task: the reloaded list says which. If it cannot be
  /// reloaded either, the task is shown again.
  Future<void> _unconfirmed(_Pending p, bool Function() stale) async {
    final task = p.task;
    _refreshAfterChange(p);
    final reloaded = await _reload();
    if (stale()) return;
    final stillThere =
        !reloaded ||
        (ref
                .read(dashboardPlanProvider)
                .valueOrNull
                ?.tasks
                .any((t) => t.id == task.id) ??
            true);
    if (stillThere) _emit(hidden: {...state.hidden}..remove(task.id));
    ref.read(taskActionErrorProvider.notifier).state = !reloaded
        ? 'Couldn\'t confirm the change. "${task.title}" is shown again.'
        : stillThere
        ? 'Couldn\'t confirm the change. "${task.title}" is still in your '
              'list.'
        : 'Couldn\'t confirm the change. "${task.title}" is no longer in '
              'your list.';
  }

  void _bringBack(DashboardTask task, String reason) {
    _emit(hidden: {...state.hidden}..remove(task.id));
    ref.read(taskActionErrorProvider.notifier).state =
        '"${task.title}" was not deleted and is back in your list. $reason';
  }
}
