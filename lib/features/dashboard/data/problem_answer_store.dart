import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'datasources/dsa_datasource.dart';

/// An answer ("Solved alone" / "Needed help") saved on the phone until the
/// server has it. It is sent only after the task's completion has synced.
class PendingProblemAnswer {
  final String taskId;
  final ProblemOutcome outcome;

  /// The account that answered; only that account sends it.
  final String? ownerId;

  const PendingProblemAnswer({
    required this.taskId,
    required this.outcome,
    this.ownerId,
  });

  Map<String, dynamic> toJson() => {
    'taskId': taskId,
    'outcome': outcome.wire,
    'ownerId': ownerId,
  };

  static PendingProblemAnswer? fromJson(Object? json) {
    if (json is! Map) return null;
    final taskId = json['taskId'];
    final outcome = ProblemOutcome.fromWire(json['outcome'] as String?);
    final ownerId = json['ownerId'];
    if (taskId is! String || outcome == null) return null;
    return PendingProblemAnswer(
      taskId: taskId,
      outcome: outcome,
      ownerId: ownerId is String ? ownerId : null,
    );
  }
}

/// Local persistence for [PendingProblemAnswer]s, one per task. One list on
/// the device holds every account's answers; a store sees and changes only
/// those of [userId] (null, signed out: none), so an answer is never sent
/// under another account. Other accounts' answers are kept for them.
class ProblemAnswerStore {
  const ProblemAnswerStore(this.userId);

  final String? userId;

  static const _key = 'dsa.pending_answers';

  bool _mine(PendingProblemAnswer a) => userId != null && a.ownerId == userId;

  Future<List<PendingProblemAnswer>> load() async {
    if (userId == null) return [];
    final prefs = await SharedPreferences.getInstance();
    return _decode(prefs.getString(_key)).where(_mine).toList();
  }

  /// Adds [answer] for this store's account, replacing an earlier one for
  /// the same task. Throws when signed out or when the write fails.
  Future<void> add(PendingProblemAnswer answer) async {
    final owner = userId;
    if (owner == null) throw StateError('No account to save the answer for');
    final prefs = await SharedPreferences.getInstance();
    final list = _decode(prefs.getString(_key))
      ..removeWhere((a) => a.taskId == answer.taskId && _mine(a))
      ..add(
        PendingProblemAnswer(
          taskId: answer.taskId,
          outcome: answer.outcome,
          ownerId: owner,
        ),
      );
    await _write(prefs, list);
  }

  /// Throws when the write fails.
  Future<void> remove(String taskId) async {
    if (userId == null) return;
    final prefs = await SharedPreferences.getInstance();
    final list = _decode(prefs.getString(_key))
      ..removeWhere((a) => a.taskId == taskId && _mine(a));
    await _write(prefs, list);
  }

  static Future<void> _write(
    SharedPreferences prefs,
    List<PendingProblemAnswer> list,
  ) async {
    if (!await prefs.setString(_key, _encode(list))) {
      throw StateError('Could not save the pending answers');
    }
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
