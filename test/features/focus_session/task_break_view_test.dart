import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/task_list_tile.dart';
import 'package:Skolar/features/focus_session/widgets/task_break_view.dart';

const _task = DashboardTask(
  id: 'task-a',
  title: 'Revise heaps',
  subject: 'Algorithms',
  timerDuration: Duration(minutes: 45),
);

const _other = DashboardTask(
  id: 'task-b',
  title: 'Lab report',
  subject: 'Physics',
  timerDuration: Duration(minutes: 30),
);

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  test('progress label', () {
    expect(taskProgressLabel(25 * 60, 45 * 60), '25 of 45 min');
    expect(taskProgressLabel(0, 30 * 60), '0 of 30 min');
  });

  group('task list tile', () {
    testWidgets('saved blocks: "25 of 45 min", and a tap resumes', (
      tester,
    ) async {
      DashboardTask? started;
      await tester.pumpWidget(
        _wrap(
          TaskListTile(
            task: _task,
            savedSeconds: 25 * 60,
            onStart: (t) => started = t,
          ),
        ),
      );
      expect(find.text('25 of 45 min'), findsOneWidget);
      await tester.tap(find.text('Revise heaps'));
      expect(started?.id, 'task-a');
    });

    testWidgets('no saved blocks: just the timer length', (tester) async {
      await tester.pumpWidget(_wrap(const TaskListTile(task: _task)));
      expect(find.text('45m'), findsOneWidget);
      expect(find.textContaining(' of '), findsNothing);
    });

    testWidgets('a task from an earlier day says so', (tester) async {
      const carried = DashboardTask(
        id: 'task-c',
        title: 'Old task',
        subject: 'Maths',
        timerDuration: Duration(minutes: 45),
        carriedOver: true,
      );
      await tester.pumpWidget(
        _wrap(const TaskListTile(task: carried, savedSeconds: 25 * 60)),
      );
      expect(find.text('From an earlier day'), findsOneWidget);
      expect(find.text('25 of 45 min'), findsOneWidget);
    });
  });

  group('break view', () {
    Future<List<String>> pump(
      WidgetTester tester, {
      int breakLeft = 299,
      DashboardTask? suggestion,
    }) async {
      final taps = <String>[];
      await tester.pumpWidget(
        _wrap(
          TaskBreakView(
            taskTitle: 'Revise heaps',
            savedSeconds: 25 * 60,
            plannedSeconds: 45 * 60,
            nextBlockSeconds: 20 * 60,
            breakSecondsLeft: breakLeft,
            onNextBlock: () => taps.add('next'),
            onStop: () => taps.add('stop'),
            suggestion: suggestion,
            onSwitch: () => taps.add('switch'),
            onDismissSuggestion: () => taps.add('dismiss'),
          ),
        ),
      );
      return taps;
    }

    testWidgets('shows progress and the break; next block only on a tap', (
      tester,
    ) async {
      final taps = await pump(tester);
      expect(find.text('25 of 45 min'), findsOneWidget);
      expect(find.text('04:59'), findsOneWidget);
      expect(find.text('Start next block (20 min)'), findsOneWidget);
      expect(taps, isEmpty);
      await tester.tap(find.byKey(const Key('task-break-next')));
      await tester.tap(find.byKey(const Key('task-break-stop')));
      expect(taps, ['next', 'stop']);
    });

    testWidgets('after the break it waits for the tap', (tester) async {
      await pump(tester, breakLeft: 0);
      expect(find.text('Break over'), findsOneWidget);
      expect(find.byKey(const Key('task-break-next')), findsOneWidget);
    });

    testWidgets('a suggestion can be taken or dismissed', (tester) async {
      final taps = await pump(tester, suggestion: _other);
      expect(find.byKey(const Key('task-break-suggestion')), findsOneWidget);
      expect(find.text('Lab report'), findsOneWidget);
      await tester.tap(find.byKey(const Key('task-break-switch')));
      await tester.tap(find.byKey(const Key('task-break-dismiss')));
      expect(taps, ['switch', 'dismiss']);
    });

    testWidgets('no suggestion: no card', (tester) async {
      await pump(tester);
      expect(find.byKey(const Key('task-break-suggestion')), findsNothing);
    });
  });

  test('topic key: study topic first, else the topic text', () {
    const linked = DashboardTask(
      id: 'x',
      title: 't',
      subject: 'OS',
      timerDuration: Duration(minutes: 25),
      studyTopicId: 'st-1',
    );
    expect(linked.topicKey, 'study:st-1');
    expect(_task.topicKey, 'topic:algorithms');
    const sameText = DashboardTask(
      id: 'y',
      title: 'u',
      subject: ' algorithms ',
      timerDuration: Duration(minutes: 25),
    );
    expect(sameText.topicKey, _task.topicKey);
  });
}
