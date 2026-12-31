import '../../../../core/errors/either.dart';
import '../../../../core/errors/failures.dart';
import '../entities/dashboard_entity.dart';

abstract class DashboardRepository {
  Future<Either<Failure, ProgressStats>> getProgressStats();
  Future<Either<Failure, DashboardPlan>> getPlan();

  /// Completes a task from its locally measured timer. Failures are typed so a
  /// queued completion knows whether to retry: [NetworkFailure] (no response)
  /// and [ServerFailure] are retryable, [TaskRejectedFailure] is final.
  Future<Either<Failure, DashboardPlan>> completeTask({
    required String taskId,
    required String clientId,
    required int durationSeconds,
    required DateTime startedAt,
    required DateTime completedOn,
    List<TaskSegment>? segments,
  });

  /// Reports one timer block (`log_task_block`). [TaskRejectedFailure] is a
  /// final refusal (its message is the reason); [NetworkFailure] and
  /// [ServerFailure] are retryable with the same [blockId].
  Future<Either<Failure, void>> logTaskBlock({
    required String blockId,
    required String taskId,
    required DateTime startedAt,
    required int seconds,
    required String day,
  });
  Future<Either<Failure, DashboardPlan>> addTask({
    required String title,
    required String topic,
    required DateTime plannedFor,
    required int timerSeconds,
    required String clientId,
    String? userSubjectId,
  });
  Future<Either<Failure, List<SubjectOption>>> getUserSubjects();

  /// Takes a task off the plan (it is marked dropped, not deleted).
  /// [TaskRejectedFailure] means the server refused it for good (finished,
  /// not found, signed out); [NetworkFailure] and [ServerFailure] mean it
  /// did not go through.
  Future<Either<Failure, void>> removeTask(
    String taskId, {
    bool skipTopic = false,
  });
}
