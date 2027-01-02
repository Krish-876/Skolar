import 'dart:math' as math;

import 'package:timezone/timezone.dart' as tz;

import 'package:Skolar/features/study_setup/domain/entities/upcoming_event.dart';

/// Deadline reminders ring at this hour, local time.
const deadlineReminderHour = 9;

/// The weekly check-in rings on this weekday at this hour, local time.
const weeklyCheckInWeekday = DateTime.sunday;
const weeklyCheckInHour = 18;

/// iOS keeps at most 64 pending notifications per app; two are left for the
/// placement warnings (see placement_warnings).
const maxPendingReminders = 62;

/// How many ids deadline reminders may use. Stays 64 although fewer are
/// scheduled now: an older version may have left reminders under the last ids.
const _deadlineReminderIdCount = 64;

/// Deadline reminders take the ids from here, soonest first.
const firstDeadlineReminderId = 7000;
const weeklyCheckInId = 7100;

/// Every id a reminder can have. Focus notifications (9001, 9002) are not
/// among them, so the two never cancel each other.
final Set<int> reminderIds = {
  for (var i = 0; i < _deadlineReminderIdCount; i++)
    firstDeadlineReminderId + i,
  weeklyCheckInId,
};

const weeklyCheckInTitle = 'Weekly check-in';
const weeklyCheckInBody = 'Check in and plan your week';

/// One notification to schedule at [at] (local wall-clock time in its zone).
class PlannedReminder {
  final int id;
  final tz.TZDateTime at;
  final String title;
  final String body;

  /// Repeats every week at the same weekday and time.
  final bool weekly;

  const PlannedReminder({
    required this.id,
    required this.at,
    required this.title,
    required this.body,
    this.weekly = false,
  });

  @override
  bool operator ==(Object other) =>
      other is PlannedReminder &&
      other.id == id &&
      other.at == at &&
      other.title == title &&
      other.body == body &&
      other.weekly == weekly;

  @override
  int get hashCode => Object.hash(id, at, title, body, weekly);

  @override
  String toString() =>
      'PlannedReminder($id, $at, "$body"${weekly ? ', weekly' : ''})';
}

/// What to do with the reminders already scheduled.
sealed class ReminderAction {
  const ReminderAction();
}

/// Leave them as they are: the deadlines could not be loaded, and old
/// reminders beat none.
class KeepReminders extends ReminderAction {
  const KeepReminders();
}

/// Make [reminders] the whole set: schedule each, cancel every other
/// reminder id. Empty clears them all.
class ReplaceReminders extends ReminderAction {
  final List<PlannedReminder> reminders;
  const ReplaceReminders(this.reminders);
}

/// The reminders for a student, given the current state of things.
///
/// [gates] are the open deadlines, null if they failed to load. Each gets a
/// reminder at [deadlineReminderHour] on the day it enters its lead-days
/// window and on the day before it closes, one only if those are the same
/// day; times not after [now] are dropped. A weekly check-in is added. Of
/// them all, only the soonest [limit] are kept. Times are in [now]'s zone.
ReminderAction planReminders({
  required bool signedIn,
  required bool enabled,
  required List<StudentGate>? gates,
  required tz.TZDateTime now,
  int limit = maxPendingReminders,
}) {
  if (!signedIn || !enabled) return const ReplaceReminders([]);
  if (gates == null) return const KeepReminders();

  final location = now.location;
  final candidates =
      <({tz.TZDateTime at, String title, String body, bool weekly})>[];

  final seen = <String>{};
  for (final gate in gates) {
    if (gate.id != null && !seen.add(gate.id!)) continue;
    // Plain calendar arithmetic, so a DST change cannot shift a day.
    final due = DateTime.utc(
      gate.dueDate.year,
      gate.dueDate.month,
      gate.dueDate.day,
    );
    final daysBefore = {math.max(gate.leadDays, 0), 1};
    for (final days in daysBefore) {
      final day = due.subtract(Duration(days: days));
      final at = tz.TZDateTime(
        location,
        day.year,
        day.month,
        day.day,
        deadlineReminderHour,
      );
      if (!at.isAfter(now)) continue;
      candidates.add((
        at: at,
        title: 'Upcoming deadline',
        body: deadlineReminderText(gate.title, days, due),
        weekly: false,
      ));
    }
  }

  candidates.add((
    at: nextWeeklyCheckIn(now),
    title: weeklyCheckInTitle,
    body: weeklyCheckInBody,
    weekly: true,
  ));

  // Stable sort: same-time reminders keep the order the gates came in.
  final indexed = candidates.indexed.toList()
    ..sort((a, b) {
      final byTime = a.$2.at.compareTo(b.$2.at);
      return byTime != 0 ? byTime : a.$1.compareTo(b.$1);
    });

  var nextId = firstDeadlineReminderId;
  return ReplaceReminders([
    for (final (_, c) in indexed.take(math.max(limit, 0)))
      PlannedReminder(
        id: c.weekly ? weeklyCheckInId : nextId++,
        at: c.at,
        title: c.title,
        body: c.body,
        weekly: c.weekly,
      ),
  ]);
}

/// e.g. "GSoC proposal closes in 7 days (20 Jan)".
String deadlineReminderText(String title, int daysLeft, DateTime due) {
  final when = switch (daysLeft) {
    0 => 'today',
    1 => 'tomorrow',
    _ => 'in $daysLeft days',
  };
  return '${title.trim()} closes $when (${due.day} ${_months[due.month - 1]})';
}

// Spelt out so the text never depends on the device's locale data.
const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// The first [weeklyCheckInWeekday] at [weeklyCheckInHour] after [now], in
/// [now]'s zone.
tz.TZDateTime nextWeeklyCheckIn(tz.TZDateTime now) {
  for (var i = 0; ; i++) {
    final at = tz.TZDateTime(
      now.location,
      now.year,
      now.month,
      now.day + i,
      weeklyCheckInHour,
    );
    if (at.weekday == weeklyCheckInWeekday && at.isAfter(now)) return at;
  }
}

/// Reminder ids in [pending] that [plan] no longer uses: the ones to cancel.
/// Ids that are not reminder ids (focus notifications) are never included.
Set<int> staleReminderIds(Iterable<int> pending, List<PlannedReminder> plan) {
  final kept = {for (final r in plan) r.id};
  return {
    for (final id in pending)
      if (reminderIds.contains(id) && !kept.contains(id)) id,
  };
}
