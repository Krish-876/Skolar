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
/// tasks, blocks waiting to be reported one by one, finished tasks waiting
/// to sync, and the run of blocks on one topic.
///
/// Every record carries the account that made it (`ownerId`). The app uses
/// [TaskTimerStore.forAccount]: it sees, changes and removes only the records
/// of the signed-in account, stamps that account on everything it writes,
/// and keeps other accounts' records on the device untouched (a sign-out
/// clears nothing). A completion queued before records had an owner can be
/// tried by any account, until the server says that account does not own
/// its task ([markNotOwned]).
///
/// Writes of completions and saved blocks throw [TaskTimerStorageException]
/// when the platform reports that nothing was written.
class TaskTimerStore {
  /// Every record on the device, whatever its account; writes keep the
  /// owner a record already has. For tests and tools.
  const TaskTimerStore() : userId = null, _scoped = false;

  /// The records of account [userId] only. Null means signed out: nothing
  /// is visible and nothing can be written.
  const TaskTimerStore.forAccount(this.userId) : _scoped = true;

  /// The account this store works for (null: device-wide, or signed out).
  final String? userId;
  final bool _scoped;

  static const _activeKey = 'task_timer.active';
  static const _pendingKey = 'task_timer.pending';
  static const _progressKey = 'task_timer.progress';
  static const _topicRunKey = 'task_timer.topic_run';
  static const _blocksKey = 'task_timer.blocks';

  /// A record of [ownerId] belongs to this store's account.
  bool _mine(String? ownerId) =>
      !_scoped || (userId != null && ownerId == userId);

  /// This account may send [c]: its own, or an unowned one the server has
  /// not refused to this account as "not your task".
  bool _mayTry(PendingCompletion c) =>
      !_scoped ||
      (userId != null &&
          (c.ownerId == userId ||
              (c.ownerId == null && !c.notOwnedBy.contains(userId))));

  /// The owner to write on a record that had [current].
  String? _owner(String? current) => _scoped ? userId : current;

  void _checkSignedIn() {
    if (_scoped && userId == null) {
      throw const TaskTimerStorageException('signed out: nothing is saved');
    }
  }

  Future<ActiveTaskTimer?> loadActive() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_activeKey);
    if (raw == null) return null;
    final ActiveTaskTimer timer;
    try {
      timer = ActiveTaskTimer.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      await prefs.remove(_activeKey); // corrupt record: treat as none
      return null;
    }
    return _mine(timer.ownerId) ? timer : null;
  }

  Future<void> saveActive(ActiveTaskTimer timer) async {
    _checkSignedIn();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _activeKey,
      jsonEncode(timer.withOwner(_owner(timer.ownerId)).toJson()),
    );
  }

  /// Removes this account's running-block record; another account's stays.
  Future<void> clearActive() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_activeKey);
    if (raw == null) return;
    try {
      final timer = ActiveTaskTimer.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
      if (!_mine(timer.ownerId)) return;
    } catch (_) {
      // Corrupt: nobody's.
    }
    await prefs.remove(_activeKey);
  }

  /// Completions this account may send, oldest first.
  Future<List<PendingCompletion>> loadPending() async {
    final prefs = await SharedPreferences.getInstance();
    return _decode(prefs.getString(_pendingKey)).where(_mayTry).toList();
  }

  /// Adds [completion], replacing this account's entry with the same client
  /// id.
  Future<void> addPending(PendingCompletion completion) async {
    _checkSignedIn();
    final prefs = await SharedPreferences.getInstance();
    final list = _decode(prefs.getString(_pendingKey))
      ..removeWhere((c) => c.clientId == completion.clientId && _mayTry(c))
      ..add(completion.copyWith(ownerId: _owner(completion.ownerId)));
    await _write(prefs, _pendingKey, _encode(list));
  }

  Future<void> removePending(String clientId) async {
    final prefs = await SharedPreferences.getInstance();
    final list = _decode(prefs.getString(_pendingKey))
      ..removeWhere((c) => c.clientId == clientId && _mayTry(c));
    await prefs.setString(_pendingKey, _encode(list));
  }

  /// The server said the unowned completion [clientId] is not this account's
  /// task (42501): it is kept for other accounts and never tried by this one
  /// again. An owned completion is not changed.
  Future<void> markNotOwned(String clientId) async {
    final me = userId;
    if (!_scoped || me == null) return;
    final prefs = await SharedPreferences.getInstance();
    final list = [
      for (final c in _decode(prefs.getString(_pendingKey)))
        c.clientId == clientId && c.ownerId == null
            ? c.copyWith(notOwnedBy: {...c.notOwnedBy, me}.toList())
            : c,
    ];
    await _write(prefs, _pendingKey, _encode(list));
  }

  /// Saved blocks of this account's unfinished tasks, by task id. Throws
  /// [TaskTimerStorageException] when the saved blocks exist but cannot be
  /// read, so a caller never mistakes them for "nothing saved".
  Future<Map<String, TaskProgress>> loadAllProgress() async {
    final prefs = await SharedPreferences.getInstance();
    return Map.fromEntries(
      _decodeProgress(
        prefs.getString(_progressKey),
      ).entries.where((e) => _mine(e.value.ownerId)),
    );
  }

  Future<TaskProgress?> loadProgress(String taskId) async =>
      (await loadAllProgress())[taskId];

  /// Saves [progress]. What the server said about a block (logged or
  /// refused, recorded by the block sync while a timer screen was open) is
  /// kept, so a timer holding an older copy cannot undo it.
  Future<void> saveProgress(TaskProgress progress) async {
    _checkSignedIn();
    final prefs = await SharedPreferences.getInstance();
    final all = _decodeProgress(prefs.getString(_progressKey));
    final stored = all[progress.taskId];
    if (stored != null && !_mine(stored.ownerId)) {
      throw const TaskTimerStorageException(
        'these saved blocks belong to another account',
      );
    }
    all[progress.taskId] = _keepStates(
      progress.copyWith(ownerId: _owner(progress.ownerId)),
      stored,
    );
    await _write(prefs, _progressKey, _encodeProgress(all));
  }

  static TaskProgress _keepStates(TaskProgress next, TaskProgress? stored) {
    if (stored == null || stored.clientId != next.clientId) return next;
    final known = {
      for (final s in stored.segments)
        if (s.id != null) s.id!: s,
    };
    return TaskProgress(
      taskId: next.taskId,
      clientId: next.clientId,
      rejectedMessage: next.rejectedMessage ?? stored.rejectedMessage,
      ownerId: next.ownerId,
      segments: [
        for (final s in next.segments)
          switch (known[s.id]) {
            final old? => s.withState(
              logged: s.logged || old.logged,
              refused: s.refused ?? old.refused,
            ),
            null => s,
          },
      ],
    );
  }

  /// Records the server's answer for block [blockId] of [taskId] in its saved
  /// blocks, if they are still on the device and this account's.
  Future<void> markBlock(
    String taskId,
    String blockId, {
    bool logged = false,
    String? refused,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final all = _decodeProgress(prefs.getString(_progressKey));
    final progress = all[taskId];
    if (progress == null ||
        !_mine(progress.ownerId) ||
        !progress.segments.any((s) => s.id == blockId)) {
      return;
    }
    all[taskId] = progress.copyWith(
      segments: [
        for (final s in progress.segments)
          s.id == blockId ? s.withState(logged: logged, refused: refused) : s,
      ],
    );
    await _write(prefs, _progressKey, _encodeProgress(all));
  }

  /// This account's blocks waiting to be reported, and its refused ones
  /// (kept), oldest first. Throws [TaskTimerStorageException] when the
  /// record cannot be read.
  Future<List<PendingBlock>> loadBlocks() async {
    final prefs = await SharedPreferences.getInstance();
    return _decodeBlocks(
      prefs.getString(_blocksKey),
    ).where((b) => _mine(b.ownerId)).toList();
  }

  /// Adds [block], unless one with the same id is already there (its state
  /// is kept).
  Future<void> addBlock(PendingBlock block) async {
    _checkSignedIn();
    final prefs = await SharedPreferences.getInstance();
    final list = _decodeBlocks(prefs.getString(_blocksKey));
    if (list.any((b) => b.blockId == block.blockId)) return;
    list.add(block.withOwner(_owner(block.ownerId)));
    await _write(prefs, _blocksKey, _encodeBlocks(list));
  }

  /// The server has block [blockId]: it leaves the outbox.
  Future<void> removeBlock(String blockId) async {
    final prefs = await SharedPreferences.getInstance();
    final list = _decodeBlocks(prefs.getString(_blocksKey))
      ..removeWhere((b) => b.blockId == blockId && _mine(b.ownerId));
    await _write(prefs, _blocksKey, _encodeBlocks(list));
  }

  /// The server refused block [blockId] for good: it stays, marked, and is
  /// never sent again.
  Future<void> refuseBlock(String blockId, String message) async {
    final prefs = await SharedPreferences.getInstance();
    final list = [
      for (final b in _decodeBlocks(prefs.getString(_blocksKey)))
        b.blockId == blockId && _mine(b.ownerId) ? b.withRefusal(message) : b,
    ];
    await _write(prefs, _blocksKey, _encodeBlocks(list));
  }

  /// Forgets the refused blocks of [taskIds] (done or dropped tasks). Blocks
  /// still waiting to be reported stay: they count whatever the task became.
  Future<void> forgetRefusedBlocks(Iterable<String> taskIds) async {
    final ids = taskIds.toSet();
    if (ids.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final list = _decodeBlocks(prefs.getString(_blocksKey));
    final kept = list
        .where(
          (b) =>
              b.refused == null || !ids.contains(b.taskId) || !_mine(b.ownerId),
        )
        .toList();
    if (kept.length == list.length) return;
    await _write(prefs, _blocksKey, _encodeBlocks(kept));
  }

  static List<PendingBlock> _decodeBlocks(String? raw) {
    if (raw == null) return [];
    final List<dynamic> list;
    try {
      list = jsonDecode(raw) as List<dynamic>;
    } catch (_) {
      // Treating it as empty would let the next write drop every block.
      throw const TaskTimerStorageException('block outbox is unreadable');
    }
    final out = <PendingBlock>[];
    for (final e in list) {
      try {
        out.add(PendingBlock.fromJson(e as Map<String, dynamic>));
      } catch (_) {}
    }
    return out;
  }

  static String _encodeBlocks(List<PendingBlock> list) =>
      jsonEncode(list.map((b) => b.toJson()).toList());

  /// Forgets the saved blocks of [taskIds]: only for tasks that are done
  /// or dropped, or that the student chose to start over. Blocks among them
  /// not yet in the outbox are queued first, so they are still reported; if
  /// that write fails, this throws and nothing is forgotten.
  Future<void> removeProgress(Iterable<String> taskIds) async {
    final ids = taskIds.toSet();
    if (ids.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final all = _decodeProgress(prefs.getString(_progressKey));
    final going = [
      for (final id in ids)
        if (all[id] case final p? when _mine(p.ownerId)) p,
    ];
    if (going.isEmpty) return;

    final outbox = _decodeBlocks(prefs.getString(_blocksKey));
    final queued = {for (final b in outbox) b.blockId};
    final missing = [
      for (final p in going)
        for (final s in p.segments)
          if (s.pending && !queued.contains(s.id))
            PendingBlock(
              blockId: s.id!,
              taskId: p.taskId,
              segment: s,
              ownerId: p.ownerId,
            ),
    ];
    if (missing.isNotEmpty) {
      await _write(prefs, _blocksKey, _encodeBlocks([...outbox, ...missing]));
    }

    for (final p in going) {
      all.remove(p.taskId);
    }
    await _write(prefs, _progressKey, _encodeProgress(all));
  }

  /// The server accepted the completion [clientId] of [taskId]: its saved
  /// blocks are no longer needed. Blocks saved under another client id (the
  /// task was started over since) are kept.
  Future<void> forgetCompletedProgress(String taskId, String clientId) async {
    final prefs = await SharedPreferences.getInstance();
    final all = _decodeProgress(prefs.getString(_progressKey));
    final p = all[taskId];
    if (p == null || p.clientId != clientId || !_mine(p.ownerId)) return;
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
    if (progress == null ||
        progress.clientId != clientId ||
        !_mine(progress.ownerId)) {
      return;
    }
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
