// fake_async ships with flutter_test; it is not a direct dependency.
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/features/focus_session/controllers/exit_grace_period.dart';
import 'package:Skolar/features/focus_session/controllers/focus_timer_controller.dart';
import 'package:Skolar/features/focus_session/controllers/local_task_timer.dart';
import 'package:Skolar/features/focus_session/controllers/task_blocks.dart';
import 'package:Skolar/features/focus_session/data/models/pending_completion.dart';
import 'package:Skolar/features/focus_session/services/task_timer_store.dart';

class _Time {
  Duration now = Duration.zero;
  void advance(Duration d) => now += d;
}

class _FakeClock implements ElapsedClock {
  _FakeClock(this._time);
  final _Time _time;
  Duration _accumulated = Duration.zero;
  Duration? _mark;

  @override
  void start() => _mark ??= _time.now;

  @override
  void stop() {
    if (_mark != null) {
      _accumulated += _time.now - _mark!;
      _mark = null;
    }
  }

  @override
  void reset() {
    _accumulated = Duration.zero;
    if (_mark != null) _mark = _time.now;
  }

  @override
  Duration get elapsed =>
      _accumulated + (_mark == null ? Duration.zero : _time.now - _mark!);
}

const _store = TaskTimerStore();
const _min = 60;

/// A 45-minute task: blocks of 25 and 20 minutes.
const _planned = 45 * _min;

/// Monday 29 Dec 2026, 09:00 local.
final _monday = DateTime(2026, 12, 29, 9);

/// One device "process": a timer for task-a over a fake monotonic clock and a
/// wall clock that starts at [start].
class _Device {
  _Device({required DateTime start, TaskProgress? progress})
    : wall = start,
      timer = null {
    timer = LocalTaskTimer(
      taskId: 'task-a',
      plannedSeconds: _planned,
      progress: progress,
      store: _store,
      clockFactory: () => _FakeClock(time),
      now: () => wall,
      newId: () => 'uuid-a',
    );
  }

  final time = _Time();
  DateTime wall;
  LocalTaskTimer? timer;
  LocalTaskTimer get t => timer!;

  void elapse(Duration d) {
    wall = wall.add(d);
    time.advance(d);
  }

  /// Runs the next block to its end and saves it.
  Future<BlockResult?> runBlock() async {
    await t.start();
    elapse(Duration(seconds: t.blockSeconds));
    return t.finishBlock();
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LocalTaskTimer.debugResetRecovery();
  });

  group('block lengths', () {
    test('25-minute blocks; a last piece under 10 minutes is merged', () {
      expect(taskBlockSeconds, 25 * _min);
      expect(taskBlockMergeBelowSeconds, 10 * _min);
      expect(taskBlockPlan(25 * _min), [25 * _min]);
      expect(taskBlockPlan(30 * _min), [30 * _min]);
      expect(taskBlockPlan(34 * _min), [34 * _min]);
      expect(taskBlockPlan(35 * _min), [25 * _min, 10 * _min]);
      expect(taskBlockPlan(45 * _min), [25 * _min, 20 * _min]);
      expect(taskBlockPlan(55 * _min), [25 * _min, 30 * _min]);
      expect(taskBlockPlan(60 * _min), [25 * _min, 25 * _min, 10 * _min]);
      expect(taskBlockPlan(10 * _min), [10 * _min]);
    });

    test('the break is the Pomodoro break: 5 minutes', () {
      expect(taskBreakSeconds, FocusTimerController.pomodoroBreakDuration);
      expect(taskBreakSeconds, 5 * _min);
    });
  });

  group('saving blocks', () {
    test(
      'a finished block is saved on the device with one client id',
      () async {
        final d = _Device(start: _monday);
        expect(d.t.blockSeconds, 25 * _min);
        final r = await d.runBlock();

        expect(r!.completion, isNull);
        expect(r.savedSeconds, 25 * _min);
        expect(r.segment.startedAt, _monday.toUtc());
        final saved = await _store.loadProgress('task-a');
        expect(saved!.clientId, 'uuid-a');
        expect(saved.segments.single.seconds, 25 * _min);
        expect(await _store.loadActive(), isNull);
        expect(await _store.loadPending(), isEmpty);
        expect(d.t.blockSeconds, 20 * _min, reason: 'the next block');
      },
    );

    test('the last block queues the completion with every block', () async {
      final d = _Device(start: _monday);
      await d.runBlock();
      d.elapse(const Duration(minutes: 5)); // the break
      final r = await d.runBlock();

      final c = r!.completion!;
      expect(c.clientId, 'uuid-a');
      expect(c.durationSeconds, _planned);
      expect(c.startedAt, _monday.toUtc());
      expect(c.segments, [
        TaskSegment(startedAt: _monday.toUtc(), seconds: 25 * _min),
        TaskSegment(
          startedAt: _monday.add(const Duration(minutes: 30)).toUtc(),
          seconds: 20 * _min,
        ),
      ]);
      expect((await _store.loadPending()).single.segments, c.segments);
      expect(
        await _store.loadProgress('task-a'),
        isNull,
        reason: 'the blocks now live in the queued completion',
      );
    });

    test(
      'a block whose countdown fired early is discarded; earlier blocks stay',
      () async {
        final d = _Device(start: _monday);
        await d.runBlock();
        await d.t.start();
        d.elapse(const Duration(minutes: 19));
        expect(await d.t.finishBlock(), isNull);
        expect((await _store.loadProgress('task-a'))!.savedSeconds, 25 * _min);
        expect(d.t.savedSeconds, 25 * _min);
      },
    );
  });

  group('leaving and the app being killed', () {
    test('leaving during block 2 (past the grace period) keeps block 1', () {
      fakeAsync((async) {
        final d = _Device(start: _monday);
        final grace = ExitGracePeriod();
        d.runBlock();
        async.flushMicrotasks();

        d.t.start();
        d.elapse(const Duration(minutes: 12));
        // Minimized; not back within the grace period.
        d.t.leave();
        grace.start(() => d.t.reset());
        d.elapse(FocusTimerController.exitGracePeriod);
        async.elapse(FocusTimerController.exitGracePeriod);
        async.flushMicrotasks();

        expect(d.t.isRunning, isFalse);
        expect(d.t.savedSeconds, 25 * _min);
        expect(d.t.blockSeconds, 20 * _min, reason: 'block 2 starts over');
      });
    });

    test('after leaving, the saved block is still on the device', () async {
      final d = _Device(start: _monday);
      await d.runBlock();
      await d.t.start();
      d.elapse(const Duration(minutes: 12));
      d.t.leave();
      await d.t.reset(); // what the grace period does when it runs out

      final saved = await _store.loadProgress('task-a');
      expect(saved!.segments, hasLength(1));
      expect(saved.savedSeconds, 25 * _min);
      expect(await _store.loadActive(), isNull);
      expect(await _store.loadPending(), isEmpty);
    });

    test(
      'app killed during block 2: block 2 is discarded, block 1 kept',
      () async {
        final d = _Device(start: _monday);
        await d.runBlock();
        await d.t.start(); // block 2 running...
        d.elapse(const Duration(minutes: 7));
        // ...and the process dies. Next launch:
        LocalTaskTimer.debugResetRecovery();
        final interrupted = await LocalTaskTimer.recoverInterrupted(_store);

        expect(interrupted, (taskId: 'task-a', savedSeconds: 25 * _min));
        expect(await _store.loadActive(), isNull);
        final saved = await _store.loadProgress('task-a');
        expect(saved!.savedSeconds, 25 * _min);
        expect(saved.clientId, 'uuid-a');
      },
    );
  });

  group('resuming', () {
    test(
      'next day: resumes from the saved block with the same client id',
      () async {
        final monday = _Device(start: _monday);
        await monday.runBlock();

        // Tuesday, a new process, the task now planned for another day.
        final tuesday = _monday.add(const Duration(days: 1, hours: 2));
        final saved = await _store.loadProgress('task-a');
        final d = _Device(start: tuesday, progress: saved);
        expect(d.t.clientId, 'uuid-a');
        expect(d.t.savedSeconds, 25 * _min);
        expect(d.t.blockSeconds, 20 * _min);

        final c = (await d.runBlock())!.completion!;
        expect(c.clientId, 'uuid-a');
        expect(c.completedOn, '2026-12-30');
        expect(c.startedAt, _monday.toUtc(), reason: 'the first block');
        expect(c.durationSeconds, _planned);
        expect(c.segments!.map((s) => s.startedAt), [
          _monday.toUtc(),
          tuesday.toUtc(),
        ]);
      },
    );

    test('blocks that already cover a shortened timer complete it', () async {
      final progress = TaskProgress(
        taskId: 'task-a',
        clientId: 'uuid-a',
        segments: [
          TaskSegment(startedAt: _monday.toUtc(), seconds: 25 * _min),
          TaskSegment(
            startedAt: _monday.add(const Duration(minutes: 30)).toUtc(),
            seconds: 25 * _min,
          ),
        ],
      );
      await _store.saveProgress(progress);
      final d = _Device(
        start: _monday.add(const Duration(days: 1)),
        progress: progress,
      );
      expect(d.t.isCovered, isTrue);
      await d.t.start();
      expect(d.t.isRunning, isFalse, reason: 'nothing left to time');

      final c = await d.t.completeSaved();
      expect(c!.durationSeconds, 50 * _min);
      expect(c.segments, progress.segments);
      expect(await _store.loadProgress('task-a'), isNull);
      expect((await _store.loadPending()).single.clientId, 'uuid-a');
    });
  });

  group('blocks in a row on one topic', () {
    test(
      'counts same-topic blocks on one day; another topic or day resets',
      () async {
        expect(await _store.recordBlockTopic('study:os', '2026-12-29'), 1);
        expect(await _store.recordBlockTopic('study:os', '2026-12-29'), 2);
        expect(await _store.recordBlockTopic('study:os', '2026-12-29'), 3);
        expect(await _store.recordBlockTopic('topic:maths', '2026-12-29'), 1);
        expect(await _store.recordBlockTopic('study:os', '2026-12-29'), 1);
        expect(await _store.recordBlockTopic('study:os', '2026-12-30'), 1);
      },
    );
  });

  group('the store', () {
    test('progress of several tasks is kept apart and removed by id', () async {
      TaskProgress p(String id) => TaskProgress(
        taskId: id,
        clientId: 'c-$id',
        segments: [TaskSegment(startedAt: _monday.toUtc(), seconds: 60)],
      );
      await _store.saveProgress(p('a'));
      await _store.saveProgress(p('b'));
      expect(
        (await _store.loadAllProgress()).keys,
        unorderedEquals(['a', 'b']),
      );
      await _store.removeProgress(['a']);
      expect((await _store.loadAllProgress()).keys, ['b']);
    });

    test('a completion queued by an older app version has no segments', () {
      final old = PendingCompletion.fromJson({
        'taskId': 't',
        'clientId': 'c',
        'startedAt': '2026-12-21T09:00:00.000Z',
        'durationSeconds': 1500,
        'completedOn': '2026-12-21',
      });
      expect(old.segments, isNull);
      expect(old.toJson().containsKey('segments'), isFalse);
    });
  });
}
