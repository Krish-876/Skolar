/// A holiday from `student_holidays` (see the 20270104090000 migration).
///
/// It covers [startedOn] up to the day before [endedOn]; while it is on,
/// [endedOn] is null. The day it is turned off is a normal day again.
class Holiday {
  final String id;
  final DateTime startedOn;
  final DateTime? endedOn;

  /// True: "Keep prepping", only placement prep is planned. False: nothing.
  final bool keepPrep;

  /// The minutes a week chosen for prep; set exactly when [keepPrep] is true.
  final int? prepMinutesPerWeek;

  /// Exam id -> "Still prepare for this exam".
  final Map<String, bool> exams;

  const Holiday({
    required this.id,
    required this.startedOn,
    this.endedOn,
    required this.keepPrep,
    this.prepMinutesPerWeek,
    this.exams = const {},
  });

  bool get isOn => endedOn == null;

  /// Whether [day] (a local date) is a holiday day.
  bool covers(DateTime day) {
    final d = DateTime(day.year, day.month, day.day);
    if (d.isBefore(startedOn)) return false;
    final end = endedOn;
    return end == null || d.isBefore(end);
  }

  /// A `student_holidays` row, with its `student_holiday_exams`, or the
  /// `holiday` object `start_holiday` returns (exams under `exams`).
  factory Holiday.fromRow(Map<String, dynamic> row) {
    final exams = <String, bool>{};
    final list = row['exams'] ?? row['student_holiday_exams'];
    if (list is List) {
      for (final e in list) {
        if (e is Map && e['exam_id'] is String && e['keep_prep'] is bool) {
          exams[e['exam_id'] as String] = e['keep_prep'] as bool;
        }
      }
    }
    final ended = row['ended_on'] as String?;
    return Holiday(
      id: row['id'] as String,
      startedOn: DateTime.parse(row['started_on'] as String),
      endedOn: ended == null ? null : DateTime.parse(ended),
      keepPrep: row['keep_prep'] as bool,
      prepMinutesPerWeek: (row['prep_minutes_per_week'] as num?)?.toInt(),
      exams: exams,
    );
  }
}

/// What the student chose in the holiday sheet.
class HolidayChoice {
  final bool keepPrep;

  /// Whole hours a week, [minPrepHours]..[maxPrepHours]; only with [keepPrep].
  final int? prepHoursPerWeek;

  /// Exam id -> "Still prepare for this exam".
  final Map<String, bool> exams;

  static const minPrepHours = 1;
  static const maxPrepHours = 70;

  const HolidayChoice({
    required this.keepPrep,
    this.prepHoursPerWeek,
    this.exams = const {},
  }) : assert(!keepPrep || prepHoursPerWeek != null);

  int? get prepMinutesPerWeek =>
      keepPrep ? prepHoursPerWeek! * Duration.minutesPerHour : null;
}

/// Whether [day] is a holiday day of any of [holidays].
bool onHoliday(Iterable<Holiday> holidays, DateTime day) =>
    holidays.any((h) => h.covers(day));
