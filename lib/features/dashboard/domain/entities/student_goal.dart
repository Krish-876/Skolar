/// A weekly goal the student sets, such as "Research, 180 min a week": a
/// `career_units` row with `weekly_minutes` set. career_units is the one goal
/// record that Nova chat, the weekly plan and deadlines share. The weekly
/// planner reserves this time every calendar week (Monday to Sunday) before it
/// plans topics, unless the goal is paused.
///
/// A goal is matched to its planned tasks by name, so renaming one starts
/// this week's count again.
library;

const goalTitleMaxLength = 60;
const goalMinWeeklyMinutes = 15;
const goalMaxWeeklyMinutes = 3000;

class StudentGoal {
  /// Null for a goal not saved yet.
  final String? id;

  /// The career unit's name.
  final String title;
  final int weeklyMinutes;

  /// A paused goal keeps its minutes but the planner reserves no time for it.
  final bool paused;

  const StudentGoal({
    this.id,
    required this.title,
    required this.weeklyMinutes,
    this.paused = false,
  });

  factory StudentGoal.fromRow(Map<String, dynamic> row) => StudentGoal(
    id: row['id'] as String?,
    title: (row['name'] as String? ?? '').trim(),
    weeklyMinutes: (row['weekly_minutes'] as num?)?.toInt() ?? 0,
    paused: row['paused_at'] != null,
  );
}

/// A goal a deadline can belong to: any of the student's career units
/// (Nova's career interests included), with or without weekly time.
class GoalOption {
  final String id;
  final String name;
  final bool confirmed;
  final bool paused;

  const GoalOption({
    required this.id,
    required this.name,
    this.confirmed = true,
    this.paused = false,
  });

  factory GoalOption.fromRow(Map<String, dynamic> row) => GoalOption(
    id: row['id'] as String,
    name: (row['name'] as String? ?? '').trim(),
    confirmed: row['confirmed_at'] != null,
    paused: row['paused_at'] != null,
  );
}

/// The goals the deadline form offers: confirmed, unpaused ones, plus the
/// linked goal [linkedId] when it is paused (or otherwise hidden), so editing
/// a deadline never loses its goal. Sorted by name, ignoring case.
List<GoalOption> deadlineGoalChoices(
  Iterable<GoalOption> options, {
  String? linkedId,
}) =>
    options
        .where((o) => (o.confirmed && !o.paused) || o.id == linkedId)
        .toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

/// What saving a goal did.
enum GoalSaveResult {
  saved,

  /// The name was an existing goal that is paused: its minutes were set but
  /// it stays paused, so no time is planned for it yet.
  savedButPaused,
}

/// Why saving or changing a goal failed.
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
