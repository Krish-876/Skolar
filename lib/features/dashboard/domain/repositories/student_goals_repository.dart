import '../entities/student_goal.dart';

/// The student's weekly goals (career units with weekly minutes). Failures
/// are [StudentGoalException]s.
abstract class StudentGoalsRepository {
  /// Confirmed career units with weekly minutes, paused ones included. Oldest
  /// first (the order the planner serves them in).
  Future<List<StudentGoal>> getGoals();

  /// With no id: sets the time on the career unit of that name (ignoring case
  /// and surrounding spaces) if there is one, else adds a confirmed one. A
  /// paused unit stays paused ([GoalSaveResult.savedButPaused]). With an id:
  /// renames it and changes its minutes.
  Future<GoalSaveResult> saveGoal(StudentGoal goal);

  /// Clears the goal's weekly minutes. The career unit itself is never
  /// deleted: Nova's facts hang off it.
  Future<void> removeGoal(String goalId);

  Future<void> pauseGoal(String goalId);

  /// First pauses the student's other active units of the same name that
  /// have no weekly minutes (never deleting or merging them), then resumes.
  /// Safe to try again after a failure.
  Future<void> resumeGoal(String goalId);

  /// Every career unit of the student, for the deadline form's goal picker.
  Future<List<GoalOption>> getGoalOptions();
}
