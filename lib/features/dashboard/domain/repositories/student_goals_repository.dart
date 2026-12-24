import '../entities/student_goal.dart';

/// The student's weekly goal minimums. Failures are [StudentGoalException]s.
abstract class StudentGoalsRepository {
  /// Oldest first (the order the planner serves them in).
  Future<List<StudentGoal>> getGoals();

  /// Inserts [goal] when it has no id, else updates it.
  Future<void> saveGoal(StudentGoal goal);

  Future<void> deleteGoal(String goalId);
}
