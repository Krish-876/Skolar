import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart';
import 'package:Skolar/features/deadline_reminders/deadline_reminders.dart';
import 'package:Skolar/features/placement/domain/placement_forecast.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart';
import 'package:Skolar/features/placement_warnings/data/holiday_status.dart';
import 'package:Skolar/features/placement_warnings/domain/placement_warning_plan.dart';
import 'package:Skolar/features/placement_warnings/placement_warnings.dart';

import '../deadline_reminders/deadline_reminders_test.dart' show FakeScheduler;
import 'placement_warning_plan_test.dart' show forecast;

class _Scheduler extends FakeScheduler {
  bool failing = false;

  @override
  Future<void> schedule(PlannedReminder reminder) async {
    if (failing) throw Exception('plugin down');
    return super.schedule(reminder);
  }
}

class _SignedIn extends SignedInUserId {
  @override
  String? build() => 'a';
}

void main() {
  tz_data.initializeTimeZones();
  final kolkata = tz.getLocation('Asia/Kolkata');
  tz.TZDateTime at(int day, int hour) =>
      tz.TZDateTime(kolkata, 2027, 1, day, hour);

  late _Scheduler scheduler;
  late DateTime now;
  late String? user;
  late bool enabled;
  late int asked;
  late Future<bool> Function(String) holiday;
  final behind = forecast(ForecastOutlook.behind);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    scheduler = _Scheduler();
    now = at(1, 15);
    user = 'a';
    enabled = true;
    asked = 0;
    holiday = (_) async => false;
  });

  /// A new one is a cold start: only what was saved carries over.
  PlacementWarnings start() => PlacementWarnings(
    currentUserId: () => user,
    loadHolidayWithoutPrep: (id) => holiday(id),
    remindersEnabled: () async => enabled,
    askPermissionOnce: () async => asked++,
    scheduler: scheduler,
    clock: () => now,
  );

  DateTime? warningAt() => scheduler.pending[placementWarningId]?.at;
  DateTime? quietAt() => scheduler.pending[placementQuietId]?.at;

  test('a loaded forecast schedules both, and asks for permission', () async {
    await start().forecastLoaded('a', behind);
    expect(warningAt(), at(2, 11));
    expect(quietAt(), at(9, 11));
    expect(asked, greaterThan(0));
  });

  test('no warning, no permission prompt', () async {
    await start().forecastLoaded('a', forecast(ForecastOutlook.safe));
    expect(scheduler.pending.keys, {placementQuietId});
    expect(asked, 0);
  });

  test('a better forecast cancels the warning', () async {
    final w = start();
    await w.forecastLoaded('a', behind);
    await w.forecastLoaded('a', forecast(ForecastOutlook.likely));
    expect(scheduler.pending.keys, {placementQuietId});
  });

  test('opening the app moves the quiet reminder, also offline', () async {
    await start().forecastLoaded('a', forecast(ForecastOutlook.likely));
    expect(quietAt(), at(9, 11));
    holiday = (_) async => throw Exception('offline');
    now = at(5, 15);
    await start().recompute();
    expect(quietAt(), at(13, 11));
  });

  test('once the warning rang, the next waits a week', () async {
    await start().forecastLoaded('a', behind);
    now = at(3, 15);
    await start().recompute();
    expect(warningAt(), at(9, 11));
    expect(quietAt(), at(16, 11));
  });

  test('the weekly limit outlives a sign-out', () async {
    final w = start();
    await w.forecastLoaded('a', behind);
    now = at(3, 15);
    await w.clear();
    await w.forecastLoaded('a', behind);
    expect(warningAt(), at(9, 11));
  });

  group('holiday without prep', () {
    test('cancels both, and ending it brings them back', () async {
      final w = start();
      await w.forecastLoaded('a', behind);
      holiday = (_) async => true;
      await w.recompute();
      expect(scheduler.pending, isEmpty);
      holiday = (_) async => false;
      await w.recompute();
      expect(scheduler.pending.keys, placementWarningIds);
    });

    test('never read: nothing; last answer used when offline', () async {
      holiday = (_) async => throw Exception('offline');
      await start().forecastLoaded('a', behind);
      expect(scheduler.pending, isEmpty);

      holiday = (_) async => true;
      await start().recompute();
      holiday = (_) async => throw Exception('offline');
      await start().recompute();
      expect(scheduler.pending, isEmpty);
    });

    test('an older, slower answer does not replace a newer one', () async {
      final slow = Completer<bool>();
      holiday = (_) => slow.future;
      final w = start();
      final first = w.forecastLoaded('a', behind);
      await pumpEventQueue();
      holiday = (_) async => true;
      await w.recompute();
      slow.complete(false);
      await first;
      expect(scheduler.pending, isEmpty);
    });
  });

  group('sign-out and accounts', () {
    test('sign-out does not wait for the network, and wins', () async {
      await start().forecastLoaded('a', behind);
      final slow = Completer<bool>();
      holiday = (_) => slow.future;
      final w = start();
      final open = w.recompute();
      await pumpEventQueue();
      user = null;
      await w.clear();
      expect(scheduler.pending, isEmpty);
      slow.complete(false);
      await open;
      expect(scheduler.pending, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('placement_warnings_state'), isNull);
    });

    test('a forecast that loads after sign-out is dropped', () async {
      user = null;
      await start().forecastLoaded('a', behind);
      expect(scheduler.pending, isEmpty);
    });

    test('another account never keeps the last one\'s', () async {
      await start().forecastLoaded('a', behind);
      user = 'b'; // no sign-out event in between
      holiday = (_) async => throw Exception('offline');
      final w = start();
      await w.recompute();
      expect(scheduler.pending, isEmpty);
      await w.forecastLoaded('a', behind);
      expect(scheduler.pending, isEmpty);
    });

    test('follows the auth events', () async {
      final events = StreamController<AuthState>();
      final w = start();
      await w.forecastLoaded('a', behind);
      final sub = syncPlacementWarningsWithAuth(events.stream, w);
      user = null;
      events.add(const AuthState(AuthChangeEvent.signedOut, null));
      await pumpEventQueue();
      expect(scheduler.pending, isEmpty);
      scheduler.pending[placementWarningId] = null; // left by an older run
      events.add(const AuthState(AuthChangeEvent.initialSession, null));
      await pumpEventQueue();
      expect(scheduler.pending, isEmpty);
      await sub.cancel();
      await events.close();
    });
  });

  test('the Reminders switch turns them off and on', () async {
    final w = start();
    await w.forecastLoaded('a', behind);
    final reminders = DeadlineReminders(
      loadGates: () async => [],
      isSignedIn: () => true,
      scheduler: FakeScheduler(),
    );
    late Future<void> done;
    reminders.onEnabledChanged = () => done = w.recompute();
    enabled = false;
    await reminders.setEnabled(false);
    await done;
    expect(scheduler.pending, isEmpty);
    enabled = true;
    await reminders.setEnabled(true);
    await done;
    expect(scheduler.pending.keys, placementWarningIds);
  });

  test('one that could not be scheduled does not count as shown', () async {
    scheduler.failing = true;
    await start().forecastLoaded('a', behind);
    scheduler.failing = false;
    now = at(3, 15);
    await start().recompute();
    expect(warningAt(), at(4, 11));
  });

  test('other notifications are left alone', () async {
    scheduler.pending.addAll({7000: null, 7100: null, 9001: null});
    final w = start();
    await w.forecastLoaded('a', behind);
    await w.clear();
    expect(scheduler.pending.keys, {7000, 7100, 9001});
  });

  group('reading the holiday', () {
    Future<bool> read(List<Map<String, dynamic>> rows, [List<Uri>? urls]) {
      final client = SupabaseClient(
        'http://localhost',
        'key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          urls?.add(request.url);
          return http.Response(
            jsonEncode(rows),
            200,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }),
      );
      addTearDown(client.dispose);
      return loadHolidayWithoutPrep(client, 'a');
    }

    test('only an open one without prep counts', () async {
      final urls = <Uri>[];
      expect(await read([], urls), isFalse);
      expect(
        await read([
          {'keep_prep': true},
        ]),
        isFalse,
      );
      expect(
        await read([
          {'keep_prep': false},
        ]),
        isTrue,
      );
      expect(urls.single.path, endsWith('/student_holidays'));
      expect(urls.single.queryParameters['user_id'], 'eq.a');
      expect(urls.single.queryParameters['ended_on'], 'is.null');
    });
  });

  testWidgets('Home hands over each forecast that loads, not failures', (
    tester,
  ) async {
    var failing = false;
    var loads = 0;
    late WidgetRef ref;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          placementWarningsProvider.overrideWithValue(start()),
          signedInUserIdProvider.overrideWith(_SignedIn.new),
          placementForecastProvider.overrideWith((ref, id) async {
            loads++;
            if (failing) throw Exception('offline');
            return behind;
          }),
        ],
        child: PlacementWarningsListener(
          child: Consumer(
            builder: (_, r, _) {
              ref = r;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(scheduler.pending.keys, placementWarningIds);
    expect(loads, 1);

    scheduler.pending.clear();
    failing = true;
    ref.invalidate(placementForecastProvider);
    await tester.pumpAndSettle();
    expect(loads, 2);
    expect(scheduler.pending, isEmpty);
  });
}
