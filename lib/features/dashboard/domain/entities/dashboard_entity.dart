/// A single day's completion data, used by the streak strip and rollups.
///
/// [date] is always a local calendar date (midnight, no time component)
/// — never a UTC instant — since a "day" for streak purposes is defined
/// by the student's local clock.
///
/// [sessionCount] is the number of activity_log rows for this day (used
/// by the heatmap tint — previously called tasksCompleted).
///
/// [focusSecondsThisDay] is the sum of duration_seconds only for rows
/// that meet or exceed the configured threshold (used for the hours badge).
class DailyCompletion {
  final DateTime date;

  /// Number of focus sessions logged on this day (drives heatmap tint).
  /// Replaces the old `tasksCompleted` field; semantics differ: these are
  /// session-count rows, not task-completion events. isActiveDay semantics
  /// are preserved: any session > 0 counts as an active day.
  final int sessionCount;

  /// Focus seconds that met the counting threshold on this day (the
  /// "productive time" the weekly analysis charts).
  final int focusSeconds;

  const DailyCompletion({
    required this.date,
    required this.sessionCount,
    this.focusSeconds = 0,
  });

  /// A day counts toward the streak if at least one session was logged.
  bool get isActiveDay => sessionCount > 0;

  /// Legacy accessor so widgets that read `.tasksCompleted` keep compiling
  /// without changes; both refer to the same value.
  @Deprecated('Use sessionCount instead. Represents focus session events.')
  int get tasksCompleted => sessionCount;
}

/// Supabase-sourced counters — deliberately separate from [DashboardPlan]
/// (which comes from Nova) so the two data sources never get conflated.
class ProgressStats {
  final int tasksCompletedThisWeek;
  final int tasksPlannedThisWeek;

  /// Total focus seconds that meet the threshold, in the open semester's
  /// counted range ([semesterStart], [semesterEnd]); 0 with no open semester.
  /// Format in presentation only (presentation/providers compute hours label).
  final int focusSecondsThisSemester;

  /// Focus seconds that meet the threshold for the current configured week.
  final int focusSecondsThisWeek;

  /// Focus seconds that meet the threshold for the device-local date at load.
  final int focusSecondsToday;

  /// Rolling window (semester range), one entry per calendar day, most
  /// recent day last. Days with no sessions will still be present if the
  /// datasource includes them, but may also be absent — the widget handles
  /// both via a Map lookup with a default of zero.
  final List<DailyCompletion> dailyCompletions;

  /// Days in the current streak, worked out by the data layer.
  final int currentStreak;

  /// First day of the current configured week (local midnight), when known.
  final DateTime? weekStart;

  /// The open semester's counted range: its start to the later of its end
  /// and today. Null with no open semester.
  final DateTime? semesterStart;
  final DateTime? semesterEnd;

  /// Sessions per calendar month from [semesterStart]'s month to
  /// [semesterEnd]'s, for the chart's Semester range.
  final List<int> semesterMonthlySessions;

  const ProgressStats({
    required this.currentStreak,
    required this.tasksCompletedThisWeek,
    required this.tasksPlannedThisWeek,
    required this.focusSecondsThisSemester,
    required this.focusSecondsThisWeek,
    required this.focusSecondsToday,
    required this.dailyCompletions,
    this.weekStart,
    this.semesterStart,
    this.semesterEnd,
    this.semesterMonthlySessions = const [],
  });

  double get weeklyCompletionRatio => tasksPlannedThisWeek == 0
      ? 0.0
      : (tasksCompletedThisWeek / tasksPlannedThisWeek).clamp(0.0, 1.0);

  /// Convenience accessor in hours (for display).
  double get hoursThisWeek => focusSecondsThisWeek / 3600.0;

  /// Convenience accessor in hours (for display).
  double get hoursThisSemester => focusSecondsThisSemester / 3600.0;
}

/// One finished block of a task timer: when it started (UTC) and how long the
/// stopwatch ran. A task's blocks go to `complete_task` as `p_segments`.
class TaskSegment {
  final DateTime startedAt;
  final int seconds;

  /// The block's client id: `log_task_block`'s idempotency key and the
  /// `activity_log` row's id. Null only for blocks saved by an app version
  /// that did not report blocks one by one.
  final String? id;

  /// Device-local date the block ended (`yyyy-MM-dd`): the day it counts on.
  final String? day;

  /// The server has this block (`log_task_block` accepted it).
  final bool logged;

  /// Why the server refused this block for good, or null. A refused block is
  /// kept on the device but does not count toward its task.
  final String? refused;

  const TaskSegment({
    required this.startedAt,
    required this.seconds,
    this.id,
    this.day,
    this.logged = false,
    this.refused,
  });

  /// Saved but not yet accepted or refused by the server.
  bool get pending => id != null && !logged && refused == null;

  TaskSegment withState({bool? logged, String? refused}) => TaskSegment(
    startedAt: startedAt,
    seconds: seconds,
    id: id,
    day: day,
    logged: logged ?? this.logged,
    refused: refused ?? this.refused,
  );

  /// How the block is stored on the device.
  Map<String, dynamic> toJson() => {
    ...toRpcJson(),
    if (logged) 'logged': true,
    if (refused != null) 'refused': refused,
  };

  /// How the block is sent in `complete_task`'s `p_segments`.
  Map<String, dynamic> toRpcJson() => {
    'started_at': startedAt.toUtc().toIso8601String(),
    'seconds': seconds,
    if (id != null) 'id': id,
    if (day != null) 'day': day,
  };

  factory TaskSegment.fromJson(Map<String, dynamic> json) => TaskSegment(
    startedAt: DateTime.parse(json['started_at'] as String).toUtc(),
    seconds: json['seconds'] as int,
    id: json['id'] as String?,
    day: json['day'] as String?,
    logged: json['logged'] == true,
    refused: json['refused'] as String?,
  );

  /// The same block: same start and length (id, day and state aside).
  @override
  bool operator ==(Object other) =>
      other is TaskSegment &&
      other.startedAt == startedAt &&
      other.seconds == seconds;

  @override
  int get hashCode => Object.hash(startedAt, seconds);

  @override
  String toString() => 'TaskSegment($startedAt, ${seconds}s)';
}

/// One item in a Nova-generated plan.
class DashboardTask {
  final String id;
  final String title;
  final String subject;
  final Duration timerDuration;
  final bool completed;

  /// True when Nova's planner made this task (`tasks.origin = 'nova'`).
  final bool fromNova;

  /// The study topic this task works on, if any, and its name.
  final String? studyTopicId;
  final String? studyTopicName;

  /// Planned for an earlier day (or marked missed) and listed today only
  /// because this device has saved blocks for it.
  final bool carriedOver;

  /// For a task from the student's DSA problem list (`tasks.problem_slot`):
  /// 'new' or 'revision'; null for every other task.
  final String? problemSlot;

  /// The problem's page, when the problem is still in the list.
  final String? problemUrl;

  /// Whether "Solved alone" / "Needed help" reached the server for this task.
  final bool problemAnswered;

  const DashboardTask({
    required this.id,
    required this.title,
    required this.subject,
    required this.timerDuration,
    this.completed = false,
    this.fromNova = false,
    this.studyTopicId,
    this.studyTopicName,
    this.carriedOver = false,
    this.problemSlot,
    this.problemUrl,
    this.problemAnswered = false,
  });

  /// What "two blocks in a row on one topic" compares: the study topic, or
  /// the task's topic text when no study topic is linked.
  String get topicKey => studyTopicId != null
      ? 'study:$studyTopicId'
      : 'topic:${subject.trim().toLowerCase()}';

  /// A task from the student's DSA problem list.
  bool get isProblemTask => problemSlot != null;

  /// Done, but "Solved alone" / "Needed help" has not reached the server.
  bool get needsProblemAnswer => isProblemTask && completed && !problemAnswered;

  DashboardTask copyWith({bool? completed}) => DashboardTask(
    id: id,
    title: title,
    subject: subject,
    timerDuration: timerDuration,
    completed: completed ?? this.completed,
    fromNova: fromNova,
    studyTopicId: studyTopicId,
    studyTopicName: studyTopicName,
    carriedOver: carriedOver,
    problemSlot: problemSlot,
    problemUrl: problemUrl,
    problemAnswered: problemAnswered,
  );
}

/// Mirrors the future `POST /reasoning/{user_id}/run` response shape:
/// `{plan, stale, note}`.
class DashboardPlan {
  /// Today's tasks only (the streak and the progress ring count them).
  final List<DashboardTask> tasks;
  final bool stale;
  final String? note;

  /// Done DSA problem tasks from earlier days still waiting for "Solved
  /// alone" / "Needed help". Their problem is not planned again until
  /// answered, so they are asked about whatever day they were done.
  final List<DashboardTask> unansweredProblems;

  const DashboardPlan({
    required this.tasks,
    this.stale = false,
    this.note,
    this.unansweredProblems = const [],
  });

  /// Every problem task to ask about: today's done ones not answered yet,
  /// then earlier ones.
  List<DashboardTask> get problemsToAnswer => [
    ...tasks.where((t) => t.needsProblemAnswer),
    ...unansweredProblems,
  ];

  List<DashboardTask> get remainingTasks =>
      tasks.where((t) => !t.completed).toList(growable: false);
}

/// A subject the student can attach a new task to (`user_subjects.id`).
class SubjectOption {
  final String id;
  final String name;
  const SubjectOption({required this.id, required this.name});
}
