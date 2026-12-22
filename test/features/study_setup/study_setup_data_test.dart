import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/core/errors/failures.dart';
import 'package:Skolar/features/onboarding/data/datasources/onboarding_datasource.dart';
import 'package:Skolar/features/onboarding/data/dtos/onboarding_dto.dart';
import 'package:Skolar/features/study_setup/data/repository_impl/study_setup_repository_impl.dart';
import 'package:Skolar/features/study_setup/domain/entities/study_setup.dart';
import 'package:Skolar/shared/models/exam_type.dart';

import 'fake_server.dart';

const _minutes = {1: 60, 2: 75, 3: 90, 4: 105, 5: 0, 6: 720, 7: 120};
const _value = {
  'hours': null,
  'minutes_by_weekday': {
    '1': 60,
    '2': 75,
    '3': 90,
    '4': 105,
    '5': 0,
    '6': 720,
    '7': 120,
  },
};

void main() {
  group('study minutes', () {
    test('upserts the exact row on (user_id, key)', () async {
      final s = FakeServer();
      await s.dataSource.saveStudyMinutes(_minutes);

      final r = s.requests.single;
      expect(r.method, 'POST');
      expect(r.url.path, endsWith('/rest/v1/nova_config'));
      expect(r.url.queryParameters['on_conflict'], 'user_id,key');
      expect(r.headers['Prefer'], contains('resolution=merge-duplicates'));
      expect(jsonDecode(r.body), {
        'user_id': 'user-1',
        'key': 'capacity_hour_mapping',
        'value': _value,
      });
    });

    test('reads only the signed-in user\'s row', () async {
      final s = FakeServer()
        ..configRows = [
          {'value': _value},
        ];
      expect(await s.dataSource.getStudyMinutes(), _minutes);
      final query = s.requests.single.url.queryParameters;
      expect(query['user_id'], 'eq.user-1');
      expect(query['key'], 'eq.capacity_hour_mapping');
    });

    test('the old {"hours": null} row counts as not set', () async {
      final s = FakeServer()
        ..configRows = [
          {
            'value': {'hours': null},
          },
        ];
      expect(await s.dataSource.getStudyMinutes(), isNull);
    });
  });

  group('exam dates', () {
    test('upserts a plain date on (user_subject_id, exam_type)', () async {
      for (final type in examSlots) {
        final s = FakeServer();
        // A late-evening time must not shift the date.
        await s.dataSource.saveExamDate(
          'us-1',
          type,
          DateTime(2026, 3, 5, 23, 59),
        );
        final r = s.requests.single;
        expect(r.url.path, endsWith('/rest/v1/user_subject_exams'));
        expect(
          r.url.queryParameters['on_conflict'],
          'user_subject_id,exam_type',
        );
        expect(jsonDecode(r.body), {
          'user_subject_id': 'us-1',
          'exam_type': type.name,
          'exam_date': '2026-03-05',
        });
      }
    });

    test('clearing a date deletes just that row', () async {
      final s = FakeServer();
      await StudySetupRepositoryImpl(
        s.dataSource,
      ).setExamDate(userSubjectId: 'us-1', type: ExamType.midsem, date: null);
      final r = s.requests.single;
      expect(r.method, 'DELETE');
      expect(r.url.queryParameters, {
        'user_subject_id': 'eq.us-1',
        'exam_type': 'eq.midsem',
      });
    });

    test('reads dates back without a timezone shift', () async {
      final s = FakeServer()
        ..examRows = [
          {
            'user_subject_id': 'us-1',
            'exam_type': 'compre',
            'exam_date': '2026-05-01',
          },
        ];
      final dates = await s.dataSource.getExamDates();
      expect(dates['us-1'], {ExamType.compre: DateTime(2026, 5)});
    });
  });

  group('errors', () {
    for (final (name, offline, matcher) in [
      ('offline', true, isA<NetworkFailure>()),
      ('server error', false, isA<ServerFailure>()),
    ]) {
      test('$name is a failure for every call', () async {
        final s = FakeServer()
          ..offline = offline
          ..failing = !offline;
        final repo = StudySetupRepositoryImpl(s.dataSource);
        for (final result in [
          await repo.getStudyMinutes(),
          await repo.saveStudyMinutes(_minutes),
          await repo.getExamDates(),
          await repo.setExamDate(
            userSubjectId: 'us-1',
            type: ExamType.quiz1,
            date: DateTime(2026),
          ),
          await repo.setExamDate(
            userSubjectId: 'us-1',
            type: ExamType.quiz1,
            date: null,
          ),
          await repo.getUpcomingExams(DateTime(2026)),
        ]) {
          expect(result.fold((f) => f, (_) => null), matcher);
        }
      });
    }
  });

  group('onboarding p_daily_capacity', () {
    Future<Map<String, dynamic>> send(OnboardingDto dto) async {
      final s = FakeServer();
      await OnboardingRemoteDataSource(
        client: s.client,
        currentUserId: () => 'user-1',
      ).save(dto);
      return jsonDecode(s.requests.single.body) as Map<String, dynamic>;
    }

    test('carries the chosen minutes and keeps study_capacity', () async {
      final body = await send(
        const OnboardingDto(
          studyCapacity: 'Normal',
          minutesByWeekday: _minutes,
        ),
      );
      expect(body['p_daily_capacity'], _value);
      expect(body['p_study_capacity'], 'Normal');
    });

    test('is null when skipped, so saved hours are not overwritten', () async {
      final body = await send(const OnboardingDto());
      expect(body.containsKey('p_daily_capacity'), isTrue);
      expect(body['p_daily_capacity'], isNull);
    });
  });

  group('rules', () {
    test('prefill splits the weekly hours, rounded to 15 minutes', () {
      for (final (capacity, perDay) in [
        ('Light', 60),
        ('Normal', 165),
        ('Packed', 255),
        (null, 165),
      ]) {
        expect(prefillMinutes(capacity), {
          for (var d = 1; d <= 7; d++) d: perDay,
        }, reason: '$capacity');
      }
    });

    test('next exam skips past dates and counts today as 0 days', () {
      final today = DateTime(2026, 3, 10, 18);
      final dates = {
        ExamType.quiz1: DateTime(2026, 2, 1),
        ExamType.midsem: DateTime(2026, 3, 10),
        ExamType.compre: DateTime(2026, 5, 1),
      };
      expect(nextExam(dates, today)?.type, ExamType.midsem);
      expect(nextExam(dates, today)?.days, 0);
      expect(nextExam({ExamType.quiz1: DateTime(2026, 3, 9)}, today), isNull);
    });

    test('warns only when a later exam is dated earlier', () {
      expect(
        examOrderWarning({
          ExamType.quiz1: DateTime(2026, 3, 1),
          ExamType.compre: DateTime(2026, 3, 1),
        }),
        isNull,
      );
      expect(
        examOrderWarning({
          ExamType.midsem: DateTime(2026, 3, 2),
          ExamType.compre: DateTime(2026, 3, 1),
        }),
        startsWith('Compre is dated before Midsem'),
      );
    });
  });
}
