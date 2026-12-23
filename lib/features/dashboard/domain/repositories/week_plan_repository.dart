import '../entities/week_plan.dart';

/// Why a week-plan request failed. Each has its own message in the UI.
enum WeekPlanErrorKind {
  /// No connection to the server.
  offline,

  /// The request took too long; a save may or may not have happened.
  timeout,

  /// 409: the tasks changed while saving; nothing was applied.
  conflict,

  /// 422: the request was unusable (usually the device clock is off).
  invalid,

  /// 429: too many requests.
  rateLimited,

  /// The session has ended.
  signedOut,

  /// Anything else (5xx, an unreadable response).
  server,

  /// Set by the app, never by the server: task completions saved offline
  /// could not be synced, so the planner was not asked (it would plan
  /// without them).
  unsyncedCompletions,
}

class WeekPlanException implements Exception {
  final WeekPlanErrorKind kind;
  final String? detail;
  const WeekPlanException(this.kind, [this.detail]);

  @override
  String toString() =>
      'WeekPlanException($kind${detail == null ? '' : ': $detail'})';
}

abstract class WeekPlanRepository {
  /// Plans the next 7 days. [localNow] is device time with its UTC offset;
  /// [requestId] is reused for a preview, its save and every retry, so
  /// repeating a request never saves twice. Throws [WeekPlanException].
  Future<WeekPlan> planWeek({
    required String localNow,
    required String requestId,
    required bool dryRun,
  });
}
