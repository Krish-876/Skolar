import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:Skolar/features/dashboard/data/datasources/student_goals_datasource.dart';
import 'package:Skolar/features/dashboard/domain/entities/student_goal.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// A fake PostgREST for career_units: GETs answer [rows] (filters are not
/// applied), writes are recorded and answered with an empty body, or with
/// [failCode] when set.
class _Server {
  List<Map<String, dynamic>> rows = [];
  String? failCode;

  /// How many resume writes (`paused_at: null`) still fail, with 500.
  int failResumes = 0;
  final requests = <http.Request>[];

  Iterable<http.Request> get writes => requests.where((r) => r.method != 'GET');

  Future<http.Response> _handle(http.Request r) async {
    requests.add(r);
    if (r.method == 'PATCH' &&
        failResumes > 0 &&
        (jsonDecode(r.body) as Map).containsKey('paused_at') &&
        (jsonDecode(r.body) as Map)['paused_at'] == null) {
      failResumes--;
      return http.Response(
        jsonEncode({'code': 'XX000', 'message': 'boom', 'details': null}),
        500,
        request: r,
        headers: {'content-type': 'application/json'},
      );
    }
    final failing = r.method != 'GET' && failCode != null;
    return http.Response(
      jsonEncode(
        failing
            ? {'code': failCode, 'message': 'boom', 'details': null}
            : (r.method == 'GET' ? rows : <Object>[]),
      ),
      failing ? 409 : 200,
      request: r,
      headers: {'content-type': 'application/json'},
    );
  }

  late final dataSource = StudentGoalsSupabaseDataSource(
    SupabaseClient(
      'http://localhost',
      'anon-key',
      httpClient: MockClient(_handle),
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    ),
    currentUserId: () => 'user-1',
    now: () => DateTime.utc(2026, 12, 25, 10),
  );
}

Map<String, dynamic> _unit(
  String id,
  String name, {
  int? minutes,
  bool confirmed = true,
  bool paused = false,
  String created = '2026-07-01T00:00:00+00:00',
}) => {
  'id': id,
  'name': name,
  'weekly_minutes': minutes,
  'confirmed_at': confirmed ? '2026-07-01T00:00:00+00:00' : null,
  'paused_at': paused ? '2026-08-01T00:00:00+00:00' : null,
  'created_at': created,
};

const _stamp = '2026-12-25T10:00:00.000Z';

void main() {
  group('pickGoalMatch', () {
    test('matches the name ignoring case and surrounding spaces', () {
      final rows = [_unit('a', ' dsa PRACTICE '), _unit('b', 'Reading')];
      expect(pickGoalMatch(rows, 'DSA practice')?['id'], 'a');
      expect(pickGoalMatch(rows, 'Writing'), isNull);
    });

    test('a weekly goal first, then unpaused, then the newest', () {
      final rows = [
        _unit('paused-new', 'Kotlin', paused: true, created: '2026-09-01'),
        _unit('old', 'kotlin', created: '2026-07-01'),
        _unit('new', 'KOTLIN ', created: '2026-08-01'),
      ];
      expect(pickGoalMatch(rows, 'Kotlin')?['id'], 'new');
      rows.add(_unit('goal', 'Kotlin', minutes: 60, paused: true));
      expect(pickGoalMatch(rows, 'Kotlin')?['id'], 'goal');
      final allPaused = [
        _unit('p1', 'Swift', paused: true, created: '2026-07-01'),
        _unit('p2', 'swift', paused: true, created: '2026-08-01'),
      ];
      expect(pickGoalMatch(allPaused, 'Swift')?['id'], 'p2');
    });
  });

  group('StudentGoalsSupabaseDataSource', () {
    test(
      'reads confirmed career units with weekly minutes, paused too',
      () async {
        final s = _Server()
          ..rows = [
            _unit('g1', 'Research', minutes: 180),
            _unit('g2', 'Reading', minutes: 90, paused: true),
          ];
        final goals = await s.dataSource.getGoals();
        expect(goals.map((g) => (g.id, g.title, g.weeklyMinutes, g.paused)), [
          ('g1', 'Research', 180, false),
          ('g2', 'Reading', 90, true),
        ]);
        final q = s.requests.single.url;
        expect(q.path, endsWith('/career_units'));
        expect(q.queryParameters['user_id'], 'eq.user-1');
        expect(q.queryParameters['weekly_minutes'], 'not.is.null');
        expect(q.queryParameters['confirmed_at'], 'not.is.null');
      },
    );

    test('a new name inserts a confirmed goal with source student', () async {
      final s = _Server()..rows = [_unit('x', 'Backend roles')];
      final result = await s.dataSource.saveGoal(
        const StudentGoal(title: ' Research ', weeklyMinutes: 180),
      );
      expect(result, GoalSaveResult.saved);
      final w = s.writes.single;
      expect(w.method, 'POST');
      expect(jsonDecode(w.body), {
        'user_id': 'user-1',
        'name': 'Research',
        'weekly_minutes': 180,
        'confirmed_at': _stamp,
        'source': 'student',
      });
    });

    test('an existing name sets the time on that unit', () async {
      final s = _Server()..rows = [_unit('u1', 'research')];
      final result = await s.dataSource.saveGoal(
        const StudentGoal(title: 'Research', weeklyMinutes: 120),
      );
      expect(result, GoalSaveResult.saved);
      final w = s.writes.single;
      expect(w.method, 'PATCH');
      expect(w.url.queryParameters['id'], 'eq.u1');
      expect(w.url.queryParameters['user_id'], 'eq.user-1');
      expect(jsonDecode(w.body), {'weekly_minutes': 120}); // name kept
    });

    test('an unconfirmed unit of that name is confirmed', () async {
      final s = _Server()..rows = [_unit('u1', 'Writing', confirmed: false)];
      await s.dataSource.saveGoal(
        const StudentGoal(title: 'writing', weeklyMinutes: 60),
      );
      expect(jsonDecode(s.writes.single.body), {
        'weekly_minutes': 60,
        'confirmed_at': _stamp,
      });
    });

    test('a paused goal of that name gets the time and stays paused', () async {
      final s = _Server()
        ..rows = [_unit('u1', 'Reading', minutes: 90, paused: true)];
      final result = await s.dataSource.saveGoal(
        const StudentGoal(title: 'READING', weeklyMinutes: 120),
      );
      expect(result, GoalSaveResult.savedButPaused);
      final body = jsonDecode(s.writes.single.body) as Map<String, dynamic>;
      expect(body, {'weekly_minutes': 120});
      expect(body.containsKey('paused_at'), isFalse);
    });

    test('editing renames and changes minutes by id', () async {
      final s = _Server();
      await s.dataSource.saveGoal(
        const StudentGoal(id: 'g1', title: ' Thesis ', weeklyMinutes: 240),
      );
      final w = s.writes.single;
      expect(w.method, 'PATCH');
      expect(w.url.queryParameters['id'], 'eq.g1');
      expect(jsonDecode(w.body), {'name': 'Thesis', 'weekly_minutes': 240});
      expect(s.requests.where((r) => r.method == 'GET'), isEmpty);
    });

    test('a name clash is duplicateTitle (rename and resume)', () async {
      final s = _Server()..failCode = '23505';
      for (final call in [
        () => s.dataSource.saveGoal(
          const StudentGoal(id: 'g1', title: 'Research', weeklyMinutes: 60),
        ),
        () => s.dataSource.resumeGoal('g1'),
      ]) {
        await expectLater(
          call(),
          throwsA(
            isA<StudentGoalException>().having(
              (e) => e.kind,
              'kind',
              StudentGoalErrorKind.duplicateTitle,
            ),
          ),
        );
      }
    });

    test(
      'resume pauses an active same-name unit first, then resumes',
      () async {
        // Two rows of the same name: the paused weekly goal and an active unit
        // with no weekly minutes (as onboarding can add).
        final s = _Server()
          ..rows = [
            _unit('g1', 'Reading', minutes: 90, paused: true),
            _unit('u2', ' reading '),
            _unit('u3', 'Reading list'),
            _unit('u4', 'Reading', paused: true),
          ];
        await s.dataSource.resumeGoal('g1');
        final writes = s.writes.toList();
        expect(writes, hasLength(2));
        expect(writes[0].method, 'PATCH');
        expect(jsonDecode(writes[0].body), {'paused_at': _stamp});
        expect(writes[0].url.queryParameters['id'], 'in.("u2")');
        expect(writes[0].url.queryParameters['user_id'], 'eq.user-1');
        expect(writes[0].url.queryParameters['weekly_minutes'], 'is.null');
        expect(writes[0].url.queryParameters['paused_at'], 'is.null');
        expect(jsonDecode(writes[1].body), {'paused_at': null});
        expect(writes[1].url.queryParameters['id'], 'eq.g1');
        expect(s.requests.where((r) => r.method == 'DELETE'), isEmpty);
      },
    );

    test('a failed resume works when tried again', () async {
      final s = _Server()
        ..rows = [
          _unit('g1', 'Reading', minutes: 90, paused: true),
          _unit('u2', 'Reading'),
        ]
        ..failResumes = 1;
      await expectLater(
        s.dataSource.resumeGoal('g1'),
        throwsA(isA<StudentGoalException>()),
      );
      expect(s.writes.map((w) => jsonDecode(w.body)), [
        {'paused_at': _stamp},
        {'paused_at': null},
      ]);
      // The first step stayed done: the other unit is paused now.
      s.rows = [
        _unit('g1', 'Reading', minutes: 90, paused: true),
        _unit('u2', 'Reading', paused: true),
      ];
      s.requests.clear();
      await s.dataSource.resumeGoal('g1');
      expect(s.writes.map((w) => jsonDecode(w.body)), [
        {'paused_at': null},
      ]);
    });

    test('unitsToPauseBeforeResume: same name, active, no weekly minutes', () {
      final rows = [
        _unit('g1', 'DSA', minutes: 120, paused: true),
        _unit('a', 'dsa'),
        _unit('b', ' DSA '),
        _unit('c', 'DSA', paused: true),
        _unit('d', 'DSA practice'),
      ];
      expect(unitsToPauseBeforeResume(rows, 'g1'), ['a', 'b']);
      expect(unitsToPauseBeforeResume(rows, 'missing'), isEmpty);
      expect(unitsToPauseBeforeResume([rows.first], 'g1'), isEmpty);
    });

    test('remove clears weekly_minutes and never deletes the unit', () async {
      final s = _Server();
      await s.dataSource.removeGoal('g1');
      final w = s.writes.single;
      expect(w.method, 'PATCH');
      expect(w.url.queryParameters['id'], 'eq.g1');
      expect(jsonDecode(w.body), {'weekly_minutes': null});
      expect(s.requests.where((r) => r.method == 'DELETE'), isEmpty);
    });

    test('pause sets paused_at; resume clears it', () async {
      final s = _Server();
      await s.dataSource.pauseGoal('g1');
      await s.dataSource.resumeGoal('g1');
      expect(s.writes.map((w) => jsonDecode(w.body)), [
        {'paused_at': _stamp},
        {'paused_at': null},
      ]);
      expect(
        s.writes.every((w) => w.url.queryParameters['id'] == 'eq.g1'),
        isTrue,
      );
    });

    test(
      'goal options: every career unit, with confirmed and paused',
      () async {
        final s = _Server()
          ..rows = [
            _unit('a', 'Backend roles'),
            _unit('b', 'Draft', confirmed: false),
            _unit('c', 'Reading', paused: true),
          ];
        final options = await s.dataSource.getGoalOptions();
        expect(options.map((o) => (o.id, o.confirmed, o.paused)), [
          ('a', true, false),
          ('b', false, false),
          ('c', true, true),
        ]);
      },
    );
  });

  test(
    'deadline choices: confirmed and unpaused, plus a paused linked goal',
    () {
      const options = [
        GoalOption(id: 'a', name: 'research'),
        GoalOption(id: 'b', name: 'Draft', confirmed: false),
        GoalOption(id: 'c', name: 'Reading', paused: true),
        GoalOption(id: 'd', name: 'Backend roles'),
      ];
      expect(deadlineGoalChoices(options).map((o) => o.id), ['d', 'a']);
      expect(deadlineGoalChoices(options, linkedId: 'c').map((o) => o.id), [
        'd',
        'c',
        'a',
      ]);
    },
  );
}
