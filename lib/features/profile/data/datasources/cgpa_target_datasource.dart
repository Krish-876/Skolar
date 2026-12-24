import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:Skolar/features/subjects/domain/usecases/subjects_usecases.dart';

import '../../domain/cgpa_target.dart';

const _table = 'student_cgpa';

/// The student's CGPA target and this semester's credits.
abstract class CgpaTargetRepository {
  /// Null when the student has not set a target.
  Future<StudentCgpa?> getTarget();

  /// Creates or replaces the student's one row.
  Future<void> saveTarget(StudentCgpa cgpa);

  Future<void> deleteTarget();

  /// `users.semester_credits`, shared with the Subjects page.
  Future<int?> getSemesterCredits();

  Future<void> setSemesterCredits(int value);
}

/// `student_cgpa` through Supabase (RLS limits it to the student's own row;
/// the user_id filters say so again). Semester credits go through the
/// Subjects feature's use cases, so `users` is read and written one way.
class CgpaTargetSupabaseDataSource implements CgpaTargetRepository {
  final SupabaseClient _client;
  final GetCreditTargetUseCase _getCredits;
  final SetCreditTargetUseCase _setCredits;

  CgpaTargetSupabaseDataSource(
    this._client, {
    required GetCreditTargetUseCase getCredits,
    required SetCreditTargetUseCase setCredits,
  }) : _getCredits = getCredits,
       _setCredits = setCredits;

  String get _userId {
    final id = _client.auth.currentUser?.id;
    if (id == null) throw StateError('Not signed in');
    return id;
  }

  @override
  Future<StudentCgpa?> getTarget() async {
    final row = await _client
        .from(_table)
        .select('current_cgpa, credits_completed, target_cgpa')
        .eq('user_id', _userId)
        .maybeSingle();
    return row == null ? null : StudentCgpa.fromRow(row);
  }

  @override
  Future<void> saveTarget(StudentCgpa cgpa) async {
    await _client.from(_table).upsert({
      'user_id': _userId,
      ...cgpa.toRow(),
    }, onConflict: 'user_id');
  }

  @override
  Future<void> deleteTarget() async {
    await _client.from(_table).delete().eq('user_id', _userId);
  }

  @override
  Future<int?> getSemesterCredits() async {
    final result = await _getCredits(userId: _userId);
    return result.fold((f) => throw Exception(f.message), (v) => v);
  }

  @override
  Future<void> setSemesterCredits(int value) async {
    final result = await _setCredits(userId: _userId, value: value);
    result.fold((f) => throw Exception(f.message), (_) {});
  }
}

/// Saves checked entries: the target row, then this semester's credits when
/// they were given. Used by the Profile card and onboarding.
Future<void> saveCgpaTarget(
  CgpaTargetRepository repo,
  CgpaValidation entries,
) async {
  final cgpa = entries.cgpa;
  if (cgpa == null) throw ArgumentError('entries are not valid');
  await repo.saveTarget(cgpa);
  final credits = entries.semesterCredits;
  if (credits != null) await repo.setSemesterCredits(credits);
}
