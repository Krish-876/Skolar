import 'package:Skolar/features/semesters/data/semester_repository.dart';
import 'package:Skolar/features/semesters/domain/student_semester.dart';
import 'package:Skolar/features/semesters/domain/usual_semester_dates.dart';

const usualDates = UsualSemesterDates(
  oddStart: MonthDay(8, 1),
  oddEnd: MonthDay(12, 18),
  evenStart: MonthDay(1, 6),
  evenEnd: MonthDay(5, 15),
);

StudentSemester semester({
  String id = 'sem-open',
  String label = '2026-S1',
  int year = 3,
  int semester = 1,
  DateTime? startsOn,
  DateTime? endsOn,
  int? credits,
  DateTime? closedAt,
  SemesterSummary? summary,
}) => StudentSemester(
  id: id,
  label: label,
  yearOfStudy: year,
  semester: semester,
  startsOn: startsOn ?? DateTime(2026, 8, 1),
  endsOn: endsOn ?? DateTime(2026, 12, 18),
  credits: credits,
  closedAt: closedAt,
  summary: summary,
);

/// In-memory [SemesterRepository] that records the calls the app makes.
class FakeSemesterRepository implements SemesterRepository {
  List<StudentSemester> semesters;
  List<CatalogSubject> catalog;
  List<ExamAhead> exams;
  SemesterException? reopenError;
  final calls = <String>[];
  ({String id, double cgpa, int credits, double? sgpa})? lastResult;
  ({SemesterChoice next, List<String> subjectIds})? lastClose;
  List<String>? lastAdded;

  FakeSemesterRepository({
    List<StudentSemester>? semesters,
    this.catalog = const [],
    this.exams = const [],
    this.reopenError,
  }) : semesters = semesters ?? [semester()];

  @override
  Future<List<StudentSemester>> getSemesters() async => [...semesters];

  @override
  Future<UsualSemesterDates?> getUsualDates() async => usualDates;

  @override
  Future<List<CatalogSubject>> getCatalog({
    required int yearOfStudy,
    required int semester,
  }) async => catalog;

  @override
  Future<int> countSubjects(String label) async => 0;

  @override
  Future<List<ExamAhead>> examsAhead(String label, DateTime today) async =>
      exams;

  @override
  Future<void> addSubjects(String label, List<String> subjectIds) async {
    calls.add('addSubjects');
    lastAdded = subjectIds;
  }

  @override
  Future<StudentSemester> openFirstSemester(
    SemesterChoice choice, {
    int? credits,
  }) async {
    calls.add('openFirstSemester');
    final s = semester(
      year: choice.yearOfStudy,
      semester: choice.semester,
      startsOn: choice.startsOn,
      endsOn: choice.endsOn,
      credits: credits,
    );
    semesters = [s];
    return s;
  }

  @override
  Future<CloseSemesterResult> closeSemester(
    SemesterChoice next, {
    List<String> subjectIds = const [],
  }) async {
    calls.add('closeSemester');
    lastClose = (next: next, subjectIds: subjectIds);
    final open = semester(
      id: 'sem-next',
      label: '2027-S2',
      year: next.yearOfStudy,
      semester: next.semester,
      startsOn: next.startsOn,
      endsOn: next.endsOn,
    );
    semesters = [
      open,
      for (final s in semesters)
        s.isOpen
            ? semester(
                id: s.id,
                label: s.label,
                year: s.yearOfStudy,
                semester: s.semester,
                startsOn: s.startsOn,
                endsOn: s.endsOn,
                closedAt: DateTime(2027, 1, 2),
                summary: const SemesterSummary(),
              )
            : s,
    ];
    return CloseSemesterResult(closed: true, open: open, tasksDropped: 0);
  }

  @override
  Future<StudentSemester> reopenLastSemester() async {
    calls.add('reopenLastSemester');
    if (reopenError != null) throw reopenError!;
    throw UnimplementedError();
  }

  @override
  Future<StudentSemester> updateDates(
    DateTime startsOn,
    DateTime endsOn,
  ) async {
    calls.add('updateDates');
    throw UnimplementedError();
  }

  @override
  Future<StudentSemester> setCredits(int? credits) async {
    calls.add('setCredits');
    throw UnimplementedError();
  }

  @override
  Future<bool> addResult(
    String semesterId, {
    required double cgpa,
    required int creditsCompleted,
    double? sgpa,
  }) async {
    calls.add('addResult');
    lastResult = (
      id: semesterId,
      cgpa: cgpa,
      credits: creditsCompleted,
      sgpa: sgpa,
    );
    return true;
  }
}
