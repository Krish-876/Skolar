import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'package:Skolar/features/deadline_reminders/deadline_reminders.dart';
import 'package:Skolar/features/placement/domain/placement.dart';
import 'package:Skolar/features/placement/domain/placement_forecast.dart';
import 'package:Skolar/features/placement_warnings/domain/placement_warning_plan.dart';

PlacementForecast forecast(
  ForecastOutlook outlook, {
  int minutes = 25,
  ConfirmProblem? confirm,
  bool topic = true,
}) => PlacementForecast(
  outlook: outlook,
  gate: null,
  weeksToGate: null,
  topicsLeft: 3,
  placementHoursPerWeek: null,
  hoursPerWeekNeeded: null,
  nextTopic: topic
      ? NextTopic(
          id: 't',
          name: 'Arrays',
          track: 'dsa',
          trackState: TrackState.active,
          minutes: minutes,
          confirm: confirm,
        )
      : null,
);

void main() {
  tz_data.initializeTimeZones();
  final kolkata = tz.getLocation('Asia/Kolkata');
  tz.TZDateTime at(int day, int hour, [int minute = 0]) =>
      tz.TZDateTime(kolkata, 2027, 1, day, hour, minute);

  Map<int, PlannedReminder> plan(
    ForecastOutlook outlook, {
    tz.TZDateTime? now,
    bool? holiday = false,
    DateTime? lastShown,
    DateTime? planned,
    bool topic = true,
  }) => {
    for (final r in planPlacementWarnings(
      forecast: SavedForecast.of(forecast(outlook, topic: topic)),
      holidayWithoutPrep: holiday,
      now: now ?? at(1, 15),
      lastShownAt: lastShown,
      plannedWarningAt: planned,
    ))
      r.id: r,
  };

  group('which are planned', () {
    for (final outlook in ForecastOutlook.values) {
      test('$outlook', () {
        final warns =
            outlook == ForecastOutlook.atRisk ||
            outlook == ForecastOutlook.behind;
        expect(plan(outlook).keys, {
          if (warns) placementWarningId,
          if (outlook != ForecastOutlook.done) placementQuietId,
        });
      });
    }

    test('without a next topic: the warning only', () {
      final p = plan(ForecastOutlook.behind, topic: false);
      expect(p.keys, {placementWarningId});
      expect(
        p[placementWarningId]!.body,
        'At your last check, placement prep was behind for the next gate.',
      );
    });

    test('none in a holiday without prep, or when that is not known', () {
      expect(plan(ForecastOutlook.behind, holiday: true), isEmpty);
      expect(plan(ForecastOutlook.behind, holiday: null), isEmpty);
    });

    test('none without a forecast', () {
      expect(
        planPlacementWarnings(
          forecast: null,
          holidayWithoutPrep: false,
          now: at(1, 15),
        ),
        isEmpty,
      );
    });
  });

  group('when', () {
    test('the warning is tomorrow at 11, the quiet one a week after it', () {
      final p = plan(ForecastOutlook.behind);
      expect(p[placementWarningId]!.at, at(2, 11));
      expect(p[placementQuietId]!.at, at(9, 11));
    });

    test('quiet: the first 11:00 at least 7 days after the open', () {
      DateTime quiet(tz.TZDateTime now) =>
          plan(ForecastOutlook.likely, now: now)[placementQuietId]!.at;
      expect(quiet(at(1, 9)), at(8, 11));
      expect(quiet(at(1, 11)), at(8, 11));
      expect(quiet(at(1, 11, 1)), at(9, 11));
    });

    test('a planned warning keeps its time when the app is opened again', () {
      final p = plan(ForecastOutlook.atRisk, now: at(2, 9), planned: at(2, 11));
      expect(p[placementWarningId]!.at, at(2, 11));
    });

    test('one planned in another time zone moves to 11:00 here', () {
      final p = plan(ForecastOutlook.atRisk, now: at(2, 9), planned: at(2, 14));
      expect(p[placementWarningId]!.at, at(3, 11));
    });

    test('a planned time far ahead (the clock was changed) is not kept', () {
      final p = plan(ForecastOutlook.atRisk, planned: at(30, 11));
      expect(p[placementWarningId]!.at, at(2, 11));
    });

    test('at least a week after the last one shown, and apart', () {
      final p = plan(
        ForecastOutlook.behind,
        now: at(3, 15),
        lastShown: at(2, 11),
      );
      expect(p[placementWarningId]!.at, at(9, 11));
      expect(p[placementQuietId]!.at, at(16, 11));
    });

    test('opening every day for a month: never two within a week', () {
      final rung = <tz.TZDateTime>[];
      var pending = <PlannedReminder>[];
      for (var day = 1; day <= 28; day++) {
        final now = at(day, 15);
        rung.addAll(pending.map((r) => r.at).where((t) => t.isBefore(now)));
        pending = planPlacementWarnings(
          forecast: SavedForecast.of(forecast(ForecastOutlook.behind)),
          holidayWithoutPrep: false,
          now: now,
          lastShownAt: rung.lastOrNull,
          plannedWarningAt: pending
              .where((r) => r.id == placementWarningId)
              .firstOrNull
              ?.at,
        );
      }
      expect(rung, [at(2, 11), at(9, 11), at(16, 11), at(23, 11)]);
    });

    test('stays at 11:00 across a DST change', () {
      final ny = tz.getLocation('America/New_York'); // changes on 14 March
      final p = planPlacementWarnings(
        forecast: SavedForecast.of(forecast(ForecastOutlook.behind)),
        holidayWithoutPrep: false,
        now: tz.TZDateTime(ny, 2027, 3, 10, 10),
      );
      expect(p.first.at, tz.TZDateTime(ny, 2027, 3, 11, 11));
      expect(p.last.at, tz.TZDateTime(ny, 2027, 3, 18, 11));
    });
  });

  group('wording', () {
    String body(PlacementForecast f, int id) => planPlacementWarnings(
      forecast: SavedForecast.of(f),
      holidayWithoutPrep: false,
      now: at(1, 15),
    ).singleWhere((r) => r.id == id).body;

    test('behind and tight are told apart, as of the last check', () {
      expect(
        body(forecast(ForecastOutlook.behind), placementWarningId),
        'At your last check, placement prep was behind for the next gate. '
        'Next step: Arrays, about 25 min.',
      );
      expect(
        body(forecast(ForecastOutlook.atRisk), placementWarningId),
        'At your last check, placement prep looked tight for the next gate. '
        'Next step: Arrays, about 25 min.',
      );
    });

    test('quiet: one step, and nothing about being away', () {
      expect(
        body(forecast(ForecastOutlook.behind), placementQuietId),
        "When you're ready: Arrays, about 25 min.",
      );
    });

    test('a long or unknown length is left out', () {
      for (final minutes in [0, 61]) {
        expect(
          body(
            forecast(ForecastOutlook.likely, minutes: minutes),
            placementQuietId,
          ),
          "When you're ready: Arrays.",
        );
      }
    });

    test('a likely known topic is its one problem', () {
      const problem = ConfirmProblem(title: 'Two Sum', url: 'u', minutes: 15);
      expect(
        body(
          forecast(ForecastOutlook.likely, confirm: problem),
          placementQuietId,
        ),
        'When you\'re ready: try "Two Sum", about 15 min.',
      );
    });
  });

  test('ids are apart from the reminder and focus ids', () {
    expect(
      placementWarningIds.intersection({...reminderIds, 9001, 9002}),
      isEmpty,
    );
    expect(maxPendingReminders + placementWarningIds.length, 64);
  });
}
