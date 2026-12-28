import 'dart:convert';

import 'package:Skolar/features/holiday/data/holiday_repository.dart';
import 'package:Skolar/features/holiday/domain/holiday.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _holiday = {
  'id': 'h1',
  'started_on': '2026-12-20',
  'ended_on': null,
  'keep_prep': true,
  'prep_minutes_per_week': 360,
  'exams': [
    {'exam_id': 'e1', 'keep_prep': true},
    {'exam_id': 'e2', 'keep_prep': false},
  ],
};

/// A signed-in client whose requests go to [handle].
Future<SupabaseClient> _client(
  Future<http.Response> Function(http.Request) handle,
) async {
  final client = SupabaseClient(
    'http://localhost',
    'anon-key',
    authOptions: const AuthClientOptions(autoRefreshToken: false),
    httpClient: MockClient(handle),
  );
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
  return client;
}

http.Response _json(http.Request r, Object body, [int status = 200]) =>
    http.Response(
      jsonEncode(body),
      status,
      request: r,
      headers: {'content-type': 'application/json'},
    );

void main() {
  test('start sends the choice in minutes, with every exam choice', () async {
    final sent = <String, dynamic>{};
    final repo = HolidaySupabaseRepository(
      await _client((r) async {
        expect(r.url.path, endsWith('/rpc/start_holiday'));
        sent.addAll(jsonDecode(r.body) as Map<String, dynamic>);
        return _json(r, {'status': 'started', 'holiday': _holiday});
      }),
    );
    final h = await repo.start(
      const HolidayChoice(
        keepPrep: true,
        prepHoursPerWeek: 6,
        exams: {'e1': true, 'e2': false},
      ),
    );
    expect(sent, {
      'p_keep_prep': true,
      'p_prep_minutes_per_week': 360,
      'p_exams': [
        {'exam_id': 'e1', 'keep_prep': true},
        {'exam_id': 'e2', 'keep_prep': false},
      ],
    });
    expect(h.isOn, isTrue);
    expect(h.prepMinutesPerWeek, 360);
    expect(h.exams, {'e1': true, 'e2': false});
  });

  test('"Nothing at all" sends no minutes', () async {
    final sent = <String, dynamic>{};
    final repo = HolidaySupabaseRepository(
      await _client((r) async {
        sent.addAll(jsonDecode(r.body) as Map<String, dynamic>);
        return _json(r, {
          'status': 'started',
          'holiday': {
            ..._holiday,
            'keep_prep': false,
            'prep_minutes_per_week': null,
            'exams': <Object>[],
          },
        });
      }),
    );
    await repo.start(const HolidayChoice(keepPrep: false));
    expect(sent, {
      'p_keep_prep': false,
      'p_prep_minutes_per_week': null,
      'p_exams': <Object>[],
    });
  });

  test('end calls end_holiday', () async {
    final paths = <String>[];
    final repo = HolidaySupabaseRepository(
      await _client((r) async {
        paths.add(r.url.path);
        return _json(r, {'status': 'removed', 'holiday': null});
      }),
    );
    await repo.end();
    expect(paths, [endsWith('/rpc/end_holiday')]);
  });

  test('refusals become messages', () async {
    Future<HolidayException> refusal(String code) async {
      final repo = HolidaySupabaseRepository(
        await _client(
          (r) async => _json(r, {
            'code': code,
            'message': 'server says $code',
            'details': null,
            'hint': null,
          }, 400),
        ),
      );
      try {
        await repo.end();
      } on HolidayException catch (e) {
        return e;
      }
      fail('no refusal');
    }

    expect((await refusal('HD001')).message, 'Holiday mode is already on.');
    expect((await refusal('HD002')).message, 'Holiday mode is already off.');
    expect((await refusal('HD002')).code, 'HD002');
    expect((await refusal('22023')).message, 'server says 22023');
    expect(
      (await refusal('XX000')).message,
      'Something went wrong. Please try again.',
    );
  });

  test('current reads the open holiday with its exams', () async {
    Uri? asked;
    final repo = HolidaySupabaseRepository(
      await _client((r) async {
        asked = r.url;
        return _json(r, [
          {
            for (final e in _holiday.entries)
              if (e.key != 'exams') e.key: e.value,
            'student_holiday_exams': [
              {'exam_id': 'e1', 'keep_prep': false},
            ],
          },
        ]);
      }),
    );
    final h = await repo.current();
    expect(asked!.path, endsWith('/student_holidays'));
    expect(asked!.queryParameters['ended_on'], 'is.null');
    expect(asked!.queryParameters['user_id'], 'eq.user-1');
    expect(h!.exams, {'e1': false});
    expect(h.startedOn, DateTime(2026, 12, 20));
  });

  test('current is null without an open holiday', () async {
    final repo = HolidaySupabaseRepository(
      await _client((r) async => _json(r, <Object>[])),
    );
    expect(await repo.current(), isNull);
  });

  test('a holiday covers its first day up to the day before it ended', () {
    final h = Holiday(
      id: 'h',
      startedOn: DateTime(2026, 12, 20),
      endedOn: DateTime(2026, 12, 23),
      keepPrep: false,
    );
    expect(h.covers(DateTime(2026, 12, 19)), isFalse);
    expect(h.covers(DateTime(2026, 12, 20, 23)), isTrue);
    expect(h.covers(DateTime(2026, 12, 22)), isTrue);
    expect(h.covers(DateTime(2026, 12, 23)), isFalse);
    final open = Holiday(
      id: 'o',
      startedOn: DateTime(2026, 12, 20),
      keepPrep: false,
    );
    expect(open.covers(DateTime(2027, 3, 1)), isTrue);
  });
}
