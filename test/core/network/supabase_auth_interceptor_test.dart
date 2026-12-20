import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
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
}

class _RecordingAdapter implements HttpClientAdapter {
  final ResponseBody Function(RequestOptions options) respond;

  _RecordingAdapter(this.respond);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => respond(options);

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
