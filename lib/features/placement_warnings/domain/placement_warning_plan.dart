import 'package:timezone/timezone.dart' as tz;

import 'package:Skolar/features/deadline_reminders/domain/reminder_plan.dart'
    show PlannedReminder;
import 'package:Skolar/features/placement/domain/placement_forecast.dart';

/// Placement notifications ring at this hour, local time: clear of deadline
/// reminders (9:00) and the weekly check-in (Sunday 18:00).
const placementWarningHour = 11;

/// The quiet reminder comes this many days after the app was last opened,
/// and two placement notifications are always at least this far apart.
const placementWarningGapDays = 7;

/// Outside the deadline reminder ids (7000-7100) and the focus ones
/// (9001, 9002), so none of them cancels another.
const placementWarningId = 7200;
const placementQuietId = 7201;
const placementWarningIds = {placementWarningId, placementQuietId};

const placementWarningTitle = 'Placement prep';
const placementQuietTitle = 'One small next step';

/// A topic longer than this is named without its length: "about 300 min" is
/// not a small step.
const _longestStepMinutes = 60;

/// The part of the last loaded forecast the notifications need.
class SavedForecast {
  final ForecastOutlook outlook;

  /// e.g. "Arrays, about 25 min"; null when the forecast names no topic.
  final String? step;

  const SavedForecast({required this.outlook, this.step});

  factory SavedForecast.of(PlacementForecast forecast) => SavedForecast(
    outlook: forecast.outlook,
    step: forecast.nextTopic == null ? null : _stepText(forecast.nextTopic!),
  );

  static SavedForecast? fromJson(Object? json) {
    if (json is! Map) return null;
    final step = json['step'];
    return SavedForecast(
      outlook:
          ForecastOutlook.values.asNameMap()[json['outlook']] ??
          ForecastOutlook.unknown,
      step: step is String ? step : null,
    );
  }

  Map<String, dynamic> toJson() => {'outlook': outlook.name, 'step': step};
}

String _stepText(NextTopic topic) {
  final confirm = topic.confirm;
  final name = confirm == null ? topic.name : 'try "${confirm.title}"';
  final minutes = confirm?.minutes ?? topic.minutes;
  return minutes > 0 && minutes <= _longestStepMinutes
      ? '$name, about $minutes min'
      : name;
}

/// What the warning says, or null when [forecast] is no reason for one. It
/// speaks of the last check: the phone cannot know what changed since.
String? placementWarningText(SavedForecast forecast) {
  final standing = switch (forecast.outlook) {
    ForecastOutlook.behind =>
      'At your last check, placement prep was behind for the next gate.',
    ForecastOutlook.atRisk =>
      'At your last check, placement prep looked tight for the next gate.',
    _ => null,
  };
  if (standing == null) return null;
  final step = forecast.step;
  return step == null ? standing : '$standing Next step: $step.';
}

/// The quiet reminder, or null when there is no step to suggest.
String? placementQuietText(SavedForecast forecast) =>
    forecast.step == null || forecast.outlook == ForecastOutlook.done
    ? null
    : "When you're ready: ${forecast.step}.";

/// The placement notifications to have scheduled when the app is open at
/// [now]; every other placement notification is to be cancelled.
///
/// - The warning: tomorrow, when the last forecast was tight or behind. One
///   already planned ([plannedWarningAt]) keeps its time, so that opening the
///   app every day does not push it back for ever.
/// - The quiet reminder: [placementWarningGapDays] after now. Opening the app
///   plans it again, so it only rings when the app stays closed.
///
/// Both wait until [placementWarningGapDays] after the last one shown
/// ([lastShownAt]) and after each other. None without a forecast, during a
/// holiday without prep, or when it is not known whether there is one
/// ([holidayWithoutPrep] null).
List<PlannedReminder> planPlacementWarnings({
  required SavedForecast? forecast,
  required bool? holidayWithoutPrep,
  required tz.TZDateTime now,
  DateTime? lastShownAt,
  DateTime? plannedWarningAt,
}) {
  if (forecast == null || holidayWithoutPrep != false) return const [];
  final location = now.location;

  tz.TZDateTime? warningAt;
  final warning = placementWarningText(forecast);
  if (warning != null) {
    warningAt = tz.TZDateTime(
      location,
      now.year,
      now.month,
      now.day + 1,
      placementWarningHour,
    );
    if (lastShownAt != null) {
      warningAt = _later(
        warningAt,
        _gapAfter(tz.TZDateTime.from(lastShownAt, location)),
      );
    }
    if (plannedWarningAt != null) {
      final planned = tz.TZDateTime.from(plannedWarningAt, location);
      // In a new time zone it may no longer be 11:00: then plan it afresh.
      if (planned.isAfter(now) &&
          planned.isBefore(warningAt) &&
          planned.hour == placementWarningHour) {
        warningAt = planned;
      }
    }
  }

  final quiet = placementQuietText(forecast);
  var quietAt = _gapAfter(now);
  if (warningAt != null) quietAt = _later(quietAt, _gapAfter(warningAt));

  return [
    if (warning != null)
      PlannedReminder(
        id: placementWarningId,
        at: warningAt!,
        title: placementWarningTitle,
        body: warning,
      ),
    if (quiet != null)
      PlannedReminder(
        id: placementQuietId,
        at: quietAt,
        title: placementQuietTitle,
        body: quiet,
      ),
  ];
}

tz.TZDateTime _later(tz.TZDateTime a, tz.TZDateTime b) => a.isAfter(b) ? a : b;

/// The first [placementWarningHour] at least [placementWarningGapDays]
/// calendar days after [time]. Calendar days, so a DST change shifts nothing.
tz.TZDateTime _gapAfter(tz.TZDateTime time) {
  final ringsThatDay = !DateTime.utc(
    0,
    1,
    1,
    time.hour,
    time.minute,
    time.second,
  ).isAfter(DateTime.utc(0, 1, 1, placementWarningHour));
  return tz.TZDateTime(
    time.location,
    time.year,
    time.month,
    time.day + placementWarningGapDays + (ringsThatDay ? 0 : 1),
    placementWarningHour,
  );
}
