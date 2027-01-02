import 'dart:async';

import '../data/models/pending_completion.dart';
import 'task_timer_store.dart';

enum SendOutcome {
  /// The server has the completion (including "already completed").
  synced,

  /// The server refused it for good; retrying cannot help.
  rejected,

  /// No response or a server error; keep it and try again later.
  retry,

  /// An unowned completion (queued before records had an owner) is not the
  /// signed-in account's task (42501): kept for other accounts, never tried
  /// by this one again, never refused for good.
  notOwner,
}

class SendResult {
  final SendOutcome outcome;
  final String? message;
  const SendResult.synced() : outcome = SendOutcome.synced, message = null;
  const SendResult.retry() : outcome = SendOutcome.retry, message = null;
  const SendResult.rejected(String this.message)
    : outcome = SendOutcome.rejected;
  const SendResult.notOwner() : outcome = SendOutcome.notOwner, message = null;
}

class SyncReport {
  final List<PendingCompletion> synced;
  final List<({PendingCompletion completion, String message})> rejected;
  final List<PendingCompletion> remaining;

  /// Timer blocks the server refused in the same sync (see
  /// [PendingBlockSync]); a completion that held one was withdrawn.
  final List<({PendingBlock block, String message})> refusedBlocks;

  const SyncReport({
    this.synced = const [],
    this.rejected = const [],
    this.remaining = const [],
    this.refusedBlocks = const [],
  });

  SyncReport withRefusedBlocks(
    List<({PendingBlock block, String message})> blocks,
  ) => SyncReport(
    synced: synced,
    rejected: rejected,
    remaining: remaining,
    refusedBlocks: blocks,
  );
}

/// Sends locally saved finished timers to the server, oldest first, always
/// with the client id they were created with. A completion waits while any
/// block of its task is still waiting to be reported (the task is completed
/// only after its blocks are accepted). A record leaves the queue only
/// when the server has it or has refused it for good. The task's saved
/// blocks are forgotten only once the server has the completion; after a
/// final refusal they are kept, marked as refused.
class PendingCompletionSync {
  /// [stillCurrent] says whether [_store]'s account is still the signed-in
  /// one: checked before each send and after each answer, so a sign-out or
  /// account switch mid-pass never sends one account's record with another's
  /// session, nor applies an answer to the wrong account.
  PendingCompletionSync(
    this._store,
    this._send, {
    bool Function()? stillCurrent,
  }) : _stillCurrent = stillCurrent ?? _always;

  static bool _always() => true;

  final TaskTimerStore _store;
  final bool Function() _stillCurrent;

  /// The account this queue works for.
  String? get userId => _store.userId;
  final Future<SendResult> Function(PendingCompletion completion) _send;
  Future<SyncReport>? _running;

  Future<List<PendingCompletion>> pending() => _store.loadPending();

  /// One pass over the queue. A second call while one is running waits for it
  /// and then makes its own pass, so a completion saved in the meantime is
  /// never skipped and never sent twice at once.
  Future<SyncReport> flush() async {
    while (_running != null) {
      try {
        await _running;
      } catch (_) {}
    }
    final run = _flushOnce();
    _running = run;
    try {
      return await run;
    } finally {
      _running = null;
    }
  }

  Future<SyncReport> _flushOnce() async {
    final synced = <PendingCompletion>[];
    final rejected = <({PendingCompletion completion, String message})>[];
    final remaining = <PendingCompletion>[];
    final List<PendingBlock> blocks;
    try {
      blocks = await _store.loadBlocks();
    } catch (_) {
      // Cannot tell whether blocks are waiting: send nothing this pass.
      return SyncReport(remaining: await _store.loadPending());
    }
    for (final c in await _store.loadPending()) {
      if (blocks.any((b) => b.taskId == c.taskId && b.refused == null)) {
        remaining.add(c);
        continue;
      }
      if (!_stillCurrent()) {
        remaining.add(c); // another account now: left for this one's return
        continue;
      }
      final SendResult result;
      try {
        result = await _send(c);
      } catch (_) {
        remaining.add(c);
        continue;
      }
      if (!_stillCurrent()) {
        // The account changed while it was in flight: the answer may be for
        // the other session. Sent again later (same id, so it is safe).
        remaining.add(c);
        continue;
      }
      switch (result.outcome) {
        case SendOutcome.synced:
          await _store.removePending(c.clientId);
          synced.add(c);
          try {
            await _store.forgetCompletedProgress(c.taskId, c.clientId);
          } catch (_) {
            // Forgotten on a later plan load: the task is done.
          }
        case SendOutcome.rejected:
          final message = result.message ?? '';
          // Marked before the record leaves the queue, so the blocks can
          // never be left unmarked and resubmitted.
          try {
            await _store.markProgressRejected(c.taskId, c.clientId, message);
          } catch (_) {
            remaining.add(c);
            continue;
          }
          await _store.removePending(c.clientId);
          rejected.add((completion: c, message: message));
        case SendOutcome.retry:
          remaining.add(c);
        case SendOutcome.notOwner:
          try {
            await _store.markNotOwned(c.clientId);
          } catch (_) {
            remaining.add(c); // tried again; still never deleted
          }
      }
    }
    return SyncReport(synced: synced, rejected: rejected, remaining: remaining);
  }
}

/// What became of a completion that a sync did not report on (another pass
/// may have handled it first). See [completionFate].
sealed class CompletionFate {
  const CompletionFate();
}

/// Still queued: it will be sent.
class CompletionWaiting extends CompletionFate {
  const CompletionWaiting();
}

/// The server has it (it left the queue and its saved blocks are gone).
class CompletionAccepted extends CompletionFate {
  const CompletionAccepted();
}

/// Refused for good: the saved blocks carry the reason.
class CompletionRejected extends CompletionFate {
  final String message;
  const CompletionRejected(this.message);
}

/// Withdrawn because [segment], one of its blocks, was refused: the task is
/// not covered any more.
class CompletionWithdrawn extends CompletionFate {
  final TaskSegment segment;
  const CompletionWithdrawn(this.segment);
}

/// Tells from the store what became of [completion]: a completion leaves the
/// queue only when accepted, refused for good (its saved blocks are then
/// marked with the reason) or withdrawn for a refused block (that block is
/// marked). Unreadable storage counts as still waiting.
Future<CompletionFate> completionFate(
  TaskTimerStore store,
  PendingCompletion completion,
) async {
  try {
    final queued = (await store.loadPending()).any(
      (c) => c.clientId == completion.clientId,
    );
    if (queued) return const CompletionWaiting();
    final progress = await store.loadProgress(completion.taskId);
    final refused = progress?.refusedSegments.firstOrNull;
    if (refused != null) return CompletionWithdrawn(refused);
    final reason = progress?.rejectedMessage;
    if (reason != null && progress!.clientId == completion.clientId) {
      return CompletionRejected(reason);
    }
    return const CompletionAccepted();
  } catch (_) {
    return const CompletionWaiting();
  }
}
