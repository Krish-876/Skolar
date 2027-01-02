import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../focus_session/controllers/local_task_timer.dart';
import '../../../focus_session/data/models/pending_completion.dart';
import '../../../focus_session/services/pending_block_sync.dart';
import '../../../focus_session/services/pending_completion_sync.dart';
import '../../../focus_session/services/task_timer_store.dart';
import '../../../placement/presentation/providers/placement_provider.dart'
    show placementForecastProvider;
import '../../domain/failures/task_rejected_failure.dart';

import '../../../../core/services/activity_log_service.dart';
import '../../../../core/services/activity_log_service_impl.dart';
import '../../../../core/utils/usecase.dart';
import '../../data/datasources/dashboard_datasource.dart';
import '../../data/datasources/dashboard_supabase_datasource.dart';
import '../../data/repository_impl/dashboard_repository_impl.dart';
import '../../domain/entities/dashboard_entity.dart';
import '../../domain/repositories/dashboard_repository.dart';
import '../../domain/usecases/dashboard_usecases.dart';
import 'problem_answer_provider.dart';
import 'task_removal_provider.dart';

export '../../data/datasources/dashboard_datasource.dart'
    show DashboardDummyDataSource;

enum StreakViewMode { week, month }

/// Every visual state the expanded task section can be in — driven by the
/// on-page debug toggle so each one can be reviewed without waiting on real
/// async timing or engineering a real error/stale response.
enum DebugTaskSectionState {
  real,
  loading,
  error,
  stale,
  noTasksRemaining,
  noDataYet,
}

// ---------------------------------------------------------------------------
// Activity log service provider
// ---------------------------------------------------------------------------

/// Exposed so focus_timer_page.dart can call it after a session completes.
final activityLogServiceProvider = Provider<ActivityLogService>(
  (ref) => ActivityLogServiceImpl(Supabase.instance.client),
);

// ---------------------------------------------------------------------------
// Dashboard data providers
// ---------------------------------------------------------------------------

/// Switch this to DashboardDummyDataSource() to go back to dummy data.
/// Kept as a separate Provider so tests can override it with a
/// DashboardDummyDataSource without touching anything else.
final dashboardDataSourceProvider = Provider<DashboardDataSource>((ref) {
  // The store is read on each call: it follows the signed-in account.
  TaskTimerStore store() => ref.read(taskTimerStoreProvider);
  return DashboardSupabaseDataSource(
    Supabase.instance.client,
    locallyHeldTaskIds: () => locallyHeldTaskIds(store()),
    // Done or dropped: saved blocks and refused ones go (unsent blocks are
    // queued first, and still sent: they count either way).
    forgetSavedBlocks: (ids) async {
      final s = store();
      await s.removeProgress(ids);
      await s.forgetRefusedBlocks(ids);
    },
  );
});

final dashboardRepositoryProvider = Provider<DashboardRepository>(
  (ref) => DashboardRepositoryImpl(ref.read(dashboardDataSourceProvider)),
);

final _getProgressStatsProvider = Provider(
  (ref) => GetProgressStats(ref.read(dashboardRepositoryProvider)),
);
final _getDashboardPlanProvider = Provider(
  (ref) => GetDashboardPlan(ref.read(dashboardRepositoryProvider)),
);
final _completeTaskProvider = Provider(
  (ref) => CompleteTask(ref.read(dashboardRepositoryProvider)),
);
final _addTaskProvider = Provider(
  (ref) => AddTask(ref.read(dashboardRepositoryProvider)),
);
final _getUserSubjectsProvider = Provider(
  (ref) => GetUserSubjects(ref.read(dashboardRepositoryProvider)),
);

final progressStatsProvider = FutureProvider<ProgressStats>((ref) async {
  final result = await ref.read(_getProgressStatsProvider)(const NoParams());
  return result.fold(
    (failure) => throw Exception(failure.message),
    (data) => data,
  );
});

/// The student's own subjects, for the add-task form's picker.
final userSubjectOptionsProvider =
    FutureProvider.autoDispose<List<SubjectOption>>((ref) async {
      final result = await ref.read(_getUserSubjectsProvider)(const NoParams());
      return result.fold(
        (failure) => throw Exception(failure.message),
        (data) => data,
      );
    });

final streakViewModeProvider = StateProvider<StreakViewMode>(
  (ref) => StreakViewMode.week,
);

final debugTaskSectionStateProvider = StateProvider<DebugTaskSectionState>(
  (ref) => DebugTaskSectionState.real,
);

/// Bumped by `DashboardPage`'s pull-to-refresh on every reload — a plain
/// counter other widgets can `ref.listen` for, not data itself. The week
/// strip (`_WeekStrip` in streak_strip.dart) listens for this to page itself
/// back to the current week on refresh, regardless of which week the user
/// had swiped to.
final dashboardRefreshSignalProvider = StateProvider<int>((ref) => 0);

/// Local persistence for task timers, for the signed-in account only: other
/// accounts' records on this device are kept but never read, shown or sent.
/// A new store is made when the account changes. Overridable in tests.
final taskTimerStoreProvider = Provider<TaskTimerStore>(
  (ref) => TaskTimerStore.forAccount(ref.watch(signedInUserIdProvider)),
);

/// The account whose session the Supabase client is using right now (null
/// when signed out). Read synchronously before and after every send, so a
/// record is never sent, nor its answer applied, under another account.
/// Overridable in tests.
final liveUserIdProvider = Provider<String? Function()>(
  (ref) =>
      () => Supabase.instance.client.auth.currentUser?.id,
);

/// Tasks this device holds work for: saved blocks, or a completion still
/// waiting to sync. An earlier-day task stays listed for either.
Future<Set<String>> locallyHeldTaskIds(TaskTimerStore store) async {
  final pending = (await store.loadPending()).map((c) => c.taskId);
  final saved = (await store.loadAllProgress()).keys;
  return {...saved, ...pending};
}

/// Saved timer blocks of unfinished tasks on this device, by task id: the
/// task list shows "25 of 45 min" from it. Refreshed with
/// [DashboardPlanNotifier.reloadSavedBlocks] whenever the store changes.
final savedTaskBlocksProvider = StateProvider<Map<String, TaskProgress>>(
  (ref) => const {},
);

/// Ids of tasks whose timer finished on this device but whose completion has
/// not reached the server yet. The task list labels them "Saved, will sync".
final pendingCompletionTaskIdsProvider = StateProvider<Set<String>>(
  (ref) => const {},
);

/// The task whose timer screen is open (or being opened), so a double tap
/// cannot stack two timers.
final activeTaskTimerProvider = StateProvider<String?>((ref) => null);

/// Last task-action error (e.g. a missed task could not be completed), for
/// the UI to show once. The plan itself stays on screen when an action fails.
final taskActionErrorProvider = StateProvider<String?>((ref) => null);

final dashboardPlanProvider =
    AsyncNotifierProvider<DashboardPlanNotifier, DashboardPlan>(
      DashboardPlanNotifier.new,
    );

class DashboardPlanNotifier extends AsyncNotifier<DashboardPlan> {
  static const _retryEvery = Duration(seconds: 30);

  Timer? _retryTimer;
  bool _disposed = false;
  DashboardPlan? _latestSyncedPlan;
  PendingCompletionSync? _sync;
  PendingBlockSync? _blockSync;

  /// The signed-in account's queue. A new one after an account change; a
  /// pass still running for the previous account finishes on its own and
  /// stops sending as soon as that account is no longer signed in.
  PendingCompletionSync get _syncer {
    final store = ref.read(taskTimerStoreProvider);
    final current = _sync;
    if (current != null && current.userId == store.userId) return current;
    return _sync = PendingCompletionSync(
      store,
      _sendCompletion,
      stillCurrent: _isCurrent(store),
    );
  }

  PendingBlockSync get _blockSyncer {
    final store = ref.read(taskTimerStoreProvider);
    final current = _blockSync;
    if (current != null && current.userId == store.userId) return current;
    return _blockSync = PendingBlockSync(
      store,
      _sendBlock,
      stillCurrent: _isCurrent(store),
    );
  }

  /// Whether [store]'s account is the one the client is signed in as now.
  bool Function() _isCurrent(TaskTimerStore store) {
    final live = ref.read(liveUserIdProvider);
    return () => store.userId != null && live() == store.userId;
  }

  @override
  Future<DashboardPlan> build() async {
    // invalidateSelf (pull-to-refresh) rebuilds this same instance after
    // running onDispose: without this, later updates would all be skipped.
    _disposed = false;
    // Another account: a new plan, its own saved blocks and its own queue.
    // listen + invalidateSelf, not watch: a sync still running for the old
    // account may use ref until it notices the change and stops.
    ref.listen<String?>(signedInUserIdProvider, (previous, next) {
      if (previous != next) ref.invalidateSelf();
    });
    ref.onDispose(() {
      _disposed = true;
      _retryTimer?.cancel();
      // Cleared, or `??=` in syncPending would never start a new one.
      _retryTimer = null;
    });
    final result = await ref.read(_getDashboardPlanProvider)(const NoParams());
    final plan = result.fold(
      (failure) => throw Exception(failure.message),
      (data) => data,
    );
    // After build has settled: discard a block a previous run left behind,
    // show the saved blocks (loading the plan may have forgotten some), and
    // push out anything finished while offline.
    Future(_startup);
    return plan;
  }

  /// The timer of [taskId], wired to report each saved block at once
  /// ([LocalTaskTimer.onBlockSaved] → [reportSavedBlocks]). The timer screen
  /// opens task timers only through this.
  LocalTaskTimer openTaskTimer({
    required String taskId,
    required int plannedSeconds,
    TaskProgress? progress,
    ElapsedClock Function()? clockFactory,
    DateTime Function()? now,
  }) => LocalTaskTimer(
    taskId: taskId,
    plannedSeconds: plannedSeconds,
    progress: progress,
    store: ref.read(taskTimerStoreProvider),
    clockFactory: clockFactory,
    now: now,
    onBlockSaved: reportSavedBlocks,
  );

  /// A block was just saved on the device: shows it, and sends it (with
  /// anything else waiting) in the background, so the break screen never
  /// waits on the network.
  void reportSavedBlocks() {
    if (_disposed) return;
    unawaited(reloadSavedBlocks());
    unawaited(syncPending().then((_) {}, onError: (_) {}));
  }

  /// Re-reads the saved blocks of unfinished tasks into
  /// [savedTaskBlocksProvider].
  Future<void> reloadSavedBlocks() async {
    try {
      final all = await ref.read(taskTimerStoreProvider).loadAllProgress();
      if (_disposed) return;
      ref.read(savedTaskBlocksProvider.notifier).state = all;
    } catch (_) {
      // Local storage unavailable: nothing to show.
    }
  }

  Future<void> _startup() async {
    if (_disposed) return;
    try {
      final interrupted = await LocalTaskTimer.recoverInterrupted(
        ref.read(taskTimerStoreProvider),
      );
      if (_disposed) return;
      if (interrupted != null) {
        ref.read(taskActionErrorProvider.notifier).state =
            interruptedBlockMessage(interrupted.savedSeconds);
      }
      await reloadSavedBlocks();
      await syncPending();
    } catch (_) {
      // Local storage unavailable: nothing to recover or sync.
    }
  }

  /// Reloads today's tasks. Removals still waiting out their Undo time are
  /// sent first, so the reload already reflects them; [flushRemovals] is
  /// false only when a removal itself asks for the reload.
  Future<void> refresh({bool flushRemovals = true}) async {
    if (flushRemovals) {
      await ref.read(taskRemovalProvider.notifier).flush(reload: false);
    }
    ref.invalidateSelf();
    await future;
  }

  /// Creates a task, then refreshes the plan and the weekly counts. Returns
  /// null on success, otherwise the message to show; the caller keeps its
  /// `clientId` so a retry is idempotent.
  Future<String?> addTask(AddTaskParams params) async {
    final result = await ref.read(_addTaskProvider)(params);
    return result.fold((failure) => failure.message, (plan) {
      state = AsyncData(plan);
      ref.invalidate(progressStatsProvider);
      return null;
    });
  }

  Future<SendResult> _sendCompletion(PendingCompletion c) async {
    final result = await ref.read(_completeTaskProvider)(
      CompleteTaskParams(
        taskId: c.taskId,
        clientId: c.clientId,
        durationSeconds: c.durationSeconds,
        startedAt: c.startedAt,
        completedOn: DateTime.parse(c.completedOn),
        segments: c.segments,
      ),
    );
    return result.fold(
      (failure) => switch (failure) {
        // Queued before completions had an account: "not this account's
        // task", never a reason to drop it.
        TaskNotOwnedFailure() when c.ownerId == null =>
          const SendResult.notOwner(),
        TaskRejectedFailure() => SendResult.rejected(failure.message),
        _ => const SendResult.retry(),
      },
      (plan) {
        _latestSyncedPlan = plan;
        return const SendResult.synced();
      },
    );
  }

  Future<SendResult> _sendBlock(PendingBlock b) async {
    final result = await ref
        .read(dashboardRepositoryProvider)
        .logTaskBlock(
          blockId: b.blockId,
          taskId: b.taskId,
          startedAt: b.segment.startedAt,
          seconds: b.segment.seconds,
          day:
              b.segment.day ??
              LocalTaskTimer.localDay(
                b.segment.startedAt
                    .add(Duration(seconds: b.segment.seconds))
                    .toLocal(),
              ),
        );
    return result.fold(
      (failure) => failure is TaskRejectedFailure
          ? SendResult.rejected(failure.message)
          : const SendResult.retry(),
      (_) => const SendResult.synced(),
    );
  }

  Future<void> _publishPending() async {
    final ids = (await _syncer.pending()).map((c) => c.taskId).toSet();
    if (_disposed) return;
    ref.read(pendingCompletionTaskIdsProvider.notifier).state = ids;
  }

  /// Reports every saved timer block (each counts on its own day), then
  /// sends every finished-but-unsynced timer to the server (same UUID each
  /// time), then refreshes the plan and the weekly counts if any went
  /// through. A completion waits until its task's blocks are accepted.
  /// A refused block is always shown (it stays on the device, not counted). What is still queued keeps its "Saved, will sync" label and is
  /// retried every 30 seconds, on the next plan load and on pull-to-refresh.
  /// Final refusals are shown once via [taskActionErrorProvider] unless
  /// [surfaceRejections] is false (the caller reports them itself).
  Future<SyncReport> syncPending({bool surfaceRejections = true}) async {
    final syncer = _syncer;
    final blockSyncer = _blockSyncer;
    final stillCurrent = _isCurrent(ref.read(taskTimerStoreProvider));
    await _publishPending();
    BlockSyncReport blocks;
    try {
      blocks = await blockSyncer.flush();
    } catch (_) {
      blocks = const BlockSyncReport(); // local storage unavailable
    }
    final report = (await syncer.flush()).withRefusedBlocks(blocks.refused);
    if (_disposed) return report;
    if (!stillCurrent()) {
      // The account changed during the pass: nothing of it is shown to the
      // new account (its own sync runs when its plan loads).
      return report;
    }

    await _publishPending();
    if (report.synced.isNotEmpty ||
        report.rejected.isNotEmpty ||
        blocks.logged.isNotEmpty ||
        blocks.refused.isNotEmpty) {
      // Saved blocks were forgotten (accepted), or marked logged or refused.
      unawaited(reloadSavedBlocks());
    }
    if (blocks.logged.isNotEmpty && report.synced.isEmpty) {
      // Focus time counted on its own day: the weekly counts changed.
      ref
        ..invalidate(progressStatsProvider)
        ..invalidate(placementForecastProvider);
    }
    if (blocks.refused.isNotEmpty) {
      final r = blocks.refused.first;
      ref.read(taskActionErrorProvider.notifier).state = refusedBlockMessage(
        r.block.segment.seconds,
        r.message,
      );
    }
    if (report.synced.isNotEmpty && _latestSyncedPlan != null) {
      state = AsyncData(_latestSyncedPlan!);
      ref
        ..invalidate(progressStatsProvider)
        // A saved task timer is focused time the Placement check counts.
        ..invalidate(placementForecastProvider);
    }
    if (surfaceRejections &&
        report.rejected.isNotEmpty &&
        blocks.refused.isEmpty) {
      ref.read(taskActionErrorProvider.notifier).state =
          report.rejected.first.message;
    }
    // "Solved alone" / "Needed help" answers wait for their task's
    // completion: send the ones whose completion is now on the server.
    unawaited(ref.read(problemAnswersProvider.notifier).flush());

    if (report.remaining.isEmpty && blocks.remaining.isEmpty) {
      _retryTimer?.cancel();
      _retryTimer = null;
    } else {
      _retryTimer ??= Timer.periodic(_retryEvery, (_) => syncPending());
    }
    return report;
  }
}

/// Shown when the server refused a timer block for good: it is kept on the
/// device but does not count, so the task needs that time again.
String refusedBlockMessage(int seconds, String reason) {
  final minutes = (seconds / 60).round();
  return 'A $minutes-min block wasn\'t counted. $reason It stays on this '
      'phone, and the task needs $minutes more min.';
}

/// Shown when a block was cut short (the app was closed, or the user left or
/// gave up): only that block is lost.
String interruptedBlockMessage(int savedSeconds) {
  final saved = savedSeconds ~/ 60;
  return savedSeconds > 0
      ? 'The current block was discarded. Your earlier blocks are kept '
            '($saved min saved).'
      : 'The current block was discarded.';
}
