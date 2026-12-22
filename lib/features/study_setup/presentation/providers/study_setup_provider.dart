import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/features/subjects/domain/utils/semester_utils.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../data/datasources/study_setup_datasource.dart';
import '../../data/datasources/upcoming_events_cache.dart';
import '../../data/repository_impl/study_setup_repository_impl.dart';
import '../../domain/entities/study_setup.dart';
import '../../domain/entities/upcoming_event.dart';
import '../../domain/repositories/study_setup_repository.dart';
import 'today_provider.dart';

export 'today_provider.dart';

final studySetupDataSourceProvider = Provider<StudySetupDataSource>(
  (_) => StudySetupSupabaseDataSource(Supabase.instance.client),
);

final studySetupRepositoryProvider = Provider<StudySetupRepository>(
  (ref) => StudySetupRepositoryImpl(ref.watch(studySetupDataSourceProvider)),
);

/// The student's saved weekday minutes; null if never set.
final studyMinutesProvider = FutureProvider.autoDispose<WeekMinutes?>((
  ref,
) async {
  final result = await ref
      .watch(studySetupRepositoryProvider)
      .getStudyMinutes();
  return result.fold(
    (failure) => throw Exception(failure.message),
    (data) => data,
  );
});

final examDatesProvider = FutureProvider.autoDispose<ExamDates>((ref) async {
  final result = await ref.watch(studySetupRepositoryProvider).getExamDates();
  return result.fold(
    (failure) => throw Exception(failure.message),
    (data) => data,
  );
});

/// [savedAt] is set when loading failed and [data] is the copy saved then.
typedef LoadedEvents = ({UpcomingEvents data, DateTime? savedAt});

/// Exams from today onwards, refetched when the date changes. Falls back to
/// the last saved copy, and fails only when there is none.
final upcomingEventsProvider = FutureProvider.autoDispose<LoadedEvents>((
  ref,
) async {
  final today = ref.watch(todayProvider);
  final clock = ref.watch(setupClockProvider);
  final dataSource = ref.watch(studySetupDataSourceProvider);
  final repository = ref.watch(studySetupRepositoryProvider);
  const cache = UpcomingEventsCache();
  final userId = dataSource.userId;

  final result = await repository.getUpcomingExams(today);
  return result.fold(
    (failure) async {
      final saved = userId == null ? null : await cache.load(userId);
      if (saved == null) throw Exception(failure.message);
      return (
        data: (
          events: [
            for (final e in saved.data.events)
              if (daysUntil(e.date, today) >= 0) e,
          ],
          hasPast: saved.data.hasPast,
        ),
        savedAt: saved.savedAt,
      );
    },
    (data) async {
      if (userId != null) {
        await cache.save(
          userId,
          data,
          clock(),
          stillSignedIn: () => dataSource.userId == userId,
        );
      }
      return (data: data, savedAt: null);
    },
  );
});

/// Dismissing lasts until the next semester.
String _dismissedKey(String userId, DateTime now) =>
    'setup_prompt_dismissed_hours_${userId}_${SemesterUtils.currentSemesterLabel(now)}';

/// Whether to nudge the student to set study hours. False when we cannot tell
/// (signed out, offline): better no prompt than a wrong one.
final hoursPromptProvider = FutureProvider<bool>((ref) async {
  final userId = ref.watch(studySetupDataSourceProvider).userId;
  if (userId == null) return false;
  final prefs = await SharedPreferences.getInstance();
  final now = ref.watch(setupClockProvider)();
  if (prefs.getBool(_dismissedKey(userId, now)) ?? false) return false;

  final minutes = await ref
      .watch(studySetupRepositoryProvider)
      .getStudyMinutes();
  return minutes.fold((_) => false, (saved) => saved == null);
});

Future<void> dismissHoursPrompt(WidgetRef ref) async {
  final userId = ref.read(studySetupDataSourceProvider).userId;
  if (userId == null) return;
  final prefs = await SharedPreferences.getInstance();
  final now = ref.read(setupClockProvider)();
  await prefs.setBool(_dismissedKey(userId, now), true);
  ref.invalidate(hoursPromptProvider);
}
