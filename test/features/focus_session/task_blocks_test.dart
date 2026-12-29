// fake_async ships with flutter_test; it is not a direct dependency.
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Comes with shared_preferences; used to make writes fail.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:Skolar/features/focus_session/controllers/exit_grace_period.dart';
import 'package:Skolar/features/focus_session/controllers/focus_timer_controller.dart';
import 'package:Skolar/features/focus_session/controllers/local_task_timer.dart';
import 'package:Skolar/features/focus_session/controllers/task_blocks.dart';
import 'package:Skolar/features/focus_session/data/models/pending_completion.dart';
import 'package:Skolar/features/focus_session/services/pending_completion_sync.dart';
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

/// Prefs whose writes report failure (setString returns false) while
/// [failing] is set, like a full disk.
class _FlakyPrefs extends InMemorySharedPreferencesStore {
  _FlakyPrefs() : super.empty();
  bool failing = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (failing) return false;
    return super.setValue(valueType, key, value);
  }
}

_FlakyPrefs _useFlakyPrefs() {
  final prefs = _FlakyPrefs();
  SharedPreferences.setMockInitialValues({}); // drops the cached instance
  SharedPreferencesStorePlatform.instance = prefs;
  return prefs;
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
  _Device({
    required DateTime start,
    TaskProgress? progress,
    int plannedSeconds = _planned,
  }) : wall = start,
       timer = null {
    timer = LocalTaskTimer(
      taskId: 'task-a',
      plannedSeconds: plannedSeconds,
      progress: progress,
      store: _store,
      clockFactory: () => _FakeClock(time),
      now: () => wall,
      // The task's client id first, then one id per saved block.
      newId: () => _ids++ == 0 ? 'uuid-a' : 'block-${_ids - 1}',
    );
  }

  int _ids = 0;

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
        TaskSegment(
          startedAt: _monday.toUtc(),
          seconds: 25 * _min,
          day: '2026-12-29',
        ),
        TaskSegment(
          startedAt: _monday.add(const Duration(minutes: 30)).toUtc(),
          seconds: 20 * _min,
          day: '2026-12-29',
        ),
      ]);
      expect((await _store.loadPending()).single.segments, c.segments);
      expect(
        (await _store.loadProgress('task-a'))!.segments,
        c.segments,
        reason: 'kept, with the last block, until the server accepts it',
      );
    });

    test('every saved block is queued to be reported on its own', () async {
      final d = _Device(start: _monday);
      final first = await d.runBlock();
      expect((await _store.loadBlocks()).map((b) => (b.blockId, b.taskId)), [
        ('block-1', 'task-a'),
      ]);
      expect((await _store.loadBlocks()).single.segment, first!.segment);
      d.elapse(const Duration(minutes: 5));
      await d.runBlock();
      // The last block is queued too: if it reaches the server after the
      // completion, the server already has it and counts it once.
      expect((await _store.loadBlocks()).map((b) => b.blockId), [
        'block-1',
        'block-2',
      ]);
    });

    test('a block saved before days were recorded loads and sends none', () {
      final old = TaskSegment.fromJson({
        'started_at': '2026-12-28T09:00:00.000Z',
        'seconds': 1500,
      });
      expect(old.day, isNull);
      expect(old.toJson(), {
        'started_at': '2026-12-28T09:00:00.000Z',
        'seconds': 1500,
      });
      final withDay = TaskSegment.fromJson({
        ...old.toJson(),
        'day': '2026-12-28',
      });
      expect(withDay.day, '2026-12-28');
      expect(withDay, isNot(old));
      expect(
        PendingBlock.fromJson(
          PendingBlock(blockId: 'b', taskId: 't', segment: withDay).toJson(),
        ).segment,
        withDay,
      );
    });

    test('a block counts on the local day it ended', () async {
      // Starts at 23:50 on 29 Dec, ends at 00:15 on 30 Dec.
      final d = _Device(start: DateTime(2026, 12, 29, 23, 50));
      final r = await d.runBlock();
      expect(r!.segment.day, '2026-12-30');
      expect((await _store.loadBlocks()).single.segment.day, '2026-12-30');
      expect(
        (await _store.loadProgress('task-a'))!.segments.single.day,
        '2026-12-30',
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
      expect(
        (await _store.loadProgress('task-a'))!.segments,
        progress.segments,
      );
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
  group('saving can fail', () {
    test(
      'a write that returns false is not "saved"; a retry saves it',
      () async {
        final prefs = _useFlakyPrefs();
        final d = _Device(start: _monday);
        await d.t.start();
        d.elapse(const Duration(minutes: 25));
        prefs.failing = true;
        final r = await d.t.finishBlock();

        expect(r!.saved, isFalse);
        expect(r.completion, isNull);
        expect(d.t.hasUnsavedBlock, isTrue);
        expect(d.t.savedSeconds, 25 * _min, reason: 'held in memory');
        await d.t.start();
        expect(
          d.t.isRunning,
          isFalse,
          reason: 'no new block while one is unsaved',
        );
        await expectLater(d.t.retrySave(), throwsA(isA<Exception>()));
        expect(d.t.hasUnsavedBlock, isTrue);

        prefs.failing = false;
        expect(await d.t.retrySave(), isNull);
        expect(d.t.hasUnsavedBlock, isFalse);
        final saved = await _store.loadProgress('task-a');
        expect(saved!.clientId, 'uuid-a');
        expect(saved.savedSeconds, 25 * _min);
      },
    );

    test('a block is reported on its own only once it is saved', () async {
      final prefs = _useFlakyPrefs();
      final d = _Device(start: _monday);
      await d.t.start();
      d.elapse(const Duration(minutes: 25));
      prefs.failing = true;
      expect((await d.t.finishBlock())!.saved, isFalse);
      prefs.failing = false;
      expect(
        await _store.loadBlocks(),
        isEmpty,
        reason: 'the student may still leave without it',
      );

      await d.t.retrySave();
      final reported = await _store.loadBlocks();
      expect(reported.single.taskId, 'task-a');
      expect(reported.single.segment.seconds, 25 * _min);
    });

    test(
      'the last block: a failed queue write is retried into the completion',
      () async {
        final prefs = _useFlakyPrefs();
        final d = _Device(start: _monday);
        await d.runBlock();
        d.elapse(const Duration(minutes: 5));
        await d.t.start();
        d.elapse(const Duration(minutes: 20));
        prefs.failing = true;
        final r = await d.t.finishBlock();
        expect(r!.saved, isFalse);
        expect(r.completion, isNull);

        prefs.failing = false;
        final c = await d.t.retrySave();
        expect(c!.durationSeconds, _planned);
        expect(c.segments, hasLength(2));
        expect((await _store.loadPending()).single.clientId, 'uuid-a');
        expect((await _store.loadProgress('task-a'))!.segments, hasLength(2));
      },
    );

    test(
      'unreadable saved blocks are an error, never "nothing saved"',
      () async {
        SharedPreferences.setMockInitialValues({
          'task_timer.progress': 'not json',
        });
        await expectLater(
          _store.loadProgress('task-a'),
          throwsA(isA<TaskTimerStorageException>()),
        );
        // A save would otherwise overwrite every task's blocks.
        final d = _Device(start: _monday);
        final r = await d.runBlock();
        expect(r!.saved, isFalse);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('task_timer.progress'), 'not json');
      },
    );

    test(
      'an interrupted block is still reported when blocks are unreadable',
      () async {
        SharedPreferences.setMockInitialValues({
          'task_timer.progress': 'not json',
        });
        await _store.saveActive(
          ActiveTaskTimer(
            taskId: 'task-a',
            clientId: 'uuid-a',
            startedAt: _monday.toUtc(),
            plannedSeconds: 25 * _min,
          ),
        );
        final r = await LocalTaskTimer.recoverInterrupted(_store);
        expect(r, (taskId: 'task-a', savedSeconds: 0));
      },
    );
  });

  test(
    "a late block never takes the task past the server's one-day limit",
    () async {
      // A 24-hour task with 23 h 45 min saved: the last block is 15 minutes.
      final d = _Device(
        start: _monday,
        progress: TaskProgress(
          taskId: 'task-a',
          clientId: 'uuid-a',
          segments: [
            TaskSegment(
              startedAt: _monday.subtract(const Duration(days: 2)).toUtc(),
              seconds: 85500,
            ),
          ],
        ),
        plannedSeconds: 86400,
      );
      expect(d.t.blockSeconds, 900);
      await d.t.start();
      d.elapse(const Duration(seconds: 1000)); // the countdown fired late
      final c = (await d.t.finishBlock())!.completion!;
      expect(c.segments!.last.seconds, 900);
      expect(c.durationSeconds, 86400);
      expect(
        c.durationSeconds,
        c.segments!.fold<int>(0, (sum, s) => sum + s.seconds),
      );
    },
  );

  group('saved blocks and the server\'s answer', () {
    Future<_Device> finishTask() async {
      final d = _Device(start: _monday);
      await d.runBlock();
      d.elapse(const Duration(minutes: 5));
      await d.runBlock();
      return d;
    }

    PendingCompletionSync sync(SendResult answer) =>
        PendingCompletionSync(_store, (_) async => answer);

    test('accepted: the saved blocks are forgotten', () async {
      await finishTask();
      final r = await sync(const SendResult.synced()).flush();
      expect(r.synced, hasLength(1));
      expect(await _store.loadProgress('task-a'), isNull);
      expect(await _store.loadPending(), isEmpty);
    });

    test('no answer: the saved blocks and the completion stay', () async {
      await finishTask();
      await sync(const SendResult.retry()).flush();
      expect((await _store.loadProgress('task-a'))!.rejected, isFalse);
      expect(await _store.loadPending(), hasLength(1));
    });

    test(
      'refused for good: the blocks are kept, marked, never resent',
      () async {
        await finishTask();
        final r = await sync(
          const SendResult.rejected('Latest block is more than 7 days ago'),
        ).flush();
        expect(r.rejected, hasLength(1));
        expect(await _store.loadPending(), isEmpty);
        final kept = (await _store.loadProgress('task-a'))!;
        expect(kept.savedSeconds, _planned);
        expect(kept.rejectedMessage, 'Latest block is more than 7 days ago');

        // Tapping the task again: nothing is queued, nothing starts.
        final again = _Device(start: _monday, progress: kept);
        expect(again.t.rejected, isTrue);
        expect(await again.t.completeSaved(), isNull);
        await again.t.start();
        expect(again.t.isRunning, isFalse);
        expect(await _store.loadPending(), isEmpty);

        // Starting over is the student's choice, and only then are they gone.
        await again.t.discardSaved();
        expect(await _store.loadProgress('task-a'), isNull);
      },
    );

    test(
      'a stale answer never forgets blocks saved after a start-over',
      () async {
        await finishTask();
        await _store.saveProgress(
          TaskProgress(
            taskId: 'task-a',
            clientId: 'uuid-new',
            segments: [TaskSegment(startedAt: _monday.toUtc(), seconds: 60)],
          ),
        );
        await sync(const SendResult.synced()).flush();
        expect((await _store.loadProgress('task-a'))!.clientId, 'uuid-new');
      },
    );

    test(
      'covered blocks whose queue write fails are kept for a retry',
      () async {
        final progress = TaskProgress(
          taskId: 'task-a',
          clientId: 'uuid-a',
          segments: [
            TaskSegment(startedAt: _monday.toUtc(), seconds: 50 * _min),
          ],
        );
        final prefs = _useFlakyPrefs();
        await _store.saveProgress(progress);
        final d = _Device(start: _monday, progress: progress);
        prefs.failing = true;
        await expectLater(
          d.t.completeSaved(),
          throwsA(isA<TaskTimerStorageException>()),
        );
        prefs.failing = false;
        expect((await _store.loadProgress('task-a'))!.savedSeconds, 50 * _min);
        expect((await d.t.completeSaved())!.durationSeconds, 50 * _min);
      },
    );
  });
}
