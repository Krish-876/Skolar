import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    hide Headers, MultipartFile;
import 'package:Skolar/core/network/supabase_auth_interceptor.dart';

void main() {
  test('reads the current access token for every request', () async {
    var token = 'first-token';
    final authorizationHeaders = <String?>[];
    final dio = Dio(BaseOptions(baseUrl: 'https://backend.test'));
    dio.httpClientAdapter = _RecordingAdapter((options) {
      authorizationHeaders.add(options.headers['Authorization'] as String?);
      return _response(200);
    });
    dio.interceptors.add(
      SupabaseAuthInterceptor(
        dio: dio,
        accessToken: () => token,
        refreshAccessToken: () async => null,
      ),
    );

    await dio.get<void>('/first');
    token = 'second-token';
    await dio.get<void>('/second');

    expect(authorizationHeaders, ['Bearer first-token', 'Bearer second-token']);
  });

  test(
    'refreshes once and retries once before surfacing sign-in state',
    () async {
      var refreshCount = 0;
      var requestCount = 0;
      final authorizationHeaders = <String?>[];
      final dio = Dio(BaseOptions(baseUrl: 'https://backend.test'));
      dio.httpClientAdapter = _RecordingAdapter((options) {
        requestCount++;
        authorizationHeaders.add(options.headers['Authorization'] as String?);
        return _response(401);
      });
      dio.interceptors.add(
        SupabaseAuthInterceptor(
          dio: dio,
          accessToken: () => 'expired-token',
          refreshAccessToken: () async {
            refreshCount++;
            return 'refreshed-token';
          },
        ),
      );

      await expectLater(
        dio.get<void>('/protected'),
        throwsA(
          isA<DioException>().having(
            (error) => error.error,
            'error',
            isA<PleaseSignInAgainException>(),
          ),
        ),
      );

      expect(refreshCount, 1);
      expect(requestCount, 2);
      expect(authorizationHeaders, [
        'Bearer expired-token',
        'Bearer refreshed-token',
      ]);
    },
  );

  test('retries multipart requests with cloned file parts', () async {
    var requestCount = 0;
    final requestBodies = <String>[];
    final dio = Dio(BaseOptions(baseUrl: 'https://backend.test'));
    dio.httpClientAdapter = _RecordingAdapter(
      (options) {
        requestCount++;
        return _response(requestCount == 1 ? 401 : 200);
      },
      recordStream: (requestStream) async {
        final chunks = <int>[];
        if (requestStream != null) {
          await for (final chunk in requestStream) {
            chunks.addAll(chunk);
          }
        }
        requestBodies.add(String.fromCharCodes(chunks));
      },
    );
    dio.interceptors.add(
      SupabaseAuthInterceptor(
        dio: dio,
        accessToken: () => 'expired-token',
        refreshAccessToken: () async => 'refreshed-token',
      ),
    );

    final data = FormData.fromMap({
      'document': MultipartFile.fromBytes([80, 89, 81], filename: 'paper.pdf'),
    });
    await dio.post<void>('/upload', data: data);

    expect(requestCount, 2);
    expect(data.isFinalized, isTrue);
    expect(requestBodies.last, contains('paper.pdf'));
    expect(requestBodies.last, contains('PYQ'));
  });

  test(
    'forwards a retry 500 or 429 without converting it to sign-in',
    () async {
      for (final statusCode in [500, 429]) {
        var requestCount = 0;
        final dio = Dio(BaseOptions(baseUrl: 'https://backend.test'));
        dio.httpClientAdapter = _RecordingAdapter((options) {
          requestCount++;
          return _response(requestCount == 1 ? 401 : statusCode);
        });
        dio.interceptors.add(
          SupabaseAuthInterceptor(
            dio: dio,
            accessToken: () => 'expired-token',
            refreshAccessToken: () async => 'refreshed-token',
          ),
        );

        await expectLater(
          dio.get<void>('/protected'),
          throwsA(
            isA<DioException>()
                .having(
                  (error) => error.response?.statusCode,
                  'status',
                  statusCode,
                )
                .having(
                  (error) => error.error,
                  'error',
                  isNot(isA<PleaseSignInAgainException>()),
                ),
          ),
        );
        expect(requestCount, 2);
      }
    },
  );

  test(
    'forwards a retry network error without converting it to sign-in',
    () async {
      var requestCount = 0;
      final dio = Dio(BaseOptions(baseUrl: 'https://backend.test'));
      dio.httpClientAdapter = _RecordingAdapter((options) {
        requestCount++;
        if (requestCount == 1) return _response(401);
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        );
      });
      dio.interceptors.add(
        SupabaseAuthInterceptor(
          dio: dio,
          accessToken: () => 'expired-token',
          refreshAccessToken: () async => 'refreshed-token',
        ),
      );

      await expectLater(
        dio.get<void>('/protected'),
        throwsA(
          isA<DioException>()
              .having((error) => error.response, 'response', isNull)
              .having(
                (error) => error.error,
                'error',
                isNot(isA<PleaseSignInAgainException>()),
              ),
        ),
      );
      expect(requestCount, 2);
    },
  );

  test('forwards the original 401 after a transient refresh failure', () async {
    final dio = Dio(BaseOptions(baseUrl: 'https://backend.test'));
    dio.httpClientAdapter = _RecordingAdapter((_) => _response(401));
    dio.interceptors.add(
      SupabaseAuthInterceptor(
        dio: dio,
        accessToken: () => 'expired-token',
        refreshAccessToken: () async => throw AuthRetryableFetchException(),
      ),
    );

    await expectLater(
      dio.get<void>('/protected'),
      throwsA(
        isA<DioException>()
            .having((error) => error.response?.statusCode, 'status', 401)
            .having(
              (error) => error.error,
              'error',
              isNot(isA<PleaseSignInAgainException>()),
            ),
      ),
    );
  });

  test('marks a revoked refresh token as signed out', () async {
    final dio = Dio(BaseOptions(baseUrl: 'https://backend.test'));
    dio.httpClientAdapter = _RecordingAdapter((_) => _response(401));
    dio.interceptors.add(
      SupabaseAuthInterceptor(
        dio: dio,
        accessToken: () => 'expired-token',
        refreshAccessToken: () async => throw const AuthApiException(
          'Refresh token not found',
          statusCode: '400',
          code: 'refresh_token_not_found',
        ),
      ),
    );

    await expectLater(
      dio.get<void>('/protected'),
      throwsA(
        isA<DioException>().having(
          (error) => error.error,
          'error',
          isA<PleaseSignInAgainException>(),
        ),
      ),
    );
  });
}

class _RecordingAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) respond;
  final Future<void> Function(Stream<Uint8List>? requestStream)? recordStream;

  _RecordingAdapter(
    FutureOr<ResponseBody> Function(RequestOptions options) respond, {
    this.recordStream,
  }) : respond = ((options) async => await respond(options));

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    await recordStream?.call(requestStream);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _response(int statusCode) => ResponseBody.fromString(
  statusCode == 200 ? '{"ok":true}' : '{"error":"unauthorized"}',
  statusCode,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);
