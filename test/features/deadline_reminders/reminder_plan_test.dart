import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'package:Skolar/features/deadline_reminders/domain/reminder_plan.dart';
import 'package:Skolar/features/study_setup/domain/entities/upcoming_event.dart';

late tz.Location kolkata;
late tz.Location newYork;

StudentGate gate(
  String due, {
  String id = 'g-1',
  String title = 'GSoC proposal',
  int leadDays = 7,
}) => StudentGate(
  id: id,
  title: title,
  kind: GateKind.proposal,
  dueDate: DateTime.parse(due),
  leadDays: leadDays,
);

tz.TZDateTime at(
  tz.Location l,
  int y,
  int m,
  int d, [
  int h = 0,
  int min = 0,
]) => tz.TZDateTime(l, y, m, d, h, min);

List<PlannedReminder> plan(
  List<StudentGate> gates,
  tz.TZDateTime now, {
  int limit = maxPendingReminders,
}) {
  final action = planReminders(
    signedIn: true,
    enabled: true,
    gates: gates,
    now: now,
    limit: limit,
  );
  return (action as ReplaceReminders).reminders;
}

/// The deadline reminders only, without the weekly check-in.
List<PlannedReminder> deadlines(List<PlannedReminder> all) => [
  for (final r in all)
    if (!r.weekly) r,
];

void main() {
  setUpAll(() {
    tz_data.initializeTimeZones();
    kolkata = tz.getLocation('Asia/Kolkata');
    newYork = tz.getLocation('America/New_York');
  });

  // Friday 1 Jan 2027, 10:00 in India.
  tz.TZDateTime jan1() => at(kolkata, 2027, 1, 1, 10);

  group('deadline reminders', () {
    test('one when the window opens and one the day before, at 9:00', () {
      final reminders = deadlines(plan([gate('2027-01-20')], jan1()));
      expect(reminders, [
        PlannedReminder(
          id: firstDeadlineReminderId,
          at: at(kolkata, 2027, 1, 13, 9),
          title: 'Upcoming deadline',
          body: 'GSoC proposal closes in 7 days (20 Jan)',
        ),
        PlannedReminder(
          id: firstDeadlineReminderId + 1,
          at: at(kolkata, 2027, 1, 19, 9),
          title: 'Upcoming deadline',
          body: 'GSoC proposal closes tomorrow (20 Jan)',
        ),
      ]);
    });

    test('a one-day window gives a single reminder, not two', () {
      final reminders = deadlines(
        plan([gate('2027-01-20', leadDays: 1)], jan1()),
      );
      expect(reminders.map((r) => r.at), [at(kolkata, 2027, 1, 19, 9)]);
      expect(reminders.single.body, 'GSoC proposal closes tomorrow (20 Jan)');
    });

    test('no warning days: on the day itself and the day before', () {
      final reminders = deadlines(
        plan([gate('2027-01-20', leadDays: 0)], jan1()),
      );
      expect(reminders.map((r) => (r.at, r.body)), [
        (at(kolkata, 2027, 1, 19, 9), 'GSoC proposal closes tomorrow (20 Jan)'),
        (at(kolkata, 2027, 1, 20, 9), 'GSoC proposal closes today (20 Jan)'),
      ]);
    });

    test('a window crossing a month or year end counts calendar days', () {
      final reminders = deadlines(
        plan([gate('2027-03-01', leadDays: 30)], jan1()),
      );
      expect(reminders.map((r) => r.at), [
        at(kolkata, 2027, 1, 30, 9),
        at(kolkata, 2027, 2, 28, 9),
      ]);
      expect(reminders.first.body, 'GSoC proposal closes in 30 days (1 Mar)');
    });

    test('the title is trimmed', () {
      final reminders = deadlines(
        plan([gate('2027-01-20', title: '  Hostel form ')], jan1()),
      );
      expect(reminders.first.body, 'Hostel form closes in 7 days (20 Jan)');
    });
  });

  group('times already past are skipped', () {
    final g = gate('2027-01-20');

    test('the window opened earlier today: only the day-before one', () {
      final reminders = deadlines(plan([g], at(kolkata, 2027, 1, 13, 9, 1)));
      expect(reminders.map((r) => r.at), [at(kolkata, 2027, 1, 19, 9)]);
      expect(reminders.single.id, firstDeadlineReminderId);
    });

    test('a minute before 9:00 still counts as upcoming', () {
      final reminders = deadlines(plan([g], at(kolkata, 2027, 1, 13, 8, 59)));
      expect(reminders, hasLength(2));
    });

    test('exactly 9:00 is not after now, so it is skipped', () {
      final reminders = deadlines(plan([g], at(kolkata, 2027, 1, 19, 9)));
      expect(reminders, isEmpty);
    });

    test('a missed deadline has no reminders', () {
      final reminders = deadlines(plan([gate('2026-12-20')], jan1()));
      expect(reminders, isEmpty);
    });

    test('a deadline added inside its window still gets the day before', () {
      final reminders = deadlines(
        plan([gate('2027-01-04', leadDays: 14)], jan1()),
      );
      expect(reminders.map((r) => r.body), [
        'GSoC proposal closes tomorrow (4 Jan)',
      ]);
    });
  });

  group('changes', () {
    final a = gate('2027-01-20', id: 'a', title: 'A');
    final b = gate('2027-01-25', id: 'b', title: 'B');

    test('planning twice gives the same ids: nothing is doubled', () {
      expect(plan([a, b], jan1()), plan([a, b], jan1()));
      final ids = [
        for (final r in plan([a, b], jan1())) r.id,
      ];
      expect(ids.toSet(), hasLength(ids.length));
    });

    test('an edited date moves its reminders, with no leftovers', () {
      final before = plan([a], jan1());
      final edited = gate('2027-02-10', id: 'a', title: 'A');
      final after = plan([edited], jan1());

      expect(deadlines(after).map((r) => r.at), [
        at(kolkata, 2027, 2, 3, 9),
        at(kolkata, 2027, 2, 9, 9),
      ]);
      expect(
        deadlines(after).every((r) => r.body.contains('(10 Feb)')),
        isTrue,
      );
      // Same number of reminders: the old ids are reused, so none is stale.
      expect(staleReminderIds(before.map((r) => r.id), after), isEmpty);
    });

    test('an edited title changes the text under the same ids', () {
      final after = plan([gate('2027-01-20', id: 'a', title: 'A2')], jan1());
      expect(deadlines(after).map((r) => r.id), [7000, 7001]);
      expect(deadlines(after).first.body, startsWith('A2 closes'));
    });

    test('a shorter lead time drops the merged reminder', () {
      final before = plan([gate('2027-01-20', id: 'a', leadDays: 3)], jan1());
      final after = plan([gate('2027-01-20', id: 'a', leadDays: 1)], jan1());
      expect(deadlines(before), hasLength(2));
      expect(deadlines(after), hasLength(1));
      expect(staleReminderIds(before.map((r) => r.id), after), {7001});
    });

    for (final change in ['marked done', 'deleted']) {
      test('a deadline $change loses its reminders', () {
        // Done and deleted gates are simply no longer among the open ones.
        final before = plan([a, b], jan1());
        final after = plan([b], jan1());

        expect(deadlines(before), hasLength(4));
        expect(deadlines(after).map((r) => r.body), [
          'B closes in 7 days (25 Jan)',
          'B closes tomorrow (25 Jan)',
        ]);
        expect(staleReminderIds(before.map((r) => r.id), after), {7002, 7003});
      });
    }

    test('the last deadline gone leaves only the weekly check-in', () {
      final before = plan([a], jan1());
      final after = plan([], jan1());
      expect(after.single.weekly, isTrue);
      expect(staleReminderIds(before.map((r) => r.id), after), {7000, 7001});
    });

    test('the same gate twice is reminded once', () {
      expect(deadlines(plan([a, a], jan1())), hasLength(2));
    });
  });

  group('when nothing is scheduled', () {
    final gates = [gate('2027-01-20')];

    test('signed out: clears them all', () {
      final action = planReminders(
        signedIn: false,
        enabled: true,
        gates: gates,
        now: jan1(),
      );
      expect((action as ReplaceReminders).reminders, isEmpty);
    });

    test('sign-out cancels every reminder but no focus notification', () {
      final pending = [7000, 7001, 7005, weeklyCheckInId, 9001, 9002];
      expect(staleReminderIds(pending, const []), {
        7000,
        7001,
        7005,
        weeklyCheckInId,
      });
    });

    test('switched off: clears them all', () {
      final action = planReminders(
        signedIn: true,
        enabled: false,
        gates: gates,
        now: jan1(),
      );
      expect((action as ReplaceReminders).reminders, isEmpty);
    });

    test('deadlines failed to load: keeps what is scheduled', () {
      final action = planReminders(
        signedIn: true,
        enabled: true,
        gates: null,
        now: jan1(),
      );
      expect(action, isA<KeepReminders>());
    });

    test('signed out wins over a failed load', () {
      final action = planReminders(
        signedIn: false,
        enabled: true,
        gates: null,
        now: jan1(),
      );
      expect(action, isA<ReplaceReminders>());
    });
  });

  group('weekly check-in', () {
    test('next Sunday at 18:00, repeating', () {
      final weekly = plan([], jan1()).single;
      expect(weekly.id, weeklyCheckInId);
      expect(weekly.at, at(kolkata, 2027, 1, 3, 18));
      expect(weekly.at.weekday, DateTime.sunday);
      expect(weekly.weekly, isTrue);
      expect(weekly.body, 'Check in and plan your week');
    });

    test('on Sunday before 18:00 it is today; at 18:00 next week', () {
      expect(
        nextWeeklyCheckIn(at(kolkata, 2027, 1, 3, 17, 59)),
        at(kolkata, 2027, 1, 3, 18),
      );
      expect(
        nextWeeklyCheckIn(at(kolkata, 2027, 1, 3, 18)),
        at(kolkata, 2027, 1, 10, 18),
      );
    });
  });

  group('iOS limit', () {
    // 40 gates, two reminders each, a day apart: 80 plus the weekly one.
    final many = [
      for (var i = 0; i < 40; i++)
        gate(
          '2027-${(2 + i ~/ 28).toString().padLeft(2, '0')}-${(1 + i % 28).toString().padLeft(2, '0')}',
          id: 'g$i',
          title: 'Gate $i',
          leadDays: 20,
        ),
    ];

    test('keeps the soonest 62, with unique reminder ids', () {
      final all = plan(many, jan1(), limit: 1000);
      final kept = plan(many, jan1());

      expect(all, hasLength(81));
      expect(kept, hasLength(maxPendingReminders));
      final soonest = [...all]..sort((a, b) => a.at.compareTo(b.at));
      expect(
        kept.map((r) => r.at),
        soonest.take(maxPendingReminders).map((r) => r.at),
      );
      final latestKept = kept
          .map((r) => r.at)
          .reduce((a, b) => a.isAfter(b) ? a : b);
      for (final dropped in soonest.skip(maxPendingReminders)) {
        expect(dropped.at.isBefore(latestKept), isFalse);
      }
      final ids = kept.map((r) => r.id).toSet();
      expect(ids, hasLength(maxPendingReminders));
      expect(reminderIds.containsAll(ids), isTrue);
      // The check-in is within a week, so it is among the soonest.
      expect(kept.where((r) => r.weekly), hasLength(1));
    });

    test('the ids an older version used (64) can still be cancelled', () {
      expect(staleReminderIds([7062, 7063], const []), {7062, 7063});
    });

    test('ids are handed out soonest first', () {
      final kept = deadlines(plan(many, jan1()));
      for (var i = 1; i < kept.length; i++) {
        expect(kept[i].id, kept[i - 1].id + 1);
        expect(kept[i].at.isBefore(kept[i - 1].at), isFalse);
      }
    });
  });

  group('time zone', () {
    test('9:00 local in each zone, so the instants differ', () {
      final g = [gate('2027-01-20')];
      final india = deadlines(plan(g, at(kolkata, 2027, 1, 1)));
      final us = deadlines(plan(g, at(newYork, 2027, 1, 1)));

      expect(india.first.at.hour, 9);
      expect(us.first.at.hour, 9);
      expect(india.first.at.location, kolkata);
      expect(us.first.at.location, newYork);
      // 9:00 IST is 03:30 UTC; 9:00 EST is 14:00 UTC.
      expect(india.first.at.toUtc(), DateTime.utc(2027, 1, 13, 3, 30));
      expect(us.first.at.toUtc(), DateTime.utc(2027, 1, 13, 14));
    });

    test('a daylight-saving change keeps 9:00 on the clock', () {
      // US clocks go forward on Sunday 14 Mar 2027.
      final reminders = deadlines(
        plan([gate('2027-03-15', leadDays: 2)], at(newYork, 2027, 3, 1)),
      );
      expect(reminders.map((r) => (r.at.day, r.at.hour)), [(13, 9), (14, 9)]);
      expect(reminders.map((r) => r.at.toUtc().hour), [14, 13]);
    });

    test('"now" is judged in the same zone', () {
      // 08:30 in India is 03:00 UTC: the 9:00 IST reminder is still ahead.
      final now = tz.TZDateTime.from(DateTime.utc(2027, 1, 13, 3), kolkata);
      expect(deadlines(plan([gate('2027-01-20')], now)), hasLength(2));
    });
  });

  test('reminder text', () {
    final due = DateTime(2027, 1, 20);
    expect(
      deadlineReminderText('GSoC proposal', 7, due),
      'GSoC proposal closes in 7 days (20 Jan)',
    );
    expect(deadlineReminderText('X', 1, due), 'X closes tomorrow (20 Jan)');
    expect(deadlineReminderText('X', 0, due), 'X closes today (20 Jan)');
    expect(
      deadlineReminderText('X', 2, DateTime(2027, 12, 5)),
      'X closes in 2 days (5 Dec)',
    );
  });
}
