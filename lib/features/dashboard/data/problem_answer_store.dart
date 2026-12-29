import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'datasources/dsa_datasource.dart';

/// An answer ("Solved alone" / "Needed help") saved on the phone until the
/// server has it. It is sent only after the task's completion has synced.
class PendingProblemAnswer {
  final String taskId;
  final ProblemOutcome outcome;

  const PendingProblemAnswer({required this.taskId, required this.outcome});

  Map<String, dynamic> toJson() => {'taskId': taskId, 'outcome': outcome.wire};

  static PendingProblemAnswer? fromJson(Object? json) {
    if (json is! Map) return null;
    final taskId = json['taskId'];
    final outcome = ProblemOutcome.fromWire(json['outcome'] as String?);
    if (taskId is! String || outcome == null) return null;
    return PendingProblemAnswer(taskId: taskId, outcome: outcome);
  }
}

/// Local persistence for [PendingProblemAnswer]s, one per task.
class ProblemAnswerStore {
  const ProblemAnswerStore();

  static const _key = 'dsa.pending_answers';

  Future<List<PendingProblemAnswer>> load() async {
    final prefs = await SharedPreferences.getInstance();
    return _decode(prefs.getString(_key));
  }

  /// Adds [answer], replacing an earlier one for the same task.
  Future<void> add(PendingProblemAnswer answer) async {
    final prefs = await SharedPreferences.getInstance();
    final list = _decode(prefs.getString(_key))
      ..removeWhere((a) => a.taskId == answer.taskId)
      ..add(answer);
    await prefs.setString(_key, _encode(list));
  }

  Future<void> remove(String taskId) async {
    final prefs = await SharedPreferences.getInstance();
    final list = _decode(prefs.getString(_key))
      ..removeWhere((a) => a.taskId == taskId);
    await prefs.setString(_key, _encode(list));
  }

  static List<PendingProblemAnswer> _decode(String? raw) {
    if (raw == null) return [];
    try {
      return [
        for (final e in jsonDecode(raw) as List<dynamic>)
          ?PendingProblemAnswer.fromJson(e),
      ];
    } catch (_) {
      return []; // corrupt list: nothing recoverable
    }
  }

  static String _encode(List<PendingProblemAnswer> list) =>
      jsonEncode(list.map((a) => a.toJson()).toList());
}
