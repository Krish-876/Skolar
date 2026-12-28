import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../holiday/presentation/providers/holiday_providers.dart';
import '../../../study_setup/domain/entities/study_setup.dart';
import '../../../study_setup/presentation/providers/study_setup_provider.dart';
import '../../domain/entities/dashboard_entity.dart';

/// Remembers the last day the streak page was shown, so it opens once a day
/// at most, even if the plan was reloaded in between.
class StreakCelebrationStore {
  const StreakCelebrationStore();

  static const _key = 'streak_celebration.shown_on';

  Future<String?> lastShownOn() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_key);
  }

  Future<void> markShown(String day) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, day);
  }
}

/// Overridable in tests.
final streakCelebrationStoreProvider = Provider<StreakCelebrationStore>(
  (ref) => const StreakCelebrationStore(),
);

/// True when [finishedTaskId] is the first of today's tasks to be completed:
/// no other task in [tasksBefore] (today's plan, read before the completion)
/// was already done. An unknown plan counts as first; the once-a-day record
/// still stops a second showing.
bool isFirstTaskOfDay(List<DashboardTask>? tasksBefore, String finishedTaskId) {
  if (tasksBefore == null) return true;
  return !tasksBefore.any((t) => t.completed && t.id != finishedTaskId);
}

/// A weekday with a 0-minute target is a rest day: the streak does not grow
/// on it (see `currentStreak`). Unknown targets mean no rest days.
bool isRestDay(WeekMinutes? minutes, DateTime day) =>
    minutes?[day.weekday] == 0;

/// Holiday days do not grow the streak either (see `currentStreak`). Unknown
/// (not loadable) counts as no holiday.
Future<bool> _isHolidayDay(Ref ref, DateTime day) async {
  try {
    final holiday = await ref.read(currentHolidayProvider.future);
    return holiday?.covers(day) ?? false;
  } catch (_) {
    return false;
  }
}

/// Decides whether finishing a task should open the streak page: only for the
/// first task completed on [day] (`yyyy-MM-dd`), only on a day that is not a
/// rest day or a holiday day, and only once that day. Records the showing
/// when it says yes. Never throws: a failed check just skips the page.
Future<bool> claimStreakCelebration(
  Ref ref, {
  required String day,
  required List<DashboardTask>? tasksBefore,
  required String finishedTaskId,
}) async {
  void skip(String why) => debugPrint('Streak page skipped: $why');
  try {
    if (!isFirstTaskOfDay(tasksBefore, finishedTaskId)) {
      skip('another task was already completed today');
      return false;
    }
    final store = ref.read(streakCelebrationStoreProvider);
    if (await store.lastShownOn() == day) {
      skip('already shown on $day');
      return false;
    }

    final minutes =
        (await ref.read(studySetupRepositoryProvider).getStudyMinutes()).fold(
          (_) => null,
          (m) => m,
        );
    if (isRestDay(minutes, DateTime.parse(day))) {
      skip('$day is a rest day');
      return false;
    }
    if (await _isHolidayDay(ref, DateTime.parse(day))) {
      skip('$day is a holiday day');
      return false;
    }

    await store.markShown(day);
    return true;
  } catch (e) {
    skip('the check failed: $e');
    return false;
  }
}

/// [claimStreakCelebration], callable from widgets.
final streakCelebrationProvider = Provider<StreakCelebration>(
  StreakCelebration.new,
);

class StreakCelebration {
  StreakCelebration(this._ref);
  final Ref _ref;

  Future<bool> claim({
    required String day,
    required List<DashboardTask>? tasksBefore,
    required String finishedTaskId,
  }) => claimStreakCelebration(
    _ref,
    day: day,
    tasksBefore: tasksBefore,
    finishedTaskId: finishedTaskId,
  );
}
