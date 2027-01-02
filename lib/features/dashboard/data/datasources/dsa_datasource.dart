import 'package:supabase_flutter/supabase_flutter.dart';

/// How a DSA problem task went, asked once its timer completes it. Only
/// [neededHelp] brings the problem back for revision (+1, +7, +30 days).
enum ProblemOutcome {
  solvedAlone('solved_alone'),
  neededHelp('needed_help');

  const ProblemOutcome(this.wire);

  /// The value `record_problem_result` takes.
  final String wire;

  static ProblemOutcome? fromWire(String? value) {
    for (final o in values) {
      if (o.wire == value) return o;
    }
    return null;
  }
}

/// What sending an answer came to.
enum AnswerSendOutcome {
  /// The server has it (or already had the same answer).
  recorded,

  /// The task's completion has not reached the server yet: send it later.
  notCompletedYet,

  /// Refused for good (not a problem task, not this student's, a different
  /// answer already recorded): drop it.
  refused,

  /// No response or an unknown error: keep it and try again later.
  retry,
}

class AnswerSendResult {
  final AnswerSendOutcome outcome;

  /// 'passed' or 'failed' when this answer decided a topic check.
  final String? topicCheck;

  const AnswerSendResult(this.outcome, {this.topicCheck});
}

/// What "I know this topic" came to.
enum TopicCheckOutcome {
  /// Its two problems are on today's list.
  scheduledToday,

  /// Today's new problems were already planned: it comes on the next study
  /// day.
  queued,

  /// A check of this topic is already planned.
  alreadyPlanned,

  /// The topic has fewer than 2 new problems left (DS004).
  notEnoughProblems,
}

/// The DSA problem list RPCs. Today's problem tasks themselves are added by
/// `plan_today`, which the dashboard calls when it loads its plan.
class DsaDataSource {
  DsaDataSource(this._client);

  final SupabaseClient _client;

  /// `record_problem_result`. Never throws: every failure is mapped to an
  /// [AnswerSendOutcome].
  Future<AnswerSendResult> recordProblemResult(
    String taskId,
    ProblemOutcome outcome,
  ) async {
    try {
      final dynamic res = await _client.rpc(
        'record_problem_result',
        params: {'p_task_id': taskId, 'p_outcome': outcome.wire},
      );
      final check = res is Map ? res['topic_check'] : null;
      return AnswerSendResult(
        AnswerSendOutcome.recorded,
        topicCheck: check is String ? check : null,
      );
    } on PostgrestException catch (e) {
      return AnswerSendResult(switch (e.code) {
        'DS002' => AnswerSendOutcome.notCompletedYet,
        'DS001' || 'DS003' || '42501' || '22023' => AnswerSendOutcome.refused,
        _ => AnswerSendOutcome.retry,
      });
    } catch (_) {
      return const AnswerSendResult(AnswerSendOutcome.retry);
    }
  }

  /// `start_topic_check` for [topic] on the device's date [today]. Throws
  /// for anything but the known outcomes (network, signed out, ...).
  Future<TopicCheckOutcome> startTopicCheck(
    String topic,
    DateTime today,
  ) async {
    try {
      final dynamic res = await _client.rpc(
        'start_topic_check',
        params: {'p_topic': topic, 'p_local_date': _dateStr(today)},
      );
      final status = res is Map ? res['status'] : null;
      return switch (status) {
        'scheduled' => TopicCheckOutcome.scheduledToday,
        'queued' => TopicCheckOutcome.queued,
        _ => TopicCheckOutcome.alreadyPlanned,
      };
    } on PostgrestException catch (e) {
      if (e.code == 'DS004') return TopicCheckOutcome.notEnoughProblems;
      rethrow;
    }
  }

  static String _dateStr(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
