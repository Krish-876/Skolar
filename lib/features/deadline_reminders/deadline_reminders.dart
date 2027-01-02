import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:timezone/timezone.dart' as tz;

import 'package:Skolar/core/notifications/app_notifications.dart';
import 'package:Skolar/features/study_setup/domain/entities/upcoming_event.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';

import 'domain/reminder_plan.dart';

export 'domain/reminder_plan.dart';

/// The device side of reminders, so the rules can be tested without one.
abstract class ReminderScheduler {
  Future<tz.Location> location();
  Future<Set<int>> pendingIds();
  Future<void> schedule(PlannedReminder reminder);
  Future<void> cancel(int id);
  Future<bool> requestPermission();

  /// Null when it cannot tell.
  Future<bool?> notificationsAllowed();
}

/// [ReminderScheduler] on [AppNotifications]. Inexact: no exact-alarm
/// permission is needed, and a few minutes late is fine for a reminder.
class PluginReminderScheduler implements ReminderScheduler {
  const PluginReminderScheduler();

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'deadline_reminders',
      'Deadline reminders',
      channelDescription:
          'Reminders before your deadlines close, and a weekly check-in',
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
    ),
    iOS: DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: false,
      presentSound: true,
    ),
  );

  AppNotifications get _app => AppNotifications.instance;

  /// How [reminder] is shown.
  @protected
  NotificationDetails detailsFor(PlannedReminder reminder) => _details;

  Future<FlutterLocalNotificationsPlugin> _plugin() async {
    if (!await _app.ensureInitialized()) {
      throw StateError('notifications are unavailable');
    }
    return _app.plugin;
  }

  @override
  Future<tz.Location> location() => _app.localLocation();

  @override
  Future<Set<int>> pendingIds() async => {
    for (final r in await (await _plugin()).pendingNotificationRequests()) r.id,
  };

  @override
  Future<void> schedule(PlannedReminder reminder) async =>
      (await _plugin()).zonedSchedule(
        reminder.id,
        reminder.title,
        reminder.body,
        reminder.at,
        detailsFor(reminder),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        matchDateTimeComponents: reminder.weekly
            ? DateTimeComponents.dayOfWeekAndTime
            : null,
        payload: AppNotifications.openHomePayload,
      );

  @override
  Future<void> cancel(int id) async => (await _plugin()).cancel(id);

  @override
  Future<bool> requestPermission() => _app.requestPermission();

  @override
  Future<bool?> notificationsAllowed() => _app.notificationsAllowed();
}

const _enabledKey = 'deadline_reminders_enabled';
const _permissionAskedKey = 'deadline_reminders_permission_asked';

/// Keeps the scheduled reminders in line with the student's deadlines.
/// Every change is queued behind the previous one, so the last call wins and
/// a sign-out cannot be undone by a reschedule that was still loading.
class DeadlineReminders {
  /// The open deadlines; throws when they cannot be loaded.
  final Future<List<StudentGate>> Function() loadGates;
  final bool Function() isSignedIn;
  final ReminderScheduler scheduler;

  DeadlineReminders({
    required this.loadGates,
    required this.isSignedIn,
    this.scheduler = const PluginReminderScheduler(),
  });

  /// Called when the switch changes, for other notifications that follow it.
  void Function()? onEnabledChanged;

  Future<void> _queue = Future.value();

  Future<void> _enqueue(Future<void> Function() task) {
    final next = _queue.then((_) => task()).catchError((Object e) {
      debugPrint('could not update reminders: $e');
    });
    return _queue = next;
  }

  /// Whether the student wants reminders; on unless switched off.
  Future<bool> enabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_enabledKey) ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Saves the switch on this device and reschedules (off clears them).
  Future<void> setEnabled(bool value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_enabledKey, value);
    } catch (e) {
      debugPrint('could not save the reminders switch: $e');
    }
    onEnabledChanged?.call();
    await reschedule();
  }

  /// Asks for notification permission the first time only. A refusal changes
  /// nothing else: reminders are still scheduled, the OS just hides them.
  Future<void> askPermissionOnce() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_permissionAskedKey) ?? false) return;
      await prefs.setBool(_permissionAskedKey, true);
      await scheduler.requestPermission();
    } catch (e) {
      debugPrint('could not ask for notification permission: $e');
    }
  }

  /// Asks for notification permission now, e.g. from an "Allow" button.
  /// True if allowed afterwards.
  Future<bool> requestPermission() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_permissionAskedKey, true);
    } catch (_) {}
    try {
      return await scheduler.requestPermission();
    } catch (e) {
      debugPrint('could not ask for notification permission: $e');
      return false;
    }
  }

  /// Whether the phone shows the app's notifications; null if unknown.
  Future<bool?> notificationsAllowed() async {
    try {
      return await scheduler.notificationsAllowed();
    } catch (_) {
      return null;
    }
  }

  /// Loads the deadlines and replaces the scheduled reminders with fresh
  /// ones; keeps the old ones if the deadlines fail to load.
  Future<void> reschedule() => _enqueue(() => _apply(signedIn: isSignedIn()));

  /// Removes every reminder, e.g. on sign-out.
  Future<void> clear() => _enqueue(() => _apply(signedIn: false));

  Future<void> _apply({required bool signedIn}) async {
    final on = signedIn && await enabled();
    List<StudentGate>? gates = const [];
    if (on) {
      try {
        gates = await loadGates();
      } catch (e) {
        debugPrint('could not load deadlines for reminders: $e');
        gates = null;
      }
    }
    final location = on ? await scheduler.location() : tz.UTC;
    final action = planReminders(
      signedIn: signedIn,
      enabled: on,
      gates: gates,
      now: tz.TZDateTime.now(location),
    );
    switch (action) {
      case KeepReminders():
        return;
      case ReplaceReminders(:final reminders):
        Set<int> pending;
        try {
          pending = await scheduler.pendingIds();
        } catch (_) {
          pending = reminderIds; // cannot tell: cancel them all
        }
        for (final id in staleReminderIds(pending, reminders)) {
          await _try(() => scheduler.cancel(id));
        }
        // Same ids replace what was there, so nothing is ever doubled.
        for (final reminder in reminders) {
          await _try(() => scheduler.schedule(reminder));
        }
    }
  }

  static Future<void> _try(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      debugPrint('reminder call failed: $e');
    }
  }
}

/// Reschedules at app start (the first event replays the saved session) and
/// on sign-in; clears on sign-out, including an expired session.
StreamSubscription<AuthState> syncRemindersWithAuth(
  Stream<AuthState> changes,
  DeadlineReminders reminders,
) => changes.listen((state) {
  switch (state.event) {
    case AuthChangeEvent.initialSession:
      state.session == null ? reminders.clear() : reminders.reschedule();
    case AuthChangeEvent.signedIn:
      reminders.reschedule();
    case AuthChangeEvent.signedOut:
      reminders.clear();
    default:
  }
}, onError: (_) {});

/// Overridden in main with the instance that also follows sign-in and out.
final deadlineRemindersProvider = Provider<DeadlineReminders>((ref) {
  final dataSource = ref.watch(studySetupDataSourceProvider);
  return DeadlineReminders(
    loadGates: dataSource.getOpenGates,
    isSignedIn: () => dataSource.userId != null,
  );
});

/// The "Reminders" switch, saved on this device.
final remindersEnabledProvider =
    AsyncNotifierProvider<RemindersEnabledNotifier, bool>(
      RemindersEnabledNotifier.new,
    );

class RemindersEnabledNotifier extends AsyncNotifier<bool> {
  @override
  Future<bool> build() => ref.read(deadlineRemindersProvider).enabled();

  /// Turning it on also asks for permission if notifications are off.
  Future<void> set(bool value) async {
    state = AsyncData(value);
    // Asked first, so the prompt does not wait for the deadlines to load.
    if (value) {
      final access = ref.read(notificationAccessProvider.notifier);
      if (await access.check() != NotificationAccess.allowed) {
        await access.request();
      }
    }
    await ref.read(deadlineRemindersProvider).setEnabled(value);
  }
}

/// Whether the phone shows Skolar's notifications.
enum NotificationAccess {
  allowed,

  /// Off, and asking may still bring up the system prompt.
  off,

  /// Off, and a request just came back refused: the system may no longer
  /// show its prompt, so the student has to use the phone's settings.
  blocked,

  /// Cannot tell; nothing is shown.
  unknown,
}

/// Checked on start and again whenever the app resumes, since the student
/// may have changed it in the phone's settings meanwhile.
final notificationAccessProvider =
    AsyncNotifierProvider.autoDispose<
      NotificationAccessNotifier,
      NotificationAccess
    >(NotificationAccessNotifier.new);

class NotificationAccessNotifier
    extends AutoDisposeAsyncNotifier<NotificationAccess> {
  @override
  Future<NotificationAccess> build() {
    final lifecycle = AppLifecycleListener(onResume: check);
    ref.onDispose(lifecycle.dispose);
    return _read(previous: null);
  }

  Future<NotificationAccess> _read({
    required NotificationAccess? previous,
  }) async {
    final allowed = await ref
        .read(deadlineRemindersProvider)
        .notificationsAllowed();
    return switch (allowed) {
      null => NotificationAccess.unknown,
      true => NotificationAccess.allowed,
      // A refusal is remembered until they are allowed.
      false =>
        previous == NotificationAccess.blocked
            ? NotificationAccess.blocked
            : NotificationAccess.off,
    };
  }

  /// Looks again, e.g. after coming back from the phone's settings.
  Future<NotificationAccess> check() async {
    final access = await _read(previous: state.valueOrNull);
    state = AsyncData(access);
    return access;
  }

  /// Shows the system prompt if it still can.
  Future<void> request() async {
    final granted = await ref
        .read(deadlineRemindersProvider)
        .requestPermission();
    state = AsyncData(
      granted
          ? NotificationAccess.allowed
          : await _read(previous: NotificationAccess.blocked),
    );
  }
}
