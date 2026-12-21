import '../../../../core/errors/either.dart';
import '../../../../core/errors/failures.dart';
import '../../domain/entities/dashboard_entity.dart';
import '../../domain/repositories/dashboard_repository.dart';
import '../datasources/dashboard_datasource.dart';
import '../datasources/dashboard_supabase_datasource.dart'
    show AddTaskException, TaskCompletionException;

class DashboardRepositoryImpl implements DashboardRepository {
  final DashboardDataSource dataSource;
  const DashboardRepositoryImpl(this.dataSource);

  @override
  Future<Either<Failure, ProgressStats>> getProgressStats() async {
    try {
      final dto = await dataSource.getProgressStats();
      return Right(dto.toEntity());
    } catch (e) {
      return Left(ServerFailure());
    }
  }

  @override
  Future<Either<Failure, DashboardPlan>> getPlan() async {
    try {
      final dto = await dataSource.getPlan();
      return Right(dto.toEntity());
    } catch (e) {
      return Left(ServerFailure());
    }
  }

  @override
  Future<Either<Failure, DashboardPlan>> toggleTaskCompletion(
    String taskId,
  ) async {
    try {
      final dto = await dataSource.toggleTask(taskId);
      return Right(dto.toEntity());
    } on TaskCompletionException catch (e) {
      return Left(ServerFailure(e.message));
    } catch (e) {
      return Left(ServerFailure());
    }
  }

  @override
  Future<Either<Failure, DashboardPlan>> addTask({
    required String title,
    required String topic,
    required DateTime plannedFor,
    required int timerSeconds,
    required String clientId,
    String? userSubjectId,
  }) async {
    try {
      final dto = await dataSource.addTask(
        title: title,
        topic: topic,
        plannedFor: plannedFor,
        timerSeconds: timerSeconds,
        clientId: clientId,
        userSubjectId: userSubjectId,
      );
      return Right(dto.toEntity());
    } on AddTaskException catch (e) {
      return Left(ServerFailure(e.message));
    } catch (e) {
      return Left(ServerFailure());
    }
  }

  @override
  Future<Either<Failure, List<SubjectOption>>> getUserSubjects() async {
    try {
      final dtos = await dataSource.getUserSubjects();
      return Right(dtos.map((d) => d.toEntity()).toList());
    } catch (e) {
      return Left(ServerFailure());
    }
  }

  @override
  Future<Either<Failure, List<DevelopmentAxis>>> getDevelopmentAxes() async {
    try {
      final dtos = await dataSource.getDevelopmentAxes();
      return Right(dtos.map((d) => d.toEntity()).toList());
    } catch (e) {
      return Left(ServerFailure());
    }
  }
}
