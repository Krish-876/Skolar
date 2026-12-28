import 'package:Skolar/features/dashboard/domain/repositories/week_plan_repository.dart';
import 'package:Skolar/features/dashboard/presentation/providers/week_plan_provider.dart';
import 'package:Skolar/features/holiday/data/holiday_repository.dart';
import 'package:Skolar/features/holiday/domain/holiday.dart';
import 'package:Skolar/features/holiday/presentation/providers/holiday_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../dashboard/week_plan_fixtures.dart';
import 'fake_holiday_repository.dart';

class MemoryReplanStore implements HolidayReplanStore {
  bool pending = false;

  @override
  Future<bool> isPending() async => pending;

  @override
  Future<void> setPending(bool value) async => pending = value;
}

class _World {
  final holidays = InMemoryHolidayRepository();
  final plans = FakeWeekPlanRepository();
  final store = MemoryReplanStore();
  bool synced = true;
  int homeReloads = 0;
  late final container = ProviderContainer(
    overrides: [
      holidayRepositoryProvider.overrideWithValue(holidays),
      holidayReplanStoreProvider.overrideWithValue(store),
      weekPlanRepositoryProvider.overrideWithValue(plans),
      weekPlanSyncProvider.overrideWithValue(() async => synced),
      weekPlanAfterSaveProvider.overrideWithValue(() async => homeReloads++),
      weekPlanClockProvider.overrideWithValue(() => DateTime(2026, 12, 28, 9)),
      weekPlanIdProvider.overrideWithValue(() => 'req-1'),
    ],
  );

  HolidayActions get actions => container.read(holidayActionsProvider);
}

const _prep = HolidayChoice(
  keepPrep: true,
  prepHoursPerWeek: 6,
  exams: {'e1': true},
);

void main() {
  test('starting saves, replans the week and reloads Home', () async {
    final w = _World();
    final result = await w.actions.start(_prep);
    expect(w.holidays.started.single.prepMinutesPerWeek, 360);
    expect(w.plans.calls, hasLength(1));
    expect(w.plans.calls.single.dryRun, isFalse);
    expect(w.plans.calls.single.requestId, 'req-1');
    expect(w.homeReloads, 1);
    expect(w.store.pending, isFalse);
    expect(result.replan, HolidayReplan.done);
    expect(result.message, 'Holiday mode is on. Your week has been replanned.');
    expect((await w.container.read(currentHolidayProvider.future))!.isOn, true);
  });

  test(
    'Nova unreachable: the holiday stays saved, the plan updates later',
    () async {
      final w = _World();
      w.plans.onSave = () => failWith(WeekPlanErrorKind.offline);
      final result = await w.actions.start(_prep);
      expect(w.holidays.started, hasLength(1));
      expect(result.replan, HolidayReplan.later);
      expect(result.message, contains('it will update later'));
      expect(w.store.pending, isTrue);
      expect(w.homeReloads, 1, reason: 'Home still shows the holiday');
    },
  );

  test('completions still waiting to sync: no replan yet, later', () async {
    final w = _World()..synced = false;
    final result = await w.actions.start(_prep);
    expect(w.plans.calls, isEmpty);
    expect(result.replan, HolidayReplan.later);
    expect(w.store.pending, isTrue);
  });

  test('Home opening repeats a replan that did not get through', () async {
    final w = _World();
    final retry = w.container.read(holidayReplanRetryProvider);
    await retry();
    expect(w.plans.calls, isEmpty, reason: 'nothing pending');

    w.store.pending = true;
    await retry();
    expect(w.plans.calls, hasLength(1));
    expect(w.store.pending, isFalse);
  });

  test('ending replans too', () async {
    final w = _World();
    await w.actions.start(_prep);
    final result = await w.actions.end();
    expect(w.holidays.ended, 1);
    expect(w.plans.calls, hasLength(2));
    expect(
      result.message,
      'Holiday mode is off. Your week has been replanned.',
    );
    expect(await w.container.read(currentHolidayProvider.future), isNull);
  });

  test('a refused change replans nothing', () async {
    final w = _World();
    w.holidays.failNext = const HolidayException('No.', code: '42501');
    await expectLater(w.actions.start(_prep), throwsA(isA<HolidayException>()));
    expect(w.plans.calls, isEmpty);
    expect(w.homeReloads, 0);
  });
}
