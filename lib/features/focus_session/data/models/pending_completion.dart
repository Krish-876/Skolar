/// A task timer that ran to the end on this device and still has to reach the
/// server. Saved locally the moment the timer finishes, so it survives being
/// offline or the app being closed; synced with `complete_task` using the same
/// [clientId] on every attempt (the server treats a repeat as a no-op).
class PendingCompletion {
  final String taskId;

  /// One UUID per timer session; the idempotency key for `complete_task`.
  final String clientId;

  /// When the timer started (UTC), as measured on the device.
  final DateTime startedAt;

  /// How long the timer ran, from the monotonic stopwatch.
  final int durationSeconds;

  /// Device-local calendar date the timer finished on (`yyyy-MM-dd`).
  final String completedOn;

  const PendingCompletion({
    required this.taskId,
    required this.clientId,
    required this.startedAt,
    required this.durationSeconds,
    required this.completedOn,
  });

  Map<String, dynamic> toJson() => {
    'taskId': taskId,
    'clientId': clientId,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'durationSeconds': durationSeconds,
    'completedOn': completedOn,
  };

  factory PendingCompletion.fromJson(Map<String, dynamic> json) =>
      PendingCompletion(
        taskId: json['taskId'] as String,
        clientId: json['clientId'] as String,
        startedAt: DateTime.parse(json['startedAt'] as String).toUtc(),
        durationSeconds: json['durationSeconds'] as int,
        completedOn: json['completedOn'] as String,
      );
}

/// A timer that is running right now. Persisted only so that a restart can
/// notice a timer that was interrupted by the app being closed; it is never
/// resumed (leaving the app resets a task timer).
class ActiveTaskTimer {
  final String taskId;
  final String clientId;
  final DateTime startedAt;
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
