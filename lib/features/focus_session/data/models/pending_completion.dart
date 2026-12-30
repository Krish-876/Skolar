import '../../../dashboard/domain/entities/dashboard_entity.dart'
    show TaskSegment;

export '../../../dashboard/domain/entities/dashboard_entity.dart'
    show TaskSegment;

/// A task whose blocks added up to its timer on this device and that still
/// has to reach the server. Saved locally the moment the last block finishes,
/// so it survives being offline or the app being closed; synced with
/// `complete_task` using the same [clientId] on every attempt (the server
/// treats a repeat as a no-op).
class PendingCompletion {
  final String taskId;

  /// One UUID per task, kept from its first block to the completion; the
  /// idempotency key for `complete_task`.
  final String clientId;

  /// When the first block started (UTC), as measured on the device.
  final DateTime startedAt;

  /// Total running time of all blocks, from the monotonic stopwatch.
  final int durationSeconds;

  /// Device-local calendar date the last block finished on (`yyyy-MM-dd`).
  final String completedOn;

  /// Every block, sent as `p_segments`. Null for a completion queued by a
  /// version of the app without blocks: it is sent the old way, as one
  /// interval from [startedAt].
  final List<TaskSegment>? segments;

  const PendingCompletion({
    required this.taskId,
    required this.clientId,
    required this.startedAt,
    required this.durationSeconds,
    required this.completedOn,
    this.segments,
  });

  Map<String, dynamic> toJson() => {
    'taskId': taskId,
    'clientId': clientId,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'durationSeconds': durationSeconds,
    'completedOn': completedOn,
    if (segments != null) 'segments': segments!.map((s) => s.toJson()).toList(),
  };

  factory PendingCompletion.fromJson(Map<String, dynamic> json) =>
      PendingCompletion(
        taskId: json['taskId'] as String,
        clientId: json['clientId'] as String,
        startedAt: DateTime.parse(json['startedAt'] as String).toUtc(),
        durationSeconds: json['durationSeconds'] as int,
        completedOn: json['completedOn'] as String,
        segments: (json['segments'] as List<dynamic>?)
            ?.map((e) => TaskSegment.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

/// A block that is running right now. Persisted only so that a restart can
/// notice a block that was interrupted by the app being closed; the block
/// itself is never resumed (leaving the app discards the current block), but
/// the task's saved blocks are kept.
class ActiveTaskTimer {
  final String taskId;
  final String clientId;
  final DateTime startedAt;

  /// Length of this block.
  final int plannedSeconds;

  const ActiveTaskTimer({
    required this.taskId,
    required this.clientId,
    required this.startedAt,
    required this.plannedSeconds,
  });

  Map<String, dynamic> toJson() => {
    'taskId': taskId,
    'clientId': clientId,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'plannedSeconds': plannedSeconds,
  };

  factory ActiveTaskTimer.fromJson(Map<String, dynamic> json) =>
      ActiveTaskTimer(
        taskId: json['taskId'] as String,
        clientId: json['clientId'] as String,
        startedAt: DateTime.parse(json['startedAt'] as String).toUtc(),
        plannedSeconds: json['plannedSeconds'] as int,
      );
}

/// The finished blocks of a task that is not complete yet, kept on the
/// device until the task is completed or dropped. Survives the app being
/// closed and the task moving to another day.
class TaskProgress {
  final String taskId;

  /// Stays the same from the first block to `complete_task`.
  final String clientId;
  final List<TaskSegment> segments;

  /// Set when the server refused the completion made of these blocks for
  /// good (the reason to show). The blocks are kept, but are never sent
  /// again on their own: the student decides to start the task over.
  final String? rejectedMessage;

  const TaskProgress({
    required this.taskId,
    required this.clientId,
    required this.segments,
    this.rejectedMessage,
  });

  /// Seconds that count toward the task: every block the server did not
  /// refuse.
  int get savedSeconds => countedSegments.fold(0, (sum, s) => sum + s.seconds);

  /// Blocks that count toward the task (all but refused ones).
  List<TaskSegment> get countedSegments =>
      segments.where((s) => s.refused == null).toList();

  /// Blocks the server refused: kept, shown, never counted.
  List<TaskSegment> get refusedSegments =>
      segments.where((s) => s.refused != null).toList();

  bool get rejected => rejectedMessage != null;

  TaskProgress withSegment(TaskSegment segment) => TaskProgress(
    taskId: taskId,
    clientId: clientId,
    segments: [...segments, segment],
    rejectedMessage: rejectedMessage,
  );

  TaskProgress withRejection(String message) => TaskProgress(
    taskId: taskId,
    clientId: clientId,
    segments: segments,
    rejectedMessage: message,
  );

  Map<String, dynamic> toJson() => {
    'taskId': taskId,
    'clientId': clientId,
    'segments': segments.map((s) => s.toJson()).toList(),
    if (rejectedMessage != null) 'rejectedMessage': rejectedMessage,
  };

  factory TaskProgress.fromJson(Map<String, dynamic> json) => TaskProgress(
    taskId: json['taskId'] as String,
    clientId: json['clientId'] as String,
    segments: (json['segments'] as List<dynamic>)
        .map((e) => TaskSegment.fromJson(e as Map<String, dynamic>))
        .toList(),
    rejectedMessage: json['rejectedMessage'] as String?,
  );
}

/// One finished block waiting to be reported with `log_task_block`, kept
/// until the server accepts it, or refuses it for good ([refused] is then
/// the reason and it is never sent again). Independent of the task's saved
/// blocks, so a block still counts when its task is later dropped or started
/// over.
class PendingBlock {
  final String blockId;
  final String taskId;
  final TaskSegment segment;
  final String? refused;

  const PendingBlock({
    required this.blockId,
    required this.taskId,
    required this.segment,
    this.refused,
  });

  PendingBlock withRefusal(String message) => PendingBlock(
    blockId: blockId,
    taskId: taskId,
    segment: segment,
    refused: message,
  );

  Map<String, dynamic> toJson() => {
    'blockId': blockId,
    'taskId': taskId,
    'segment': segment.toJson(),
    if (refused != null) 'refused': refused,
  };

  factory PendingBlock.fromJson(Map<String, dynamic> json) => PendingBlock(
    blockId: json['blockId'] as String,
    taskId: json['taskId'] as String,
    segment: TaskSegment.fromJson(json['segment'] as Map<String, dynamic>),
    refused: json['refused'] as String?,
  );
}
