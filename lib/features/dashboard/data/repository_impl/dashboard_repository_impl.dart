import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../../../../core/errors/either.dart';
import '../../../../core/errors/failures.dart';
import '../../domain/failures/removal_unconfirmed_failure.dart';
import '../../domain/failures/task_rejected_failure.dart';
import '../../domain/entities/dashboard_entity.dart';
import '../../domain/repositories/dashboard_repository.dart';
import '../datasources/dashboard_datasource.dart';
import '../datasources/dashboard_supabase_datasource.dart'
    show
        AddTaskException,
        RemoveTaskException,
        TaskBlockException,
        TaskCompletionError,
        TaskCompletionException;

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
  Future<Either<Failure, void>> logTaskBlock({
    required String blockId,
    required String taskId,
    required DateTime startedAt,
    required int seconds,
    required String day,
  }) async {
    try {
      await dataSource.logTaskBlock(
        blockId: blockId,
        taskId: taskId,
        startedAt: startedAt,
        seconds: seconds,
        day: day,
      );
      return Right(null);
    } on TaskBlockException catch (e) {
      return Left(TaskRejectedFailure(e.message));
    } on PostgrestException catch (e) {
      debugPrint('log_task_block failed: code=${e.code} message=${e.message}');
      return Left(ServerFailure(_saveServerError));
    } on TimeoutException {
      return Left(NetworkFailure(_saveNetworkError));
    } on http.ClientException {
      return Left(NetworkFailure(_saveNetworkError));
    } catch (e) {
      debugPrint('log_task_block failed: $e');
      return Left(NetworkFailure(_saveNetworkError));
    }
  }

  @override
  Future<Either<Failure, DashboardPlan>> completeTask({
    required String taskId,
    required String clientId,
    required int durationSeconds,
    required DateTime startedAt,
    required DateTime completedOn,
    List<TaskSegment>? segments,
  }) async {
    try {
      final dto = await dataSource.completeTask(
        taskId: taskId,
        clientId: clientId,
        durationSeconds: durationSeconds,
        startedAt: startedAt,
        completedOn: completedOn,
        segments: segments,
      );
      return Right(dto.toEntity());
    } on TaskCompletionException catch (e) {
      return Left(
        e.error == TaskCompletionError.notFound
            ? TaskNotOwnedFailure(e.message)
            : TaskRejectedFailure(e.message),
      );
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

  /// [TaskRejectedFailure] or [ServerFailure]: the server answered and
  /// refused, nothing changed. [RemovalUnconfirmedFailure]: no answer, so the
  /// outcome is unknown.
  @override
  Future<Either<Failure, void>> removeTask(
    String taskId, {
    bool skipTopic = false,
  }) async {
    try {
      await dataSource.removeTask(taskId, skipTopic: skipTopic);
      return Right(null);
    } on RemoveTaskException catch (e) {
      return Left(TaskRejectedFailure(e.message));
    } on PostgrestException catch (e) {
      if (_noAnswerFromDatabase(e)) {
        return Left(RemovalUnconfirmedFailure(_removeUnconfirmed));
      }
      // The database raised an error, so the call was rolled back.
      debugPrint('remove_task refused: ${e.code}');
      return Left(ServerFailure(_removeServerError));
    } catch (e) {
      // Offline, timed out, connection dropped, unreadable reply.
      debugPrint('remove_task unconfirmed: ${e.runtimeType}');
      return Left(RemovalUnconfirmedFailure(_removeUnconfirmed));
    }
  }

  /// An HTTP status instead of a Postgres code: a gateway answered (502, 503,
  /// 504) or the request timed out (408), not the database, which may still
  /// have run the call.
  static bool _noAnswerFromDatabase(PostgrestException e) {
    final status = int.tryParse(e.code ?? '');
    if (status == null || (e.code ?? '').length != 3) return false;
    return status == 408 || status >= 500;
  }

  static const _removeUnconfirmed =
      'No answer from the server, so the change could not be confirmed.';
  static const _removeServerError =
      'Something went wrong on our side. Please try again.';
}
