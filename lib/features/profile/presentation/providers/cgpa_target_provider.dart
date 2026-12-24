import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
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

  const CgpaCardData({this.target, this.semesterCredits});
}

/// What the CGPA target card shows. Invalidate after a change.
final cgpaCardProvider = FutureProvider.autoDispose<CgpaCardData>((ref) async {
  final repo = ref.watch(cgpaTargetRepositoryProvider);
  final (target, credits) = await (
    repo.getTarget(),
    repo.getSemesterCredits(),
  ).wait;
  return CgpaCardData(target: target, semesterCredits: credits);
});
