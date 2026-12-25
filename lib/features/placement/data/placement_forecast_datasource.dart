import 'dart:async' show TimeoutException;
import 'dart:io' show SocketException;

import 'package:dio/dio.dart';

import '../../../core/network/supabase_auth_interceptor.dart';
import '../domain/placement_forecast.dart';

enum ForecastErrorKind { signedOut, offline, server }

class ForecastException implements Exception {
  final ForecastErrorKind kind;
  final String? detail;
  const ForecastException(this.kind, [this.detail]);

  @override
  String toString() => 'ForecastException($kind, $detail)';
}

/// Calls `GET /forecast/{user_id}` through the Nova API client (the same
/// authenticated Dio as Plan my week), and turns every failure into a
/// [ForecastException]. [load] is given the user it loads for; when that is
/// no longer the signed-in user it is treated as signed out, so one
/// student's result is never fetched for another.
class PlacementForecastDataSource {
  final Dio _dio;
  final String? Function() _currentUserId;

  PlacementForecastDataSource(
    this._dio, {
    required String? Function() currentUserId,
  }) : _currentUserId = currentUserId;

  Future<PlacementForecast> load(String userId) async {
    if (_currentUserId() != userId) {
      throw const ForecastException(ForecastErrorKind.signedOut);
    }
    final Response<dynamic> response;
    try {
      response = await _dio.get<dynamic>('/forecast/$userId');
    } on DioException catch (e) {
      throw _fromDio(e);
    } on SocketException catch (e) {
      throw ForecastException(ForecastErrorKind.offline, e.message);
    } on TimeoutException catch (e) {
      throw ForecastException(ForecastErrorKind.offline, e.message);
    }
    final data = response.data;
    if (data is! Map) {
      throw const ForecastException(
        ForecastErrorKind.server,
        'The response was not a forecast.',
      );
    }
    try {
      return PlacementForecast.fromJson(Map<String, dynamic>.from(data));
    } on FormatException catch (e) {
      throw ForecastException(ForecastErrorKind.server, e.message);
    } on TypeError catch (e) {
      throw ForecastException(ForecastErrorKind.server, e.toString());
    }
  }

  static ForecastException _fromDio(DioException e) {
    if (e.error is PleaseSignInAgainException ||
        e.response?.statusCode == 401) {
      return const ForecastException(ForecastErrorKind.signedOut);
    }
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
        return ForecastException(ForecastErrorKind.offline, e.message);
      case DioExceptionType.unknown when e.error is SocketException:
        return ForecastException(ForecastErrorKind.offline, e.message);
      default:
        return ForecastException(
          ForecastErrorKind.server,
          '${e.response?.statusCode}',
        );
    }
  }
}
