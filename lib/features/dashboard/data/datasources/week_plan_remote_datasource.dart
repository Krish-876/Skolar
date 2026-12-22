import 'dart:io' show SocketException;

import 'package:dio/dio.dart';

import '../../../../core/network/supabase_auth_interceptor.dart';
import '../../domain/entities/week_plan.dart';
import '../../domain/repositories/week_plan_repository.dart';
import '../dtos/week_plan_dto.dart';

/// Calls `POST /study-plan/{user_id}/week` through the Nova API client (the
/// same authenticated Dio as Nova chat), and turns every failure into a
/// [WeekPlanException] so the UI can say exactly what went wrong.
class WeekPlanRemoteDataSource implements WeekPlanRepository {
  final Dio _dio;
  final String? Function() _currentUserId;

  WeekPlanRemoteDataSource(
    this._dio, {
    required String? Function() currentUserId,
  }) : _currentUserId = currentUserId;

  @override
  Future<WeekPlan> planWeek({
    required String localNow,
    required String requestId,
    required bool dryRun,
  }) async {
    final userId = _currentUserId();
    if (userId == null) {
      throw const WeekPlanException(WeekPlanErrorKind.signedOut);
    }
    final Response<dynamic> response;
    try {
      response = await _dio.post<dynamic>(
        '/study-plan/$userId/week',
        data: {
          'local_now': localNow,
          'request_id': requestId,
          'dry_run': dryRun,
        },
      );
    } on DioException catch (e) {
      throw _fromDio(e);
    } on SocketException catch (e) {
      throw WeekPlanException(WeekPlanErrorKind.offline, e.message);
    }
    final data = response.data;
    if (data is! Map) {
      throw const WeekPlanException(
        WeekPlanErrorKind.server,
        'The response was not a plan.',
      );
    }
    try {
      return weekPlanFromJson(Map<String, dynamic>.from(data));
    } on FormatException catch (e) {
      throw WeekPlanException(WeekPlanErrorKind.server, e.message);
    } on TypeError catch (e) {
      throw WeekPlanException(WeekPlanErrorKind.server, e.toString());
    }
  }

  static WeekPlanException _fromDio(DioException e) {
    if (e.error is PleaseSignInAgainException) {
      return const WeekPlanException(WeekPlanErrorKind.signedOut);
    }
    final detail = _detail(e.response?.data);
    switch (e.response?.statusCode) {
      case 401:
        return WeekPlanException(WeekPlanErrorKind.signedOut, detail);
      case 409:
        return WeekPlanException(WeekPlanErrorKind.conflict, detail);
      case 422:
        return WeekPlanException(WeekPlanErrorKind.invalid, detail);
      case 429:
        return WeekPlanException(WeekPlanErrorKind.rateLimited, detail);
    }
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return WeekPlanException(WeekPlanErrorKind.timeout, e.message);
      case DioExceptionType.connectionError:
        return WeekPlanException(WeekPlanErrorKind.offline, e.message);
      case DioExceptionType.unknown when e.error is SocketException:
        return WeekPlanException(WeekPlanErrorKind.offline, e.message);
      default:
        return WeekPlanException(WeekPlanErrorKind.server, detail ?? e.message);
    }
  }

  static String? _detail(Object? data) =>
      data is Map ? data['detail']?.toString() : data?.toString();
}
