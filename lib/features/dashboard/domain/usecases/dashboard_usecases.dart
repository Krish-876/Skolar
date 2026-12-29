import '../../../../core/errors/either.dart';
import '../../../../core/errors/failures.dart';
import '../../../../core/utils/usecase.dart';
import '../entities/dashboard_entity.dart';
import '../repositories/dashboard_repository.dart';

class GetProgressStats implements UseCase<ProgressStats, NoParams> {
  final DashboardRepository repository;
  const GetProgressStats(this.repository);

  @override
  Future<Either<Failure, ProgressStats>> call(NoParams params) =>
      repository.getProgressStats();
}

class GetDashboardPlan implements UseCase<DashboardPlan, NoParams> {
  final DashboardRepository repository;
  const GetDashboardPlan(this.repository);

  @override
  Future<Either<Failure, DashboardPlan>> call(NoParams params) =>
      repository.getPlan();
}

class CompleteTaskParams {
  final String taskId;

  /// Idempotency key: one per timer session, reused on retry.
  final String clientId;
  final int durationSeconds;
  final DateTime startedAt;
  final DateTime completedOn;

  /// The timer's blocks; null for a completion queued before blocks existed.
  final List<TaskSegment>? segments;
  const CompleteTaskParams({
    required this.taskId,
    required this.clientId,
    required this.durationSeconds,
    required this.startedAt,
    required this.completedOn,
    this.segments,
  });
}

class CompleteTask implements UseCase<DashboardPlan, CompleteTaskParams> {
  final DashboardRepository repository;
  const CompleteTask(this.repository);

  @override
  Future<Either<Failure, DashboardPlan>> call(CompleteTaskParams p) =>
      repository.completeTask(
        taskId: p.taskId,
        clientId: p.clientId,
        durationSeconds: p.durationSeconds,
        startedAt: p.startedAt,
        completedOn: p.completedOn,
        segments: p.segments,
      );
}

typedef LogTaskBlockParams = ({
  String blockId,
  String taskId,
  TaskSegment segment,
});

class LogTaskBlock implements UseCase<void, LogTaskBlockParams> {
  final DashboardRepository repository;
  const LogTaskBlock(this.repository);

  @override
  Future<Either<Failure, void>> call(LogTaskBlockParams p) => repository
      .logTaskBlock(blockId: p.blockId, taskId: p.taskId, segment: p.segment);
}

class AddTaskParams {
  final String title;
  final String topic;
  final DateTime plannedFor;
  final int timerSeconds;

  /// Idempotency key: generated once per form open, reused on retry.
  final String clientId;
  final String? userSubjectId;
  const AddTaskParams({
    required this.title,
    required this.topic,
    required this.plannedFor,
    required this.timerSeconds,
    required this.clientId,
    this.userSubjectId,
  });
}

class AddTask implements UseCase<DashboardPlan, AddTaskParams> {
  final DashboardRepository repository;
  const AddTask(this.repository);

  @override
  Future<Either<Failure, DashboardPlan>> call(AddTaskParams p) =>
      repository.addTask(
        title: p.title,
        topic: p.topic,
        plannedFor: p.plannedFor,
        timerSeconds: p.timerSeconds,
        clientId: p.clientId,
        userSubjectId: p.userSubjectId,
      );
}

class GetUserSubjects implements UseCase<List<SubjectOption>, NoParams> {
  final DashboardRepository repository;
  const GetUserSubjects(this.repository);

  @override
  Future<Either<Failure, List<SubjectOption>>> call(NoParams params) =>
      repository.getUserSubjects();
}

typedef RemoveTaskParams = ({String taskId, bool skipTopic});

class RemoveTask implements UseCase<void, RemoveTaskParams> {
  final DashboardRepository repository;
  const RemoveTask(this.repository);

  @override
  Future<Either<Failure, void>> call(RemoveTaskParams params) =>
      repository.removeTask(params.taskId, skipTopic: params.skipTopic);
}
