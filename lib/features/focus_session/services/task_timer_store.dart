import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../data/models/pending_completion.dart';

/// Local persistence for task timers: the block that is running (so a
/// restart can tell it was interrupted), the saved blocks of unfinished
/// tasks, finished tasks waiting to sync, and the run of blocks on one topic.
class TaskTimerStore {
  const TaskTimerStore();

  static const _activeKey = 'task_timer.active';
  static const _pendingKey = 'task_timer.pending';
  static const _progressKey = 'task_timer.progress';
  static const _topicRunKey = 'task_timer.topic_run';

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
    await prefs.setString(_pendingKey, _encode(list));
  }

  Future<void> removePending(String clientId) async {
    final prefs = await SharedPreferences.getInstance();
    final list = _decode(prefs.getString(_pendingKey))
      ..removeWhere((c) => c.clientId == clientId);
    await prefs.setString(_pendingKey, _encode(list));
  }

  /// Saved blocks of every unfinished task, by task id.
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
    await prefs.setString(_progressKey, _encodeProgress(all));
  }

  /// Forgets the saved blocks of [taskIds]: only for tasks that are done
  /// (or whose completion is queued) or dropped.
  Future<void> removeProgress(Iterable<String> taskIds) async {
    final ids = taskIds.toSet();
    if (ids.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final all = _decodeProgress(prefs.getString(_progressKey));
    if (!all.keys.any(ids.contains)) return;
    all.removeWhere((id, _) => ids.contains(id));
    await prefs.setString(_progressKey, _encodeProgress(all));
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

  /// Entries are decoded one by one so a corrupt entry loses only itself,
  /// never the saved blocks of other tasks.
  static Map<String, TaskProgress> _decodeProgress(String? raw) {
    if (raw == null) return {};
    final Map<String, dynamic> map;
    try {
      map = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return {};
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
