import '../../domain/entities/dashboard_entity.dart';

/// DTO for the `get_activity_daily` RPC response row.
///
/// The RPC returns: (day date, sessions int8, counted_focus_seconds int8).
/// `sessions`  = count of all rows for this day (heatmap).
/// `counted_focus_seconds` = SUM(duration_seconds) where duration >= threshold.
class ActivityDailyRowDto {
  final String day; // ISO yyyy-MM-dd
  final int sessions;
  final int countedFocusSeconds;

  const ActivityDailyRowDto({
    required this.day,
    required this.sessions,
    required this.countedFocusSeconds,
  });

  factory ActivityDailyRowDto.fromJson(Map<String, dynamic> json) =>
      ActivityDailyRowDto(
        day: json['day'] as String,
        sessions: (json['sessions'] as num).toInt(),
        countedFocusSeconds: (json['counted_focus_seconds'] as num).toInt(),
      );

  DailyCompletion toEntity() => DailyCompletion(
    date: DateTime.parse(day),
    sessionCount: sessions,
    focusSeconds: countedFocusSeconds,
  );
}

class DailyCompletionDto {
  final String date; // ISO yyyy-MM-dd
  final int tasksCompleted;
  final int focusSeconds;

  const DailyCompletionDto({
    required this.date,
    required this.tasksCompleted,
    this.focusSeconds = 0,
  });

  factory DailyCompletionDto.fromJson(Map<String, dynamic> json) =>
      DailyCompletionDto(
        date: json['date'] as String,
        tasksCompleted: json['tasksCompleted'] as int,
        focusSeconds: json['focusSeconds'] as int? ?? 0,
      );

  Map<String, dynamic> toJson() => {
    'date': date,
    'tasksCompleted': tasksCompleted,
    'focusSeconds': focusSeconds,
  };

  DailyCompletion toEntity() => DailyCompletion(
    date: DateTime.parse(date),
    sessionCount: tasksCompleted,
    focusSeconds: focusSeconds,
  );
}

class ProgressStatsDto {
  final int tasksCompletedThisWeek;
  final int tasksPlannedThisWeek;
  final int focusSecondsThisSemester;
  final int focusSecondsThisWeek;
  final int focusSecondsToday;
  final List<DailyCompletionDto> dailyCompletions;
  final int currentStreak;

  /// ISO yyyy-MM-dd: first day of the current configured week.
  final String? weekStart;

  /// ISO yyyy-MM-dd: the open semester's counted range (see ProgressStats).
  final String? semesterStart;
  final String? semesterEnd;
  final List<int> semesterMonthlySessions;

  const ProgressStatsDto({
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

  factory ProgressStatsDto.fromJson(Map<String, dynamic> json) =>
      ProgressStatsDto(
        currentStreak: json['currentStreak'] as int,
        tasksCompletedThisWeek: json['tasksCompletedThisWeek'] as int,
        tasksPlannedThisWeek: json['tasksPlannedThisWeek'] as int,
        focusSecondsThisSemester: json['focusSecondsThisSemester'] as int,
        focusSecondsThisWeek: json['focusSecondsThisWeek'] as int,
        focusSecondsToday: json['focusSecondsToday'] as int,
        dailyCompletions: (json['dailyCompletions'] as List)
            .map((e) => DailyCompletionDto.fromJson(e as Map<String, dynamic>))
            .toList(),
        weekStart: json['weekStart'] as String?,
        semesterStart: json['semesterStart'] as String?,
        semesterEnd: json['semesterEnd'] as String?,
        semesterMonthlySessions: [
          for (final v
              in (json['semesterMonthlySessions'] as List?) ?? const [])
            (v as num).toInt(),
        ],
      );

  Map<String, dynamic> toJson() => {
    'currentStreak': currentStreak,
    'tasksCompletedThisWeek': tasksCompletedThisWeek,
    'tasksPlannedThisWeek': tasksPlannedThisWeek,
    'focusSecondsThisSemester': focusSecondsThisSemester,
    'focusSecondsThisWeek': focusSecondsThisWeek,
    'focusSecondsToday': focusSecondsToday,
    'dailyCompletions': dailyCompletions.map((e) => e.toJson()).toList(),
    'weekStart': weekStart,
    'semesterStart': semesterStart,
    'semesterEnd': semesterEnd,
    'semesterMonthlySessions': semesterMonthlySessions,
  };

  ProgressStats toEntity() => ProgressStats(
    currentStreak: currentStreak,
    tasksCompletedThisWeek: tasksCompletedThisWeek,
    tasksPlannedThisWeek: tasksPlannedThisWeek,
    focusSecondsThisSemester: focusSecondsThisSemester,
    focusSecondsThisWeek: focusSecondsThisWeek,
    focusSecondsToday: focusSecondsToday,
    dailyCompletions: dailyCompletions.map((e) => e.toEntity()).toList(),
    weekStart: weekStart == null ? null : DateTime.tryParse(weekStart!),
    semesterStart: semesterStart == null
        ? null
        : DateTime.tryParse(semesterStart!),
    semesterEnd: semesterEnd == null ? null : DateTime.tryParse(semesterEnd!),
    semesterMonthlySessions: semesterMonthlySessions,
  );
}

class DashboardTaskDto {
  final String id;
  final String title;
  final String subject;
  final int timerMinutes;
  final bool completed;
  final bool fromNova;
  final String? studyTopicId;
  final String? studyTopicName;
  final String? problemSlot;
  final String? problemUrl;
  final bool problemAnswered;

  /// From an earlier day, listed because this device has saved blocks for it.
  final bool carriedOver;

  const DashboardTaskDto({
    required this.id,
    required this.title,
    required this.subject,
    required this.timerMinutes,
    this.completed = false,
    this.fromNova = false,
    this.studyTopicId,
    this.studyTopicName,
    this.carriedOver = false,
    this.problemSlot,
    this.problemUrl,
    this.problemAnswered = false,
  });

  factory DashboardTaskDto.fromJson(Map<String, dynamic> json) =>
      DashboardTaskDto(
        id: json['id'] as String,
        title: json['title'] as String,
        subject: json['subject'] as String,
        timerMinutes: json['timerMinutes'] as int,
        completed: json['completed'] as bool? ?? false,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'subject': subject,
    'timerMinutes': timerMinutes,
    'completed': completed,
  };

  DashboardTask toEntity() => DashboardTask(
    id: id,
    title: title,
    subject: subject,
    timerDuration: Duration(minutes: timerMinutes),
    completed: completed,
    fromNova: fromNova,
    studyTopicId: studyTopicId,
    studyTopicName: studyTopicName,
    carriedOver: carriedOver,
    problemSlot: problemSlot,
    problemUrl: problemUrl,
    problemAnswered: problemAnswered,
  );
}

/// Mirrors the future Nova `POST /reasoning/{user_id}/run` response:
/// `{plan, stale, note}`.
class DashboardPlanDto {
  final List<DashboardTaskDto> plan;
  final bool stale;
  final String? note;

  /// See [DashboardPlan.unansweredProblems].
  final List<DashboardTaskDto> unansweredProblems;

  const DashboardPlanDto({
    required this.plan,
    this.stale = false,
    this.note,
    this.unansweredProblems = const [],
  });

  factory DashboardPlanDto.fromJson(Map<String, dynamic> json) =>
      DashboardPlanDto(
        plan: (json['plan'] as List)
            .map((e) => DashboardTaskDto.fromJson(e as Map<String, dynamic>))
            .toList(),
        stale: json['stale'] as bool? ?? false,
        note: json['note'] as String?,
      );

  Map<String, dynamic> toJson() => {
    'plan': plan.map((e) => e.toJson()).toList(),
    'stale': stale,
    'note': note,
  };

  DashboardPlan toEntity() => DashboardPlan(
    tasks: plan.map((e) => e.toEntity()).toList(),
    stale: stale,
    note: note,
    unansweredProblems: unansweredProblems.map((e) => e.toEntity()).toList(),
  );
}

/// One of the student's own `user_subjects` rows, labelled for a picker.
class SubjectOptionDto {
  final String id;
  final String name;
  const SubjectOptionDto({required this.id, required this.name});

  SubjectOption toEntity() => SubjectOption(id: id, name: name);
}
