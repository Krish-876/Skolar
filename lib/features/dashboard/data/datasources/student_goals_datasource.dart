import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/entities/student_goal.dart';
import '../../domain/repositories/student_goals_repository.dart';

const _table = 'career_units';
const _goalColumns =
    'id, name, weekly_minutes, confirmed_at, paused_at, created_at';

/// The career unit a new goal named [title] should go on, from the student's
/// [rows]: the same name ignoring case and surrounding spaces. An existing
/// weekly goal first (there is at most one), then an unpaused unit, then the
/// newest. Null when no unit has that name.
Map<String, dynamic>? pickGoalMatch(
  Iterable<Map<String, dynamic>> rows,
  String title,
) {
  final key = title.trim().toLowerCase();
  final matches = [
    for (final r in rows)
      if ((r['name'] as String? ?? '').trim().toLowerCase() == key) r,
  ];
  if (matches.isEmpty) return null;
  int rank(Map<String, dynamic> r) =>
      (r['weekly_minutes'] != null ? 0 : 2) + (r['paused_at'] == null ? 0 : 1);
  matches.sort((a, b) {
    final byRank = rank(a).compareTo(rank(b));
    if (byRank != 0) return byRank;
    final byAge = '${b['created_at'] ?? ''}'.compareTo(
      '${a['created_at'] ?? ''}',
    );
    if (byAge != 0) return byAge;
    return '${b['id']}'.compareTo('${a['id']}');
  });
  return matches.first;
}

/// The units to pause before the weekly goal [goalId] is resumed: the
/// student's other active units with the same name (trimmed, ignoring case)
/// and no weekly minutes, such as one onboarding added while the goal was
/// paused. Resuming beside one of them would break
/// career_units_user_active_name_uidx (one unpaused unit per exact name).
List<String> unitsToPauseBeforeResume(
  Iterable<Map<String, dynamic>> rows,
  String goalId,
) {
  String key(Object? name) => '${name ?? ''}'.trim().toLowerCase();
  Map<String, dynamic>? goal;
  for (final r in rows) {
    if (r['id'] == goalId) goal = r;
  }
  if (goal == null) return const [];
  final name = key(goal['name']);
  return [
    for (final r in rows)
      if (r['id'] != goalId &&
          r['paused_at'] == null &&
          r['weekly_minutes'] == null &&
          key(r['name']) == name)
        r['id'] as String,
  ];
}

/// Weekly goals in `career_units` through Supabase. RLS limits every call to
/// the student's own rows; the user_id filters say so again. Nothing here
/// deletes a career unit.
class StudentGoalsSupabaseDataSource implements StudentGoalsRepository {
  final SupabaseClient _client;
  final String? Function()? _currentUserId;
  final DateTime Function() _now;

  StudentGoalsSupabaseDataSource(
    this._client, {
    String? Function()? currentUserId,
    DateTime Function()? now,
  }) : _currentUserId = currentUserId,
       _now = now ?? DateTime.now;

  String get _userId {
    final id = _currentUserId != null
        ? _currentUserId()
        : _client.auth.currentUser?.id;
    if (id == null) {
      throw const StudentGoalException(StudentGoalErrorKind.signedOut);
    }
    return id;
  }

  String get _stamp => _now().toUtc().toIso8601String();

  @override
  Future<List<StudentGoal>> getGoals() => _guard(() async {
    final rows = await _client
        .from(_table)
        .select(_goalColumns)
        .eq('user_id', _userId)
        .not('weekly_minutes', 'is', null)
        .not('confirmed_at', 'is', null)
        .order('created_at', ascending: true)
        .order('id', ascending: true);
    return [for (final row in rows) StudentGoal.fromRow(row)];
  });

  @override
  Future<GoalSaveResult> saveGoal(StudentGoal goal) => _guard(() async {
    final userId = _userId;
    final name = goal.title.trim();
    final id = goal.id;
    if (id != null) {
      await _client
          .from(_table)
          .update({'name': name, 'weekly_minutes': goal.weeklyMinutes})
          .eq('id', id)
          .eq('user_id', userId);
      return GoalSaveResult.saved;
    }
    final rows = await _client
        .from(_table)
        .select(_goalColumns)
        .eq('user_id', userId);
    final match = pickGoalMatch(rows, name);
    if (match == null) {
      await _client.from(_table).insert({
        'user_id': userId,
        'name': name,
        'weekly_minutes': goal.weeklyMinutes,
        'confirmed_at': _stamp,
        'source': 'student',
      });
      return GoalSaveResult.saved;
    }
    await _client
        .from(_table)
        .update({
          'weekly_minutes': goal.weeklyMinutes,
          // The student is using it now: an unconfirmed unit becomes confirmed.
          if (match['confirmed_at'] == null) 'confirmed_at': _stamp,
        })
        .eq('id', match['id'] as String)
        .eq('user_id', userId);
    return match['paused_at'] == null
        ? GoalSaveResult.saved
        : GoalSaveResult.savedButPaused;
  });

  @override
  Future<void> removeGoal(String goalId) =>
      _set(goalId, {'weekly_minutes': null});

  @override
  Future<void> pauseGoal(String goalId) => _set(goalId, {'paused_at': _stamp});

  /// Two steps: pause the same-name units in the way (never deleted or
  /// merged), then resume. If the second step fails, trying again works: the
  /// first then finds nothing left to pause.
  @override
  Future<void> resumeGoal(String goalId) => _guard(() async {
    final userId = _userId;
    final rows = await _client
        .from(_table)
        .select('id, name, weekly_minutes, paused_at')
        .eq('user_id', userId);
    final others = unitsToPauseBeforeResume(rows, goalId);
    if (others.isNotEmpty) {
      await _client
          .from(_table)
          .update({'paused_at': _stamp})
          .eq('user_id', userId)
          .inFilter('id', others)
          .isFilter('weekly_minutes', null)
          .isFilter('paused_at', null);
    }
    await _client
        .from(_table)
        .update({'paused_at': null})
        .eq('id', goalId)
        .eq('user_id', userId);
  });

  @override
  Future<List<GoalOption>> getGoalOptions() => _guard(() async {
    final rows = await _client
        .from(_table)
        .select('id, name, confirmed_at, paused_at')
        .eq('user_id', _userId)
        .order('name', ascending: true);
    return [for (final row in rows) GoalOption.fromRow(row)];
  });

  Future<void> _set(String goalId, Map<String, dynamic> values) =>
      _guard(() async {
        await _client
            .from(_table)
            .update(values)
            .eq('id', goalId)
            .eq('user_id', _userId);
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
