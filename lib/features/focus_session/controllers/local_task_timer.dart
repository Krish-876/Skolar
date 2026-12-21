import 'dart:async';

import 'package:uuid/uuid.dart';

import '../data/models/pending_completion.dart';
import '../services/task_timer_store.dart';

/// A monotonic elapsed-time source. [Stopwatch] in production (it keeps
/// counting correctly if the user changes the device clock); a fake in tests.
abstract class ElapsedClock {
  void start();
  void stop();
  Duration get elapsed;
}

class StopwatchClock implements ElapsedClock {
  final Stopwatch _stopwatch = Stopwatch();

  @override
  void start() => _stopwatch.start();

  @override
  void stop() => _stopwatch.stop();

  @override
  Duration get elapsed => _stopwatch.elapsed;
}

/// The timer of one dashboard task, running entirely on the device: starting
/// it makes no network call. The duration is measured with a monotonic clock;
/// the wall-clock start time is only recorded to report to the server.
///
/// Interruptions follow the focus session's existing exit grace period
/// (`FocusTimerController.exitGracePeriod`): [leave] holds the stopwatch when
/// the app is minimized, [returned] continues it if the user came back in
/// time, and [reset] throws the timer away if they did not. Giving up and the
/// process dying ([recoverInterrupted]) reset it too. Only a timer that ran
/// its whole planned length yields a [PendingCompletion] from [finish], and
/// its duration is the stopwatch's *running* time, so time spent away is not
/// counted.
class LocalTaskTimer {
  LocalTaskTimer({
    required this.taskId,
    required this.plannedSeconds,
    TaskTimerStore store = const TaskTimerStore(),
    ElapsedClock Function()? clockFactory,
    DateTime Function()? now,
    String Function()? newId,
  }) : _store = store,
       _clock = (clockFactory ?? StopwatchClock.new)(),
       _awayClock = (clockFactory ?? StopwatchClock.new)(),
       _now = now ?? DateTime.now,
       clientId = (newId ?? const Uuid().v4)();

  final String taskId;
  final int plannedSeconds;

  /// Idempotency key for this session's `complete_task`; never changes, so a
  /// queued retry cannot complete the task twice.
  final String clientId;

  final TaskTimerStore _store;
  final ElapsedClock _clock;
  final ElapsedClock _awayClock;
  final DateTime Function() _now;

  static const _drift = Duration(seconds: 1);

  DateTime? _startedAt;
  bool _running = false;
  bool _away = false;
  Duration _awayAccounted = Duration.zero;

  /// True from [start] until [finish] / [reset], including while away.
  bool get isRunning => _running;

  /// True between [leave] and [returned]: the stopwatch is held.
  bool get isAway => _away;
  DateTime? get startedAt => _startedAt;

  /// Time the stopwatch has actually been running (away time excluded).
  Duration get runningTime => _running ? _clock.elapsed : Duration.zero;

  /// The app was minimized or the timer interrupted. Holds the stopwatch and
  /// starts measuring the time away (monotonically, on the device).
  void leave() {
    if (!_running || _away) return;
    _clock.stop();
    _awayClock.start();
    _away = true;
  }

  /// The user came back inside the grace period: the stopwatch continues.
  /// Returns how long they were away, or null if they had not left.
  Duration? returned() {
    if (!_away) return null;
    _awayClock.stop();
    final total = _awayClock.elapsed;
    final away = total - _awayAccounted;
    _awayAccounted = total;
    _away = false;
    _clock.start();
    return away;
  }

  /// Starts counting immediately; the returned future only covers saving the
  /// state locally and never needs to be awaited before the timer is running.
  Future<void> start() {
    if (_running) return Future.value();
    _startedAt = _now().toUtc();
    _clock.start();
    _running = true;
    return _store
        .saveActive(
          ActiveTaskTimer(
            taskId: taskId,
            clientId: clientId,
            startedAt: _startedAt!,
            plannedSeconds: plannedSeconds,
          ),
        )
        .catchError((Object _) {});
  }

  /// Throws the running timer away (left the app, gave up, page closed).
  /// A no-op when it is not running.
  Future<void> reset() async {
    if (!_running) return;
    _clock.stop();
    _awayClock.stop();
    _running = false;
    _away = false;
    try {
      await _store.clearActive();
    } catch (_) {}
  }

  /// Ends a timer that reached its planned length. Saves the completion
  /// locally *before* forgetting the running timer, so a crash in between can
  /// only lose the "running" marker, never a finished task.
  ///
  /// Returns null (and resets) when the monotonic clock says the timer has
  /// not actually run for [plannedSeconds], e.g. the countdown fired early.
  Future<PendingCompletion?> finish() async {
    if (!_running) return null;
    _clock.stop();
    _awayClock.stop();
    _running = false;
    _away = false;
    // Running time only: the seconds spent away are not in the stopwatch.
    final elapsed = _clock.elapsed;
    // The countdown that triggers finish() runs on the wall clock and the
    // stopwatch on a monotonic one, so they can differ by a few milliseconds;
    // a shortfall under a second is treated as exactly the planned length.
    if (elapsed + _drift < Duration(seconds: plannedSeconds)) {
      try {
        await _store.clearActive();
      } catch (_) {}
      return null;
    }
    final local = _now();
    final completion = PendingCompletion(
      taskId: taskId,
      clientId: clientId,
      startedAt: _startedAt!,
      durationSeconds: elapsed.inSeconds.clamp(plannedSeconds, 86400).toInt(),
      completedOn:
          '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}',
    );
    await _store.addPending(completion);
    try {
      await _store.clearActive();
    } catch (_) {}
    return completion;
  }

  static bool _recovered = false;

  /// Run once per process start. A timer record left over from a previous run
  /// means the app was closed while it was running; leaving the app resets a
  /// task timer, so the record is discarded. Returns true if one was found.
  static Future<bool> recoverInterrupted(TaskTimerStore store) async {
    if (_recovered) return false;
    _recovered = true;
    final leftover = await store.loadActive();
    if (leftover == null) return false;
    await store.clearActive();
    return true;
  }

  /// Lets tests simulate a fresh process.
  static void debugResetRecovery() => _recovered = false;
}
