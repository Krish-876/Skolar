import 'dart:async';

import '../data/models/pending_completion.dart';
import 'pending_completion_sync.dart';
import 'task_timer_store.dart';

class BlockSyncReport {
  /// Accepted (or already on the server): they count on their own day.
  final List<PendingBlock> logged;

  /// Refused for good, with the reason. Kept on the device, never resent.
  final List<({PendingBlock block, String message})> refused;

  /// No answer or a server error: sent again on the next sync, same id.
  final List<PendingBlock> remaining;

  const BlockSyncReport({
    this.logged = const [],
    this.refused = const [],
    this.remaining = const [],
  });
}

/// Reports every saved block with `log_task_block`, oldest first, always
/// with the block id it was saved with, so each block counts on the day it
/// was done even before (or without) its task being finished.
///
/// A block leaves the outbox only when the server has it. A refused block is
/// kept, marked with the reason, in the outbox and in its task's saved blocks
/// (where it stops counting toward the task); a completion already queued
/// with it is withdrawn, since the task is no longer covered.
class PendingBlockSync {
  /// [stillCurrent]: as for [PendingCompletionSync], so a block is only ever
  /// sent, and its answer applied, while its own account is signed in.
  PendingBlockSync(this._store, this._send, {bool Function()? stillCurrent})
    : _stillCurrent = stillCurrent ?? _always;

  static bool _always() => true;

  final TaskTimerStore _store;
  final bool Function() _stillCurrent;

  /// The account this outbox works for.
  String? get userId => _store.userId;
  final Future<SendResult> Function(PendingBlock block) _send;
  Future<BlockSyncReport>? _running;

  /// Blocks of [taskId] not answered yet (a completion of the task waits).
  Future<bool> hasUnsent(String taskId) async => (await _store.loadBlocks())
      .any((b) => b.taskId == taskId && b.refused == null);

  /// One pass over the outbox. A second call while one is running waits for
  /// it and then makes its own pass.
  Future<BlockSyncReport> flush() async {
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

  Future<BlockSyncReport> _flushOnce() async {
    await _addMissing();
    final logged = <PendingBlock>[];
    final refused = <({PendingBlock block, String message})>[];
    final remaining = <PendingBlock>[];
    for (final b in await _store.loadBlocks()) {
      if (b.refused != null) continue;
      if (!_stillCurrent()) {
        remaining.add(b);
        continue;
      }
      final SendResult result;
      try {
        result = await _send(b);
      } catch (_) {
        remaining.add(b);
        continue;
      }
      if (!_stillCurrent()) {
        remaining.add(b); // answer may be for another session: resent later
        continue;
      }
      switch (result.outcome) {
        case SendOutcome.synced:
          try {
            await _store.markBlock(b.taskId, b.blockId, logged: true);
          } catch (_) {}
          await _store.removeBlock(b.blockId);
          logged.add(b);
        case SendOutcome.rejected:
          final message = result.message ?? '';
          // Marked in the saved blocks first: if that fails, the block stays
          // in the outbox unmarked and is tried again, never lost.
          try {
            await _store.markBlock(b.taskId, b.blockId, refused: message);
            await _withdrawCompletion(b);
            await _store.refuseBlock(b.blockId, message);
          } catch (_) {
            remaining.add(b);
            continue;
          }
          refused.add((block: b, message: message));
        case SendOutcome.retry || SendOutcome.notOwner:
          remaining.add(b);
      }
    }
    return BlockSyncReport(
      logged: logged,
      refused: refused,
      remaining: remaining,
    );
  }

  /// A saved block that never made it into the outbox (its write failed
  /// after the block itself was saved) is added now.
  Future<void> _addMissing() async {
    final Map<String, TaskProgress> all;
    final Set<String> queued;
    try {
      all = await _store.loadAllProgress();
      queued = {for (final b in await _store.loadBlocks()) b.blockId};
    } catch (_) {
      return;
    }
    for (final p in all.values) {
      for (final s in p.segments) {
        if (!s.pending || queued.contains(s.id)) continue;
        try {
          await _store.addBlock(
            PendingBlock(blockId: s.id!, taskId: p.taskId, segment: s),
          );
        } catch (_) {}
      }
    }
  }

  /// A queued completion that contains [block] can no longer go out: the
  /// refused block does not count, so the task is not covered.
  Future<void> _withdrawCompletion(PendingBlock block) async {
    for (final c in await _store.loadPending()) {
      if (c.taskId != block.taskId) continue;
      if (c.segments?.contains(block.segment) ?? false) {
        await _store.removePending(c.clientId);
      }
    }
  }
}
