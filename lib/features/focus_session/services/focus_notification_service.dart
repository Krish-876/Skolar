import 'package:Skolar/core/notifications/app_notifications.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Ids of the notifications shown during a focus session. Other features
/// (deadline reminders) use other ids, so cancelling these leaves them alone.
const focusExitWarningId = 9001;
const focusCancelledId = 9002;
const focusNotificationIds = [focusExitWarningId, focusCancelledId];

class FocusNotificationService {
  FocusNotificationService._();

  static FlutterLocalNotificationsPlugin get _notificationsPlugin =>
      AppNotifications.instance.plugin;

  static bool _isInitialized = false;

  /// Sets up the shared notifications and asks for permission, once.
  static Future<void> init() async {
    if (_isInitialized) return;
    if (!await AppNotifications.instance.ensureInitialized()) return;
    _isInitialized = true;
    await AppNotifications.instance.requestPermission();
  }

  /// Show warning when user leaves the app during active focus.
  static Future<void> showExitWarningNotification() async {
    await init();

    const androidDetails = AndroidNotificationDetails(
      'focus_session_channel',
      'Focus Session Alerts',
      channelDescription: 'Alerts and warnings for active focus sessions',
      importance: Importance.max,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
      showWhen: true,
    );

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    const notificationDetails = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    await _notificationsPlugin.show(
      focusExitWarningId,
      'Focus Session in Progress',
      'Return to Skolar to keep your session alive. Leaving again will cancel your focus.',
      notificationDetails,
    );
  }

  /// Show alert when session is cancelled due to leaving the app.
  static Future<void> showSessionCancelledNotification() async {
    await init();

    const androidDetails = AndroidNotificationDetails(
      'focus_session_channel',
      'Focus Session Alerts',
      channelDescription: 'Alerts and warnings for active focus sessions',
      importance: Importance.high,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
      showWhen: true,
    );

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    const notificationDetails = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    await _notificationsPlugin.show(
      focusCancelledId,
      'Focus Session Cancelled',
      'Your session was cancelled because you left the app during focus time.',
      notificationDetails,
    );
  }

  /// Cancels the focus notifications only: deadline reminders stay.
  static Future<void> cancelAll() async {
    for (final id in focusNotificationIds) {
      try {
        await _notificationsPlugin.cancel(id);
      } catch (_) {}
    }
  }
}
