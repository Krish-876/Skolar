import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/features/profile/data/datasources/cgpa_target_datasource.dart';
import 'package:Skolar/features/profile/domain/cgpa_target.dart';
import 'package:Skolar/features/semesters/domain/student_semester.dart';

import '../semesters/fake_semester_repository.dart' show semester;
import 'cgpa_fakes.dart';

CgpaOutlook _outlook(
  double? current,
  int completed,
  double target, {
  int? semester = 20,
}) => cgpaOutlook(
  StudentCgpa(
    currentCgpa: current,
    creditsCompleted: completed,
    targetCgpa: target,
  ),
  semesterCredits: semester,
);

int _required(CgpaOutlook o) => (o as CgpaRequired).requiredHundredths;

void main() {
  group('semesterAwaitingResult', () {
    StudentSemester closed({
      Map<String, dynamic>? cgpa = const {
        'current_cgpa': 8.6,
        'credits_completed': 80,
        'target_cgpa': 8.75,
      },
      Map<String, dynamic>? result,
    }) => semester(
      closedAt: DateTime(2027, 1, 2),
      summary: SemesterSummary.fromJson({'cgpa': cgpa, 'result': result}),
    );
    const asClosed = StudentCgpa(
      currentCgpa: 8.6,
      creditsCompleted: 80,
      targetCgpa: 9,
    );

    test('no result, values as at closing: wait for the result', () {
      final s = closed();
      expect(semesterAwaitingResult(asClosed, s), same(s));
    });

    test('the student changed the CGPA or the credits: use theirs', () {
      const newCgpa = StudentCgpa(
        currentCgpa: 8.7,
        creditsCompleted: 80,
        targetCgpa: 9,
      );
      const newCredits = StudentCgpa(
        currentCgpa: 8.6,
        creditsCompleted: 100,
        targetCgpa: 9,
      );
      expect(semesterAwaitingResult(newCgpa, closed()), isNull);
      expect(semesterAwaitingResult(newCredits, closed()), isNull);
    });

    test('a changed target alone still waits', () {
      const t = StudentCgpa(
        currentCgpa: 8.6,
        creditsCompleted: 80,
        targetCgpa: 8.2,
      );
      expect(semesterAwaitingResult(t, closed()), isNotNull);
    });

    test('a result is in: nothing to wait for', () {
      final s = closed(
        result: {'cgpa': 8.7, 'credits_completed': 100, 'in_cgpa': true},
      );
      expect(semesterAwaitingResult(asClosed, s), isNull);
    });

    test('no CGPA in the summary, or no closed semester: as before', () {
      expect(semesterAwaitingResult(asClosed, closed(cgpa: null)), isNull);
      expect(semesterAwaitingResult(asClosed, null), isNull);
      expect(semesterAwaitingResult(asClosed, semester()), isNull); // open
    });

    test('first semester: no CGPA then or now, 0 credits, still waits', () {
      const first = StudentCgpa(
        currentCgpa: null,
        creditsCompleted: 0,
        targetCgpa: 9,
      );
      final s = closed(
        cgpa: {'current_cgpa': null, 'credits_completed': 0, 'target_cgpa': 9},
      );
      expect(semesterAwaitingResult(first, s), isNotNull);
      const later = StudentCgpa(
        currentCgpa: 9.1,
        creditsCompleted: 20,
        targetCgpa: 9,
      );
      expect(semesterAwaitingResult(later, s), isNull);
    });

    test('compares in hundredths', () {
      const close = StudentCgpa(
        currentCgpa: 8.600000001,
        creditsCompleted: 80,
        targetCgpa: 9,
      );
      expect(semesterAwaitingResult(close, closed()), isNotNull);
    });
  });

  group('cgpaOutlook (current 8.6, completed 80, semester 20)', () {
    test('target 8.75 needs 9.35', () {
      expect(_required(_outlook(8.6, 80, 8.75)), 935);
    });

    test('target 9.0 is out of reach; best 8.88', () {
      final o = _outlook(8.6, 80, 9.0);
      expect(o, isA<CgpaOutOfReach>());
      expect((o as CgpaOutOfReach).bestHundredths, 888);
    });

    test('required exactly 10 is still in reach', () {
      // (8.88 * 100 - 8.6 * 80) / 20 = 10
      expect(_required(_outlook(8.6, 80, 8.88)), 1000);
      expect(_outlook(8.6, 80, 8.89), isA<CgpaOutOfReach>());
    });

    test('required <= 0 is safe', () {
      // 8.6 * 80 / 100 = 6.88: a 0 SGPA keeps 6.88.
      expect(_outlook(8.6, 80, 6.88), isA<CgpaSafe>());
      expect(_outlook(8.6, 80, 5.0), isA<CgpaSafe>());
      expect(_required(_outlook(8.6, 80, 6.89)), 5);
    });
  });

  group('cgpaOutlook rounding', () {
    test('completed 0: required equals the target', () {
      expect(_required(_outlook(null, 0, 8.75)), 875);
      expect(_required(_outlook(9.9, 0, 7.31)), 731, reason: 'current ignored');
    });

    test('rounds up without floating-point error adding 0.01', () {
      // In doubles (5.9 * 38 - 5 * 20) / 18 = 6.900000000000001.
      expect(_required(_outlook(5.0, 20, 5.9, semester: 18)), 690);
      expect(_required(_outlook(5.0, 20, 6.65)), 830);
    });

    test('rounds a true fraction up', () {
      // (9 * 23 - 8 * 20) / 3 = 15.67 -> out of reach; use 8.1 instead:
      // (810 * 23 - 800 * 20) / 3 = 876.67 hundredths -> 8.77
      expect(_required(_outlook(8.0, 20, 8.1, semester: 3)), 877);
    });

    test('best rounds down', () {
      // (800 * 20 + 1000 * 3) / 23 = 826.08 -> 8.26
      final o = _outlook(8.0, 20, 9.5, semester: 3) as CgpaOutOfReach;
      expect(o.bestHundredths, 826);
    });
  });

  group('cgpaOutlook semester credits', () {
    test('missing or zero asks for them', () {
      expect(
        _outlook(8.6, 80, 8.75, semester: null),
        isA<CgpaNeedsSemesterCredits>(),
      );
      expect(
        _outlook(8.6, 80, 8.75, semester: 0),
        isA<CgpaNeedsSemesterCredits>(),
      );
    });
  });

  test('formatHundredths', () {
    expect(formatHundredths(935), '9.35');
    expect(formatHundredths(1000), '10.00');
    expect(formatHundredths(5), '0.05');
    expect(formatHundredths(690), '6.90');
  });

  group('StudentCgpa rows', () {
    test('reads numbers and strings', () {
      final a = StudentCgpa.fromRow({
        'current_cgpa': 8.6,
        'credits_completed': 80,
        'target_cgpa': '8.75',
      });
      expect(a.currentCgpa, 8.6);
      expect(a.creditsCompleted, 80);
      expect(a.targetCgpa, 8.75);
    });

    test('no current CGPA is saved with no completed credits', () {
      const c = StudentCgpa(currentCgpa: 9, creditsCompleted: 0, targetCgpa: 8);
      expect(c.toRow(), {
        'current_cgpa': null,
        'credits_completed': 0,
        'target_cgpa': 8.0,
      });
    });
  });

  group('validateCgpaEntries', () {
    CgpaValidation v(
      CgpaEntries e, {
      bool firstSemester = false,
      bool requireSemester = true,
    }) => validateCgpaEntries(
      e,
      firstSemester: firstSemester,
      requireSemesterCredits: requireSemester,
    );

    test('complete entries', () {
      final r = v(
        const CgpaEntries(
          current: ' 8.6 ',
          completed: '80',
          semesterCredits: '20',
          target: '8.75',
        ),
      );
      expect(r.isValid, isTrue);
      expect(r.cgpa!.currentCgpa, 8.6);
      expect(r.cgpa!.creditsCompleted, 80);
      expect(r.cgpa!.targetCgpa, 8.75);
      expect(r.semesterCredits, 20);
    });

    test('ranges and formats', () {
      final r = v(
        const CgpaEntries(
          current: '10.01',
          completed: '401',
          semesterCredits: '0',
          target: '8.755',
        ),
      );
      expect(r.isValid, isFalse);
      expect(r.errors.keys, containsAll(CgpaField.values));
      expect(
        v(
          const CgpaEntries(
            current: '1.2.3',
            completed: '80',
            semesterCredits: '20',
            target: '9',
          ),
        ).errors.keys,
        [CgpaField.current],
      );
      expect(
        v(
          const CgpaEntries(
            current: '10',
            completed: '400',
            semesterCredits: '100',
            target: '0',
          ),
        ).isValid,
        isTrue,
      );
    });

    test('current CGPA is needed only with completed credits', () {
      expect(
        v(
          const CgpaEntries(
            completed: '80',
            semesterCredits: '20',
            target: '9',
          ),
        ).errors.keys,
        [CgpaField.current],
      );
      final r = v(
        const CgpaEntries(completed: '0', semesterCredits: '20', target: '9'),
      );
      expect(r.isValid, isTrue);
      expect(r.cgpa!.currentCgpa, isNull);
    });

    test('first semester: completed 0, current ignored', () {
      final r = v(
        const CgpaEntries(
          current: 'x',
          completed: 'y',
          semesterCredits: '22',
          target: '9',
        ),
        firstSemester: true,
      );
      expect(r.isValid, isTrue);
      expect(r.cgpa!.creditsCompleted, 0);
      expect(r.cgpa!.currentCgpa, isNull);
    });

    test('semester credits optional when not required', () {
      final r = v(
        const CgpaEntries(completed: '0', target: '9'),
        requireSemester: false,
      );
      expect(r.isValid, isTrue);
      expect(r.semesterCredits, isNull);
      expect(v(const CgpaEntries(completed: '0', target: '9')).errors.keys, [
        CgpaField.semesterCredits,
      ]);
    });

    test('isBlank counts only visible fields', () {
      const hidden = CgpaEntries(current: '8', completed: '80');
      expect(hidden.isBlank(firstSemester: true), isTrue);
      expect(hidden.isBlank(firstSemester: false), isFalse);
      expect(
        const CgpaEntries(target: ' ').isBlank(firstSemester: false),
        isTrue,
      );
    });
  });

  group('saveCgpaTarget', () {
    test('saves the row, then semester credits when given', () async {
      final repo = FakeCgpaRepository();
      final ok = validateCgpaEntries(
        const CgpaEntries(
          current: '8.6',
          completed: '80',
          semesterCredits: '20',
          target: '8.75',
        ),
        firstSemester: false,
        requireSemesterCredits: true,
      );
      await saveCgpaTarget(repo, ok);
      expect(repo.target!.targetCgpa, 8.75);
      expect(repo.semesterCredits, 20);
      expect(repo.calls, ['saveTarget', 'setSemesterCredits']);
    });

    test('leaves semester credits alone when empty', () async {
      final repo = FakeCgpaRepository(semesterCredits: 18);
      final ok = validateCgpaEntries(
        const CgpaEntries(completed: '0', target: '9'),
        firstSemester: false,
        requireSemesterCredits: false,
      );
      await saveCgpaTarget(repo, ok);
      expect(repo.semesterCredits, 18);
      expect(repo.calls, ['saveTarget']);
    });

    test('refuses invalid entries', () async {
      final repo = FakeCgpaRepository();
      final bad = validateCgpaEntries(
        const CgpaEntries(),
        firstSemester: false,
        requireSemesterCredits: true,
      );
      expect(() => saveCgpaTarget(repo, bad), throwsArgumentError);
      expect(repo.calls, isEmpty);
    });
  });
}
