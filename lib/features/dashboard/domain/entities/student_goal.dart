/// A weekly goal minimum the student sets (a `student_goals` row), such as
/// "Research, 180 min a week". The weekly planner reserves this time every
/// calendar week (Monday to Sunday) before it plans topics.
///
/// A goal is matched to its planned tasks by title, so renaming one starts
/// this week's count again.
library;

const goalTitleMaxLength = 60;
const goalMinWeeklyMinutes = 15;
const goalMaxWeeklyMinutes = 3000;

class StudentGoal {
  /// Null for a goal not saved yet.
  final String? id;
  final String title;
  final int weeklyMinutes;

  const StudentGoal({
    this.id,
    required this.title,
    required this.weeklyMinutes,
  });

  factory StudentGoal.fromRow(Map<String, dynamic> row) => StudentGoal(
    id: row['id'] as String?,
    title: (row['title'] as String? ?? '').trim(),
    weeklyMinutes: (row['weekly_minutes'] as num?)?.toInt() ?? 0,
  );

  /// The columns the student edits.
  Map<String, dynamic> toRow() => {
    'title': title.trim(),
    'weekly_minutes': weeklyMinutes,
  };
}

/// Why saving or deleting a goal failed.
enum StudentGoalErrorKind {
  /// Another goal already has this name (names ignore case).
  duplicateTitle,
  signedOut,
  other,
}

class StudentGoalException implements Exception {
  final StudentGoalErrorKind kind;
  final String? detail;
  const StudentGoalException(this.kind, [this.detail]);

  @override
  String toString() =>
      'StudentGoalException($kind${detail == null ? '' : ': $detail'})';
}
