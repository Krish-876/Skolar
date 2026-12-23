import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/utils/local_time.dart';
import '../../../nova_chat/data/datasources/nova_chat_remote_datasource.dart'
    show createNovaApiClient;
import '../../data/datasources/week_plan_remote_datasource.dart';
import '../../domain/entities/week_plan.dart';
import '../../domain/repositories/week_plan_repository.dart';
import 'dashboard_provider.dart';
import 'task_removal_provider.dart';

/// Overridable in tests.
final weekPlanRepositoryProvider = Provider<WeekPlanRepository>(
  (ref) => WeekPlanRemoteDataSource(
    createNovaApiClient(),
    currentUserId: () => Supabase.instance.client.auth.currentUser?.id,
  ),
);

/// Device clock for `local_now`. Overridable in tests.
final weekPlanClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

/// Makes a new request_id. Overridable in tests.
final weekPlanIdProvider = Provider<String Function()>(
  (ref) =>
      () => const Uuid().v4(),
);

/// Reloads what a saved plan changes: today's tasks, and the progress stats
/// (which carry this week's planned/completed counts and the weekly chart).
/// A failed reload is shown by those widgets themselves, never as a failed
/// save. Overridable in tests.
final weekPlanAfterSaveProvider = Provider<Future<void> Function()>(
  (ref) => () async {
    ref.invalidate(progressStatsProvider);
    try {
      await ref.read(dashboardPlanProvider.notifier).refresh();
    } catch (_) {
      // The task list shows its own error.
    }
  },
);

/// Sends removals still waiting out their Undo time, then the queue of task
/// completions saved offline, before every preview and save, so Nova plans
/// from what the student sees. True when nothing is left waiting: completions the server
/// refused for good leave the queue (and are reported by the dashboard), so
/// they never block planning. Overridable in tests.
final weekPlanSyncProvider = Provider<Future<bool> Function()>(
  (ref) => () async {
    await ref.read(taskRemovalProvider.notifier).flush();
    final report = await ref.read(dashboardPlanProvider.notifier).syncPending();
    return report.remaining.isEmpty;
  },
);

final weekPlanControllerProvider =
    StateNotifierProvider.autoDispose<WeekPlanController, WeekPlanState>(
      (ref) => WeekPlanController(
        repository: ref.watch(weekPlanRepositoryProvider),
        clock: ref.watch(weekPlanClockProvider),
        newRequestId: ref.watch(weekPlanIdProvider),
        afterSave: ref.watch(weekPlanAfterSaveProvider),
        syncCompletions: ref.watch(weekPlanSyncProvider),
      ),
    );

enum WeekPlanStep {
  /// Nothing loaded yet, or the preview failed.
  idle,
  loadingPreview,

  /// A preview is shown; the student can use it.
  preview,
  saving,
  saved,
}

class WeekPlanState {
  final WeekPlanStep step;

  /// The dry-run plan the student is looking at.
  final WeekPlan? preview;

  /// What the server saved, once saved.
  final WeekPlan? saved;

  /// The last failure, if the last request failed.
  final WeekPlanErrorKind? error;

  /// Whether [error] came from saving (the preview is still on screen).
  final bool errorWhileSaving;

  /// The save was answered but the server did not save (for example the
  /// plan had too many tasks). Nothing changed.
  final bool notSaved;

  /// The saved plan is not the one previewed; the UI shows the saved one.
  final bool savedDiffers;

  const WeekPlanState({
    this.step = WeekPlanStep.idle,
    this.preview,
    this.saved,
    this.error,
    this.errorWhileSaving = false,
    this.notSaved = false,
    this.savedDiffers = false,
  });

  bool get busy =>
      step == WeekPlanStep.loadingPreview || step == WeekPlanStep.saving;

  /// The plan can be saved: it is a preview with something to change.
  bool get canSave =>
      step == WeekPlanStep.preview &&
      preview != null &&
      preview!.status != WeekPlanStatus.needsHours &&
      !preview!.changes.isEmpty;
}

/// One preview-then-save flow. Each new preview gets a new request_id; the
/// save and every retry of either reuse it, so a repeated request never
/// saves twice. Calls made while a request is running are ignored.
class WeekPlanController extends StateNotifier<WeekPlanState> {
  WeekPlanController({
    required WeekPlanRepository repository,
    required DateTime Function() clock,
    required String Function() newRequestId,
    required Future<void> Function() afterSave,
    required Future<bool> Function() syncCompletions,
  }) : _repository = repository,
       _clock = clock,
       _newRequestId = newRequestId,
       _afterSave = afterSave,
       _syncCompletions = syncCompletions,
       super(const WeekPlanState());

  final WeekPlanRepository _repository;
  final DateTime Function() _clock;
  final String Function() _newRequestId;
  final Future<void> Function() _afterSave;
  final Future<bool> Function() _syncCompletions;

  String? _requestId;
  bool _busy = false;

  /// The request_id of the current preview.
  String? get requestId => _requestId;

  /// A fresh dry-run preview, with a new request_id.
  Future<void> preview() async {
    if (_busy) return;
    _requestId = _newRequestId();
    await _loadPreview();
  }

  /// Repeats what failed, with the same request_id.
  Future<void> retry() async {
    if (_busy) return;
    if (state.errorWhileSaving) return save();
    if (_requestId == null) return preview();
    await _loadPreview();
  }

  Future<void> _loadPreview() async {
    _busy = true;
    state = const WeekPlanState(step: WeekPlanStep.loadingPreview);
    try {
      await _syncFirst();
      final plan = await _call(dryRun: true);
      if (!mounted) return;
      state = WeekPlanState(step: WeekPlanStep.preview, preview: plan);
    } on WeekPlanException catch (e) {
      if (!mounted) return;
      state = WeekPlanState(error: e.kind);
    } finally {
      _busy = false;
    }
  }

  /// Saves the previewed plan ("Use this plan").
  Future<void> save() async {
    final shown = state.preview;
    if (_busy || _requestId == null || shown == null) return;
    if (shown.changes.isEmpty || shown.status == WeekPlanStatus.needsHours) {
      return;
    }
    _busy = true;
    state = WeekPlanState(step: WeekPlanStep.saving, preview: shown);
    try {
      await _syncFirst();
      final result = await _call(dryRun: false);
      if (result.saved) {
        if (mounted) {
          state = WeekPlanState(
            step: WeekPlanStep.saved,
            preview: shown,
            saved: result,
            savedDiffers: !result.sameTasksAs(shown),
          );
        }
        // Even if the sheet was closed while saving: the dashboard must show
        // what was saved.
        await _afterSave();
        return;
      }
      if (!mounted) return;
      if (result.changes.isEmpty) {
        // Someone else brought the week up to date first: nothing to save.
        state = WeekPlanState(step: WeekPlanStep.preview, preview: result);
      } else {
        state = WeekPlanState(
          step: WeekPlanStep.preview,
          preview: shown,
          notSaved: true,
        );
      }
    } on WeekPlanException catch (e) {
      if (!mounted) return;
      state = WeekPlanState(
        step: WeekPlanStep.preview,
        preview: shown,
        error: e.kind,
        errorWhileSaving: true,
      );
    } finally {
      _busy = false;
    }
  }

  /// Completions saved offline must reach the server before it plans, or
  /// the plan would count finished work as still to do. Throws
  /// [WeekPlanErrorKind.unsyncedCompletions] when any are still waiting.
  Future<void> _syncFirst() async {
    bool synced;
    try {
      synced = await _syncCompletions();
    } catch (_) {
      synced = false;
    }
    if (!synced) {
      throw const WeekPlanException(WeekPlanErrorKind.unsyncedCompletions);
    }
  }

  Future<WeekPlan> _call({required bool dryRun}) async {
    try {
      return await _repository.planWeek(
        localNow: isoWithOffset(_clock()),
        requestId: _requestId!,
        dryRun: dryRun,
      );
    } on WeekPlanException {
      rethrow;
    } catch (e) {
      throw WeekPlanException(WeekPlanErrorKind.server, e.toString());
    }
  }
}
