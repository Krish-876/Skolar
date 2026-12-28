import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:Skolar/features/dashboard/data/datasources/dashboard_supabase_datasource.dart';
import 'package:Skolar/features/dashboard/data/dtos/dashboard_dto.dart';
import 'package:Skolar/features/study_setup/domain/entities/study_setup.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Wednesday, in the morning.
final _now = DateTime(2026, 3, 18, 8);

/// The stats the data source reports with sessions [activeDaysAgo]. Like the
/// server, the fake returns only the days inside the requested range.
Future<ProgressStatsDto> _stats(
  Iterable<int> activeDaysAgo, {
  DateTime? now,
  WeekMinutes? week,
  bool hoursFail = false,
  List<Map<String, dynamic>>? rpcCalls,
  Map<String, dynamic>? openSemester,
  List<Map<String, dynamic>> holidays = const [],
  bool holidaysFail = false,
  List<Uri>? holidayRequests,
}) async {
  final today = now ?? _now;
  final client = SupabaseClient(
    'http://localhost',
    'anon-key',
    authOptions: const AuthClientOptions(autoRefreshToken: false),
    httpClient: MockClient((r) async {
      Object? body = <Object>[];
      var status = 200;
      if (r.url.path.endsWith('/rpc/get_activity_daily')) {
        final range = jsonDecode(r.body) as Map<String, dynamic>;
        rpcCalls?.add(range);
        body = [
          for (final ago in activeDaysAgo)
            if (plainDate(DateTime(today.year, today.month, today.day - ago))
                case final day
                when day.compareTo(range['p_from'] as String) >= 0 &&
                    day.compareTo(range['p_to'] as String) <= 0)
              {'day': day, 'sessions': 1, 'counted_focus_seconds': 1500},
        ];
      } else if (r.url.path.endsWith('/student_holidays')) {
        holidayRequests?.add(r.url);
        if (holidaysFail) {
          status = 400;
          body = {'code': 'XX000', 'message': 'boom'};
        } else {
          body = holidays;
        }
      } else if (r.url.path.endsWith('/student_semesters')) {
        body = openSemester == null ? <Object>[] : [openSemester];
      } else if (r.url.query.contains('capacity_hour_mapping')) {
        if (hoursFail) {
          status = 400;
          body = {'code': 'XX000', 'message': 'boom'};
        } else if (week != null) {
          body = [
            {'value': capacityValue(week)},
          ];
        }
      }
      return http.Response(
        jsonEncode(body),
        status,
        request: r,
        headers: {'content-type': 'application/json'},
      );
    }),
  );
  // The study hours query needs a signed-in user.
  final payload = base64Url.encode(
    utf8.encode(jsonEncode({'exp': 4102444800, 'sub': 'user-1'})),
  );
  await client.auth.recoverSession(
    jsonEncode({
      'access_token': 'h.$payload.s',
      'refresh_token': 'r',
      'token_type': 'bearer',
      'user': {
        'id': 'user-1',
        'aud': 'authenticated',
        'app_metadata': <String, dynamic>{},
        'user_metadata': <String, dynamic>{},
        'created_at': '2026-01-01T00:00:00Z',
      },
    }),
  );
  final source = DashboardSupabaseDataSource(client, now: () => today);
  return source.getProgressStats();
}

Future<int> _streak(
  Iterable<int> activeDaysAgo, {
  WeekMinutes? week,
  bool hoursFail = false,
  List<Map<String, dynamic>> holidays = const [],
  bool holidaysFail = false,
}) async => (await _stats(
  activeDaysAgo,
  week: week,
  hoursFail: hoursFail,
  holidays: holidays,
  holidaysFail: holidaysFail,
)).currentStreak;

String _ago(int days) =>
    plainDate(DateTime(_now.year, _now.month, _now.day - days));

/// A `student_holidays` row from [startedAgo] days ago; [endedAgo] null while
/// it is on.
Map<String, dynamic> _holiday(int startedAgo, [int? endedAgo]) => {
  'id': 'h-$startedAgo',
  'started_on': _ago(startedAgo),
  'ended_on': endedAgo == null ? null : _ago(endedAgo),
  'keep_prep': false,
  'prep_minutes_per_week': null,
};

/// Every day is 60 minutes except Sundays and Saturdays, which are rest days.
final WeekMinutes _weekendsOff = {
  for (var day = 1; day <= 7; day++) day: day >= 6 ? 0 : 60,
};

void main() {
  test('in the morning, before any session, yesterday still counts', () async {
    expect(await _streak([1, 2, 3]), 3);
    expect(await _streak([0, 1, 2, 3]), 4);
  });

  test('a full missed day ends it', () async {
    expect(await _streak([2, 3, 4]), 0);
    expect(await _streak([0, 2, 3]), 1);
    expect(await _streak([]), 0);
  });

  test('rest days neither break nor add', () async {
    // Ago 3 and 4 are Sunday and Saturday.
    expect(await _streak([1, 2, 5, 6], week: _weekendsOff), 4);
    expect(await _streak([1, 2, 3, 4, 5], week: _weekendsOff), 3);
    // A missed working day still ends it.
    expect(await _streak([1, 5], week: _weekendsOff), 1);
  });

  group('holiday days', () {
    test('neither break nor add, past holidays included', () async {
      // On holiday 5 to 3 days ago (turned off 2 days ago).
      final past = [_holiday(5, 2)];
      expect(await _streak([1, 2, 6, 7], holidays: past), 4);
      expect(await _streak([1, 2, 6, 7]), 2);
      // Study on a holiday day does not add.
      expect(await _streak([1, 2, 4, 6, 7], holidays: past), 4);
    });

    test('the day it was turned off is a normal day', () async {
      // On holiday 4 to 2 days ago, turned off yesterday.
      final ended = [_holiday(4, 1)];
      expect(await _streak([5, 6], holidays: ended), 0);
      expect(await _streak([1, 5, 6], holidays: ended), 3);
    });

    test('an open holiday keeps the streak from before it', () async {
      final on = [_holiday(2)];
      expect(await _streak([3, 4], holidays: on), 2);
      expect(await _streak([3, 4]), 0);
    });

    test('holidays that fail to load count as none', () async {
      expect(
        await _streak([3, 4], holidays: [_holiday(2)], holidaysFail: true),
        0,
      );
    });

    test('reads every holiday that covers a loaded day', () async {
      final requests = <Uri>[];
      await _stats([1], holidayRequests: requests);
      expect(requests, hasLength(1));
      final from = plainDate(DateTime(_now.year, _now.month, _now.day - 364));
      expect(
        requests.single.queryParameters['or'],
        '(ended_on.is.null,ended_on.gt.$from)',
      );
      expect(requests.single.queryParameters['user_id'], 'eq.user-1');
    });
  });

  test('all rest days: nothing to count', () async {
    final off = {for (var day = 1; day <= 7; day++) day: 0};
    expect(await _streak([1, 2], week: off), 0);
  });

  test('without study hours every day is normal', () async {
    expect(await _streak([1, 2, 5, 6]), 2);
    expect(await _streak([1, 2, 5, 6], week: _weekendsOff, hoursFail: true), 2);
  });

  test('counts past the 30-day heatmap', () async {
    expect(await _streak(List.generate(45, (i) => i + 1)), 45);
  });

  test('a 60-day streak crosses a semester start; totals do not', () async {
    // 20 January: the open semester began on the 1st, 19 days earlier.
    final calls = <Map<String, dynamic>>[];
    final stats = await _stats(
      List.generate(60, (i) => i + 1),
      now: DateTime(2026, 1, 20, 8),
      rpcCalls: calls,
      openSemester: {'starts_on': '2026-01-01', 'ends_on': '2026-05-15'},
    );
    expect(stats.currentStreak, 60);
    expect(stats.focusSecondsThisSemester, 19 * 1500);
    // Tuesday, in a week starting on Sunday: two earlier days.
    expect(stats.focusSecondsThisWeek, 2 * 1500);
    expect(stats.focusSecondsToday, 0);
    expect(stats.dailyCompletions, hasLength(30));
    expect(stats.dailyCompletions.first.date, '2025-12-22');
    expect(calls, hasLength(1));
    expect(calls.single['p_from'], '2025-01-21');
  });

  test('semester total: from the open semester; none without one', () async {
    final none = await _stats([1, 2], now: DateTime(2026, 1, 20, 8));
    expect(none.focusSecondsThisSemester, 0);
    expect(none.semesterStart, isNull);
    // Ended on 18 December, not closed yet: still counts up to today.
    final late = await _stats(
      [1, 30, 60],
      now: DateTime(2027, 1, 3, 8),
      openSemester: {'starts_on': '2026-11-15', 'ends_on': '2026-12-18'},
    );
    expect(late.focusSecondsThisSemester, 2 * 1500);
    expect(late.semesterEnd, '2027-01-03');
    expect(late.semesterMonthlySessions, [0, 1, 1]);
  });

  test('a streak longer than the loaded year shows what was loaded', () async {
    expect(await _streak(List.generate(400, (i) => i)), 365);
  });
}
