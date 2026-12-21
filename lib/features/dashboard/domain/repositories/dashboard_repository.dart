import '../../../../core/errors/either.dart';
import '../../../../core/errors/failures.dart';
import '../entities/dashboard_entity.dart';

abstract class DashboardRepository {
  Future<Either<Failure, ProgressStats>> getProgressStats();
  Future<Either<Failure, DashboardPlan>> getPlan();
  Future<Either<Failure, DashboardPlan>> toggleTaskCompletion(String taskId);
  Future<Either<Failure, DashboardPlan>> addTask({
    required String title,
    required String topic,
    required DateTime plannedFor,
    required int timerSeconds,
    required String clientId,
    String? userSubjectId,
  });
  Future<Either<Failure, List<SubjectOption>>> getUserSubjects();
  Future<Either<Failure, List<DevelopmentAxis>>> getDevelopmentAxes();
}
