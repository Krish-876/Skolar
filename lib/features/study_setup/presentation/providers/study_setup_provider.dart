import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';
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

/// [savedAt] is set when refreshing failed and [data] is the copy saved then.
typedef LoadedEvents = ({UpcomingEvents data, DateTime? savedAt});

/// Exams from today onwards and every open gate (missed ones too), refetched when the date changes. Saved upcoming
/// events are shown straight away while the server is asked; they are also the
/// fallback if that fails, which is an error only when nothing was saved.
final upcomingEventsProvider = StreamProvider.autoDispose<LoadedEvents>((
  ref,
) async* {
  final today = ref.watch(todayProvider);
  final clock = ref.watch(setupClockProvider);
  final dataSource = ref.watch(studySetupDataSourceProvider);
  final repository = ref.watch(studySetupRepositoryProvider);
  const cache = UpcomingEventsCache();
  final userId = dataSource.userId;

  // Set once a newer load replaces this one, so that a late response can
  // neither be shown nor overwrite the saved copy.
  var superseded = false;
  ref.onDispose(() => superseded = true);

  final request = repository.getUpcomingEvents(today);
  final saved = userId == null ? null : await cache.load(userId);
  final UpcomingEvents? fallback = saved == null
      ? null
      : (
          events: [
            for (final e in saved.data.events)
              if (isShown(e, today)) e,
          ],
          hasPast: saved.data.hasPast,
        );
  // An empty saved list is not shown early: it may well be out of date.
  if (fallback != null && fallback.events.isNotEmpty) {
    yield (data: fallback, savedAt: null);
  }

  final result = await request;
  if (superseded) return;
  final failure = result.fold((failure) => failure, (_) => null);
  if (failure != null) {
    if (fallback == null) throw Exception(failure.message);
    yield (data: fallback, savedAt: saved!.savedAt);
    return;
  }
  final data = result.fold((_) => null, (data) => data)!;
  if (userId != null) {
    await cache.save(
      userId,
      data,
      clock(),
      stillSignedIn: () => !superseded && dataSource.userId == userId,
    );
  }
  yield (data: data, savedAt: null);
});

/// Dismissing lasts until the next semester: the key carries the open
/// semester's label ("none" when it cannot be read).
String _dismissedKey(String userId, String semesterLabel) =>
    'setup_prompt_dismissed_hours_${userId}_$semesterLabel';

Future<String> _openSemesterLabel(Ref ref, {required bool watch}) async {
  try {
    final open = await (watch
        ? ref.watch(openSemesterProvider.future)
        : ref.read(openSemesterProvider.future));
    return open?.label ?? 'none';
  } catch (_) {
    return 'none';
  }
}

/// Whether to nudge the student to set study hours. False when we cannot tell
/// (signed out, offline): better no prompt than a wrong one.
final hoursPromptProvider = FutureProvider<bool>((ref) async {
  final userId = ref.watch(studySetupDataSourceProvider).userId;
  if (userId == null) return false;
  final prefs = await SharedPreferences.getInstance();
  final label = await _openSemesterLabel(ref, watch: true);
  if (prefs.getBool(_dismissedKey(userId, label)) ?? false) return false;

  final minutes = await ref
      .watch(studySetupRepositoryProvider)
      .getStudyMinutes();
  return minutes.fold((_) => false, (saved) => saved == null);
});

Future<void> dismissHoursPrompt(WidgetRef ref) async {
  final userId = ref.read(studySetupDataSourceProvider).userId;
  if (userId == null) return;
  final prefs = await SharedPreferences.getInstance();
  final label = await ref
      .read(openSemesterProvider.future)
      .then((s) => s?.label ?? 'none', onError: (_) => 'none');
  await prefs.setBool(_dismissedKey(userId, label), true);
  ref.invalidate(hoursPromptProvider);
}
