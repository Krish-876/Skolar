import 'package:dio/dio.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:Skolar/core/network/http_client.dart';

class PleaseSignInAgainException implements Exception {
  const PleaseSignInAgainException();

  @override
  String toString() => 'Please sign in again.';
}

class SupabaseAuthInterceptor extends Interceptor {
  static const _retryKey = 'supabaseAuthRetry';
  static const _retryTokenKey = 'supabaseAuthRetryToken';

  final Dio _dio;
  final String? Function() _accessToken;
  final Future<String?> Function() _refreshAccessToken;

  SupabaseAuthInterceptor({
    required Dio dio,
    String? Function()? accessToken,
    Future<String?> Function()? refreshAccessToken,
  }) : _dio = dio,
       _accessToken =
           accessToken ??
           (() => Supabase.instance.client.auth.currentSession?.accessToken),
       _refreshAccessToken =
           refreshAccessToken ??
           (() async {
             final session = await Supabase.instance.client.auth
                 .refreshSession();
             return session.session?.accessToken;
           });

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final token = options.extra[_retryTokenKey] as String? ?? _accessToken();
    if (token == null || token.isEmpty) {
      HttpClient(_dio).removeAuthToken(requestOptions: options);
    } else {
      HttpClient(_dio).setAuthToken(token, requestOptions: options);
    }
    handler.next(options);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) async {
    if (err.response?.statusCode != 401) {
      handler.next(err);
      return;
    }

    final request = err.requestOptions;
    if (request.extra[_retryKey] == true) {
      handler.reject(_signInAgain(err));
      return;
    }

    try {
      final refreshedToken = await _refreshAccessToken();
      if (refreshedToken == null || refreshedToken.isEmpty) {
        handler.reject(_signInAgain(err));
        return;
      }

      request.extra[_retryKey] = true;
      request.extra[_retryTokenKey] = refreshedToken;
      request.headers['Authorization'] = 'Bearer $refreshedToken';
      handler.resolve(await _dio.fetch<dynamic>(request));
    } catch (error) {
      if (error is DioException &&
          error.requestOptions.extra[_retryKey] == true) {
        handler.reject(_signInAgain(error));
      } else {
        handler.reject(_signInAgain(err));
      }
    }
  }

  DioException _signInAgain(DioException error) => DioException(
    requestOptions: error.requestOptions,
    response: error.response,
    error: const PleaseSignInAgainException(),
    message: 'Please sign in again.',
    type: error.type,
  );
}

void rethrowIfSessionExpired(DioException error) {
  if (error.response?.statusCode == 401 ||
      error.error is PleaseSignInAgainException) {
    throw const PleaseSignInAgainException();
  }
}
