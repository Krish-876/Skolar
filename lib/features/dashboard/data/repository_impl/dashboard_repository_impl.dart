import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../../../../core/errors/either.dart';
import '../../../../core/errors/failures.dart';
import '../../domain/failures/task_rejected_failure.dart';
import '../../domain/entities/dashboard_entity.dart';
import '../../domain/repositories/dashboard_repository.dart';
import '../datasources/dashboard_datasource.dart';
import '../datasources/dashboard_supabase_datasource.dart'
    show AddTaskException, RemoveTaskException, TaskCompletionException;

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
  Future<Either<Failure, DashboardPlan>> completeTask({
    required String taskId,
    required String clientId,
    required int durationSeconds,
    required DateTime startedAt,
    required DateTime completedOn,
  }) async {
    try {
      final dto = await dataSource.completeTask(
        taskId: taskId,
        clientId: clientId,
        durationSeconds: durationSeconds,
        startedAt: startedAt,
        completedOn: completedOn,
      );
      return Right(dto.toEntity());
    } on TaskCompletionException catch (e) {
      return Left(TaskRejectedFailure(e.message));
    } on PostgrestException catch (e) {
      // The server answered, so the connection is fine: don't blame it.
      debugPrint('complete_task failed: code=${e.code} message=${e.message}');
      return Left(ServerFailure(_saveServerError));
    } on TimeoutException {
      return Left(NetworkFailure(_saveNetworkError));
    } on http.ClientException {
      // No response at all (socket/DNS/TLS failure).
      return Left(NetworkFailure(_saveNetworkError));
    } catch (e) {
      debugPrint('complete_task failed unexpectedly: ${e.runtimeType}');
      return Left(ServerFailure(_saveServerError));
    }
  }

  static const _saveNetworkError =
      'Could not reach the server. Check your connection; your finished '
      'task will sync when you are back online.';
  static const _saveServerError =
      'Could not save your finished task, please try again';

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
  Future<Either<Failure, void>> removeTask(String taskId) async {
    try {
      await dataSource.removeTask(taskId);
      return Right(null);
    } on RemoveTaskException catch (e) {
      return Left(TaskRejectedFailure(e.message));
    } on TimeoutException {
      return Left(NetworkFailure(_removeNetworkError));
    } on http.ClientException {
      return Left(NetworkFailure(_removeNetworkError));
    } catch (e) {
      debugPrint('remove_task failed: ${e.runtimeType}');
      return Left(ServerFailure(_removeServerError));
    }
  }

  static const _removeNetworkError =
      'Could not reach the server. Check your connection and try again.';
  static const _removeServerError =
      'Something went wrong on our side. Please try again.';
}
