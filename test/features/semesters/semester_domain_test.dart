import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/features/dashboard/data/datasources/dashboard_supabase_datasource.dart';
import 'package:Skolar/features/dashboard/data/dtos/dashboard_dto.dart';
import 'package:Skolar/features/semesters/domain/student_semester.dart';
import 'package:Skolar/features/semesters/domain/usual_semester_dates.dart';
import 'package:Skolar/features/semesters/presentation/widgets/past_semesters_section.dart';

import 'fake_semester_repository.dart';

void main() {
  group('UsualSemesterDates', () {
    test('reads the config row; malformed rows give null', () {
      final u = UsualSemesterDates.fromConfig({
        'odd': {'start': '08-01', 'end': '12-18'},
        'even': {'start': '01-06', 'end': '05-15'},
      })!;
      expect(u.window(1, 2026), (
        start: DateTime(2026, 8, 1),
        end: DateTime(2026, 12, 18),
      ));
      expect(u.window(2, 2027), (
        start: DateTime(2027, 1, 6),
        end: DateTime(2027, 5, 15),
      ));
      expect(
        UsualSemesterDates.fromConfig({
          'odd': {'start': 'x'},
        }),
        isNull,
      );
      expect(UsualSemesterDates.fromConfig(null), isNull);
    });

    test('next: 3-1 is followed by 3-2 across 1 January', () {
      final n = usualDates.next(semester());
      expect((n.yearOfStudy, n.semester), (3, 2));
      expect(n.startsOn, DateTime(2027, 1, 6));
      expect(n.endsOn, DateTime(2027, 5, 15));
    });

    test('next: 3-2 is followed by 4-1; year 5 stays 5', () {
      final even = semester(
        label: '2027-S2',
        semester: 2,
        startsOn: DateTime(2027, 1, 6),
        endsOn: DateTime(2027, 5, 15),
      );
      final n = usualDates.next(even);
      expect((n.yearOfStudy, n.semester), (4, 1));
      expect(n.startsOn, DateTime(2027, 8, 1));
      final five = semester(
        label: '2027-S2',
        year: 5,
        semester: 2,
        startsOn: DateTime(2027, 1, 6),
        endsOn: DateTime(2027, 5, 15),
      );
      expect(usualDates.next(five).yearOfStudy, 5);
    });

    test('next works from starts_on: an end after 6 January skips no year', () {
      final late = semester(endsOn: DateTime(2027, 1, 10));
      final n = usualDates.next(late);
      expect(n.startsOn, DateTime(2027, 1, 6));
      expect(n.endsOn, DateTime(2027, 5, 15));
      final lateEven = semester(
        label: '2027-S2',
        semester: 2,
        startsOn: DateTime(2027, 1, 6),
        endsOn: DateTime(2027, 8, 5),
      );
      expect(usualDates.next(lateEven).startsOn, DateTime(2027, 8, 1));
    });

    test('current: the containing window, else the nearer one', () {
      expect(
        usualDates.current(1, DateTime(2026, 9, 1)).start,
        DateTime(2026, 8, 1),
      );
      // 25 December, says even semester: on break until 6 January.
      expect(
        usualDates.current(2, DateTime(2026, 12, 25)).start,
        DateTime(2027, 1, 6),
      );
      // 1 June, says even semester: it ended on 15 May.
      expect(
        usualDates.current(2, DateTime(2027, 6, 1)).start,
        DateTime(2027, 1, 6),
      );
    });

    test('isUsual', () {
      expect(
        usualDates.isUsual(1, DateTime(2026, 8, 1), DateTime(2026, 12, 18)),
        isTrue,
      );
      expect(
        usualDates.isUsual(1, DateTime(2026, 8, 3), DateTime(2026, 12, 18)),
        isFalse,
      );
      expect(
        usualDates.isUsual(2, DateTime(2027, 1, 6), DateTime(2027, 5, 15)),
        isTrue,
      );
    });
  });

  group('StudentSemester', () {
    test('labels sort across 1 January', () {
      expect(labelSortKey('2027-S2') > labelSortKey('2026-S1'), isTrue);
      expect(labelSortKey('2027-S1') > labelSortKey('2027-S2'), isTrue);
    });

    test('break and ended', () {
      final s = semester(
        startsOn: DateTime(2027, 1, 6),
        endsOn: DateTime(2027, 5, 15),
      );
      expect(s.isOnBreak(DateTime(2026, 12, 25)), isTrue);
      expect(s.isOnBreak(DateTime(2027, 1, 6)), isFalse);
      expect(s.hasEnded(DateTime(2027, 5, 15)), isFalse);
      expect(s.hasEnded(DateTime(2027, 5, 16)), isTrue);
      expect(s.name, '3-1');
    });

    test('summary and result parse', () {
      final s = SemesterSummary.fromJson({
        'subjects': [
          {
            'name': 'Operating Systems',
            'credits': 4,
            'focused_minutes': 90,
            'topics_done': 3,
            'exams': [
              {'type': 'compre', 'date': '2026-12-10'},
            ],
          },
        ],
        'total_focused_minutes': 90,
        'tasks_done': 5,
        'cgpa': {
          'current_cgpa': 8.0,
          'credits_completed': 60,
          'target_cgpa': 8.5,
        },
        'result': {
          'cgpa': 8.4,
          'credits_completed': 80,
          'sgpa': null,
          'in_cgpa': true,
        },
      });
      expect(s.subjects.single.exams.single.type, 'compre');
      expect(s.result!.cgpa, 8.4);
      expect(s.result!.creditsCompleted, 80);
      expect(s.result!.sgpa, isNull);
      expect(s.result!.inCgpa, isTrue);
    });

    test('exam type names', () {
      expect(examTypeName('quiz1'), 'Quiz 1');
      expect(examTypeName('compre'), 'Compre');
      expect(examTypeName('other'), 'other');
    });
  });

  test('Add result prefills completed + this semester\'s credits', () {
    final s = semester(
      credits: 20,
      closedAt: DateTime(2027, 1, 2),
      summary: SemesterSummary.fromJson({
        'cgpa': {'current_cgpa': 8.0, 'credits_completed': 60},
      }),
    );
    expect(prefillCreditsCompleted(s), 80);
    final withResult = semester(
      closedAt: DateTime(2027, 1, 2),
      summary: SemesterSummary.fromJson({
        'result': {'cgpa': 8.4, 'credits_completed': 81},
      }),
    );
    expect(prefillCreditsCompleted(withResult), 81);
    expect(prefillCreditsCompleted(semester(closedAt: DateTime(2027))), isNull);
  });

  test(
    'dashboard semester range counts to today after ends_on, across years',
    () {
      final (start, end) = semesterCountRange(
        DateTime(2026, 8, 1),
        DateTime(2026, 12, 18),
        DateTime(2027, 1, 3),
      );
      expect(end, DateTime(2027, 1, 3));
      final a = semesterActivity(
        [
          ActivityDailyRowDto.fromJson({
            'day': '2026-07-31',
            'sessions': 9,
            'counted_focus_seconds': 999,
          }),
          ActivityDailyRowDto.fromJson({
            'day': '2026-08-02',
            'sessions': 2,
            'counted_focus_seconds': 600,
          }),
          ActivityDailyRowDto.fromJson({
            'day': '2027-01-02',
            'sessions': 1,
            'counted_focus_seconds': 300,
          }),
        ],
        start,
        end,
      );
      expect(a.seconds, 900);
      expect(a.monthlySessions, [2, 0, 0, 0, 0, 1]);
    },
  );
}
