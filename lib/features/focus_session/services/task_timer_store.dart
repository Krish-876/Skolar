import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../data/models/pending_completion.dart';

/// A task-timer record could not be written, or saved blocks could not be
/// read. Callers must not treat the data as saved (or as absent).
class TaskTimerStorageException implements Exception {
  final String message;
  const TaskTimerStorageException(this.message);

  @override
  String toString() => 'TaskTimerStorageException: $message';
}

/// Local persistence for task timers: the block that is running (so a
/// restart can tell it was interrupted), the saved blocks of unfinished
/// tasks, blocks waiting to be reported one by one, finished tasks waiting
/// to sync, and the run of blocks on one topic.
///
/// Writes of completions and saved blocks throw [TaskTimerStorageException]
/// when the platform reports that nothing was written.
class TaskTimerStore {
  const TaskTimerStore();

  static const _activeKey = 'task_timer.active';
  static const _pendingKey = 'task_timer.pending';
  static const _progressKey = 'task_timer.progress';
  static const _topicRunKey = 'task_timer.topic_run';
  static const _blocksKey = 'task_timer.blocks';

  Future<ActiveTaskTimer?> loadActive() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_activeKey);
    if (raw == null) return null;
    try {
      return ActiveTaskTimer.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      await prefs.remove(_activeKey); // corrupt record: treat as none
      return null;
    }
  }

  Future<void> saveActive(ActiveTaskTimer timer) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_activeKey, jsonEncode(timer.toJson()));
  }

  Future<void> clearActive() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_activeKey);
  }

  Future<List<PendingCompletion>> loadPending() async {
    final prefs = await SharedPreferences.getInstance();
    return _decode(prefs.getString(_pendingKey));
  }

  /// Adds [completion], replacing any entry with the same client id.
  Future<void> addPending(PendingCompletion completion) async {
    final prefs = await SharedPreferences.getInstance();
    final list = _decode(prefs.getString(_pendingKey))
      ..removeWhere((c) => c.clientId == completion.clientId)
      ..add(completion);
    await _write(prefs, _pendingKey, _encode(list));
  }

  Future<void> removePending(String clientId) async {
    final prefs = await SharedPreferences.getInstance();
    final list = _decode(prefs.getString(_pendingKey))
      ..removeWhere((c) => c.clientId == clientId);
    await prefs.setString(_pendingKey, _encode(list));
  }

  /// Saved blocks of every unfinished task, by task id. Throws
  /// [TaskTimerStorageException] when the saved blocks exist but cannot be
  /// read, so a caller never mistakes them for "nothing saved".
  Future<Map<String, TaskProgress>> loadAllProgress() async {
    final prefs = await SharedPreferences.getInstance();
    return _decodeProgress(prefs.getString(_progressKey));
  }

  Future<TaskProgress?> loadProgress(String taskId) async =>
      (await loadAllProgress())[taskId];

  /// Saves [progress]. What the server said about a block (logged or
  /// refused, recorded by the block sync while a timer screen was open) is
  /// kept, so a timer holding an older copy cannot undo it.
  Future<void> saveProgress(TaskProgress progress) async {
    final prefs = await SharedPreferences.getInstance();
    final all = _decodeProgress(prefs.getString(_progressKey));
    all[progress.taskId] = _keepStates(progress, all[progress.taskId]);
    await _write(prefs, _progressKey, _encodeProgress(all));
  }

  static TaskProgress _keepStates(TaskProgress next, TaskProgress? stored) {
    if (stored == null || stored.clientId != next.clientId) return next;
    final known = {
      for (final s in stored.segments)
        if (s.id != null) s.id!: s,
    };
    return TaskProgress(
      taskId: next.taskId,
      clientId: next.clientId,
      rejectedMessage: next.rejectedMessage ?? stored.rejectedMessage,
      segments: [
        for (final s in next.segments)
          switch (known[s.id]) {
            final old? => s.withState(
              logged: s.logged || old.logged,
              refused: s.refused ?? old.refused,
            ),
            null => s,
          },
      ],
    );
  }

  /// Records the server's answer for block [blockId] of [taskId] in its saved
  /// blocks, if they are still on the device.
  Future<void> markBlock(
    String taskId,
    String blockId, {
    bool logged = false,
    String? refused,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final all = _decodeProgress(prefs.getString(_progressKey));
    final progress = all[taskId];
    if (progress == null || !progress.segments.any((s) => s.id == blockId)) {
      return;
    }
    all[taskId] = TaskProgress(
      taskId: progress.taskId,
      clientId: progress.clientId,
      rejectedMessage: progress.rejectedMessage,
      segments: [
        for (final s in progress.segments)
          s.id == blockId ? s.withState(logged: logged, refused: refused) : s,
      ],
    );
    await _write(prefs, _progressKey, _encodeProgress(all));
  }

  /// Blocks waiting to be reported, and refused ones (kept), oldest first.
  /// Throws [TaskTimerStorageException] when the record cannot be read.
  Future<List<PendingBlock>> loadBlocks() async {
    final prefs = await SharedPreferences.getInstance();
    return _decodeBlocks(prefs.getString(_blocksKey));
  }

  /// Adds [block], unless one with the same id is already there (its state
  /// is kept).
  Future<void> addBlock(PendingBlock block) async {
    final prefs = await SharedPreferences.getInstance();
    final list = _decodeBlocks(prefs.getString(_blocksKey));
    if (list.any((b) => b.blockId == block.blockId)) return;
    list.add(block);
    await _write(prefs, _blocksKey, _encodeBlocks(list));
  }

  /// The server has block [blockId]: it leaves the outbox.
  Future<void> removeBlock(String blockId) async {
    final prefs = await SharedPreferences.getInstance();
    final list = _decodeBlocks(prefs.getString(_blocksKey))
      ..removeWhere((b) => b.blockId == blockId);
    await _write(prefs, _blocksKey, _encodeBlocks(list));
  }

  /// The server refused block [blockId] for good: it stays, marked, and is
  /// never sent again.
  Future<void> refuseBlock(String blockId, String message) async {
    final prefs = await SharedPreferences.getInstance();
    final list = [
      for (final b in _decodeBlocks(prefs.getString(_blocksKey)))
        b.blockId == blockId ? b.withRefusal(message) : b,
    ];
    await _write(prefs, _blocksKey, _encodeBlocks(list));
  }

  /// Forgets the refused blocks of [taskIds] (done or dropped tasks). Blocks
  /// still waiting to be reported stay: they count whatever the task became.
  Future<void> forgetRefusedBlocks(Iterable<String> taskIds) async {
    final ids = taskIds.toSet();
    if (ids.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final list = _decodeBlocks(prefs.getString(_blocksKey));
    final kept = list
        .where((b) => b.refused == null || !ids.contains(b.taskId))
        .toList();
    if (kept.length == list.length) return;
    await _write(prefs, _blocksKey, _encodeBlocks(kept));
  }

  static List<PendingBlock> _decodeBlocks(String? raw) {
    if (raw == null) return [];
    final List<dynamic> list;
    try {
      list = jsonDecode(raw) as List<dynamic>;
    } catch (_) {
      // Treating it as empty would let the next write drop every block.
      throw const TaskTimerStorageException('block outbox is unreadable');
    }
    final out = <PendingBlock>[];
    for (final e in list) {
      try {
        out.add(PendingBlock.fromJson(e as Map<String, dynamic>));
      } catch (_) {}
    }
    return out;
  }

  static String _encodeBlocks(List<PendingBlock> list) =>
      jsonEncode(list.map((b) => b.toJson()).toList());

  /// Forgets the saved blocks of [taskIds]: only for tasks that are done
  /// or dropped, or that the student chose to start over.
  Future<void> removeProgress(Iterable<String> taskIds) async {
    final ids = taskIds.toSet();
    if (ids.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final all = _decodeProgress(prefs.getString(_progressKey));
    if (!all.keys.any(ids.contains)) return;
    all.removeWhere((id, _) => ids.contains(id));
    await _write(prefs, _progressKey, _encodeProgress(all));
  }

  /// The server accepted the completion [clientId] of [taskId]: its saved
  /// blocks are no longer needed. Blocks saved under another client id (the
  /// task was started over since) are kept.
  Future<void> forgetCompletedProgress(String taskId, String clientId) async {
    final prefs = await SharedPreferences.getInstance();
    final all = _decodeProgress(prefs.getString(_progressKey));
    if (all[taskId]?.clientId != clientId) return;
    all.remove(taskId);
    await _write(prefs, _progressKey, _encodeProgress(all));
  }

  /// The server refused the completion [clientId] of [taskId] for good: its
  /// saved blocks are kept, marked with [message], so they are not sent
  /// again until the student starts the task over.
  Future<void> markProgressRejected(
    String taskId,
    String clientId,
    String message,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final all = _decodeProgress(prefs.getString(_progressKey));
    final progress = all[taskId];
    if (progress == null || progress.clientId != clientId) return;
    all[taskId] = progress.withRejection(message);
    await _write(prefs, _progressKey, _encodeProgress(all));
  }

  /// Records one finished block on [topicKey] and returns how many blocks in
  /// a row, on [day] (device-local `yyyy-MM-dd`), were on that topic. A block
  /// on another topic, or on another day, starts a new run.
  Future<int> recordBlockTopic(String topicKey, String day) async {
    final prefs = await SharedPreferences.getInstance();
    var count = 1;
    try {
      final raw = prefs.getString(_topicRunKey);
      if (raw != null) {
        final run = jsonDecode(raw) as Map<String, dynamic>;
        if (run['topic'] == topicKey && run['day'] == day) {
          count = (run['count'] as int) + 1;
        }
      }
    } catch (_) {
      // Corrupt record: start a new run.
    }
    await prefs.setString(
      _topicRunKey,
      jsonEncode({'topic': topicKey, 'day': day, 'count': count}),
    );
    return count;
  }

  static List<PendingCompletion> _decode(String? raw) {
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List<dynamic>)
          .map((e) => PendingCompletion.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return []; // corrupt list: nothing recoverable
    }
  }

  static String _encode(List<PendingCompletion> list) =>
      jsonEncode(list.map((c) => c.toJson()).toList());

  static Future<void> _write(
    SharedPreferences prefs,
    String key,
    String value,
  ) async {
    if (!await prefs.setString(key, value)) {
      throw TaskTimerStorageException('could not write $key');
    }
  }

  /// Entries are decoded one by one so a corrupt entry loses only itself,
  /// never the saved blocks of other tasks. A record that cannot be read at
  /// all throws: treating it as empty would let the next save overwrite
  /// every task's blocks.
  static Map<String, TaskProgress> _decodeProgress(String? raw) {
    if (raw == null) return {};
    final Map<String, dynamic> map;
    try {
      map = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      throw const TaskTimerStorageException('saved blocks are unreadable');
    }
    final out = <String, TaskProgress>{};
    map.forEach((id, value) {
      try {
        out[id] = TaskProgress.fromJson(value as Map<String, dynamic>);
      } catch (_) {}
    });
    return out;
  }

  static String _encodeProgress(Map<String, TaskProgress> all) =>
      jsonEncode(all.map((id, p) => MapEntry(id, p.toJson())));
}
