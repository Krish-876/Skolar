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
  List<Map<String, dynamic>> subjectRows = [];
  String? openLabel = '2026-S1';
  String? rpcErrorCode;
  String rpcErrorMessage = 'boom';
  int rpcCalls = 0;

  http.Response handle(http.Request r) {
    requests.add(r);
    final resp = _respond(r);
    // postgrest reads response.request, so the fake must set it.
    return http.Response(
      resp.body,
      resp.statusCode,
      request: r,
      headers: resp.headers,
    );
  }

  static const _json = {'content-type': 'application/json'};

  http.Response _respond(http.Request r) {
    if (r.url.path.endsWith('/rpc/add_task')) {
      rpcCalls++;
      if (rpcErrorCode != null) {
        return http.Response(
          jsonEncode({
            'code': rpcErrorCode,
            'message': rpcErrorMessage,
            'details': null,
          }),
          400,
          headers: _json,
        );
      }
      return http.Response(jsonEncode({'id': _clientId}), 200, headers: _json);
    }
    if (r.url.path.endsWith('/rest/v1/student_semesters')) {
      return http.Response(
        jsonEncode([
          if (openLabel != null) {'label': openLabel},
        ]),
        200,
        headers: _json,
      );
    }
    if (r.url.path.endsWith('/rest/v1/user_subjects')) {
      return http.Response(jsonEncode(subjectRows), 200, headers: _json);
    }
    return http.Response(jsonEncode(planRows), 200, headers: _json);
  }

  Map<String, dynamic> lastRpcBody() =>
      jsonDecode(
            requests
                .lastWhere((r) => r.url.path.endsWith('/rpc/add_task'))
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

Future<void> _add(
  DashboardSupabaseDataSource ds, {
  DateTime? plannedFor,
  String? subjectId,
}) => ds.addTask(
  title: 'Revise DSA',
  topic: 'Algorithms',
  plannedFor: plannedFor ?? DateTime.now(),
  timerSeconds: 1500,
  clientId: _clientId,
  userSubjectId: subjectId,
);

void main() {
  group('addTask / add_task', () {
    test('sends named arguments and the device-local date', () async {
      final s = _Server();
      await _add(_ds(s), plannedFor: DateTime(2026, 3, 5, 23, 59));

      final body = s.lastRpcBody();
      expect(body['p_title'], 'Revise DSA');
      expect(body['p_topic'], 'Algorithms');
      expect(body['p_planned_for'], '2026-03-05');
      expect(body['p_timer_seconds'], 1500);
      expect(body['p_client_id'], _clientId);
      expect(body.containsKey('p_user_subject_id'), isFalse);
    });

    test('includes p_user_subject_id when a subject is chosen', () async {
      final s = _Server();
      await _add(_ds(s), subjectId: 'subj-1');
      expect(s.lastRpcBody()['p_user_subject_id'], 'subj-1');
    });

    test('returns the refreshed plan after success', () async {
      final s = _Server()
        ..planRows = [
          {
            'id': _clientId,
            'title': 'Revise DSA',
            'topic': 'Algorithms',
            'timer_seconds': 1500,
            'status': 'pending',
            'user_subject_id': null,
          },
        ];
      final plan = await _ds(s).addTask(
        title: 'Revise DSA',
        topic: 'Algorithms',
        plannedFor: DateTime.now(),
        timerSeconds: 1500,
        clientId: _clientId,
      );
      expect(plan.plan.map((t) => t.id), [_clientId]);
      final planReq = s.requests.lastWhere(
        (r) => r.url.path.endsWith('/rest/v1/tasks'),
      );
      expect(planReq.url.queryParameters['planned_for'], 'eq.${_today()}');
    });

    for (final c in {
      '28000': AddTaskError.signedOut,
      '22004': AddTaskError.invalid,
      '22003': AddTaskError.invalid,
      '22023': AddTaskError.invalid,
      '42501': AddTaskError.subjectNotYours,
      '54000': AddTaskError.weekFull,
    }.entries) {
      test('${c.key} throws ${c.value}', () async {
        final s = _Server()..rpcErrorCode = c.key;
        await expectLater(
          _add(_ds(s)),
          throwsA(
            isA<AddTaskException>().having((e) => e.error, 'error', c.value),
          ),
        );
      });
    }

    test('validation codes surface the server message', () async {
      final s = _Server()
        ..rpcErrorCode = '22003'
        ..rpcErrorMessage = 'timer_seconds 30 is below the minimum 60';
      await expectLater(
        _add(_ds(s)),
        throwsA(
          isA<AddTaskException>().having(
            (e) => e.message,
            'message',
            'timer_seconds 30 is below the minimum 60',
          ),
        ),
      );
    });

    test(
      'unknown error is rethrown and a retry reuses the client id',
      () async {
        final s = _Server()..rpcErrorCode = 'XX000';
        final ds = _ds(s);
        await expectLater(_add(ds), throwsA(isA<PostgrestException>()));
        final first = s.lastRpcBody()['p_client_id'];

        s.rpcErrorCode = null;
        await _add(ds);
        expect(s.lastRpcBody()['p_client_id'], first);
        expect(s.rpcCalls, 2);
      },
    );
  });

  group('getUserSubjects', () {
    test('labels catalog and custom subjects, sorted', () async {
      final s = _Server()
        ..subjectRows = [
          {
            'id': 'u2',
            'semester': '2026-S1',
            'subjects': null,
            'custom_subjects': {'name': 'Zoology Club'},
          },
          {
            'id': 'u1',
            'semester': '2026-S1',
            'subjects': {'name': 'Algorithms'},
            'custom_subjects': null,
          },
        ];
      final list = await _ds(s).getUserSubjects();
      expect(list.map((o) => (o.id, o.name)), [
        ('u1', 'Algorithms'),
        ('u2', 'Zoology Club'),
      ]);
    });

    test('open semester only, plus older subjects with an exam ahead; '
        'a retake shows once', () async {
      final s = _Server()
        ..openLabel = '2027-S2'
        ..subjectRows = [
          {
            'id': 'old-done',
            'semester': '2026-S1',
            'subjects': {'name': 'Ethics'},
            'user_subject_exams': [
              {'exam_date': '2020-01-01'},
            ],
          },
          {
            'id': 'old-exam',
            'semester': '2026-S1',
            'subjects': {'name': 'Networks'},
            'user_subject_exams': [
              {'exam_date': '2999-01-01'},
            ],
          },
          {
            'id': 'old-retake',
            'semester': '2026-S1',
            'subjects': {'name': 'Algorithms'},
            'user_subject_exams': [
              {'exam_date': '2999-01-01'},
            ],
          },
          {
            'id': 'new-retake',
            'semester': '2027-S2',
            'subjects': {'name': 'Algorithms'},
            'user_subject_exams': <Object>[],
          },
        ];
      final list = await _ds(s).getUserSubjects();
      expect(list.map((o) => o.id), ['new-retake', 'old-exam']);
    });
  });
}
