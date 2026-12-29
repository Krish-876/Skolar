import 'dart:async';

import '../data/models/pending_completion.dart';
import 'pending_completion_sync.dart' show SendOutcome;
import 'task_timer_store.dart';

/// What one pass over the block queue did.
class BlockSyncReport {
  /// Blocks the server now has (including "already logged").
  final List<PendingBlock> synced;

  /// Blocks the server refused for good. They are dropped from the queue
  /// silently: each one is still in its task's saved blocks and reaches the
  /// server with the task's completion.
  final List<PendingBlock> rejected;

  /// Blocks still queued (no answer); tried again later.
  final List<PendingBlock> remaining;

  const BlockSyncReport({
    this.synced = const [],
    this.rejected = const [],
    this.remaining = const [],
  });
}

/// Reports saved task-timer blocks to the server one by one
/// (`log_task_block`), oldest first, always with the block id they were saved
/// with, so their focus time counts on the day they were done before the task
/// is finished. A block leaves the queue only when the server has it or has
/// refused it for good.
class PendingBlockSync {
  PendingBlockSync(this._store, this._send);

  final TaskTimerStore _store;
  final Future<SendOutcome> Function(PendingBlock block) _send;
  Future<BlockSyncReport>? _running;

  /// One pass over the queue. A second call while one is running waits for it
  /// and then makes its own pass, so a block saved in the meantime is never
  /// skipped and never sent twice at once.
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
    final synced = <PendingBlock>[];
    final rejected = <PendingBlock>[];
    final remaining = <PendingBlock>[];
    final List<PendingBlock> queue;
    try {
      queue = await _store.loadBlocks();
    } catch (_) {
      return const BlockSyncReport(); // local storage unavailable
    }
    for (final b in queue) {
      SendOutcome outcome;
      try {
        outcome = await _send(b);
      } catch (_) {
        outcome = SendOutcome.retry;
      }
      switch (outcome) {
        case SendOutcome.synced:
          await _store.removeBlock(b.blockId);
          synced.add(b);
        case SendOutcome.rejected:
          await _store.removeBlock(b.blockId);
          rejected.add(b);
        case SendOutcome.retry:
          remaining.add(b);
      }
    }
    return BlockSyncReport(
      synced: synced,
      rejected: rejected,
      remaining: remaining,
    );
  }
}
