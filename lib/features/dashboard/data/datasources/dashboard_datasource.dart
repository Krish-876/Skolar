import '../../domain/entities/dashboard_entity.dart' show TaskSegment;
import '../dtos/dashboard_dto.dart';

/// The server refused a reported block for good (`log_task_block`): too old,
/// in the future, overlapping another session, or its task is gone. Sending
/// it again cannot help; its time still arrives with the task's completion.
class TaskBlockRejectedException implements Exception {
  final String? code;
  const TaskBlockRejectedException(this.code);

  /// The codes `log_task_block` refuses a block with for good.
  static const codes = {'TK005', '42501', '22004', '22003'};
}

abstract class DashboardDataSource {
  Future<ProgressStatsDto> getProgressStats();
  Future<DashboardPlanDto> getPlan();

  /// Completes [taskId] after its local timer ran to the end, then returns the
  /// refreshed plan. [startedAt] and [durationSeconds] are what the device
  /// measured; [completedOn] is the device-local date it finished on.
  /// [segments] are the task's timer blocks (`p_segments`); null for a
  /// completion queued before blocks existed, sent as one interval.
  /// [clientId] is the idempotency key: reuse it on retry.
  Future<DashboardPlanDto> completeTask({
    required String taskId,
    required String clientId,
    required int durationSeconds,
    required DateTime startedAt,
    required DateTime completedOn,
    List<TaskSegment>? segments,
  });

  /// Reports one saved block of [taskId] through `log_task_block`, so its
  /// focus time counts on [TaskSegment.day] before the task is finished.
  /// [blockId] is the idempotency key: reuse it on retry. Throws
  /// [TaskBlockRejectedException] when the server refused the block for good.
  Future<void> logTaskBlock({
    required String blockId,
    required String taskId,
    required TaskSegment segment,
  });

  /// Creates a task through the `add_task` RPC and returns the refreshed plan.
  /// [clientId] is the idempotency key: reuse it when retrying the same form.
  Future<DashboardPlanDto> addTask({
    required String title,
    required String topic,
    required DateTime plannedFor,
    required int timerSeconds,
    required String clientId,
    String? userSubjectId,
  });

  /// The signed-in student's own subjects, for the add-task picker.
  Future<List<SubjectOptionDto>> getUserSubjects();

  /// Takes [taskId] off the plan through the `remove_task` RPC. The task is
  /// marked dropped, never deleted, and a repeated call changes nothing.
  /// [skipTopic] also marks the task's study topic skipped, in the same
  /// call; a topic that is done stays done.
  Future<void> removeTask(String taskId, {bool skipTopic = false});
}

/// In-memory dummy data for tests and previews. No Supabase, no HTTP.
///
/// NOTE: focusSecondsThisSemester and focusSecondsThisWeek are seeded
/// with plausible values (not zero) so the semester-hours badge and
/// hours-this-week badge both render in the preview/smoke-test.
class DashboardDummyDataSource implements DashboardDataSource {
  static final DateTime _today = DateTime.now();
  static DateTime _localDate(DateTime d) => DateTime(d.year, d.month, d.day);

  // Deterministic-but-varied daily completion counts for the rolling 30-day
  // window, most recent day last.
  static final List<int> _last30 = List.generate(30, (i) {
    const pattern = [0, 2, 3, 1, 4, 0, 2, 3, 1, 0];
    return pattern[i % pattern.length];
  });

  // Empty rather than fake placeholder tasks — the collapsible card's
  // "Today's Tasks" section already shows the `empty_tasks` Lottie animation
  // whenever `remainingTasks` is empty (see `_TodaysTasks` in
  // expandable_progress_card.dart), so this is what drives that state in the
  // dummy-data preview instead of hardcoded fake tasks.
  final List<DashboardTaskDto> _tasks = [];

  @override
  Future<ProgressStatsDto> getProgressStats() async {
    await Future.delayed(const Duration(milliseconds: 400));
    // 132.5 h this semester ≈ 477_000 s; 8 h this week ≈ 28_800 s
    return ProgressStatsDto(
      currentStreak: 3,
      tasksCompletedThisWeek: 9,
      tasksPlannedThisWeek: 14,
      focusSecondsThisSemester: 477000,
      focusSecondsThisWeek: 28800,
      focusSecondsToday: 4800,
      dailyCompletions: List.generate(30, (i) {
        final date = _localDate(_today).subtract(Duration(days: 29 - i));
        return DailyCompletionDto(
          date: date.toIso8601String().split('T').first,
          tasksCompleted: _last30[i],
          // About 25 counted minutes per session, for the weekly chart.
          focusSeconds: _last30[i] * 1500,
        );
      }),
    );
  }

  @override
  Future<DashboardPlanDto> getPlan() async {
    await Future.delayed(const Duration(milliseconds: 900));
    return DashboardPlanDto(plan: List.of(_tasks), stale: false, note: null);
  }

  @override
  Future<DashboardPlanDto> completeTask({
    required String taskId,
    required String clientId,
    required int durationSeconds,
    required DateTime startedAt,
    required DateTime completedOn,
    List<TaskSegment>? segments,
  }) async {
    await Future.delayed(const Duration(milliseconds: 150));
    final index = _tasks.indexWhere((t) => t.id == taskId);
    if (index != -1) {
      final t = _tasks[index];
      _tasks[index] = DashboardTaskDto(
        id: t.id,
        title: t.title,
        subject: t.subject,
        timerMinutes: t.timerMinutes,
        completed: true,
      );
    }
    return DashboardPlanDto(plan: List.of(_tasks), stale: false, note: null);
  }

  @override
  Future<void> logTaskBlock({
    required String blockId,
    required String taskId,
    required TaskSegment segment,
  }) async {}

  @override
  Future<DashboardPlanDto> addTask({
    required String title,
    required String topic,
    required DateTime plannedFor,
    required int timerSeconds,
    required String clientId,
    String? userSubjectId,
  }) async {
    await Future.delayed(const Duration(milliseconds: 150));
    _tasks.add(
      DashboardTaskDto(
        id: clientId,
        title: title,
        subject: topic,
        timerMinutes: (timerSeconds / 60).ceil(),
      ),
    );
    return DashboardPlanDto(plan: List.of(_tasks), stale: false, note: null);
  }

  @override
  Future<List<SubjectOptionDto>> getUserSubjects() async => const [];

  @override
  Future<void> removeTask(String taskId, {bool skipTopic = false}) async {
    await Future.delayed(const Duration(milliseconds: 150));
    _tasks.removeWhere((t) => t.id == taskId);
  }
}
