import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:Skolar/features/semesters/domain/student_semester.dart';
import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';
import 'package:Skolar/features/subjects/presentation/providers/subjects_provider.dart';

import '../../data/datasources/cgpa_target_datasource.dart';
import '../../domain/cgpa_target.dart';

/// Overridable in tests.
final cgpaTargetRepositoryProvider = Provider<CgpaTargetRepository>(
  (ref) => CgpaTargetSupabaseDataSource(
    Supabase.instance.client,
    getCredits: ref.read(getCreditTargetUseCaseProvider),
    setCredits: ref.read(setCreditTargetUseCaseProvider),
  ),
);

class CgpaCardData {
  /// Null when the student has no target.
  final StudentCgpa? target;
  final int? semesterCredits;

  /// The latest closed semester, when the card must wait for its result
  /// (see [semesterAwaitingResult]).
  final StudentSemester? awaitingResult;

  const CgpaCardData({this.target, this.semesterCredits, this.awaitingResult});
}

/// The latest closed semester; null when there is none or it cannot be read
/// (the card then works as before).
Future<StudentSemester?> _latestClosed(Ref ref) async {
  try {
    final past = await ref.watch(pastSemestersProvider.future);
    if (past.isEmpty) return null;
    return past.reduce((a, b) => b.sortKey > a.sortKey ? b : a);
  } catch (_) {
    return null;
  }
}

/// What the CGPA target card shows. Invalidate after a change.
final cgpaCardProvider = FutureProvider.autoDispose<CgpaCardData>((ref) async {
  final repo = ref.watch(cgpaTargetRepositoryProvider);
  final (target, credits, latestClosed) = await (
    repo.getTarget(),
    repo.getSemesterCredits(),
    _latestClosed(ref),
  ).wait;
  return CgpaCardData(
    target: target,
    semesterCredits: credits,
    awaitingResult: target == null
        ? null
        : semesterAwaitingResult(target, latestClosed),
  );
});
