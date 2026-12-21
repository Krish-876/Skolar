import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../data/models/pending_completion.dart';

/// Local persistence for task timers: the one that is running (so a restart
/// can tell it was interrupted) and finished ones waiting to sync.
class TaskTimerStore {
  const TaskTimerStore();

  static const _activeKey = 'task_timer.active';
  static const _pendingKey = 'task_timer.pending';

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
}
