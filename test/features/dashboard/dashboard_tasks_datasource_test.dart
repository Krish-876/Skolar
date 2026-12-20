import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:Skolar/features/dashboard/data/datasources/dashboard_supabase_datasource.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Records every request and answers from a small in-test "server".
class _Server {
  final requests = <http.Request>[];
  Map<String, dynamic>? taskRow = {'status': 'pending', 'timer_seconds': 1500};
  List<Map<String, dynamic>> planRows = [];
  String? rpcErrorCode;
  int rpcCalls = 0;

  http.Response handle(http.Request r) {
    requests.add(r);
    return _withRequest(_respond(r), r);
  }

  // postgrest reads response.request, so the fake must set it.
  static http.Response _withRequest(http.Response resp, http.Request r) =>
      http.Response(
        resp.body,
        resp.statusCode,
        request: r,
        headers: resp.headers,
      );

  http.Response _respond(http.Request r) {
    if (r.url.path.endsWith('/rpc/complete_task')) {
      rpcCalls++;
      if (rpcErrorCode != null) {
        return http.Response(
          jsonEncode({
            'code': rpcErrorCode,
            'message': 'boom',
            'details': null,
          }),
          400,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response(
        jsonEncode({'success': true, 'status': 'done'}),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    // maybeSingle() on `id=eq.<x>` expects a 0/1-row list.
    if (r.url.queryParameters.containsKey('id')) {
      return http.Response(
        jsonEncode(taskRow == null ? [] : [taskRow]),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    return http.Response(
      jsonEncode(planRows),
      200,
      headers: {'content-type': 'application/json'},
    );
  }

  Map<String, dynamic> lastRpcBody() =>
      jsonDecode(
            requests
                .lastWhere((r) => r.url.path.endsWith('/rpc/complete_task'))
                .body,
          )
          as Map<String, dynamic>;
}

DashboardSupabaseDataSource _ds(_Server s) {
  final client = SupabaseClient(
    'http://localhost',
    'anon-key',
    httpClient: MockClient((r) async => s.handle(r)),
  );
  return DashboardSupabaseDataSource(client);
}

String _today() {
  final n = DateTime.now();
  return '${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
}

void main() {
  group('getPlan', () {
    test('selects today, hides dropped, maps rows', () async {
      final s = _Server()
        ..planRows = [
          {
            'id': 't1',
            'title': 'Revise DSA',
            'topic': 'Algorithms',
            'timer_seconds': 90,
            'status': 'pending',
            'user_subject_id': null,
          },
          {
            'id': 't2',
            'title': 'Notes',
            'topic': 'OS',
            'timer_seconds': 1500,
            'status': 'done',
            'user_subject_id': null,
          },
        ];
      final plan = await _ds(s).getPlan();

      final q = s.requests.single.url.queryParameters;
      expect(s.requests.single.url.path, endsWith('/rest/v1/tasks'));
      expect(q['planned_for'], 'eq.${_today()}');
      expect(q['status'], 'neq.dropped');

      expect(plan.plan.map((t) => t.id), ['t1', 't2']);
      expect(plan.plan[0].timerMinutes, 2); // 90s rounds up, never to 1
      expect(plan.plan[0].completed, isFalse);
      expect(plan.plan[1].completed, isTrue);
      expect(plan.plan[0].subject, 'Algorithms');
    });
  });

  group('toggleTask / complete_task', () {
    test(
      'calls the RPC with a UUID key, timer duration and local date',
      () async {
        final s = _Server();
        await _ds(s).toggleTask('task-1');

        final body = s.lastRpcBody();
        expect(body['p_task_id'], 'task-1');
        expect(body['p_duration_seconds'], 1500);
        expect(body['p_completed_on'], _today());
        expect(
          body['p_client_id'],
          matches(
            RegExp(
              r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
            ),
          ),
        );
      },
    );

    test('already-done task is a no-op: no RPC call', () async {
      final s = _Server()..taskRow = {'status': 'done', 'timer_seconds': 60};
      await _ds(s).toggleTask('task-1');
      expect(s.rpcCalls, 0);
    });

    test('TK001 is treated as success and returns the plan', () async {
      final s = _Server()..rpcErrorCode = 'TK001';
      final plan = await _ds(s).toggleTask('task-1');
      expect(plan.plan, isEmpty);
      expect(s.rpcCalls, 1);
    });

    for (final c in {
      'TK002': TaskCompletionError.missed,
      'TK003': TaskCompletionError.dropped,
      'TK004': TaskCompletionError.durationTooShort,
      '42501': TaskCompletionError.notFound,
    }.entries) {
      test('${c.key} throws ${c.value}', () async {
        final s = _Server()..rpcErrorCode = c.key;
        await expectLater(
          _ds(s).toggleTask('task-1'),
          throwsA(
            isA<TaskCompletionException>().having(
              (e) => e.error,
              'error',
              c.value,
            ),
          ),
        );
      });
    }

    test('missing task throws notFound without calling the RPC', () async {
      final s = _Server()..taskRow = null;
      await expectLater(
        _ds(s).toggleTask('nope'),
        throwsA(
          isA<TaskCompletionException>().having(
            (e) => e.error,
            'error',
            TaskCompletionError.notFound,
          ),
        ),
      );
      expect(s.rpcCalls, 0);
    });

    test(
      'retry after an unknown error reuses the same idempotency key',
      () async {
        final s = _Server()..rpcErrorCode = 'XX000'; // not a TK code
        final ds = _ds(s);
        await expectLater(
          ds.toggleTask('task-1'),
          throwsA(isA<PostgrestException>()),
        );
        final first = s.lastRpcBody()['p_client_id'];

        s.rpcErrorCode = null;
        await ds.toggleTask('task-1');
        expect(s.lastRpcBody()['p_client_id'], first);
      },
    );

    test(
      'a terminal error drops the key so the next attempt uses a new one',
      () async {
        final s = _Server()..rpcErrorCode = 'TK004';
        final ds = _ds(s);
        await expectLater(
          ds.toggleTask('task-1'),
          throwsA(isA<TaskCompletionException>()),
        );
        final first = s.lastRpcBody()['p_client_id'];

        s.rpcErrorCode = null;
        await ds.toggleTask('task-1');
        expect(s.lastRpcBody()['p_client_id'], isNot(first));
      },
    );
  });
}
