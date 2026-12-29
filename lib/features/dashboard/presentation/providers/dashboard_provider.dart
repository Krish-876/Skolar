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
  final store = ref.read(taskTimerStoreProvider);
  return DashboardSupabaseDataSource(
    Supabase.instance.client,
    locallyHeldTaskIds: () => locallyHeldTaskIds(store),
    forgetSavedBlocks: store.removeProgress,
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
final _logTaskBlockProvider = Provider(
  (ref) => LogTaskBlock(ref.read(dashboardRepositoryProvider)),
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

/// Local persistence for task timers. Overridable in tests.
final taskTimerStoreProvider = Provider<TaskTimerStore>(
  (ref) => const TaskTimerStore(),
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

  PendingCompletionSync get _syncer => _sync ??= PendingCompletionSync(
    ref.read(taskTimerStoreProvider),
    _sendCompletion,
  );

  PendingBlockSync get _blockSyncer => _blockSync ??= PendingBlockSync(
    ref.read(taskTimerStoreProvider),
    _sendBlock,
  );

  @override
  Future<DashboardPlan> build() async {
    // invalidateSelf (pull-to-refresh) rebuilds this same instance after
    // running onDispose: without this, later updates would all be skipped.
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _retryTimer?.cancel();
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
      (failure) => failure is TaskRejectedFailure
          ? SendResult.rejected(failure.message)
          : const SendResult.retry(),
      (plan) {
        _latestSyncedPlan = plan;
        return const SendResult.synced();
      },
    );
  }

  Future<SendOutcome> _sendBlock(PendingBlock b) async {
    final result = await ref.read(_logTaskBlockProvider)((
      blockId: b.blockId,
      taskId: b.taskId,
      segment: b.segment,
    ));
    return result.fold(
      (failure) => failure is TaskRejectedFailure
          ? SendOutcome.rejected
          : SendOutcome.retry,
      (_) => SendOutcome.synced,
    );
  }

  /// Reports saved timer blocks to the server (same block id each time), so
  /// their focus time counts on the day they were done before their task is
  /// finished, then refreshes the progress stats if any went through. What
  /// is still queued is retried with the completions. Returns whether
  /// blocks are still waiting.
  Future<bool> syncBlocks() async {
    final report = await _blockSyncer.flush();
    if (_disposed) return report.remaining.isNotEmpty;
    if (report.synced.isNotEmpty) {
      ref
        ..invalidate(progressStatsProvider)
        ..invalidate(placementForecastProvider);
    }
    if (report.remaining.isNotEmpty) {
      _retryTimer ??= Timer.periodic(_retryEvery, (_) => syncPending());
    }
    return report.remaining.isNotEmpty;
  }

  Future<void> _publishPending() async {
    final ids = (await _syncer.pending()).map((c) => c.taskId).toSet();
    if (_disposed) return;
    ref.read(pendingCompletionTaskIdsProvider.notifier).state = ids;
  }

  /// Sends every finished-but-unsynced timer to the server (same UUID each
  /// time), then refreshes the plan and the weekly counts if any went
  /// through. What is still queued keeps its "Saved, will sync" label and is
  /// retried every 30 seconds, on the next plan load and on pull-to-refresh.
  /// Final refusals are shown once via [taskActionErrorProvider] unless
  /// [surfaceRejections] is false (the caller reports them itself).
  Future<SyncReport> syncPending({bool surfaceRejections = true}) async {
    // Blocks first: a completion then finds its blocks already stored.
    final blocksWaiting = await syncBlocks();
    if (_disposed) return const SyncReport();
    await _publishPending();
    final report = await _syncer.flush();
    if (_disposed) return report;

    await _publishPending();
    if (report.synced.isNotEmpty || report.rejected.isNotEmpty) {
      // Saved blocks were forgotten (accepted) or marked refused.
      unawaited(reloadSavedBlocks());
    }
    if (report.synced.isNotEmpty && _latestSyncedPlan != null) {
      state = AsyncData(_latestSyncedPlan!);
      ref
        ..invalidate(progressStatsProvider)
        // A saved task timer is focused time the Placement check counts.
        ..invalidate(placementForecastProvider);
    }
    if (surfaceRejections && report.rejected.isNotEmpty) {
      ref.read(taskActionErrorProvider.notifier).state =
          report.rejected.first.message;
    }

    if (report.remaining.isEmpty && !blocksWaiting) {
      _retryTimer?.cancel();
      _retryTimer = null;
    } else {
      _retryTimer ??= Timer.periodic(_retryEvery, (_) => syncPending());
    }
    return report;
  }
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
