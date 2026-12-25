import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'package:Skolar/core/notifications/app_notifications.dart';
import 'package:Skolar/features/deadline_reminders/deadline_reminders.dart';
import 'package:Skolar/features/study_setup/domain/entities/upcoming_event.dart';

/// Pending notifications by id, like the OS keeps them.
class FakeScheduler implements ReminderScheduler {
  final pending = <int, PlannedReminder?>{};
  int permissionRequests = 0;

  /// Listing pending notifications fails, as on some devices.
  bool listingFails = false;

  @override
  Future<tz.Location> location() async => tz.getLocation('Asia/Kolkata');

  @override
  Future<Set<int>> pendingIds() async {
    if (listingFails) throw Exception('plugin down');
    return pending.keys.toSet();
  }

  @override
  Future<void> schedule(PlannedReminder reminder) async =>
      pending[reminder.id] = reminder;

  @override
  Future<void> cancel(int id) async => pending.remove(id);

  /// What the phone reports; null when it cannot tell.
  bool? allowed = true;

  /// Whether the system prompt is shown and accepted; refused by default.
  bool grants = false;

  @override
  Future<bool> requestPermission() async {
    permissionRequests++;
    if (grants) allowed = true;
    return grants;
  }

  @override
  Future<bool?> notificationsAllowed() async => allowed;

  List<String> get bodies => [
    for (final r in pending.values)
      if (r != null && !r.weekly) r.body,
  ]..sort();
}

StudentGate gate(String id, String title, {int inDays = 20}) {
  final now = DateTime.now();
  return StudentGate(
    id: id,
    title: title,
    kind: GateKind.form,
    dueDate: DateTime(now.year, now.month, now.day + inDays),
    leadDays: 7,
  );
}

void main() {
  setUpAll(tz_data.initializeTimeZones);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  late FakeScheduler scheduler;
  late List<StudentGate>? gates; // null: loading fails
  late bool signedIn;
  late DeadlineReminders reminders;

  setUp(() {
    scheduler = FakeScheduler();
    gates = [];
    signedIn = true;
    reminders = DeadlineReminders(
      loadGates: () async => gates ?? (throw Exception('offline')),
      isSignedIn: () => signedIn,
      scheduler: scheduler,
    );
  });

  test('schedules both reminders per deadline and the check-in', () async {
    gates = [gate('a', 'Hostel form')];
    await reminders.reschedule();
    expect(scheduler.pending.keys.toSet(), {7000, 7001, weeklyCheckInId});
    expect(scheduler.bodies.first, startsWith('Hostel form closes in 7 days'));
  });

  test('rescheduling again does not duplicate anything', () async {
    gates = [gate('a', 'A'), gate('b', 'B', inDays: 30)];
    await reminders.reschedule();
    final first = Map.of(scheduler.pending);
    await reminders.reschedule();
    await reminders.reschedule();
    expect(scheduler.pending, first);
  });

  test('a deleted deadline loses its reminders', () async {
    gates = [gate('a', 'A'), gate('b', 'B', inDays: 30)];
    await reminders.reschedule();
    expect(scheduler.pending, hasLength(5));
    gates = [gate('b', 'B', inDays: 30)];
    await reminders.reschedule();
    expect(scheduler.pending, hasLength(3));
    expect(scheduler.bodies.every((b) => b.startsWith('B ')), isTrue);
  });

  test('if deadlines fail to load, the existing reminders stay', () async {
    gates = [gate('a', 'A')];
    await reminders.reschedule();
    final before = Map.of(scheduler.pending);
    gates = null;
    await reminders.reschedule();
    expect(scheduler.pending, before);
  });

  test('sign-out clears every reminder but not a focus notification', () async {
    gates = [gate('a', 'A')];
    await reminders.reschedule();
    scheduler.pending[9001] = null; // a focus warning on screen
    await reminders.clear();
    expect(scheduler.pending.keys, [9001]);
  });

  test('signed out at start: nothing is scheduled', () async {
    signedIn = false;
    gates = [gate('a', 'A')];
    await reminders.reschedule();
    expect(scheduler.pending, isEmpty);
  });

  test(
    'when pending ones cannot be listed, every reminder id is cancelled',
    () async {
      gates = [gate('a', 'A')];
      await reminders.reschedule();
      scheduler.pending[9001] = null;
      scheduler.listingFails = true;
      await reminders.clear();
      expect(scheduler.pending.keys, [9001]);
    },
  );

  test('the switch is on by default, saved, and clears when off', () async {
    expect(await reminders.enabled(), isTrue);
    gates = [gate('a', 'A')];
    await reminders.reschedule();

    await reminders.setEnabled(false);
    expect(scheduler.pending, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('deadline_reminders_enabled'), isFalse);
    expect(await reminders.enabled(), isFalse);

    await reminders.setEnabled(true);
    expect(scheduler.pending, hasLength(3));
  });

  test(
    'asks for permission only once, and a refusal changes nothing',
    () async {
      await reminders.askPermissionOnce();
      await reminders.askPermissionOnce();
      expect(scheduler.permissionRequests, 1);

      gates = [gate('a', 'A')];
      await reminders.reschedule();
      expect(scheduler.pending, hasLength(3));
    },
  );

  test('a sign-out during a slow reschedule still ends with none', () async {
    final loading = Completer<List<StudentGate>>();
    final slow = DeadlineReminders(
      loadGates: () => loading.future,
      isSignedIn: () => signedIn,
      scheduler: scheduler,
    );
    final rescheduling = slow.reschedule();
    signedIn = false;
    final clearing = slow.clear();
    loading.complete([gate('a', 'A')]);
    await Future.wait([rescheduling, clearing]);
    expect(scheduler.pending, isEmpty);
  });

  test('requestPermission always asks and marks it asked', () async {
    expect(await reminders.requestPermission(), isFalse);
    scheduler.grants = true;
    expect(await reminders.requestPermission(), isTrue);
    expect(scheduler.permissionRequests, 2);
    await reminders.askPermissionOnce(); // already asked: no third prompt
    expect(scheduler.permissionRequests, 2);
  });

  test('notificationsAllowed passes on what the phone says', () async {
    expect(await reminders.notificationsAllowed(), isTrue);
    scheduler.allowed = null;
    expect(await reminders.notificationsAllowed(), isNull);
  });

  group('follows sign-in and out', () {
    late StreamController<AuthState> auth;
    late List<String> calls;
    late StreamSubscription<AuthState> sub;

    setUp(() {
      auth = StreamController<AuthState>();
      calls = [];
      sub = syncRemindersWithAuth(auth.stream, _Recording(calls, scheduler));
    });
    tearDown(() async {
      await sub.cancel();
      await auth.close();
    });

    final session = Session(
      accessToken: 'token',
      tokenType: 'bearer',
      user: const User(
        id: 'user-1',
        appMetadata: {},
        userMetadata: {},
        aud: 'authenticated',
        createdAt: '2026-01-01T00:00:00Z',
      ),
    );

    test('app start with a session reschedules; without one clears', () async {
      auth.add(AuthState(AuthChangeEvent.initialSession, session));
      auth.add(const AuthState(AuthChangeEvent.initialSession, null));
      await pumpEventQueue();
      expect(calls, ['reschedule', 'clear']);
    });

    test('sign-in reschedules, sign-out clears, others are ignored', () async {
      auth.add(AuthState(AuthChangeEvent.signedIn, session));
      auth.add(AuthState(AuthChangeEvent.tokenRefreshed, session));
      auth.add(const AuthState(AuthChangeEvent.signedOut, null));
      auth.addError(Exception('network'));
      await pumpEventQueue();
      expect(calls, ['reschedule', 'clear']);
    });
  });

  test('guessLocation finds a zone with the same offset', () {
    final now = DateTime.now();
    final location = guessLocation(now);
    expect(
      location.timeZone(now.millisecondsSinceEpoch).offset,
      now.timeZoneOffset.inMilliseconds,
    );
  });
}

class _Recording extends DeadlineReminders {
  final List<String> calls;
  _Recording(this.calls, ReminderScheduler scheduler)
    : super(
        loadGates: () async => [],
        isSignedIn: () => true,
        scheduler: scheduler,
      );

  @override
  Future<void> reschedule() async => calls.add('reschedule');

  @override
  Future<void> clear() async => calls.add('clear');
}
