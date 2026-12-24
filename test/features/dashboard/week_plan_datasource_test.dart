import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/core/network/supabase_auth_interceptor.dart';
import 'package:Skolar/features/dashboard/data/datasources/week_plan_remote_datasource.dart';
import 'package:Skolar/features/dashboard/domain/entities/week_plan.dart';
import 'package:Skolar/features/dashboard/domain/repositories/week_plan_repository.dart';

import 'week_plan_fixtures.dart';

/// Answers each request with [respond], recording what was sent.
class _Adapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  final bodies = <Map<String, dynamic>>[];
  late ResponseBody Function(RequestOptions) respond;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    bodies.add(Map<String, dynamic>.from(options.data as Map));
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object body, int status) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

({_Adapter adapter, WeekPlanRemoteDataSource ds}) _make({
  String? userId = 'user-1',
}) {
  final adapter = _Adapter();
  final dio = Dio(BaseOptions(baseUrl: 'http://api.test'))
    ..httpClientAdapter = adapter;
  return (
    adapter: adapter,
    ds: WeekPlanRemoteDataSource(dio, currentUserId: () => userId),
  );
}

Matcher _kind(WeekPlanErrorKind kind) =>
    throwsA(isA<WeekPlanException>().having((e) => e.kind, 'kind', kind));

void main() {
  test(
    'posts local_now, request_id and dry_run to the week endpoint',
    () async {
      final m = _make();
      m.adapter.respond = (_) => _json(planJson(), 200);

      final plan = await m.ds.planWeek(
        localNow: '2026-12-22T21:05:00+05:30',
        requestId: 'req-1',
        dryRun: true,
      );

      final r = m.adapter.requests.single;
      expect(r.method, 'POST');
      expect(r.path, '/study-plan/user-1/week');
      expect(m.adapter.bodies.single, {
        'local_now': '2026-12-22T21:05:00+05:30',
        'request_id': 'req-1',
        'dry_run': true,
      });
      expect(plan.status, WeekPlanStatus.onTrack);
      expect(plan.days.keys, ['2026-12-22', '2026-12-23', '2026-12-24']);
      final today = plan.days['2026-12-22']!;
      expect(today.first.minutes, 45);
      expect(today.first.reason, 'CS F211 Midsem is in 5 days');
      expect(today.first.isStudents, isFalse);
      expect(today.last.isStudents, isTrue);
      expect(plan.changes.added, ['a1', 'a2']);
      expect(plan.changes.moved.single.from, '2026-12-21');
      expect(plan.changes.isEmpty, isFalse);
    },
  );

  test('parses options, exams without topics and behind weeks', () async {
    final m = _make();
    m.adapter.respond = (_) => _json(
      planJson(
        status: 'infeasible',
        behindWeeks: {'DSA': 1, 'Web': 0},
        examsWithoutTopics: [
          {
            'user_subject_id': 'us-1',
            'subject': 'Operating Systems',
            'exam_type': 'midsem',
            'exam_date': '2027-01-05',
          },
        ],
        options: [
          {'kind': 'more_minutes', 'extra_minutes_per_day': 30},
          {
            'kind': 'skip_optional',
            'topic_ids': ['t'],
            'topics': ['Tries'],
          },
          {
            'kind': 'move_date',
            'days': 2,
            'topic_ids': ['u'],
            'topics': ['Heaps'],
          },
          {'kind': 'something_new'},
        ],
      ),
      200,
    );

    final plan = await m.ds.planWeek(
      localNow: 'x',
      requestId: 'r',
      dryRun: true,
    );

    expect(plan.status, WeekPlanStatus.infeasible);
    expect(plan.behindWeeks, {'DSA': 1}); // tracks not behind are left out
    expect(plan.examsWithoutTopics.single.subject, 'Operating Systems');
    expect(plan.options, hasLength(3)); // unknown kinds are not shown
    expect((plan.options[0] as MoreMinutesOption).extraMinutesPerDay, 30);
    expect((plan.options[1] as SkipOptionalOption).topics, ['Tries']);
    expect((plan.options[2] as MoveDateOption).days, 2);
  });

  test('parses weekly goal warnings and the pause option, best effort', () {
    final p = plan(
      status: 'infeasible',
      options: [
        {
          'kind': 'pause_goal_minimums',
          'goal_ids': ['g1', 'g2'],
          'goals': ['Research', 'Reading'],
        },
      ],
      warnings: [
        {
          'code': 'goal_minimum_short',
          'goal_id': 'g1',
          'goal': ' Research ',
          'minutes_short': 45,
        },
        {'code': 'goal_minimum_short', 'goal': 'No minutes'},
        {'code': 'goal_minimum_short', 'goal': '', 'minutes_short': 30},
        {'code': 'track_behind', 'behind_weeks': <String, int>{}},
      ],
    );
    expect((p.options.single as PauseGoalMinimumsOption).goals, [
      'Research',
      'Reading',
    ]);
    expect(p.goalShorts, hasLength(1));
    expect(p.goalShorts.single.goal, 'Research');
    expect(p.goalShorts.single.minutesShort, 45);
    expect(plan().goalShorts, isEmpty);
  });

  test('no signed-in user: signedOut, nothing sent', () async {
    final m = _make(userId: null);
    await expectLater(
      m.ds.planWeek(localNow: 'x', requestId: 'r', dryRun: true),
      _kind(WeekPlanErrorKind.signedOut),
    );
    expect(m.adapter.requests, isEmpty);
  });

  final statuses = {
    409: WeekPlanErrorKind.conflict,
    422: WeekPlanErrorKind.invalid,
    429: WeekPlanErrorKind.rateLimited,
    401: WeekPlanErrorKind.signedOut,
    500: WeekPlanErrorKind.server,
  };
  for (final e in statuses.entries) {
    test('HTTP ${e.key} becomes ${e.value.name}', () async {
      final m = _make();
      m.adapter.respond = (_) => _json({'detail': 'nope'}, e.key);
      await expectLater(
        m.ds.planWeek(localNow: 'x', requestId: 'r', dryRun: false),
        _kind(e.value),
      );
    });
  }

  final transport =
      <String, (DioException Function(RequestOptions), WeekPlanErrorKind)>{
        'connection error': (
          (o) =>
              DioException.connectionError(requestOptions: o, reason: 'down'),
          WeekPlanErrorKind.offline,
        ),
        'receive timeout': (
          (o) => DioException.receiveTimeout(
            timeout: const Duration(seconds: 45),
            requestOptions: o,
          ),
          WeekPlanErrorKind.timeout,
        ),
        'connection timeout': (
          (o) => DioException.connectionTimeout(
            timeout: const Duration(seconds: 25),
            requestOptions: o,
          ),
          WeekPlanErrorKind.timeout,
        ),
        'session ended': (
          (o) => DioException(
            requestOptions: o,
            error: const PleaseSignInAgainException(),
          ),
          WeekPlanErrorKind.signedOut,
        ),
      };
  for (final e in transport.entries) {
    test('${e.key} becomes ${e.value.$2.name}', () async {
      final m = _make();
      m.adapter.respond = (o) => throw e.value.$1(o);
      await expectLater(
        m.ds.planWeek(localNow: 'x', requestId: 'r', dryRun: true),
        _kind(e.value.$2),
      );
    });
  }

  test('a malformed body is a server error, never a plan', () async {
    final m = _make();
    m.adapter.respond = (_) => _json({'status': 'on_track'}, 200);
    await expectLater(
      m.ds.planWeek(localNow: 'x', requestId: 'r', dryRun: true),
      _kind(WeekPlanErrorKind.server),
    );
    m.adapter.respond = (_) => _json(planJson(status: 'surprise'), 200);
    await expectLater(
      m.ds.planWeek(localNow: 'x', requestId: 'r', dryRun: true),
      _kind(WeekPlanErrorKind.server),
    );
  });
}
