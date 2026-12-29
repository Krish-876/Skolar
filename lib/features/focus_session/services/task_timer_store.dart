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
/// tasks, finished tasks waiting to sync, saved blocks waiting to be reported
/// one by one, and the run of blocks on one topic.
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

  /// Blocks waiting to be reported (`log_task_block`), oldest first.
  /// Entries are decoded one by one, so a corrupt one loses only itself.
  Future<List<PendingBlock>> loadBlocks() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_blocksKey);
    if (raw == null) return [];
    final List<dynamic> list;
    try {
      list = jsonDecode(raw) as List<dynamic>;
    } catch (_) {
      return [];
    }
    final out = <PendingBlock>[];
    for (final e in list) {
      try {
        out.add(PendingBlock.fromJson(e as Map<String, dynamic>));
      } catch (_) {}
    }
    return out;
  }

  /// Adds [block], replacing any entry with the same block id. Not cleared
  /// when its task is finished or dropped: the time was studied either way.
  Future<void> addBlock(PendingBlock block) async {
    final list = (await loadBlocks())
      ..removeWhere((b) => b.blockId == block.blockId)
      ..add(block);
    await _saveBlocks(list);
  }

  Future<void> removeBlock(String blockId) async {
    final list = (await loadBlocks())..removeWhere((b) => b.blockId == blockId);
    await _saveBlocks(list);
  }

  Future<void> _saveBlocks(List<PendingBlock> list) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _blocksKey,
      jsonEncode(list.map((b) => b.toJson()).toList()),
    );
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

  Future<void> saveProgress(TaskProgress progress) async {
    final prefs = await SharedPreferences.getInstance();
    final all = _decodeProgress(prefs.getString(_progressKey))
      ..[progress.taskId] = progress;
    await _write(prefs, _progressKey, _encodeProgress(all));
  }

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
