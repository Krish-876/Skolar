import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:Skolar/core/errors/failures.dart';
import 'package:Skolar/features/dashboard/data/datasources/dashboard_supabase_datasource.dart';
import 'package:Skolar/features/dashboard/data/repository_impl/dashboard_repository_impl.dart';
import 'package:Skolar/features/dashboard/domain/failures/task_rejected_failure.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

DashboardRepositoryImpl _repo(Future<http.Response> Function(http.Request) h) {
  final client = SupabaseClient(
    'http://localhost',
    'anon-key',
    httpClient: MockClient(h),
  );
  return DashboardRepositoryImpl(DashboardSupabaseDataSource(client));
}

Future<Failure?> _failure(DashboardRepositoryImpl repo) async {
  final r = await repo.completeTask(
    taskId: 'task-1',
    clientId: 'uuid-1',
    durationSeconds: 1500,
    startedAt: DateTime.utc(2026, 12, 21, 9),
    completedOn: DateTime(2026, 12, 21),
  );
  return r.fold((f) => f, (_) => null);
}

http.Response _pg(http.Request r, String code, int status) => http.Response(
  jsonEncode({'code': code, 'message': 'boom', 'details': null}),
  status,
  request: r,
  headers: {'content-type': 'application/json'},
);

void main() {
  late List<String> logs;
  late DebugPrintCallback original;

  setUp(() {
    logs = [];
    original = debugPrint;
    debugPrint = (String? m, {int? wrapWidth}) {
      if (m != null) logs.add(m);
    };
  });
  tearDown(() => debugPrint = original);

  group('only real network errors tell the user to check the connection', () {
    test('no response (ClientException) -> NetworkFailure', () async {
      final f = await _failure(
        _repo((_) async => throw http.ClientException('no route')),
      );
      expect(f, isA<NetworkFailure>());
      expect(f!.message, contains('connection'));
    });

    test('timeout -> NetworkFailure', () async {
      final f = await _failure(
        _repo((_) async => throw TimeoutException('slow')),
      );
      expect(f, isA<NetworkFailure>());
      expect(f!.message, contains('connection'));
    });

    test(
      'server error -> retryable, no mention of the connection, code logged',
      () async {
        final f = await _failure(_repo((r) async => _pg(r, 'XX000', 500)));
        expect(f, isA<ServerFailure>());
        expect(f, isNot(isA<TaskRejectedFailure>()));
        expect(
          f!.message,
          'Could not save your finished task, please try again',
        );
        expect(f.message, isNot(contains('connection')));
        expect(logs.single, contains('XX000'));
      },
    );

    test('a known refusal (TK005) is final and uses its own message', () async {
      final f = await _failure(_repo((r) async => _pg(r, 'TK005', 400)));
      expect(f, isA<TaskRejectedFailure>());
      expect(f!.message, contains('could not be verified'));
      expect(logs, isEmpty);
    });
  });
}
