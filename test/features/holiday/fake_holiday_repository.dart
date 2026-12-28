import 'package:Skolar/features/holiday/data/holiday_repository.dart';
import 'package:Skolar/features/holiday/domain/holiday.dart';

/// Holidays in memory, following the rules of start_holiday and end_holiday.
class InMemoryHolidayRepository implements HolidayRepository {
  InMemoryHolidayRepository({Holiday? open, DateTime? today})
    : _today = today ?? DateTime(2026, 12, 28) {
    if (open != null) holidays.add(open);
  }

  final DateTime _today;
  final holidays = <Holiday>[];
  final started = <HolidayChoice>[];
  int ended = 0;

  /// Set to make the next start or end fail with this.
  HolidayException? failNext;

  @override
  Future<Holiday?> current() async {
    for (final h in holidays) {
      if (h.isOn) return h;
    }
    return null;
  }

  @override
  Future<List<Holiday>> since(DateTime from) async => [
    for (final h in holidays)
      if (h.endedOn == null || h.endedOn!.isAfter(from)) h,
  ];

  @override
  Future<Holiday> start(HolidayChoice choice) async {
    if (failNext case final e?) {
      failNext = null;
      throw e;
    }
    if (await current() != null) {
      throw const HolidayException(
        'Holiday mode is already on.',
        code: 'HD001',
      );
    }
    started.add(choice);
    final h = Holiday(
      id: 'h${holidays.length + 1}',
      startedOn: _today,
      keepPrep: choice.keepPrep,
      prepMinutesPerWeek: choice.prepMinutesPerWeek,
      exams: choice.exams,
    );
    holidays.add(h);
    return h;
  }

  @override
  Future<void> end() async {
    if (failNext case final e?) {
      failNext = null;
      throw e;
    }
    final open = await current();
    if (open == null) {
      throw const HolidayException(
        'Holiday mode is already off.',
        code: 'HD002',
      );
    }
    ended++;
    holidays.remove(open);
    // Turned off the day it started: as if it never happened.
    if (open.startedOn.isBefore(_today)) {
      holidays.add(
        Holiday(
          id: open.id,
          startedOn: open.startedOn,
          endedOn: _today,
          keepPrep: open.keepPrep,
          prepMinutesPerWeek: open.prepMinutesPerWeek,
          exams: open.exams,
        ),
      );
    }
  }
}
