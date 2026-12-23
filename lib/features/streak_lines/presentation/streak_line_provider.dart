import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:Skolar/features/auth/presentation/providers/auth_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/streak_lines/data/streak_lines_service.dart';
import 'package:Skolar/features/streak_lines/domain/streak_line.dart';
import 'package:Skolar/features/study_setup/domain/entities/study_setup.dart';
import 'package:Skolar/features/study_setup/domain/repositories/study_setup_repository.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';
import 'package:Skolar/shared/providers/global_providers.dart';

/// The clock the streak line goes by. Tests replace it.
final streakLineClockProvider = Provider<DateTime Function()>(
  (_) => DateTime.now,
);

/// Reads the server's extra lines: those live today or with no end date.
final streakLinesFetchProvider = Provider<FetchStreakLines>((ref) {
  return () async {
    final client = ref.read(supabaseClientProvider);
    final now = ref.read(streakLineClockProvider)();
    final today =
        '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    final rows = await client
        .from('streak_lines')
        .select('id, text, situation, starts_on, ends_on')
        .or('ends_on.is.null,ends_on.gte.$today')
        .limit(1000);
    return rows.map(streakLineFromRow).whereType<StreakLine>().toList();
  };
});

/// How long the exam dates may take before the line is picked without them.
const Duration _examDatesWait = Duration(milliseconds: 1500);

/// Today's line for the streak screen, placeholders filled in. Null when it
/// can't be worked out (the streak didn't load, or no line fits); the screen
/// then shows no line.
///
/// Never waits on the network for long: the server's lines and the exam
/// dates each get a short wait, then the line is picked without them.
final streakLineProvider = FutureProvider.autoDispose<String?>((ref) async {
  try {
    final now = ref.read(streakLineClockProvider)();
    final user = ref.read(userProvider);
    // Watched before the first await, so both stay alive while loading.
    final statsFuture = ref.watch(progressStatsProvider.future);
    final examFuture = _daysToExam(ref.watch(examDatesProvider.future), now);
    final prefsFuture = SharedPreferences.getInstance();
    // Asked now, alongside the exam dates, so the two short waits overlap.
    final fetch = ref.read(streakLinesFetchProvider);
    final remoteFuture = Future(fetch)..ignore();
    final stats = await statsFuture;
    final service = StreakLineService(
      prefs: await prefsFuture,
      fetchRemote: () => remoteFuture,
    );
    return await service.lineFor(
      StreakLineInputs(
        userId: _userId(ref, user.id),
        streak: stats.currentStreak,
        now: now,
        daysToExam: await examFuture,
        name: _firstName(user.name),
      ),
    );
  } catch (_) {
    return null;
  }
});

Future<int?> _daysToExam(Future<ExamDates> examDates, DateTime now) async {
  try {
    final dates = await examDates.timeout(_examDatesWait);
    int? soonest;
    for (final subject in dates.values) {
      final next = nextExam(subject, now);
      if (next != null && (soonest == null || next.days < soonest)) {
        soonest = next.days;
      }
    }
    return soonest;
  } catch (_) {
    return null;
  }
}

String _userId(Ref ref, String fallback) {
  try {
    return ref.read(supabaseClientProvider).auth.currentUser?.id ?? fallback;
  } catch (_) {
    return fallback; // no Supabase (tests)
  }
}

/// First name, or null when there isn't a real one (the "Student"
/// placeholder) or it's too long to fit a line.
String? _firstName(String fullName) {
  final first = fullName.trim().split(RegExp(r'\s+')).first;
  if (first.isEmpty || first == 'Student' || first.length > 12) return null;
  return first;
}
