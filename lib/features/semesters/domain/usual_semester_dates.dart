import 'student_semester.dart';

/// A calendar day without a year.
class MonthDay {
  final int month;
  final int day;

  const MonthDay(this.month, this.day);

  static MonthDay? parse(Object? v) {
    if (v is! String) return null;
    final m = RegExp(r'^(\d{1,2})-(\d{1,2})$').firstMatch(v.trim());
    if (m == null) return null;
    final month = int.parse(m.group(1)!), day = int.parse(m.group(2)!);
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    return MonthDay(month, day);
  }

  DateTime inYear(int year) => DateTime(year, month, day);
}

/// A suggested semester: number, year of study and dates.
class SemesterChoice {
  final int yearOfStudy;
  final int semester;
  final DateTime startsOn;
  final DateTime endsOn;

  const SemesterChoice({
    required this.yearOfStudy,
    required this.semester,
    required this.startsOn,
    required this.endsOn,
  });

  String get name => semesterName(yearOfStudy, semester);
}

/// The usual semester dates, read from the one place they are kept: the
/// global `nova_config` row `usual_semester_dates` (odd 1 Aug - 18 Dec, even
/// 6 Jan - 15 May). Only ever used to suggest dates, always shown as "usual";
/// never to decide which semester it is.
class UsualSemesterDates {
  final MonthDay oddStart;
  final MonthDay oddEnd;
  final MonthDay evenStart;
  final MonthDay evenEnd;

  const UsualSemesterDates({
    required this.oddStart,
    required this.oddEnd,
    required this.evenStart,
    required this.evenEnd,
  });

  static const configKey = 'usual_semester_dates';

  /// Null when the value is missing or malformed.
  static UsualSemesterDates? fromConfig(Object? value) {
    if (value is! Map) return null;
    final odd = value['odd'], even = value['even'];
    if (odd is! Map || even is! Map) return null;
    final os = MonthDay.parse(odd['start']), oe = MonthDay.parse(odd['end']);
    final es = MonthDay.parse(even['start']), ee = MonthDay.parse(even['end']);
    if (os == null || oe == null || es == null || ee == null) return null;
    return UsualSemesterDates(
      oddStart: os,
      oddEnd: oe,
      evenStart: es,
      evenEnd: ee,
    );
  }

  /// The usual window of [semester] (1 odd, 2 even) in [year].
  ({DateTime start, DateTime end}) window(int semester, int year) =>
      semester == 1
      ? (start: oddStart.inYear(year), end: oddEnd.inYear(year))
      : (start: evenStart.inYear(year), end: evenEnd.inYear(year));

  /// The first usual window of [semester] that starts after [after].
  ({DateTime start, DateTime end}) firstAfter(int semester, DateTime after) {
    final day = dateOnly(after);
    var w = window(semester, day.year);
    if (!w.start.isAfter(day)) w = window(semester, day.year + 1);
    return w;
  }

  /// The usual window of [semester] for a student who says they are in it on
  /// [today] (onboarding): the one containing [today]; otherwise whichever is
  /// nearer, the last one (it ended days ago) or the next one (on break until
  /// it starts).
  ({DateTime start, DateTime end}) current(int semester, DateTime today) {
    final day = dateOnly(today);
    final windows = [
      for (final y in [day.year - 1, day.year, day.year + 1])
        window(semester, y),
    ];
    for (final w in windows) {
      if (!day.isBefore(w.start) && !day.isAfter(w.end)) return w;
    }
    final past = windows.lastWhere((w) => w.end.isBefore(day));
    final next = windows.firstWhere((w) => w.start.isAfter(day));
    return day.difference(past.end) < next.start.difference(day) ? past : next;
  }

  /// Whether [start]..[end] are exactly the usual dates of [semester].
  bool isUsual(int semester, DateTime start, DateTime end) {
    final w = window(semester, start.year);
    final w2 = window(semester, end.year);
    return (dateOnly(start) == w.start && dateOnly(end) == w.end) ||
        (dateOnly(start) == w2.start && dateOnly(end) == w2.end);
  }

  /// The semester after [open]: 3-1 is followed by 3-2, 3-2 by 4-1 (at
  /// most year 5), on the first usual dates after [open] starts. (Counting
  /// from its end would skip a year when the student moved the end past the
  /// next usual start, such as 3-1 ending on 10 January.)
  SemesterChoice next(StudentSemester open) {
    final semester = open.semester == 1 ? 2 : 1;
    final year = open.semester == 1
        ? open.yearOfStudy
        : (open.yearOfStudy + 1).clamp(1, 5);
    final w = firstAfter(semester, open.startsOn);
    return SemesterChoice(
      yearOfStudy: year,
      semester: semester,
      startsOn: w.start,
      endsOn: w.end,
    );
  }
}
