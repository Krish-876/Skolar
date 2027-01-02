import 'package:Skolar/core/errors/either.dart';
import 'package:Skolar/core/errors/failures.dart';
import 'package:Skolar/features/dashboard/presentation/providers/streak_celebration_provider.dart';
import 'package:Skolar/features/holiday/domain/holiday.dart';
import 'package:Skolar/features/holiday/presentation/providers/holiday_providers.dart';
import 'package:Skolar/features/study_setup/domain/entities/study_setup.dart';
import 'package:Skolar/features/study_setup/domain/repositories/study_setup_repository.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_holiday_repository.dart';

class _Setup extends Fake implements StudySetupRepository {
  @override
  Future<Either<Failure, WeekMinutes?>> getStudyMinutes() async =>
      Right({for (var d = 1; d <= 7; d++) d: 60});
}

class _Store extends Fake implements StreakCelebrationStore {
  String? shown;

  @override
  Future<String?> lastShownOn() async => shown;

  @override
  Future<void> markShown(String day) async => shown = day;
}

Future<bool> _claim({Holiday? open}) {
  final container = ProviderContainer(
    overrides: [
      studySetupRepositoryProvider.overrideWithValue(_Setup()),
      streakCelebrationStoreProvider.overrideWithValue(_Store()),
      holidayRepositoryProvider.overrideWithValue(
        InMemoryHolidayRepository(open: open),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container
      .read(streakCelebrationProvider)
      .claim(day: '2026-12-28', tasksBefore: const [], finishedTaskId: 't1');
}

void main() {
  test('no streak page on a holiday day: the streak does not grow', () async {
    expect(await _claim(), isTrue);
    expect(
      await _claim(
        open: Holiday(
          id: 'h',
          startedOn: DateTime(2026, 12, 26),
          keepPrep: false,
        ),
      ),
      isFalse,
    );
  });

  test('a holiday starting tomorrow does not count today', () async {
    expect(
      await _claim(
        open: Holiday(
          id: 'h',
          startedOn: DateTime(2026, 12, 29),
          keepPrep: false,
        ),
      ),
      isTrue,
    );
  });
}
