import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../data/datasources/student_goals_datasource.dart';
import '../../domain/entities/student_goal.dart';
import '../../domain/repositories/student_goals_repository.dart';

/// Overridable in tests.
final studentGoalsRepositoryProvider = Provider<StudentGoalsRepository>(
  (ref) => StudentGoalsSupabaseDataSource(Supabase.instance.client),
);

/// The student's weekly goals, paused ones included, oldest first.
/// Invalidate after a change.
final studentGoalsProvider = FutureProvider.autoDispose<List<StudentGoal>>(
  (ref) => ref.watch(studentGoalsRepositoryProvider).getGoals(),
);

/// Every career unit of the student, for the deadline form's goal picker.
final goalOptionsProvider = FutureProvider.autoDispose<List<GoalOption>>(
  (ref) => ref.watch(studentGoalsRepositoryProvider).getGoalOptions(),
);
