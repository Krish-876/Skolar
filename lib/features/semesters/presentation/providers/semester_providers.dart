import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../data/semester_repository.dart';
import '../../domain/student_semester.dart';
import '../../domain/usual_semester_dates.dart';

/// Overridable in tests.
final semesterRepositoryProvider = Provider<SemesterRepository>(
  (ref) => SemesterSupabaseRepository(Supabase.instance.client),
);

/// Today, overridable in tests.
final semesterClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

/// Every semester of the student, newest first. Invalidate after a change.
final semestersProvider = FutureProvider<List<StudentSemester>>(
  (ref) => ref.watch(semesterRepositoryProvider).getSemesters(),
);

/// The open semester: the only source of "current semester". Null when the
/// student has none (onboarding not finished).
final openSemesterProvider = FutureProvider<StudentSemester?>((ref) async {
  final all = await ref.watch(semestersProvider.future);
  final open = all.where((s) => s.isOpen).toList();
  return open.length == 1 ? open.single : null;
});

/// Closed semesters, newest first.
final pastSemestersProvider = FutureProvider<List<StudentSemester>>((
  ref,
) async {
  final all = await ref.watch(semestersProvider.future);
  return [
    for (final s in all)
      if (!s.isOpen) s,
  ];
});

/// Null when the config row cannot be read: date fields then start empty.
final usualSemesterDatesProvider = FutureProvider<UsualSemesterDates?>((
  ref,
) async {
  try {
    return await ref.watch(semesterRepositoryProvider).getUsualDates();
  } catch (_) {
    return null;
  }
});

/// Exams still ahead in the open semester.
final openSemesterExamsAheadProvider =
    FutureProvider.autoDispose<List<ExamAhead>>((ref) async {
      final open = await ref.watch(openSemesterProvider.future);
      if (open == null) return const [];
      final today = ref.watch(semesterClockProvider)();
      return ref
          .watch(semesterRepositoryProvider)
          .examsAhead(open.label, today);
    });

/// "Not yet" hides the end-of-semester question for this many days.
const semesterNotYetDays = 3;

String _notYetKey(String label) => 'semester_end_not_yet_$label';

/// What the dashboard shows about the semester.
sealed class SemesterStatus {
  const SemesterStatus();
}

/// Nothing to show.
class SemesterQuiet extends SemesterStatus {
  const SemesterQuiet();
}

/// After ends_on: "Has 3-1 ended?".
class SemesterAskEnded extends SemesterStatus {
  final StudentSemester open;
  const SemesterAskEnded(this.open);
}

/// Before starts_on: "On break before 3-2".
class SemesterOnBreak extends SemesterStatus {
  final StudentSemester open;
  const SemesterOnBreak(this.open);
}

final semesterStatusProvider = FutureProvider<SemesterStatus>((ref) async {
  final open = await ref.watch(openSemesterProvider.future);
  if (open == null) return const SemesterQuiet();
  final today = dateOnly(ref.watch(semesterClockProvider)());
  if (open.isOnBreak(today)) return SemesterOnBreak(open);
  if (!open.hasEnded(today)) return const SemesterQuiet();
  final prefs = await SharedPreferences.getInstance();
  final until = DateTime.tryParse(
    prefs.getString(_notYetKey(open.label)) ?? '',
  );
  if (until != null && today.isBefore(until)) return const SemesterQuiet();
  return SemesterAskEnded(open);
});

/// "Not yet": ask again in [semesterNotYetDays] days.
Future<void> snoozeSemesterEnd(WidgetRef ref, StudentSemester open) async {
  final prefs = await SharedPreferences.getInstance();
  final today = dateOnly(ref.read(semesterClockProvider)());
  final until = today.add(const Duration(days: semesterNotYetDays));
  await prefs.setString(_notYetKey(open.label), until.toIso8601String());
  ref.invalidate(semesterStatusProvider);
}
