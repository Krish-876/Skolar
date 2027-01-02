/// One row of `student_semesters`: the student's own record of a semester.
///
/// The open semester (`closedAt == null`, at most one) is the only source of
/// "current semester" in the app. Nothing works the semester out from the
/// date; dates are only guessed to suggest them (see `UsualSemesterDates`).
library;

DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

DateTime _day(Object? v) => dateOnly(DateTime.parse(v as String));

int? _int(Object? v) => v is num ? v.toInt() : null;

double? _double(Object? v) => v is num
    ? v.toDouble()
    : v is String
    ? double.tryParse(v)
    : null;

List<Map<String, dynamic>> _maps(Object? v) => [
  if (v is List)
    for (final e in v)
      if (e is Map) Map<String, dynamic>.from(e),
];

/// "3-1": year of study and semester, as students say it.
String semesterName(int yearOfStudy, int semester) => '$yearOfStudy-$semester';

/// "Quiz 1", "Midsem", "Quiz 2", "Compre" for the stored exam types
/// (`user_subject_exams.exam_type`); anything else as it is.
String examTypeName(String type) => switch (type) {
  'quiz1' => 'Quiz 1',
  'midsem' => 'Midsem',
  'quiz2' => 'Quiz 2',
  'compre' => 'Compre',
  _ => type,
};

class StudentSemester {
  final String id;

  /// "2026-S1" (odd, June to December) or "2027-S2" (even, January to May);
  /// the value of `user_subjects.semester`.
  final String label;
  final int yearOfStudy;
  final int semester;
  final DateTime startsOn;
  final DateTime endsOn;
  final int? credits;
  final DateTime? closedAt;
  final SemesterSummary? summary;

  const StudentSemester({
    required this.id,
    required this.label,
    required this.yearOfStudy,
    required this.semester,
    required this.startsOn,
    required this.endsOn,
    this.credits,
    this.closedAt,
    this.summary,
  });

  factory StudentSemester.fromRow(Map<String, dynamic> row) => StudentSemester(
    id: row['id'] as String,
    label: row['label'] as String,
    yearOfStudy: _int(row['year_of_study'])!,
    semester: _int(row['semester'])!,
    startsOn: _day(row['starts_on']),
    endsOn: _day(row['ends_on']),
    credits: _int(row['credits']),
    closedAt: row['closed_at'] == null
        ? null
        : DateTime.parse(row['closed_at'] as String),
    summary: row['summary'] is Map
        ? SemesterSummary.fromJson(
            Map<String, dynamic>.from(row['summary'] as Map),
          )
        : null,
  );

  bool get isOpen => closedAt == null;

  /// "3-1".
  String get name => semesterName(yearOfStudy, semester);

  /// Before [startsOn]: no college subjects are planned.
  bool isOnBreak(DateTime today) => dateOnly(today).isBefore(startsOn);

  /// After [endsOn] and still open: time to ask whether it has ended.
  bool hasEnded(DateTime today) => dateOnly(today).isAfter(endsOn);

  /// Chronological order of labels: S2 of a year (Jan-May) before its S1.
  int get sortKey => labelSortKey(label);
}

int labelSortKey(String label) {
  final m = RegExp(r'^(\d{4})-S([12])$').firstMatch(label);
  if (m == null) return -1;
  return int.parse(m.group(1)!) * 2 + (m.group(2) == '1' ? 1 : 0);
}

class SummarySubject {
  final String name;
  final String? shortName;
  final int? credits;
  final List<({String type, DateTime date})> exams;
  final int focusedMinutes;
  final int topicsDone;

  const SummarySubject({
    required this.name,
    this.shortName,
    this.credits,
    this.exams = const [],
    this.focusedMinutes = 0,
    this.topicsDone = 0,
  });

  factory SummarySubject.fromJson(Map<String, dynamic> j) => SummarySubject(
    name: (j['name'] as String?) ?? 'Subject',
    shortName: j['short_name'] as String?,
    credits: _int(j['credits']),
    exams: [
      for (final e in _maps(j['exams']))
        if (e['type'] is String && e['date'] is String)
          (type: e['type'] as String, date: _day(e['date'])),
    ],
    focusedMinutes: _int(j['focused_minutes']) ?? 0,
    topicsDone: _int(j['topics_done']) ?? 0,
  );
}

class SummaryGoal {
  final String title;
  final int weeklyMinutes;
  final int focusedMinutes;

  const SummaryGoal(this.title, this.weeklyMinutes, this.focusedMinutes);
}

class SummaryDeadline {
  final String title;
  final DateTime dueDate;

  const SummaryDeadline(this.title, this.dueDate);
}

/// The CGPA saved when the semester was closed.
class SummaryCgpa {
  final double? currentCgpa;
  final int creditsCompleted;
  final double? targetCgpa;

  const SummaryCgpa(this.currentCgpa, this.creditsCompleted, this.targetCgpa);
}

/// The result the student added for a closed semester, as their grade sheet
/// shows it. Nothing is calculated from the SGPA.
class SemesterResult {
  final double cgpa;
  final int creditsCompleted;
  final double? sgpa;

  /// Whether it replaced the CGPA target data (only the latest closed
  /// semester's does, and only when a target is set).
  final bool inCgpa;

  const SemesterResult({
    required this.cgpa,
    required this.creditsCompleted,
    this.sgpa,
    this.inCgpa = false,
  });
}

/// What `close_semester` saved about a semester.
class SemesterSummary {
  final DateTime? countedFrom;
  final DateTime? countedTo;
  final List<SummarySubject> subjects;
  final int totalFocusedMinutes;
  final int tasksDone;
  final List<SummaryGoal> goals;
  final List<SummaryDeadline> deadlinesDone;
  final List<SummaryDeadline> deadlinesMissed;
  final SummaryCgpa? cgpa;
  final SemesterResult? result;

  const SemesterSummary({
    this.countedFrom,
    this.countedTo,
    this.subjects = const [],
    this.totalFocusedMinutes = 0,
    this.tasksDone = 0,
    this.goals = const [],
    this.deadlinesDone = const [],
    this.deadlinesMissed = const [],
    this.cgpa,
    this.result,
  });

  factory SemesterSummary.fromJson(Map<String, dynamic> j) {
    final deadlines = j['deadlines'] is Map
        ? Map<String, dynamic>.from(j['deadlines'] as Map)
        : const <String, dynamic>{};
    List<SummaryDeadline> gates(Object? v) => [
      for (final g in _maps(v))
        if (g['title'] is String && g['due_date'] is String)
          SummaryDeadline(g['title'] as String, _day(g['due_date'])),
    ];
    final cgpa = j['cgpa'] is Map
        ? Map<String, dynamic>.from(j['cgpa'] as Map)
        : null;
    final result = j['result'] is Map
        ? Map<String, dynamic>.from(j['result'] as Map)
        : null;
    return SemesterSummary(
      countedFrom: j['counted_from'] is String ? _day(j['counted_from']) : null,
      countedTo: j['counted_to'] is String ? _day(j['counted_to']) : null,
      subjects: [
        for (final s in _maps(j['subjects'])) SummarySubject.fromJson(s),
      ],
      totalFocusedMinutes: _int(j['total_focused_minutes']) ?? 0,
      tasksDone: _int(j['tasks_done']) ?? 0,
      goals: [
        for (final g in _maps(j['goals']))
          if (g['title'] is String)
            SummaryGoal(
              g['title'] as String,
              _int(g['weekly_minutes']) ?? 0,
              _int(g['focused_minutes']) ?? 0,
            ),
      ],
      deadlinesDone: gates(deadlines['done']),
      deadlinesMissed: gates(deadlines['missed']),
      cgpa: cgpa == null
          ? null
          : SummaryCgpa(
              _double(cgpa['current_cgpa']),
              _int(cgpa['credits_completed']) ?? 0,
              _double(cgpa['target_cgpa']),
            ),
      result: result == null || _double(result['cgpa']) == null
          ? null
          : SemesterResult(
              cgpa: _double(result['cgpa'])!,
              creditsCompleted: _int(result['credits_completed']) ?? 0,
              sgpa: _double(result['sgpa']),
              inCgpa: result['in_cgpa'] == true,
            ),
    );
  }

  /// Credits of the subjects listed, when every one is known.
  int? get subjectCredits {
    if (subjects.isEmpty) return null;
    var total = 0;
    for (final s in subjects) {
      if (s.credits == null) return null;
      total += s.credits!;
    }
    return total;
  }
}

/// A subject an exam is still ahead for.
class ExamAhead {
  final String subject;
  final String examType;
  final DateTime date;

  /// The `user_subject_exams` row, for holiday mode's exam choices.
  final String? id;

  const ExamAhead(this.subject, this.examType, this.date, {this.id});
}

/// A catalog subject offered for a semester, for the checklist.
class CatalogSubject {
  final String id;
  final String name;
  final String? shortName;
  final int? credits;

  const CatalogSubject({
    required this.id,
    required this.name,
    this.shortName,
    this.credits,
  });
}
