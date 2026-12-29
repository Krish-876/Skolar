import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:Skolar/features/dashboard/data/datasources/dashboard_supabase_datasource.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _clientId = '3f2b8c1e-5a47-4d0e-9b6a-1c2d3e4f5a6b';

/// Records every request and answers from a small in-test "server".
class _Server {
  final requests = <http.Request>[];
  List<Map<String, dynamic>> planRows = [];

  /// Postgres code every RPC answers with, or null for success.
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
    if (r.url.path.contains('/rpc/')) {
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
    return http.Response(
      jsonEncode(planRows),
      200,
      headers: {'content-type': 'application/json'},
    );
  }

  List<http.Request> rpcRequests(String name) =>
      requests.where((r) => r.url.path.endsWith('/rpc/$name')).toList();

  Map<String, dynamic> lastRpcBody(String name) =>
      jsonDecode(rpcRequests(name).last.body) as Map<String, dynamic>;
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

Matcher _taskError(TaskCompletionError error) => throwsA(
  isA<TaskCompletionException>().having((e) => e.error, 'error', error),
);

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

      // plan_today first (today's DSA problems), then today's tasks.
      expect(s.requests, hasLength(2));
      expect(s.requests.first.url.path, endsWith('/rpc/plan_today'));
      expect(s.lastRpcBody('plan_today'), {'p_local_date': _today()});
      final read = s.requests.last;
      final q = read.url.queryParameters;
      expect(read.url.path, endsWith('/rest/v1/tasks'));
      expect(q['planned_for'], 'eq.${_today()}');
      expect(q['status'], 'neq.dropped');

      expect(plan.plan.map((t) => t.id), ['t1', 't2']);
      expect(plan.plan[0].timerMinutes, 2); // 90s rounds up, never to 1
      expect(plan.plan[0].completed, isFalse);
      expect(plan.plan[1].completed, isTrue);
      expect(plan.plan[0].subject, 'Algorithms');
      expect(plan.plan[0].problemSlot, isNull);
    });

    test('a failing plan_today still loads the plan', () async {
      final s = _Server()
        ..rpcErrorCode = 'XX000'
        ..planRows = [
          {
            'id': 't1',
            'title': 'Notes',
            'topic': 'OS',
            'timer_seconds': 1500,
            'status': 'pending',
          },
        ];
      final plan = await _ds(s).getPlan();
      expect(s.rpcRequests('plan_today'), hasLength(1));
      expect(plan.plan.map((t) => t.id), ['t1']);
    });

    test('maps the problem link, slot and answer', () async {
      final s = _Server()
        ..planRows = [
          {
            'id': 'p1',
            'title': 'Two Sum',
            'topic': 'Arrays',
            'timer_seconds': 2700,
            'status': 'done',
            'problem_slot': 'new',
            'dsa_problems': {'url': 'https://leetcode.com/problems/two-sum'},
            'dsa_problem_answers': null,
          },
          {
            'id': 'p2',
            'title': 'Kadane',
            'topic': 'Arrays',
            'timer_seconds': 1200,
            'status': 'done',
            'problem_slot': 'revision',
            'dsa_problems': null,
            'dsa_problem_answers': [
              {'outcome': 'needed_help'},
            ],
          },
        ];
      final plan = await _ds(s).getPlan();
      final select = s.requests.last.url.queryParameters['select']!;
      expect(select, contains('dsa_problems!tasks_problem_id_fkey(url)'));
      expect(
        select,
        contains('dsa_problem_answers!dsa_problem_answers_task_id_fkey'),
      );
      final tasks = plan.plan.map((t) => t.toEntity()).toList();
      expect(tasks[0].isProblemTask, isTrue);
      expect(tasks[0].problemUrl, 'https://leetcode.com/problems/two-sum');
      expect(tasks[0].needsProblemAnswer, isTrue);
      expect(tasks[1].problemSlot, 'revision');
      expect(tasks[1].problemUrl, isNull);
      expect(tasks[1].needsProblemAnswer, isFalse);
    });
  });

  group('completeTask / complete_task', () {
    final startedAt = DateTime.utc(2026, 12, 21, 9, 30);

    Future<void> complete(
      DashboardSupabaseDataSource ds, {
      int seconds = 1500,
      DateTime? completedOn,
    }) => ds.completeTask(
      taskId: 'task-1',
      clientId: _clientId,
      durationSeconds: seconds,
      startedAt: startedAt,
      completedOn: completedOn ?? DateTime.now(),
    );

    test('sends start time, measured duration, UUID and local date', () async {
      final s = _Server();
      await complete(_ds(s), seconds: 1503, completedOn: DateTime(2026, 3, 5));

      final body = s.lastRpcBody('complete_task');
      expect(body['p_task_id'], 'task-1');
      expect(body['p_client_id'], _clientId);
      expect(body['p_duration_seconds'], 1503);
      expect(body['p_completed_on'], '2026-03-05');
      expect(DateTime.parse(body['p_started_at'] as String), startedAt);
    });

    test('makes no session RPCs: starting a timer needs no network', () async {
      final s = _Server();
      await complete(_ds(s));
      expect(s.rpcRequests('start_task_session'), isEmpty);
      expect(s.rpcRequests('cancel_task_session'), isEmpty);
      expect(s.rpcRequests('complete_task'), hasLength(1));
    });

    test('does not read the task first: no manual check-off path', () async {
      final s = _Server();
      await complete(_ds(s));
      final reads = s.requests.where((r) => !r.url.path.contains('/rpc/'));
      expect(reads.single.url.queryParameters.containsKey('id'), isFalse);
      expect(reads.single.url.queryParameters['planned_for'], 'eq.${_today()}');
    });

    test('returns the refreshed plan', () async {
      final s = _Server()
        ..planRows = [
          {
            'id': 'task-1',
            'title': 'Revise DSA',
            'topic': 'Algorithms',
            'timer_seconds': 1500,
            'status': 'done',
            'user_subject_id': null,
          },
        ];
      final plan = await _ds(s).completeTask(
        taskId: 'task-1',
        clientId: _clientId,
        durationSeconds: 1500,
        startedAt: startedAt,
        completedOn: DateTime.now(),
      );
      expect(plan.plan.single.completed, isTrue);
    });

    test('TK001 is treated as success and returns the plan', () async {
      final s = _Server()..rpcErrorCode = 'TK001';
      final plan = await _ds(s).completeTask(
        taskId: 'task-1',
        clientId: _clientId,
        durationSeconds: 1500,
        startedAt: startedAt,
        completedOn: DateTime.now(),
      );
      expect(plan.plan, isEmpty);
      expect(s.rpcCalls, 1);
    });

    for (final c in {
      'TK002': TaskCompletionError.missed,
      'TK003': TaskCompletionError.dropped,
      'TK004': TaskCompletionError.durationTooShort,
      'TK005': TaskCompletionError.sessionRejected,
      '42501': TaskCompletionError.notFound,
    }.entries) {
      test('${c.key} throws ${c.value}', () async {
        final s = _Server()..rpcErrorCode = c.key;
        await expectLater(complete(_ds(s)), _taskError(c.value));
      });
    }

    test('TK005 explains the session could not be verified', () {
      final e = TaskCompletionException.fromCode('TK005', 'raw server text')!;
      expect(e.error, TaskCompletionError.sessionRejected);
      expect(e.message, contains('could not be verified'));
      expect(e.message, contains('overlap'));
      expect(e.message, isNot(contains('raw server text')));
    });

    test(
      'an unknown error is rethrown and a retry sends the same UUID',
      () async {
        final s = _Server()..rpcErrorCode = 'XX000'; // not a TK code
        final ds = _ds(s);
        await expectLater(complete(ds), throwsA(isA<PostgrestException>()));

        s.rpcErrorCode = null;
        await complete(ds);
        final bodies = s
            .rpcRequests('complete_task')
            .map((r) => jsonDecode(r.body) as Map);
        expect(bodies.map((b) => b['p_client_id']), [_clientId, _clientId]);
        expect(
          bodies.map((b) => b['p_started_at']).toSet(),
          hasLength(1),
          reason: 'a retry must report the original start time',
        );
      },
    );
  });
}
