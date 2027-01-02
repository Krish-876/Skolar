import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz_data;

import 'package:Skolar/features/deadline_reminders/deadline_reminders.dart';
import 'package:Skolar/features/focus_session/services/focus_notification_service.dart';
import 'package:Skolar/features/study_setup/domain/entities/upcoming_event.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';
import 'package:Skolar/features/study_setup/presentation/widgets/gate_sheet.dart';
import 'package:Skolar/features/study_setup/presentation/widgets/upcoming_events_card.dart';

import '../study_setup/fake_server.dart';
import 'deadline_reminders_test.dart' show FakeScheduler;

final _today = DateTime(2026, 3, 10, 14);

Map<String, dynamic> _gateRow(String date) => {
  'id': 'g-1',
  'title': 'Hostel form',
  'kind': 'form',
  'due_date': date,
  'lead_days': 7,
  'source_url': null,
  'checked_on': null,
};

/// Records what the UI asks of the reminders.
class _Spy extends DeadlineReminders {
  final calls = <String>[];
  _Spy(FakeScheduler scheduler)
    : super(
        loadGates: () async => [],
        isSignedIn: () => true,
        scheduler: scheduler,
      );

  @override
  Future<void> reschedule() async {
    calls.add('reschedule');
  }

  @override
  Future<void> askPermissionOnce() async {
    calls.add('ask');
  }
}

Future<void> _pump(
  WidgetTester tester,
  FakeServer s,
  DeadlineReminders r,
) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(
          body: SingleChildScrollView(child: UpcomingEventsCard()),
        ),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        studySetupDataSourceProvider.overrideWithValue(s.dataSource),
        setupClockProvider.overrideWithValue(() => _today),
        deadlineRemindersProvider.overrideWithValue(r),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tapVisible(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(tz_data.initializeTimeZones);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Reminders switch', () {
    testWidgets('is on by default; off clears them and is saved', (
      tester,
    ) async {
      final scheduler = FakeScheduler();
      final s = FakeServer()..gateRows = [_gateRow('2026-03-24')];
      final reminders = DeadlineReminders(
        loadGates: s.dataSource.getOpenGates,
        isSignedIn: () => true,
        scheduler: scheduler,
      );
      await _pump(tester, s, reminders);

      expect(find.text('Reminders'), findsOneWidget);
      expect(
        find.text('Deadlines, weekly check-in and placement warnings'),
        findsOneWidget,
      );
      final toggle = find.byType(Switch);
      expect(tester.widget<Switch>(toggle).value, isTrue);

      scheduler.pending[7000] = null; // something already scheduled
      await tester.tap(toggle);
      await tester.pumpAndSettle();

      expect(tester.widget<Switch>(toggle).value, isFalse);
      expect(scheduler.pending, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('deadline_reminders_enabled'), isFalse);
    });

    testWidgets('shows the saved choice', (tester) async {
      SharedPreferences.setMockInitialValues({
        'deadline_reminders_enabled': false,
      });
      await _pump(tester, FakeServer(), _Spy(FakeScheduler()));
      expect(find.text('Reminders'), findsOneWidget); // on the empty card too
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    });
  });

  group('notifications off', () {
    late FakeScheduler scheduler;
    late DeadlineReminders reminders;
    late FakeServer server;

    setUp(() {
      scheduler = FakeScheduler()..allowed = false;
      server = FakeServer()..gateRows = [_gateRow('2026-03-24')];
      reminders = DeadlineReminders(
        loadGates: server.dataSource.getOpenGates,
        isSignedIn: () => true,
        scheduler: scheduler,
      );
    });

    const offText = 'Notifications are off for Skolar';
    const settingsText = 'Turn them on in your phone settings.';
    final allow = find.widgetWithText(TextButton, 'Allow');

    Future<void> resume(WidgetTester tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
    }

    testWidgets('allowed: nothing is shown', (tester) async {
      scheduler.allowed = true;
      await _pump(tester, server, reminders);
      expect(find.text(offText), findsNothing);
      expect(allow, findsNothing);
    });

    testWidgets('cannot tell: nothing is shown', (tester) async {
      scheduler.allowed = null;
      await _pump(tester, server, reminders);
      expect(find.text(offText), findsNothing);
    });

    testWidgets('off: says so under the switch, with Allow', (tester) async {
      await _pump(tester, server, reminders);
      expect(find.text(offText), findsOneWidget);
      expect(allow, findsOneWidget);
      expect(find.text(settingsText), findsNothing);
      // Under the switch, not above it.
      expect(
        tester.getTopLeft(find.text(offText)).dy,
        greaterThan(tester.getTopLeft(find.text('Reminders')).dy),
      );
      expect(scheduler.permissionRequests, 0); // not asked unprompted
    });

    testWidgets('also on the empty card', (tester) async {
      await _pump(tester, FakeServer(), reminders);
      expect(find.text('Set exam dates'), findsOneWidget);
      expect(find.text(offText), findsOneWidget);
    });

    testWidgets('Allow asks; once granted the note goes', (tester) async {
      scheduler.grants = true;
      await _pump(tester, server, reminders);
      await tester.tap(allow);
      await tester.pumpAndSettle();
      expect(scheduler.permissionRequests, 1);
      expect(find.text(offText), findsNothing);
    });

    testWidgets('refused: points to the phone settings instead', (
      tester,
    ) async {
      await _pump(tester, server, reminders);
      await tester.tap(allow);
      await tester.pumpAndSettle();
      expect(scheduler.permissionRequests, 1);
      expect(find.text(offText), findsOneWidget);
      expect(find.text(settingsText), findsOneWidget);
      expect(allow, findsNothing);
    });

    testWidgets('a resume after turning them on in settings clears it', (
      tester,
    ) async {
      await _pump(tester, server, reminders);
      await tester.tap(allow);
      await tester.pumpAndSettle();
      expect(find.text(settingsText), findsOneWidget);

      await resume(tester); // still off: same advice
      expect(find.text(settingsText), findsOneWidget);

      scheduler.allowed = true; // changed in the phone settings
      await resume(tester);
      expect(find.text(offText), findsNothing);
    });

    testWidgets('a resume after turning them off shows it', (tester) async {
      scheduler.allowed = true;
      await _pump(tester, server, reminders);
      expect(find.text(offText), findsNothing);
      scheduler.allowed = false;
      await resume(tester);
      expect(find.text(offText), findsOneWidget);
      expect(allow, findsOneWidget);
    });

    testWidgets('reminders switched off: no note', (tester) async {
      await _pump(tester, server, reminders);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(find.text(offText), findsNothing);
      expect(scheduler.permissionRequests, 0); // turning off never asks
    });

    testWidgets('turning the switch on asks, and the answer shows', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'deadline_reminders_enabled': false,
      });
      await _pump(tester, server, reminders);
      expect(find.text(offText), findsNothing);

      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(scheduler.permissionRequests, 1);
      expect(find.text(settingsText), findsOneWidget); // refused
    });

    testWidgets('turning the switch on when allowed does not ask', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'deadline_reminders_enabled': false,
      });
      scheduler.allowed = true;
      await _pump(tester, server, reminders);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(scheduler.permissionRequests, 0);
      expect(find.text(offText), findsNothing);
    });
  });

  group('the deadline sheet', () {
    Future<_Spy> openSheet(
      WidgetTester tester,
      FakeServer s, {
      StudentGate? gate,
    }) async {
      final spy = _Spy(FakeScheduler());
      await _pump(tester, s, spy);
      final context = tester.element(find.byType(UpcomingEventsCard));
      showGateSheet(context, gate: gate);
      await tester.pumpAndSettle();
      return spy;
    }

    final existing = StudentGate.fromRow(_gateRow('2026-03-24'));

    testWidgets('saving asks for permission, then reschedules', (tester) async {
      final s = FakeServer();
      final spy = await openSheet(tester, s, gate: existing);
      await _tapVisible(tester, find.text('Save'));
      expect(spy.calls, ['ask', 'reschedule']);
    });

    testWidgets('marking done reschedules without asking', (tester) async {
      final spy = await openSheet(tester, FakeServer(), gate: existing);
      await _tapVisible(tester, find.text('Mark done'));
      expect(spy.calls, ['reschedule']);
    });

    testWidgets('deleting reschedules without asking', (tester) async {
      final spy = await openSheet(tester, FakeServer(), gate: existing);
      await _tapVisible(tester, find.text('Delete'));
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      expect(spy.calls, ['reschedule']);
    });

    testWidgets('a failed save changes no reminders', (tester) async {
      final s = FakeServer()..failing = true;
      final spy = await openSheet(tester, s, gate: existing);
      await _tapVisible(tester, find.text('Save'));
      expect(spy.calls, isEmpty);
    });
  });

  test('focus cancelAll leaves the reminders scheduled', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    await FocusNotificationService.cancelAll();

    expect(calls.map((c) => c.method), everyElement('cancel'));
    expect(calls.map((c) => (c.arguments as Map)['id']), [9001, 9002]);
    expect(reminderIds.intersection({9001, 9002}), isEmpty);
  });
}
