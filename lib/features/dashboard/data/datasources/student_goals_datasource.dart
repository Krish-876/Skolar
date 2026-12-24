import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/entities/student_goal.dart';
import '../../domain/repositories/student_goals_repository.dart';

const _table = 'student_goals';

/// `student_goals` through Supabase. RLS limits every call to the student's
/// own rows; the user_id filters say so again.
class StudentGoalsSupabaseDataSource implements StudentGoalsRepository {
  final SupabaseClient _client;
  final String? Function()? _currentUserId;

  StudentGoalsSupabaseDataSource(
    this._client, {
    String? Function()? currentUserId,
  }) : _currentUserId = currentUserId;

  String get _userId {
    final id = _currentUserId != null
        ? _currentUserId()
        : _client.auth.currentUser?.id;
    if (id == null) {
      throw const StudentGoalException(StudentGoalErrorKind.signedOut);
    }
    return id;
  }

  @override
  Future<List<StudentGoal>> getGoals() => _guard(() async {
    final rows = await _client
        .from(_table)
        .select('id, title, weekly_minutes')
        .eq('user_id', _userId)
        .order('created_at', ascending: true)
        .order('id', ascending: true);
    return [for (final row in rows) StudentGoal.fromRow(row)];
  });

  @override
  Future<void> saveGoal(StudentGoal goal) => _guard(() async {
    final userId = _userId;
    final id = goal.id;
    if (id == null) {
      await _client.from(_table).insert({'user_id': userId, ...goal.toRow()});
    } else {
      await _client
          .from(_table)
          .update(goal.toRow())
          .eq('id', id)
          .eq('user_id', userId);
    }
  });

  @override
  Future<void> deleteGoal(String goalId) => _guard(() async {
    await _client.from(_table).delete().eq('id', goalId).eq('user_id', _userId);
  });

  static Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on StudentGoalException {
      rethrow;
    } on PostgrestException catch (e) {
      throw StudentGoalException(
        e.code == '23505'
            ? StudentGoalErrorKind.duplicateTitle
            : StudentGoalErrorKind.other,
        e.message,
      );
    } catch (e) {
      throw StudentGoalException(StudentGoalErrorKind.other, e.toString());
    }
  }
}
