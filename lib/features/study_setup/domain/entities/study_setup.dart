import 'package:Skolar/shared/models/exam_type.dart';

/// Study minutes per weekday, keyed 1 (Monday) to 7 (Sunday) like
/// [DateTime.weekday].
typedef WeekMinutes = Map<int, int>;

const minutesStep = 15;
const maxDayMinutes = 720;

/// The `nova_config` value stored under `capacity_hour_mapping`.
Map<String, dynamic> capacityValue(WeekMinutes minutes) => {
  'hours': null,
  'minutes_by_weekday': {
    for (var day = 1; day <= 7; day++) '$day': minutes[day] ?? 0,
  },
};

/// Null when [value] holds no weekday minutes (e.g. `{"hours": null}`).
WeekMinutes? parseCapacityValue(Object? value) {
  final days = value is Map ? value['minutes_by_weekday'] : null;
  if (days is! Map || days.isEmpty) return null;
  return {
    for (var day = 1; day <= 7; day++)
      day: ((days['$day'] as num?)?.toInt() ?? 0).clamp(0, maxDayMinutes),
  };
}

/// A starting guess from the Light/Normal/Packed choice: the weekly hours
/// split evenly over seven days, each rounded to [minutesStep].
WeekMinutes prefillMinutes(String? studyCapacity) {
  final weeklyHours = switch (studyCapacity) {
    'Light' => 7.5,
    'Packed' => 30.0,
    _ => 20.0,
  };
  final perDay = (weeklyHours * 60 / 7 / minutesStep).round() * minutesStep;
  return {for (var day = 1; day <= 7; day++) day: perDay};
}

String formatMinutes(int minutes) {
  final h = minutes ~/ 60;
  final m = minutes % 60;
  if (h == 0) return '${m}m';
  return m == 0 ? '${h}h' : '${h}h ${m}m';
}

/// The exams a student can date, in the order they are expected to happen.
const examSlots = [
  ExamType.quiz1,
  ExamType.midsem,
  ExamType.quiz2,
  ExamType.compre,
];

String examLabel(ExamType type) =>
    type == ExamType.quiz1 ? 'Quiz 1' : type.displayLabel;

/// `yyyy-MM-dd` from the calendar fields only: no timezone conversion.
String plainDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

int daysUntil(DateTime date, DateTime today) => DateTime.utc(
  date.year,
  date.month,
  date.day,
).difference(DateTime.utc(today.year, today.month, today.day)).inDays;

/// The soonest exam on or after [today], or null.
({ExamType type, DateTime date, int days})? nextExam(
  Map<ExamType, DateTime> dates,
  DateTime today,
) {
  ({ExamType type, DateTime date, int days})? next;
  for (final type in examSlots) {
    final date = dates[type];
    if (date == null) continue;
    final days = daysUntil(date, today);
    if (days >= 0 && (next == null || days < next.days)) {
      next = (type: type, date: date, days: days);
    }
  }
  return next;
}

/// A warning when a later exam is dated before an earlier one, else null.
String? examOrderWarning(Map<ExamType, DateTime> dates) {
  final set = examSlots.where(dates.containsKey).toList();
  for (var i = 1; i < set.length; i++) {
    if (daysUntil(dates[set[i]]!, dates[set[i - 1]]!) < 0) {
      return '${examLabel(set[i])} is dated before ${examLabel(set[i - 1])}. Check the dates.';
    }
  }
  return null;
}
