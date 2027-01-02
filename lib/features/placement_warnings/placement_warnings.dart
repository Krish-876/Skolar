import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:timezone/timezone.dart' as tz;

import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart'
    show signedInUserIdProvider;
import 'package:Skolar/features/deadline_reminders/deadline_reminders.dart';
import 'package:Skolar/features/placement/domain/placement_forecast.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart'
    show placementForecastProvider;

import 'data/placement_warning_store.dart';
import 'domain/placement_warning_plan.dart';

/// Placement notifications have their own Android channel, and their text can
/// be expanded: it is longer than one line.
class PlacementWarningScheduler extends PluginReminderScheduler {
  const PlacementWarningScheduler();

  @override
  NotificationDetails detailsFor(PlannedReminder reminder) =>
      NotificationDetails(
        android: AndroidNotificationDetails(
          'placement_warnings',
          'Placement prep',
          channelDescription:
              'At most one a week: when placement prep looks tight, or a '
              'small next step after a quiet week',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          styleInformation: BigTextStyleInformation(reminder.body),
        ),
        iOS: const DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: false,
          presentSound: true,
        ),
      );
}

/// Keeps the placement notifications on this phone in line with the last
/// loaded forecast. Nothing is sent by a server: each time the app opens, the
/// ones that should ring while it is closed are scheduled again.
///
/// Changes to the schedule are queued, and never wait for the network, so a
/// sign-out always clears what came before it.
class PlacementWarnings {
  final String? Function() currentUserId;

  /// Whether this student is on a holiday without prep; throws if unknown.
  final Future<bool> Function(String userId) loadHolidayWithoutPrep;

  /// The "Reminders" switch.
  final Future<bool> Function() remindersEnabled;

  /// Asks for notification permission, the first time only.
  final Future<void> Function() askPermissionOnce;
  final ReminderScheduler scheduler;
  final PlacementWarningStore store;
  final DateTime Function() clock;

  PlacementWarnings({
    required this.currentUserId,
    required this.loadHolidayWithoutPrep,
    required this.remindersEnabled,
    required this.askPermissionOnce,
    this.scheduler = const PlacementWarningScheduler(),
    this.store = const PlacementWarningStore(),
    this.clock = DateTime.now,
  });

  static const _holidayTimeout = Duration(seconds: 15);

  Future<void> _queue = Future.value();
  int _reads = 0;
  int _newestRead = 0;

  /// A change that fails half-way cancels everything: no notification is
  /// better than a stale one.
  Future<void> _enqueue(Future<void> Function() task) =>
      _queue = _queue.then((_) => task()).catchError((Object e) {
        debugPrint('could not update placement warnings: $e');
        return _cancelAllBut(const {});
      });

  /// Call when the app opens or comes back, and when the switch changes.
  Future<void> recompute() => _refresh();

  /// Call when a new forecast has loaded for [userId].
  Future<void> forecastLoaded(String userId, PlacementForecast forecast) async {
    if (currentUserId() != userId) return;
    await _refresh(forecast: SavedForecast.of(forecast));
  }

  /// Cancels both notifications and forgets the student, on sign-out.
  Future<void> clear() => _enqueue(() async {
    await _cancelAllBut(const {});
    try {
      await _settle(await store.load());
    } finally {
      await store.clear();
    }
  });

  Future<void> _refresh({SavedForecast? forecast}) async {
    final userId = currentUserId();
    if (userId == null) return clear();
    // First with the last known holiday answer, so that this open counts even
    // when offline; then again once the answer is in.
    await _enqueue(() => _apply(userId, forecast: forecast));
    final read = ++_reads;
    final bool holiday;
    try {
      holiday = await loadHolidayWithoutPrep(userId).timeout(_holidayTimeout);
    } catch (e) {
      debugPrint('could not read the holiday for placement warnings: $e');
      return;
    }
    if (read < _newestRead) return; // a later read has answered already
    _newestRead = read;
    await _enqueue(() => _apply(userId, holidayWithoutPrep: holiday));
  }

  Future<void> _apply(
    String userId, {
    SavedForecast? forecast,
    bool? holidayWithoutPrep,
  }) async {
    // Signed out meanwhile: the sign-out's own clear does the rest.
    if (currentUserId() != userId) return;

    final saved = await store.load();
    final lastShownAt = await _settle(saved);
    // Never anything of another student's.
    final own = saved?.userId == userId ? saved : null;
    final now = tz.TZDateTime.from(clock(), await scheduler.location());
    var state = PlacementWarningState(
      userId: userId,
      forecast: forecast ?? own?.forecast,
      holidayWithoutPrep: holidayWithoutPrep ?? own?.holidayWithoutPrep,
    );
    final plan = !await remindersEnabled()
        ? const <PlannedReminder>[]
        : planPlacementWarnings(
            forecast: state.forecast,
            holidayWithoutPrep: state.holidayWithoutPrep,
            now: now,
            lastShownAt: lastShownAt,
            plannedWarningAt: own?.planned[placementWarningId],
          );

    final planned = <int, DateTime>{for (final r in plan) r.id: r.at};
    await _cancelAllBut(planned.keys.toSet());
    // Saved before scheduling: one that rings is always one we know of.
    state = state.withPlanned(planned);
    await store.save(state);
    for (final reminder in plan) {
      try {
        await scheduler.schedule(reminder);
      } catch (e) {
        debugPrint('could not schedule a placement warning: $e');
        planned.remove(reminder.id);
        await scheduler.cancel(reminder.id);
        await store.save(state.withPlanned(planned));
      }
    }
    // Not awaited: the system prompt may stay open for long.
    if (planned.containsKey(placementWarningId)) unawaited(askPermissionOnce());
  }

  /// Notes which planned notifications have rung by now; the OS does not
  /// tell. Returns when the last one did. A time in the future (the clock was
  /// changed) is ignored.
  Future<DateTime?> _settle(PlacementWarningState? saved) async {
    final now = clock();
    final before = await store.lastShownAt();
    DateTime? last;
    for (final at in [?before, ...?saved?.planned.values]) {
      if (!at.isAfter(now) && (last == null || at.isAfter(last))) last = at;
    }
    if (last != null && last != before) await store.saveLastShownAt(last);
    return last;
  }

  Future<void> _cancelAllBut(Set<int> kept) async {
    for (final id in placementWarningIds.difference(kept)) {
      try {
        await scheduler.cancel(id);
      } catch (e) {
        debugPrint('could not cancel a placement warning: $e');
      }
    }
  }
}

/// Recomputes at app start (the first event replays the saved session) and on
/// sign-in; clears on sign-out, including an expired session.
StreamSubscription<AuthState> syncPlacementWarningsWithAuth(
  Stream<AuthState> changes,
  PlacementWarnings warnings,
) => changes.listen((state) {
  switch (state.event) {
    case AuthChangeEvent.initialSession:
      state.session == null ? warnings.clear() : warnings.recompute();
    case AuthChangeEvent.signedIn:
      warnings.recompute();
    case AuthChangeEvent.signedOut:
      warnings.clear();
    default:
  }
}, onError: (_) {});

/// Overridden in main; null (no placement notifications) anywhere else.
final placementWarningsProvider = Provider<PlacementWarnings?>((_) => null);

/// On Home: hands each forecast that loads there to [PlacementWarnings]. Home
/// shows the same forecast, so this asks the server for nothing more.
class PlacementWarningsListener extends ConsumerWidget {
  const PlacementWarningsListener({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final warnings = ref.watch(placementWarningsProvider);
    if (warnings == null) return child;
    final userId = ref.watch(signedInUserIdProvider);
    if (userId != null) {
      ref.listen(placementForecastProvider(userId), (_, next) {
        if (next case AsyncData(:final value, isLoading: false)) {
          warnings.forecastLoaded(userId, value);
        }
      });
    }
    return child;
  }
}
