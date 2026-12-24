import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/providers/streak_celebration_provider.dart';

DashboardTask _task(String id, {bool completed = false}) => DashboardTask(
  id: id,
  title: id,
  subject: 'DSA',
  timerDuration: const Duration(minutes: 25),
  completed: completed,
);

void main() {
  group('isFirstTaskOfDay', () {
    test('first when no other task is done yet', () {
      expect(isFirstTaskOfDay([_task('a'), _task('b')], 'a'), isTrue);
    });

    test('not first once another task was done today', () {
      expect(
        isFirstTaskOfDay([_task('a', completed: true), _task('b')], 'b'),
        isFalse,
      );
    });

    test('the finished task itself already marked done still counts', () {
      expect(isFirstTaskOfDay([_task('a', completed: true)], 'a'), isTrue);
    });

    test('an unknown plan counts as first', () {
      expect(isFirstTaskOfDay(null, 'a'), isTrue);
    });
  });

  group('isRestDay', () {
    final wednesday = DateTime(2026, 12, 23);

    test('a 0-minute weekday is a rest day', () {
      expect(isRestDay({DateTime.wednesday: 0}, wednesday), isTrue);
    });

    test('a weekday with minutes is not', () {
      expect(isRestDay({DateTime.wednesday: 60}, wednesday), isFalse);
    });

    test('unknown targets mean no rest days', () {
      expect(isRestDay(null, wednesday), isFalse);
      expect(isRestDay({}, wednesday), isFalse);
    });
  });
}
