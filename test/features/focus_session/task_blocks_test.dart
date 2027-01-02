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
import 'package:Skolar/features/focus_session/services/pending_block_sync.dart';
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
/// [failing] is set, like a full disk; or only writes of keys containing
/// [failingKey].
class _FlakyPrefs extends InMemorySharedPreferencesStore {
  _FlakyPrefs() : super.empty();
  bool failing = false;
  String? failingKey;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (failing) return false;
    if (failingKey != null && key.contains(failingKey!)) return false;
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
      newId: () => 'uuid-a',
      newBlockId: () => 'block-${++_blocks}',
    );
  }

  static var _blocks = 0;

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
    _Device._blocks = 0;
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
        (await _store.loadProgress('task-a'))!.segments,
        c.segments,
        reason: 'kept, with the last block, until the server accepts it',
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

    // The blocks themselves are accepted first.
    Future<void> logBlocks() => PendingBlockSync(
      _store,
      (_) async => const SendResult.synced(),
    ).flush();

    test('accepted: the saved blocks are forgotten', () async {
      await finishTask();
      await logBlocks();
      final r = await sync(const SendResult.synced()).flush();
      expect(r.synced, hasLength(1));
      expect(await _store.loadProgress('task-a'), isNull);
      expect(await _store.loadPending(), isEmpty);
    });

    test('no answer: the saved blocks and the completion stay', () async {
      await finishTask();
      await logBlocks(); // else the completion waits and is never sent
      var sent = 0;
      final r = await PendingCompletionSync(_store, (_) async {
        sent++;
        return const SendResult.retry();
      }).flush();
      expect(sent, 1, reason: 'the completion was actually tried');
      expect(r.remaining, hasLength(1));
      final kept = (await _store.loadProgress('task-a'))!;
      expect(kept.rejected, isFalse);
      expect(kept.savedSeconds, _planned);
      expect(await _store.loadPending(), hasLength(1));
    });

    test(
      'refused for good: the blocks are kept, marked, never resent',
      () async {
        await finishTask();
        await logBlocks();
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
        await logBlocks();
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

  group('each block on its own day', () {
    /// A block-report sender that records every call and answers [answer].
    ({List<PendingBlock> calls, PendingBlockSync sync}) blockSync(
      SendResult Function(PendingBlock b) answer,
    ) {
      final calls = <PendingBlock>[];
      return (
        calls: calls,
        sync: PendingBlockSync(_store, (b) async {
          calls.add(b);
          return answer(b);
        }),
      );
    }

    ({List<PendingCompletion> calls, PendingCompletionSync sync})
    completionSync() {
      final calls = <PendingCompletion>[];
      return (
        calls: calls,
        sync: PendingCompletionSync(_store, (c) async {
          calls.add(c);
          return const SendResult.synced();
        }),
      );
    }

    /// 75 min: 50 min on Monday (two blocks), 25 min on Wednesday.
    Future<BlockResult> mondayWednesday() async {
      final mon = _Device(start: _monday, plannedSeconds: 75 * _min);
      await mon.runBlock();
      mon.elapse(const Duration(minutes: 5));
      await mon.runBlock();
      // The app is closed; Wednesday it resumes from the saved blocks.
      final wed = _Device(
        start: _monday.add(const Duration(days: 2)),
        progress: await _store.loadProgress('task-a'),
        plannedSeconds: 75 * _min,
      );
      return (await wed.runBlock())!;
    }

    test('Monday 50 min, Wednesday 25 min: each block keeps its day', () async {
      final r = await mondayWednesday();
      final blocks = await _store.loadBlocks();
      expect(blocks.map((b) => (b.blockId, b.segment.day, b.segment.seconds)), [
        ('block-1', '2026-12-29', 25 * _min),
        ('block-2', '2026-12-29', 25 * _min),
        ('block-3', '2026-12-31', 25 * _min),
      ]);
      // The completion carries each block's id and day, so the server never
      // counts one twice or on the wrong day.
      final c = r.completion!;
      expect(c.durationSeconds, 75 * _min);
      expect(c.completedOn, '2026-12-31');
      expect(c.segments!.map((s) => s.toRpcJson()['id']), [
        'block-1',
        'block-2',
        'block-3',
      ]);
      expect(c.segments!.map((s) => s.toRpcJson()['day']), [
        '2026-12-29',
        '2026-12-29',
        '2026-12-31',
      ]);
    });

    test('offline: blocks and the completion wait; later they go with their '
        'own day, blocks first', () async {
      await mondayWednesday();
      var online = false;
      final blocks = blockSync(
        (_) => online ? const SendResult.synced() : const SendResult.retry(),
      );
      final completions = completionSync();

      final first = await blocks.sync.flush();
      await completions.sync.flush();
      expect(first.remaining, hasLength(3));
      expect(completions.calls, isEmpty, reason: 'blocks not accepted yet');
      expect(await _store.loadBlocks(), hasLength(3));
      expect(await _store.loadPending(), hasLength(1));

      online = true;
      final second = await blocks.sync.flush();
      expect(second.logged.map((b) => b.segment.day), [
        '2026-12-29',
        '2026-12-29',
        '2026-12-31',
      ]);
      expect(await _store.loadBlocks(), isEmpty);
      expect(
        (await _store.loadProgress('task-a'))!.segments.every((s) => s.logged),
        isTrue,
      );
      await completions.sync.flush();
      expect(completions.calls, hasLength(1));
      expect(await _store.loadProgress('task-a'), isNull);
    });

    test('a retry sends the same block with the same id', () async {
      final d = _Device(start: _monday);
      await d.runBlock();
      var answers = [const SendResult.retry(), const SendResult.synced()];
      final s = blockSync((_) => answers.removeAt(0));
      await s.sync.flush();
      await s.sync.flush();
      answers = [];
      await s.sync.flush(); // nothing left to send
      expect(s.calls.map((b) => b.blockId), ['block-1', 'block-1']);
      expect(s.calls.map((b) => b.segment.startedAt).toSet(), {
        _monday.toUtc(),
      });
    });

    test('a task never finished: its block is reported and counts', () async {
      final d = _Device(start: _monday);
      await d.runBlock();
      final s = blockSync((_) => const SendResult.synced());
      final r = await s.sync.flush();
      expect(r.logged.single.segment.day, '2026-12-29');
      expect(await _store.loadPending(), isEmpty, reason: 'no completion');
      final kept = (await _store.loadProgress('task-a'))!;
      expect(kept.segments.single.logged, isTrue);
      expect(kept.savedSeconds, 25 * _min, reason: 'still resumes from here');
    });

    test('a dropped task: its unsent blocks are still reported', () async {
      final d = _Device(start: _monday);
      await d.runBlock();
      // The plan shows the task dropped: saved and refused blocks are
      // forgotten, blocks not yet sent stay.
      await _store.removeProgress({'task-a'});
      await _store.forgetRefusedBlocks({'task-a'});
      final s = blockSync((_) => const SendResult.synced());
      await s.sync.flush();
      expect(s.calls.single.blockId, 'block-1');
    });

    test('a refused block is kept, marked, not counted, and the student is '
        'told', () async {
      final d = _Device(start: _monday);
      await d.runBlock();
      d.elapse(const Duration(minutes: 5));
      final r = await d.runBlock();
      expect(r!.completion, isNotNull);

      final s = blockSync(
        (b) => b.blockId == 'block-2'
            ? const SendResult.rejected('It overlaps another session.')
            : const SendResult.synced(),
      );
      final report = await s.sync.flush();
      expect(report.refused.single.block.blockId, 'block-2');
      expect(report.refused.single.message, 'It overlaps another session.');

      // Kept in the outbox, marked, and never sent again.
      final outbox = await _store.loadBlocks();
      expect(outbox.single.blockId, 'block-2');
      expect(outbox.single.refused, 'It overlaps another session.');
      await s.sync.flush();
      expect(s.calls.where((b) => b.blockId == 'block-2'), hasLength(1));

      // Kept in the saved blocks, but it does not count: the completion
      // that held it is withdrawn and the task needs 20 more minutes.
      expect(await _store.loadPending(), isEmpty);
      final kept = (await _store.loadProgress('task-a'))!;
      expect(kept.segments, hasLength(2));
      expect(kept.refusedSegments.single.seconds, 20 * _min);
      expect(kept.savedSeconds, 25 * _min);
      final again = _Device(start: _monday, progress: kept);
      expect(again.t.isCovered, isFalse);
      expect(again.t.blockSeconds, 20 * _min);

      // A stale copy of the blocks cannot undo the refusal.
      await _store.saveProgress(
        TaskProgress(
          taskId: 'task-a',
          clientId: 'uuid-a',
          segments: [
            for (final seg in kept.segments)
              TaskSegment(
                startedAt: seg.startedAt,
                seconds: seg.seconds,
                id: seg.id,
                day: seg.day,
              ),
          ],
        ),
      );
      expect(
        (await _store.loadProgress('task-a'))!.refusedSegments,
        hasLength(1),
      );

      // Forgotten only once the task is done or dropped.
      await _store.forgetRefusedBlocks({'task-a'});
      expect(await _store.loadBlocks(), isEmpty);
    });

    test('a refused block leaves the next completion without it', () async {
      final d = _Device(start: _monday);
      await d.runBlock();
      await blockSync(
        (_) => const SendResult.rejected('It overlaps another session.'),
      ).sync.flush();
      d.elapse(const Duration(minutes: 5));
      // The open timer learns of the refusal: 25 + 20 min more are needed.
      final second = (await d.runBlock())!;
      expect(second.completion, isNull);
      expect(second.savedSeconds, 20 * _min);
      d.elapse(const Duration(minutes: 5));
      final third = (await d.runBlock())!;
      final c = third.completion!;
      expect(c.durationSeconds, _planned);
      expect(c.segments!.map((s) => s.id), ['block-2', 'block-3']);
    });

    test('saved, but queuing the completion failed: the block is not shown as '
        'unsaved', () async {
      final prefs = _useFlakyPrefs();
      final d = _Device(start: _monday);
      await d.runBlock();
      d.elapse(const Duration(minutes: 5));
      prefs.failingKey = 'task_timer.pending';
      final r = (await d.runBlock())!;
      expect(r.saved, isTrue);
      expect(r.completionFailed, isTrue);
      expect(r.completion, isNull);
      expect(d.t.hasUnsavedBlock, isFalse);
      expect((await _store.loadProgress('task-a'))!.savedSeconds, _planned);

      prefs.failingKey = null;
      final reopened = _Device(
        start: _monday,
        progress: await _store.loadProgress('task-a'),
      );
      expect(reopened.t.isCovered, isTrue);
      expect((await reopened.t.completeSaved())!.durationSeconds, _planned);
    });

    test(
      'a block missing from the outbox is added from the saved blocks',
      () async {
        final prefs = _useFlakyPrefs();
        final d = _Device(start: _monday);
        prefs.failingKey = 'task_timer.blocks';
        final r = (await d.runBlock())!;
        expect(r.saved, isTrue);
        prefs.failingKey = null;
        final s = blockSync((_) => const SendResult.synced());
        await s.sync.flush();
        expect(s.calls.single.blockId, 'block-1');
      },
    );
  });

  group('closing a task never loses a block', () {
    // Saved, but never queued: the app stopped between the two writes.
    Future<void> savedNotQueued() => _store.saveProgress(
      TaskProgress(
        taskId: 'task-a',
        clientId: 'uuid-a',
        segments: [
          TaskSegment(
            startedAt: _monday.toUtc(),
            seconds: 25 * _min,
            id: 'block-1',
            day: '2026-12-29',
          ),
        ],
      ),
    );

    test(
      'saved blocks not yet queued are queued before they are forgotten',
      () async {
        await savedNotQueued();
        expect(await _store.loadBlocks(), isEmpty);
        // The task is dropped (or done) before any sync queued the block.
        await _store.removeProgress({'task-a'});
        expect(await _store.loadProgress('task-a'), isNull);
        final queued = (await _store.loadBlocks()).single;
        expect(queued.blockId, 'block-1');
        expect(queued.segment.day, '2026-12-29');
      },
    );

    test('if queuing them fails, nothing is forgotten', () async {
      final prefs = _useFlakyPrefs();
      await savedNotQueued();
      prefs.failingKey = 'task_timer.blocks';
      await expectLater(
        _store.removeProgress({'task-a'}),
        throwsA(isA<TaskTimerStorageException>()),
      );
      prefs.failingKey = null;
      expect((await _store.loadProgress('task-a'))!.savedSeconds, 25 * _min);
    });

    test('blocks already sent are not queued again', () async {
      final d = _Device(start: _monday);
      await d.runBlock();
      await PendingBlockSync(
        _store,
        (_) async => const SendResult.synced(),
      ).flush();
      await _store.removeProgress({'task-a'});
      expect(await _store.loadBlocks(), isEmpty);
    });
  });

  group('a block refused meanwhile', () {
    test('a failed last save, then an earlier block refused: Save again does '
        'not complete the task with it', () async {
      final prefs = _useFlakyPrefs();
      final d = _Device(start: _monday);
      await d.runBlock(); // block-1, 25 min
      d.elapse(const Duration(minutes: 5));
      await d.t.start();
      d.elapse(const Duration(minutes: 20));
      prefs.failing = true;
      expect((await d.t.finishBlock())!.saved, isFalse);
      prefs.failing = false;

      // A background sync refuses block-1 before the retry.
      await _store.markBlock('task-a', 'block-1', refused: 'It overlaps.');
      expect(await d.t.retrySave(), isNull, reason: 'not covered any more');
      expect(await _store.loadPending(), isEmpty);
      expect(d.t.savedSeconds, 20 * _min);
      expect(d.t.isCovered, isFalse);
    });

    test('refused while the last block ran: no completion with it', () async {
      final d = _Device(start: _monday);
      await d.runBlock();
      d.elapse(const Duration(minutes: 5));
      await d.t.start();
      d.elapse(const Duration(minutes: 20));
      await _store.markBlock('task-a', 'block-1', refused: 'It overlaps.');
      final r = (await d.t.finishBlock())!;
      expect(r.completion, isNull);
      expect(r.savedSeconds, 20 * _min);
    });
  });

  group('what became of a completion', () {
    Future<PendingCompletion> finished() async {
      final d = _Device(start: _monday, plannedSeconds: 25 * _min);
      return (await d.runBlock())!.completion!;
    }

    test('still queued: waiting', () async {
      final c = await finished();
      expect(await completionFate(_store, c), isA<CompletionWaiting>());
    });

    test('withdrawn for a refused block: that block and its reason', () async {
      final c = await finished();
      await PendingBlockSync(
        _store,
        (_) async => const SendResult.rejected('It overlaps.'),
      ).flush();
      final fate = await completionFate(_store, c);
      expect(fate, isA<CompletionWithdrawn>());
      expect((fate as CompletionWithdrawn).segment.refused, 'It overlaps.');
    });

    test('refused for good: the reason', () async {
      final c = await finished();
      await PendingBlockSync(
        _store,
        (_) async => const SendResult.synced(),
      ).flush();
      await PendingCompletionSync(
        _store,
        (_) async => const SendResult.rejected('Dropped.'),
      ).flush();
      final fate = await completionFate(_store, c);
      expect((fate as CompletionRejected).message, 'Dropped.');
    });

    test('accepted by another pass', () async {
      final c = await finished();
      await PendingBlockSync(
        _store,
        (_) async => const SendResult.synced(),
      ).flush();
      await PendingCompletionSync(
        _store,
        (_) async => const SendResult.synced(),
      ).flush();
      expect(await completionFate(_store, c), isA<CompletionAccepted>());
    });
  });

  group('one account per record', () {
    const a = TaskTimerStore.forAccount('user-a');
    const b = TaskTimerStore.forAccount('user-b');
    const signedOut = TaskTimerStore.forAccount(null);
    final seg = TaskSegment(
      startedAt: _monday.toUtc(),
      seconds: 1500,
      id: 'block-1',
      day: '2026-12-29',
    );
    PendingCompletion done(String clientId) => PendingCompletion(
      taskId: 'task-$clientId',
      clientId: clientId,
      startedAt: _monday.toUtc(),
      durationSeconds: 1500,
      completedOn: '2026-12-29',
    );

    test('each account sees and changes only its own records', () async {
      await a.saveProgress(
        TaskProgress(taskId: 'task-a', clientId: 'c-a', segments: [seg]),
      );
      await a.addBlock(
        PendingBlock(blockId: 'block-1', taskId: 'task-a', segment: seg),
      );
      await a.addPending(done('c-a'));
      await a.saveActive(
        ActiveTaskTimer(
          taskId: 'task-a',
          clientId: 'c-a',
          startedAt: _monday.toUtc(),
          plannedSeconds: 1500,
        ),
      );

      expect(await b.loadAllProgress(), isEmpty);
      expect(await b.loadBlocks(), isEmpty);
      expect(await b.loadPending(), isEmpty);
      expect(await b.loadActive(), isNull);
      expect(await signedOut.loadPending(), isEmpty);

      // B's removals and cleanups leave A's records alone.
      await b.removeProgress({'task-a'});
      await b.removeBlock('block-1');
      await b.removePending('c-a');
      await b.clearActive();
      await b.forgetRefusedBlocks({'task-a'});
      expect((await a.loadProgress('task-a'))!.ownerId, 'user-a');
      expect((await a.loadBlocks()).single.ownerId, 'user-a');
      expect((await a.loadPending()).single.ownerId, 'user-a');
      expect((await a.loadActive())!.ownerId, 'user-a');
      await expectLater(
        b.saveProgress(
          TaskProgress(taskId: 'task-a', clientId: 'c-b', segments: [seg]),
        ),
        throwsA(isA<TaskTimerStorageException>()),
        reason: "B can never overwrite A's saved blocks",
      );
    });

    test('signed out, nothing is written', () async {
      await expectLater(
        signedOut.addPending(done('c-x')),
        throwsA(isA<TaskTimerStorageException>()),
      );
      expect(await const TaskTimerStore().loadPending(), isEmpty);
    });

    test('an unowned completion: any account may try it until the server '
        'says it is not theirs; never deleted for that', () async {
      await const TaskTimerStore().addPending(done('legacy'));
      expect((await a.loadPending()).single.clientId, 'legacy');
      expect((await b.loadPending()).single.clientId, 'legacy');

      final r = await PendingCompletionSync(
        b,
        (_) async => const SendResult.notOwner(),
      ).flush();
      expect(r.rejected, isEmpty);
      expect(await b.loadPending(), isEmpty, reason: 'B stops trying it');
      expect((await a.loadPending()).single.clientId, 'legacy');
      expect((await const TaskTimerStore().loadPending()).single.notOwnedBy, [
        'user-b',
      ]);
    });

    test(
      'an account change mid-pass stops sending and applies no answer',
      () async {
        await a.addBlock(
          PendingBlock(blockId: 'block-1', taskId: 'task-a', segment: seg),
        );
        await a.addBlock(
          PendingBlock(
            blockId: 'block-2',
            taskId: 'task-a',
            segment: TaskSegment(
              startedAt: _monday.add(const Duration(hours: 1)).toUtc(),
              seconds: 1500,
              id: 'block-2',
              day: '2026-12-29',
            ),
          ),
        );
        var signedIn = 'user-a';
        final sent = <String>[];
        final r = await PendingBlockSync(a, (block) async {
          sent.add(block.blockId);
          signedIn = 'user-b'; // switched while this one was in flight
          return const SendResult.rejected('not found');
        }, stillCurrent: () => signedIn == 'user-a').flush();
        expect(sent, ['block-1'], reason: 'nothing more sent after the switch');
        expect(r.refused, isEmpty);
        expect(r.remaining, hasLength(2));
        expect((await a.loadBlocks()).every((x) => x.refused == null), isTrue);
      },
    );
  });
}
