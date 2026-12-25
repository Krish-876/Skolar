import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

/// The one notification plugin of the app, set up once and shared by every
/// feature that shows or schedules notifications. Setting up never asks for
/// permission: features ask when it makes sense, via [requestPermission].
class AppNotifications {
  AppNotifications._();

  static final AppNotifications instance = AppNotifications._();

  /// The payload of a notification that opens the home page when tapped.
  static const openHomePayload = 'open_home';

  final FlutterLocalNotificationsPlugin plugin =
      FlutterLocalNotificationsPlugin();

  /// Called when the student taps a notification carrying [openHomePayload].
  void Function()? onOpenHome;

  Future<bool>? _initialized;
  tz.Location? _location;

  /// Safe to call many times; false when the plugin is unavailable.
  Future<bool> ensureInitialized() => _initialized ??= _initialize();

  Future<bool> _initialize() async {
    try {
      await plugin.initialize(
        const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
        onDidReceiveNotificationResponse: (response) {
          if (response.payload == openHomePayload) onOpenHome?.call();
        },
      );
      return true;
    } catch (e) {
      debugPrint('could not set up notifications: $e');
      _initialized = null; // try again next time
      return false;
    }
  }

  /// Asks to show notifications (Android 13+, iOS). False if refused or
  /// unavailable; the OS shows its prompt at most once or twice.
  Future<bool> requestPermission() async {
    if (!await ensureInitialized()) return false;
    try {
      final android = plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      if (android != null) {
        return await android.requestNotificationsPermission() ?? false;
      }
      final ios = plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();
      if (ios != null) {
        return await ios.requestPermissions(
              alert: true,
              badge: true,
              sound: true,
            ) ??
            false;
      }
    } catch (e) {
      debugPrint('could not ask for notification permission: $e');
    }
    return false;
  }

  /// Whether the phone lets the app show notifications; null when it cannot
  /// tell (no plugin, or a platform without a switch for it).
  Future<bool?> notificationsAllowed() async {
    if (!await ensureInitialized()) return null;
    try {
      final android = plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      if (android != null) return await android.areNotificationsEnabled();
      final ios = plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();
      if (ios != null) return (await ios.checkPermissions())?.isEnabled;
    } catch (e) {
      debugPrint('could not check notification permission: $e');
    }
    return null;
  }

  /// When the app was opened by tapping a notification carrying
  /// [openHomePayload], calls [onOpenHome] after the first frame.
  Future<void> openHomeIfLaunchedFromNotification() async {
    if (!await ensureInitialized()) return;
    try {
      final details = await plugin.getNotificationAppLaunchDetails();
      if (details?.didNotificationLaunchApp == true &&
          details?.notificationResponse?.payload == openHomePayload) {
        onOpenHome?.call();
      }
    } catch (e) {
      debugPrint('could not read how the app was opened: $e');
    }
  }

  /// The device's time zone, so a reminder set for 9:00 rings at 9:00 local
  /// time even across a daylight-saving change.
  Future<tz.Location> localLocation() async {
    if (_location case final location?) return location;
    tz_data.initializeTimeZones();
    tz.Location location;
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      location = tz.getLocation(info.identifier);
    } catch (e) {
      debugPrint('could not read the time zone, guessing from the offset: $e');
      location = guessLocation(DateTime.now());
    }
    tz.setLocalLocation(location);
    return _location = location;
  }
}

/// A named zone whose offset matches [now]'s; UTC if none does. Only for when
/// the device's zone name cannot be read: a named zone is needed because
/// Android schedules by zone name.
@visibleForTesting
tz.Location guessLocation(DateTime now) {
  final offset = now.timeZoneOffset.inMilliseconds;
  final at = now.millisecondsSinceEpoch;
  for (final location in tz.timeZoneDatabase.locations.values) {
    if (location.timeZone(at).offset == offset) return location;
  }
  return tz.UTC;
}
