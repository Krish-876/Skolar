import 'dart:async';
import 'dart:math';

import 'package:uuid/uuid.dart';

import '../data/models/pending_completion.dart';
import '../services/task_timer_store.dart';
import 'task_blocks.dart';

/// A monotonic elapsed-time source. [Stopwatch] in production (it keeps
/// counting correctly if the user changes the device clock); a fake in tests.
abstract class ElapsedClock {
  void start();
  void stop();
  void reset();
  Duration get elapsed;
}

class StopwatchClock implements ElapsedClock {
  final Stopwatch _stopwatch = Stopwatch();

  @override
  void start() => _stopwatch.start();

  @override
  void stop() => _stopwatch.stop();

  @override
  void reset() => _stopwatch.reset();

  @override
  Duration get elapsed => _stopwatch.elapsed;
}

/// What a finished block produced.
class BlockResult {
  /// The block just saved.
  final TaskSegment segment;

  /// Saved seconds of the task, this block included.
  final int savedSeconds;

  /// Set when the blocks reached the task's timer: the completion is queued
  /// locally (it is sent once every block is accepted).
  final PendingCompletion? completion;

  /// False when writing the block to the device failed: it is held in memory
  /// only ([LocalTaskTimer.hasUnsavedBlock]) until [LocalTaskTimer.retrySave]
  /// succeeds, and must not be shown as saved.
  final bool saved;

  /// The block is saved and its blocks cover the task, but queuing the
  /// completion failed: nothing is lost, the completion is queued again from
  /// the saved blocks ([LocalTaskTimer.completeSaved]).
  final bool completionFailed;

  const BlockResult({
    required this.segment,
    required this.savedSeconds,
    this.completion,
    this.saved = true,
    this.completionFailed = false,
  });
}

/// A block that was running when the app was closed (see
/// [LocalTaskTimer.recoverInterrupted]).
typedef InterruptedBlock = ({String taskId, int savedSeconds});

/// The timer of one dashboard task, running entirely on the device: starting
/// it makes no network call. A task runs in blocks ([nextTaskBlockSeconds]);
/// each block's length is measured with a monotonic clock and its wall-clock
/// start is recorded to report to the server.
///
/// Finished blocks are saved on the device ([TaskProgress], one stable
/// [clientId] per task) and survive the app being closed and the task moving
/// to another day: pass the saved progress to the constructor to resume.
///
/// Interruptions follow the focus session's existing exit grace period
/// (`FocusTimerController.exitGracePeriod`): [leave] holds the stopwatch when
/// the app is minimized, [returned] continues it if the user came back in
/// time, and [reset] throws the current block away if they did not. Giving
/// up and the process dying ([recoverInterrupted]) discard the current block
/// too; saved blocks are never touched by any of these. Only a block that ran
/// its whole length is saved, with the stopwatch's *running* time, so time
/// spent away is not counted.
class LocalTaskTimer {
  LocalTaskTimer({
    required this.taskId,
    required this.plannedSeconds,
    TaskProgress? progress,
    TaskTimerStore store = const TaskTimerStore(),
    ElapsedClock Function()? clockFactory,
    DateTime Function()? now,
    String Function()? newId,
    String Function()? newBlockId,
    this.onBlockSaved,
  }) : _store = store,
       _newBlockId = newBlockId ?? const Uuid().v4,
       _clock = (clockFactory ?? StopwatchClock.new)(),
       _awayClock = (clockFactory ?? StopwatchClock.new)(),
       _now = now ?? DateTime.now,
       clientId = progress?.clientId ?? (newId ?? const Uuid().v4)(),
       _segments = [...?progress?.segments],
       _rejectedMessage = progress?.rejectedMessage;

  final String taskId;

  /// Called when a block is saved on the device and no completion was queued
  /// with it (a block before the last, or the last when queuing its
  /// completion failed), so it can be reported right away. Not called when a
  /// completion was queued: whoever delivers that completion syncs.
  final void Function()? onBlockSaved;

  /// The task's whole timer, across all blocks.
  final int plannedSeconds;

  /// Idempotency key for this task's `complete_task`; the same for every
  /// block and every retry, so the task cannot be completed twice.
  final String clientId;

  final TaskTimerStore _store;
  final ElapsedClock _clock;
  final ElapsedClock _awayClock;
  final DateTime Function() _now;
  final List<TaskSegment> _segments;
  final String Function() _newBlockId;
  String? _rejectedMessage;

  static const _drift = Duration(seconds: 1);

  /// `complete_task` refuses a total over a day (activity_log's own limit).
  static const _maxTotalSeconds = 86400;

  DateTime? _startedAt;
  int _blockSeconds = 0;
  bool _running = false;
  bool _away = false;
  bool _unsaved = false;
  Duration _awayAccounted = Duration.zero;

  /// True from [start] until [finishBlock] / [reset], including while away.
  bool get isRunning => _running;

  /// True between [leave] and [returned]: the stopwatch is held.
  bool get isAway => _away;

  /// Start of the current block.
  DateTime? get startedAt => _startedAt;

  /// Time the stopwatch has actually been running in the current block
  /// (away time excluded).
  Duration get runningTime => _running ? _clock.elapsed : Duration.zero;

  List<TaskSegment> get savedSegments => List.unmodifiable(_segments);

  /// Seconds that count toward the task: blocks the server refused do not.
  int get savedSeconds => _segments
      .where((s) => s.refused == null)
      .fold(0, (sum, s) => sum + s.seconds);
  int get remainingSeconds => max(0, plannedSeconds - savedSeconds);

  /// The saved blocks already cover the task (its timer may have been
  /// shortened since): [completeSaved] finishes it without another block.
  bool get isCovered => remainingSeconds == 0;

  /// Why the server refused the completion made of the saved blocks, or
  /// null. Refused blocks are kept but not sent again: the student starts
  /// the task over ([discardSaved]) or leaves it.
  String? get rejectedMessage => _rejectedMessage;
  bool get rejected => _rejectedMessage != null;

  /// A finished block could not be written to the device: it is counted
  /// here but not saved. No new block starts until [retrySave] succeeds.
  bool get hasUnsavedBlock => _unsaved;

  /// Length of the running block, or of the next one when none is running.
  int get blockSeconds =>
      _running ? _blockSeconds : nextTaskBlockSeconds(remainingSeconds);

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

  /// Starts the next block and counts immediately; the returned future only
  /// covers saving the state locally and never needs to be awaited before
  /// the timer is running. A no-op when a block is running or nothing is
  /// left to do.
  Future<void> start() {
    if (_running || isCovered || _unsaved || rejected) return Future.value();
    _blockSeconds = nextTaskBlockSeconds(remainingSeconds);
    _clock
      ..stop()
      ..reset();
    _awayClock
      ..stop()
      ..reset();
    _awayAccounted = Duration.zero;
    _startedAt = _now().toUtc();
    _clock.start();
    _running = true;
    return _store
        .saveActive(
          ActiveTaskTimer(
            taskId: taskId,
            clientId: clientId,
            startedAt: _startedAt!,
            plannedSeconds: _blockSeconds,
          ),
        )
        .catchError((Object _) {});
  }

  /// Throws the current block away (left the app, gave up, page closed).
  /// Saved blocks stay. A no-op when no block is running.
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

  /// Ends a block that reached its length and saves it, *before* forgetting
  /// the running marker, so a crash in between can only lose the marker.
  /// When the blocks now cover the task, the completion is queued as well.
  /// The saved blocks stay until the server accepts it, or the task is done
  /// or dropped, so a refusal never loses them. If writing fails, the result
  /// says `saved: false` and the block waits for [retrySave].
  ///
  /// Returns null (and discards the block) when the monotonic clock says it
  /// has not actually run its length, e.g. the countdown fired early.
  Future<BlockResult?> finishBlock() async {
    if (!_running) return null;
    _clock.stop();
    _awayClock.stop();
    _running = false;
    _away = false;
    // Running time only: the seconds spent away are not in the stopwatch.
    final elapsed = _clock.elapsed;
    // The countdown that triggers this runs on the wall clock and the
    // stopwatch on a monotonic one, so they can differ by a few milliseconds;
    // a shortfall under a second is treated as exactly the block's length.
    if (elapsed + _drift < Duration(seconds: _blockSeconds)) {
      try {
        await _store.clearActive();
      } catch (_) {}
      return null;
    }
    // What the server said about earlier blocks while this screen was open.
    await _adoptStored();
    // Overshoot (the countdown fired late) is recorded, but never past the
    // server's limit for the whole task.
    final allowance = max(_blockSeconds, _maxTotalSeconds - savedSeconds);
    final segment = TaskSegment(
      startedAt: _startedAt!,
      seconds: max(_blockSeconds, min(elapsed.inSeconds, allowance)),
      id: _newBlockId(),
      day: localDay(_now()),
    );
    _segments.add(segment);
    _unsaved = true;

    var saved = true;
    PendingCompletion? completion;
    var completionFailed = false;
    try {
      await _saveBlock(segment);
    } catch (_) {
      saved = false;
    }
    if (saved) {
      // A block refused by a sync while this one ran no longer counts:
      // re-read before deciding the task is covered and building the
      // completion from these blocks.
      await _adoptStored();
    }
    if (saved && isCovered) {
      try {
        completion = await _queueCompletion();
      } catch (_) {
        completionFailed = true;
      }
    }
    try {
      await _store.clearActive();
    } catch (_) {}
    if (saved && completion == null) onBlockSaved?.call();
    return BlockResult(
      segment: segment,
      savedSeconds: savedSeconds,
      completion: completion,
      saved: saved,
      completionFailed: completionFailed,
    );
  }

  /// Writes a block that [finishBlock] could not save, then queues the
  /// completion when the blocks cover the task (returned). Throws when the
  /// block cannot be written ([hasUnsavedBlock] stays true), or when only the
  /// completion cannot be queued ([hasUnsavedBlock] is then false: the block
  /// is saved, and [completeSaved] queues the completion later).
  Future<PendingCompletion?> retrySave() async {
    if (!_unsaved) return null;
    await _saveBlock(_segments.last);
    await _adoptStored(); // a refusal since the failed save no longer counts
    if (!isCovered) {
      onBlockSaved?.call();
      return null;
    }
    try {
      return await _queueCompletion();
    } catch (_) {
      onBlockSaved?.call(); // the block is saved: report it anyway
      rethrow;
    }
  }

  /// Saves the blocks (this one included), then queues [segment] to be
  /// reported on its own. The report queue is best effort: a block missing
  /// from it is added again from the saved blocks on the next sync.
  Future<void> _saveBlock(TaskSegment segment) async {
    await _store.saveProgress(_progress());
    _unsaved = false;
    try {
      await _store.addBlock(
        PendingBlock(blockId: segment.id!, taskId: taskId, segment: segment),
      );
    } catch (_) {}
  }

  /// Queues the completion; idempotent (same client id).
  Future<PendingCompletion> _queueCompletion() async {
    final completion = _completion();
    await _store.addPending(completion);
    return completion;
  }

  /// Takes the server's answers (logged, refused) recorded for this task's
  /// saved blocks since they were loaded.
  Future<void> _adoptStored() async {
    final TaskProgress? stored;
    try {
      stored = await _store.loadProgress(taskId);
    } catch (_) {
      return;
    }
    if (stored == null || stored.clientId != clientId) return;
    final byId = {
      for (final s in stored.segments)
        if (s.id != null) s.id!: s,
    };
    for (var i = 0; i < _segments.length; i++) {
      final old = byId[_segments[i].id];
      if (old == null) continue;
      _segments[i] = _segments[i].withState(
        logged: old.logged,
        refused: old.refused,
      );
    }
  }

  /// Queues the completion of a task whose saved blocks already cover it
  /// ([isCovered]). Null when they do not, when there are none, or when the
  /// server already refused them ([rejectedMessage]): those are only ever
  /// discarded by the student ([discardSaved]). Throws when the queue
  /// cannot be written; the saved blocks are untouched.
  Future<PendingCompletion?> completeSaved() async {
    if (_running || !isCovered || _segments.isEmpty || rejected) return null;
    final completion = _completion();
    await _store.addPending(completion);
    return completion;
  }

  /// The student chose to start the task over: its saved blocks are
  /// discarded. Throws when that cannot be written.
  Future<void> discardSaved() async {
    if (_running) return;
    await _store.removeProgress([taskId]);
    _segments.clear();
    _rejectedMessage = null;
    _unsaved = false;
  }

  TaskProgress _progress() => TaskProgress(
    taskId: taskId,
    clientId: clientId,
    segments: _segments,
    rejectedMessage: _rejectedMessage,
  );

  PendingCompletion _completion() {
    final local = _now();
    // Refused blocks do not count, so they are not part of the completion.
    final sorted = _segments.where((s) => s.refused == null).toList()
      ..sort((a, b) => a.startedAt.compareTo(b.startedAt));
    return PendingCompletion(
      taskId: taskId,
      clientId: clientId,
      startedAt: sorted.first.startedAt,
      durationSeconds: savedSeconds,
      completedOn: localDay(local),
      segments: sorted,
    );
  }

  /// Device-local calendar date as `yyyy-MM-dd`.
  static String localDay(DateTime local) =>
      '${local.year}-${local.month.toString().padLeft(2, '0')}-'
      '${local.day.toString().padLeft(2, '0')}';

  static bool _recovered = false;

  /// Run once per process start. A running-block record left over from a
  /// previous run means the app was closed during a block; that block is
  /// discarded (leaving the app discards the current block) and the task's
  /// saved blocks are kept. Returns the interrupted task and how much of it
  /// is still saved, or null if no block was interrupted.
  static Future<InterruptedBlock?> recoverInterrupted(
    TaskTimerStore store,
  ) async {
    if (_recovered) return null;
    _recovered = true;
    final leftover = await store.loadActive();
    if (leftover == null) return null;
    await store.clearActive();
    var savedSeconds = 0;
    try {
      savedSeconds =
          (await store.loadProgress(leftover.taskId))?.savedSeconds ?? 0;
    } catch (_) {
      // Unreadable: only the message loses the number.
    }
    return (taskId: leftover.taskId, savedSeconds: savedSeconds);
  }

  /// Lets tests simulate a fresh process.
  static void debugResetRecovery() => _recovered = false;
}
