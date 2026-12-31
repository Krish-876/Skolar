// fake_async ships with flutter_test; it is not a direct dependency.
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/features/focus_session/controllers/exit_grace_period.dart';
import 'package:Skolar/features/focus_session/controllers/focus_timer_controller.dart';
import 'package:Skolar/features/focus_session/controllers/local_task_timer.dart';
import 'package:Skolar/features/focus_session/data/models/pending_completion.dart';
import 'package:Skolar/features/focus_session/services/task_timer_store.dart';

/// A shared fake monotonic time source.
class _Time {
  Duration now = Duration.zero;
  void advance(Duration d) => now += d;
}

/// A stopwatch-like clock over [_Time]: elapsed accumulates only while started.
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
const _planned = 1500;
final _grace = FocusTimerController.exitGracePeriod;
const _ms = Duration(milliseconds: 1);

/// The same moving parts the focus page wires together in task mode: the local
/// timer plus the shared [ExitGracePeriod] that resets it when it runs out.
class _Harness {
  _Harness(this.async) {
    timer = LocalTaskTimer(
      taskId: 'task-1',
      plannedSeconds: _planned,
      store: _store,
      clockFactory: () => _FakeClock(time),
      now: () => DateTime(2026, 12, 21, 9, 30).add(wallElapsed),
      newId: () => 'uuid-1',
    );
  }

  final FakeAsync async;
  final time = _Time();
  Duration wallElapsed = Duration.zero;
  late final LocalTaskTimer timer;
  final grace = ExitGracePeriod();
  bool graceExpired = false;

  /// Time passes on the wall clock, the monotonic clock and the timers.
  void elapse(Duration d) {
    wallElapsed += d;
    time.advance(d);
    async.elapse(d);
  }

  /// App minimized: the existing exit-grace flow, as the page runs it.
  void minimize() {
    timer.leave();
    grace.start(() {
      graceExpired = true;
      timer.reset();
    });
  }

  /// App reopened.
  Duration? reopen() {
    grace.cancel();
    return timer.returned();
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LocalTaskTimer.debugResetRecovery();
  });

  group('exit grace period', () {
    test('it is the focus_session constant, not a separate rule', () {
      expect(ExitGracePeriod().duration, FocusTimerController.exitGracePeriod);
    });

    test('returned just inside the window: the timer continues', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.timer.start();
        h.elapse(const Duration(seconds: 600));

        h.minimize();
        expect(h.timer.isAway, isTrue);
        h.elapse(_grace - _ms);
        expect(h.graceExpired, isFalse);

        final away = h.reopen();
        expect(away, _grace - _ms);
        expect(h.graceExpired, isFalse);
        expect(h.timer.isRunning, isTrue);
        expect(h.timer.isAway, isFalse);
        // Progress is kept: 600 s were already on the stopwatch.
        expect(h.timer.runningTime, const Duration(seconds: 600));

        h.elapse(const Duration(seconds: 900));
        expect(h.timer.runningTime, const Duration(seconds: _planned));
        async.flushMicrotasks();
      });
    });

    test('not returned in time: the block resets to 0 and is lost', () async {
      late _Harness h;
      fakeAsync((async) {
        h = _Harness(async);
        h.timer.start();
        h.elapse(const Duration(seconds: 600));

        h.minimize();
        h.elapse(_grace - _ms);
        expect(h.graceExpired, isFalse, reason: 'still inside the window');
        h.elapse(_ms); // the window is now exactly used up
        expect(h.graceExpired, isTrue);

        expect(h.timer.isRunning, isFalse);
        expect(h.timer.runningTime, Duration.zero);
        async.flushMicrotasks();
      });
      // Nothing to complete, and nothing left to resume after a restart.
      expect((await h.timer.finishBlock())?.completion, isNull);
      expect(await _store.loadPending(), isEmpty);
      expect(await _store.loadActive(), isNull);
    });

    test('reopening after the window does not bring the timer back', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.timer.start();
        h.elapse(const Duration(seconds: 600));
        h.minimize();
        h.elapse(_grace + const Duration(seconds: 5));

        expect(h.reopen(), isNull, reason: 'it was already reset');
        expect(h.timer.isRunning, isFalse);
        async.flushMicrotasks();
      });
    });
  });

  group('reported duration is the stopwatch running time', () {
    test('seconds spent away are not counted', () async {
      late _Harness h;
      late Duration away;
      fakeAsync((async) {
        h = _Harness(async);
        h.timer.start();
        h.elapse(const Duration(seconds: 700));
        h.minimize();
        h.elapse(_grace - _ms);
        away = h.reopen()!;
        h.elapse(const Duration(seconds: _planned - 700));
        async.flushMicrotasks();
      });

      final wall = h.wallElapsed;
      expect(wall, const Duration(seconds: _planned) + away);

      final done = (await h.timer.finishBlock())?.completion;
      expect(done, isNotNull);
      expect(done!.durationSeconds, _planned, reason: 'running time only');
      expect(done.durationSeconds, lessThan(wall.inSeconds));
      expect(done.clientId, 'uuid-1');
    });

    test('several short absences are all excluded', () async {
      late _Harness h;
      fakeAsync((async) {
        h = _Harness(async);
        h.timer.start();
        for (var i = 0; i < 3; i++) {
          h.elapse(const Duration(seconds: 300));
          h.minimize();
          h.elapse(_grace - _ms);
          h.reopen();
        }
        h.elapse(const Duration(seconds: _planned - 900));
        async.flushMicrotasks();
      });
      final done = (await h.timer.finishBlock())?.completion;
      expect(done!.durationSeconds, _planned);
    });

    test('start time is the wall clock at the start, in UTC', () async {
      late _Harness h;
      fakeAsync((async) {
        h = _Harness(async);
        h.timer.start();
        h.elapse(const Duration(seconds: _planned));
        async.flushMicrotasks();
      });
      final done = (await h.timer.finishBlock())?.completion;
      expect(done!.startedAt, DateTime(2026, 12, 21, 9, 30).toUtc());
      expect(done.startedAt.isUtc, isTrue);
      expect(done.completedOn, '2026-12-21');
    });
  });

  group('local persistence', () {
    test('start saves the running timer; reset clears it', () async {
      final time = _Time();
      final t = LocalTaskTimer(
        taskId: 'task-1',
        plannedSeconds: _planned,
        store: _store,
        clockFactory: () => _FakeClock(time),
        newId: () => 'uuid-1',
      );
      await t.start();
      expect((await _store.loadActive())!.clientId, 'uuid-1');
      await t.reset();
      expect(await _store.loadActive(), isNull);
    });

    test('finish saves the completion before forgetting the timer', () async {
      final time = _Time();
      final t = LocalTaskTimer(
        taskId: 'task-1',
        plannedSeconds: _planned,
        store: _store,
        clockFactory: () => _FakeClock(time),
        newId: () => 'uuid-1',
      );
      await t.start();
      time.advance(const Duration(seconds: _planned));
      final done = (await t.finishBlock())?.completion;

      expect(done!.durationSeconds, _planned);
      final pending = await _store.loadPending();
      expect(pending.single.clientId, 'uuid-1');
      expect(pending.single.durationSeconds, _planned);
      expect(await _store.loadActive(), isNull);
    });

    test('a timer that did not run its full length yields nothing', () async {
      final time = _Time();
      final t = LocalTaskTimer(
        taskId: 'task-1',
        plannedSeconds: _planned,
        store: _store,
        clockFactory: () => _FakeClock(time),
      );
      await t.start();
      time.advance(const Duration(seconds: _planned - 2));
      expect((await t.finishBlock())?.completion, isNull);
      expect(await _store.loadPending(), isEmpty);
      expect(await _store.loadActive(), isNull);
    });

    test('a few milliseconds of clock drift still completes', () async {
      final time = _Time();
      final t = LocalTaskTimer(
        taskId: 'task-1',
        plannedSeconds: _planned,
        store: _store,
        clockFactory: () => _FakeClock(time),
      );
      await t.start();
      time.advance(
        const Duration(seconds: _planned) - const Duration(milliseconds: 5),
      );
      final done = (await t.finishBlock())?.completion;
      expect(done!.durationSeconds, _planned);
    });

    test(
      'a leftover running timer is reset on the next launch, once',
      () async {
        await _store.saveActive(
          ActiveTaskTimer(
            taskId: 'task-1',
            clientId: 'uuid-9',
            startedAt: DateTime.utc(2026, 12, 21, 9),
            plannedSeconds: _planned,
          ),
        );
        expect(await LocalTaskTimer.recoverInterrupted(_store), (
          taskId: 'task-1',
          savedSeconds: 0,
        ));
        expect(await _store.loadActive(), isNull);
        expect(await LocalTaskTimer.recoverInterrupted(_store), isNull);
      },
    );
  });

  group('the countdown holds while away (task timers)', () {
    testWidgets('suspend/resume pushes the end back by the time away', (
      tester,
    ) async {
      final c = FocusTimerController(vsync: const TestVSync());
      addTearDown(c.dispose);
      c.setPomodoroEnabled(false);
      c.setDuration(60);
      c.start();
      expect(c.secondsLeft, 60);

      c.suspend();
      expect(c.isSuspended, isTrue);
      c.syncWithSystemTime(); // a held countdown ignores the wall clock
      expect(c.secondsLeft, 60);

      c.resume(const Duration(seconds: 30));
      expect(c.isSuspended, isFalse);
      expect(c.status, FocusTimerStatus.running);
      expect(c.secondsLeft, greaterThanOrEqualTo(89));
      c.reset();
    });

    testWidgets('reset clears a held countdown', (tester) async {
      final c = FocusTimerController(vsync: const TestVSync());
      addTearDown(c.dispose);
      c.setPomodoroEnabled(false);
      c.setDuration(60);
      c.start();
      c.suspend();
      c.reset();
      expect(c.isSuspended, isFalse);
      expect(c.status, FocusTimerStatus.idle);
    });
  });
}
