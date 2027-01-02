import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../data/datasources/dsa_datasource.dart';
import '../../data/problem_answer_store.dart';
import '../../domain/entities/dashboard_entity.dart';
import 'dashboard_provider.dart';
import 'task_removal_provider.dart' show signedInUserIdProvider;

/// Overridable in tests.
final dsaDataSourceProvider = Provider<DsaDataSource>(
  (ref) => DsaDataSource(Supabase.instance.client),
);

/// The signed-in account's queued answers. Overridable in tests.
final problemAnswerStoreProvider = Provider<ProblemAnswerStore>(
  (ref) => ProblemAnswerStore(ref.watch(signedInUserIdProvider)),
);

/// The problem task to ask "Solved alone" / "Needed help" about, set when its
/// timer completes it; the dashboard's listener shows the question and clears
/// it.
final problemQuestionProvider = StateProvider<DashboardTask?>((ref) => null);

/// Ids of problem tasks answered on this phone: queued or already sent. The
/// dashboard asks again only for done problem tasks not in this set whose
/// answer the server does not have. Rebuilt, with the new account's queue,
/// when the account changes.
final problemAnswersProvider =
    StateNotifierProvider<ProblemAnswers, Set<String>>(
      (ref) => ProblemAnswers(
        store: ref.watch(problemAnswerStoreProvider),
        liveUserId: ref.read(liveUserIdProvider),
        send: (taskId, outcome) => ref
            .read(dsaDataSourceProvider)
            .recordProblemResult(taskId, outcome),
        waitingCompletions: () async => {
          for (final c in await ref.read(taskTimerStoreProvider).loadPending())
            c.taskId,
        },
        onMessage: (message) =>
            ref.read(taskActionErrorProvider.notifier).state = message,
      ),
    );

/// Saves answers on the phone first, then sends each one with
/// `record_problem_result` once its task's completion has reached the server
/// (a completion still queued offline is waited for). An answer leaves the
/// queue when the server has it or refuses it for good. Answers the server
/// could not be reached for are tried again every [retryEvery].
///
/// Only the store's account sends: a pass stops as soon as the session's
/// account ([liveUserId]) is another one, and then keeps what is queued.
class ProblemAnswers extends StateNotifier<Set<String>> {
  ProblemAnswers({
    required ProblemAnswerStore store,
    required String? Function() liveUserId,
    required Future<AnswerSendResult> Function(String, ProblemOutcome) send,
    required Future<Set<String>> Function() waitingCompletions,
    required void Function(String message) onMessage,
    this.retryEvery = const Duration(seconds: 30),
  }) : _store = store,
       _liveUserId = liveUserId,
       _send = send,
       _waitingCompletions = waitingCompletions,
       _onMessage = onMessage,
       super(const {}) {
    unawaited(_loadQueued());
  }

  final ProblemAnswerStore _store;
  final String? Function() _liveUserId;
  final Future<AnswerSendResult> Function(String, ProblemOutcome) _send;
  final Future<Set<String>> Function() _waitingCompletions;
  final void Function(String message) _onMessage;
  final Duration retryEvery;
  Future<void>? _running;
  Timer? _retry;

  /// The store's account is the one the session uses.
  bool get _current {
    final owner = _store.userId;
    return mounted && owner != null && _liveUserId() == owner;
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  Future<void> _loadQueued() async {
    try {
      final queued = await _store.load();
      if (!mounted || queued.isEmpty) return;
      state = {...state, for (final a in queued) a.taskId};
    } catch (_) {
      // Local storage unavailable: nothing queued to show.
    }
  }

  /// Saves the answer for [taskId], then tries to send it.
  Future<void> answer(String taskId, ProblemOutcome outcome) async {
    state = {...state, taskId};
    final answer = PendingProblemAnswer(taskId: taskId, outcome: outcome);
    try {
      await _store.add(answer);
    } catch (_) {
      // Not saved on the phone: still try to send it now. If that fails too,
      // nothing holds the answer, so the question comes back.
      final sent = _current && await _sendOne(answer);
      if (!sent && mounted) {
        state = {...state}..remove(taskId);
        _onMessage("Couldn't save your answer. Please answer again.");
      }
      return;
    }
    await flush();
  }

  /// One pass over the queue. A call while one runs waits for it, then makes
  /// its own pass. Never throws.
  Future<void> flush() async {
    while (_running != null) {
      try {
        await _running;
      } catch (_) {}
    }
    final run = _flushOnce();
    _running = run;
    try {
      await run;
    } catch (_) {
      // Local storage unavailable: try again on the next pass.
    } finally {
      _running = null;
    }
  }

  Future<void> _flushOnce() async {
    _retry?.cancel();
    _retry = null;
    if (!_current) return;
    final queued = await _store.load();
    if (queued.isEmpty) return;
    final waiting = await _waitingCompletions();
    var unsent = false;
    for (final a in queued) {
      // Another account signed in: leave the rest for this one's next pass.
      if (!_current) return;
      // Sent once its completion syncs (that sync calls flush).
      if (waiting.contains(a.taskId)) continue;
      final leave = await _sendOne(a);
      if (!_current) return;
      if (leave) {
        await _store.remove(a.taskId);
      } else {
        unsent = true;
      }
    }
    if (unsent && mounted) _retry = Timer(retryEvery, () => unawaited(flush()));
  }

  /// Sends [a]; true when it should leave the queue.
  Future<bool> _sendOne(PendingProblemAnswer a) async {
    final result = await _send(a.taskId, a.outcome);
    switch (result.outcome) {
      case AnswerSendOutcome.recorded:
        switch (result.topicCheck) {
          case 'passed':
            _onMessage(
              'Topic check passed. The rest of this topic is skipped.',
            );
          case 'failed':
            _onMessage(
              'Topic check done. This topic stays in your daily problems.',
            );
        }
        return true;
      case AnswerSendOutcome.refused:
        return true;
      case AnswerSendOutcome.notCompletedYet:
        // Its completion is no longer queued on this phone, so the server
        // refused it: there is nothing to answer.
        if (mounted) state = {...state}..remove(a.taskId);
        return true;
      case AnswerSendOutcome.retry:
        return false;
    }
  }
}
