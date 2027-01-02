import 'package:flutter/foundation.dart' show debugPrint;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/utils/week_utils.dart';
import '../../../holiday/data/holiday_repository.dart';
import '../../../holiday/domain/holiday.dart';
import '../../../study_setup/data/datasources/study_setup_datasource.dart';
import '../../../study_setup/domain/entities/study_setup.dart';
import '../../domain/entities/dashboard_entity.dart' show TaskSegment;
import '../dtos/dashboard_dto.dart';
import '../streak.dart';
import 'dashboard_datasource.dart';

/// Live Supabase implementation of [DashboardDataSource].
///
/// Calls the `get_activity_daily` RPC (SECURITY INVOKER, auth.uid() scoped)
/// once, over the last 365 days up to the end of the semester or week, then
/// aggregates in Dart:
///
/// - semester total  = sum of counted_focus_seconds within the open semester
///   (student_semesters), from its start to the later of its end and today
/// - this week total = sum of counted_focus_seconds within the calendar week
/// - heatmap data    = 30-day daily completions array with session counts
/// - current streak  = counted back over every loaded day
///
/// Plan and task completion read the `tasks` table (RLS: SELECT own rows only)
/// and write through the `complete_task` RPC.
///
/// `tasks` has no client INSERT/UPDATE path; new tasks go through the
/// `add_task` RPC (see [addTask]) and removed ones through `remove_task` (see
/// [removeTask]).
/// The open semester's counted range: [startsOn] to the later of [endsOn]
/// and [today] (a semester whose end date passed keeps counting until the
/// student closes it).
(DateTime, DateTime) semesterCountRange(
  DateTime startsOn,
  DateTime endsOn,
  DateTime today,
) => (startsOn, endsOn.isBefore(today) ? today : endsOn);

/// Counted focus seconds in [start]..[end], and sessions per calendar month
/// from [start]'s month to [end]'s.
({int seconds, List<int> monthlySessions}) semesterActivity(
  Iterable<ActivityDailyRowDto> daily,
  DateTime start,
  DateTime end,
) {
  final months = (end.year - start.year) * 12 + end.month - start.month + 1;
  final monthly = List<int>.filled(months < 1 ? 0 : months, 0);
  var seconds = 0;
  for (final r in daily) {
    final d = DateTime.parse(r.day);
    if (d.isBefore(start) || d.isAfter(end)) continue;
    seconds += r.countedFocusSeconds;
    monthly[(d.year - start.year) * 12 + d.month - start.month] += r.sessions;
  }
  return (seconds: seconds, monthlySessions: monthly);
}

class DashboardSupabaseDataSource implements DashboardDataSource {
  final SupabaseClient _client;

  /// Sunday = 7 (Dart's DateTime.weekday convention).
  /// Cached in memory; call [invalidateConfigCache] to refresh.
  int? _cachedWeekStartDay;

  final DateTime Function() _now;

  /// Ids of the tasks this device holds work for (saved timer blocks, or a
  /// completion waiting to sync), and how to forget the blocks of tasks that
  /// turn out to be done or dropped. Both optional: without them no earlier
  /// task is listed.
  final Future<Set<String>> Function()? _locallyHeldTaskIds;
  final Future<void> Function(Set<String> taskIds)? _forgetSavedBlocks;

  DashboardSupabaseDataSource(
    this._client, {
    DateTime Function()? now,
    Future<Set<String>> Function()? locallyHeldTaskIds,
    Future<void> Function(Set<String> taskIds)? forgetSavedBlocks,
  }) : _now = now ?? DateTime.now,
       _locallyHeldTaskIds = locallyHeldTaskIds,
       _forgetSavedBlocks = forgetSavedBlocks;

  /// Every holiday that covers a day on or after [from], past ones included:
  /// their days neither grow nor break the streak. Empty when not loadable,
  /// so the streak is then counted as before holiday mode.
  Future<List<Holiday>> _holidaysSince(DateTime from) async {
    try {
      return await HolidaySupabaseRepository(_client).since(from);
    } catch (e) {
      debugPrint('Holidays for the streak failed to load: $e');
      return const [];
    }
  }

  /// Null when never set or not loadable: the streak then has no rest days.
  Future<WeekMinutes?> _studyMinutes() async {
    try {
      return await StudySetupSupabaseDataSource(_client).getStudyMinutes();
    } catch (_) {
      return null;
    }
  }

  void invalidateConfigCache() {
    _cachedWeekStartDay = null;
  }

  Future<int> _weekStartDay() async {
    if (_cachedWeekStartDay != null) return _cachedWeekStartDay!;

    try {
      final uid = _client.auth.currentUser?.id;
      // Per-user override first, then fall back to global (user_id IS NULL).
      // nullsFirst: false ensures non-null user_id row sorts before NULL global row.
      final res = await _client
          .from('nova_config')
          .select('value, user_id')
          .eq('key', 'week_start_day')
          .or(
            uid != null ? 'user_id.eq.$uid,user_id.is.null' : 'user_id.is.null',
          )
          .order('user_id', ascending: false, nullsFirst: false)
          .limit(1)
          .maybeSingle();

      if (res != null) {
        final raw = res['value'];
        int? parsed;
        if (raw is int) {
          parsed = raw;
        } else if (raw is String) {
          parsed = int.tryParse(raw);
        } else if (raw is Map || raw is List) {
          final str = raw.toString().replaceAll('"', '').trim();
          parsed = int.tryParse(str);
        }
        if (parsed != null && parsed >= 1 && parsed <= 7) {
          _cachedWeekStartDay = parsed;
          return parsed;
        }
      }
    } catch (_) {
      // Degrade gracefully to documented default (Sunday)
    }

    // Default: Sunday = 7
    _cachedWeekStartDay = 7;
    return 7;
  }

  @override
  Future<ProgressStatsDto> getProgressStats() async {
    final today = _now();
    final todayLocal = DateTime(today.year, today.month, today.day);

    // The open semester is the only source of "current".
    final semRow = await _client
        .from('student_semesters')
        .select('starts_on, ends_on')
        .isFilter('closed_at', null)
        .maybeSingle();
    final (DateTime, DateTime)? semRange = semRow == null
        ? null
        : semesterCountRange(
            DateTime.parse(semRow['starts_on'] as String),
            DateTime.parse(semRow['ends_on'] as String),
            todayLocal,
          );

    final startDay = await _weekStartDay();
    final weekStart = weekStartFor(todayLocal, startDay);
    final weekEnd = DateTime(
      weekStart.year,
      weekStart.month,
      weekStart.day + 6,
    );

    final heatmapEnd = todayLocal;

    // One RPC call. The last 365 days, for the streak, also cover the
    // semester, week and heatmap starts.
    var queryStart = DateTime(
      todayLocal.year,
      todayLocal.month,
      todayLocal.day - 364,
    );
    if (semRange != null && semRange.$1.isBefore(queryStart)) {
      queryStart = semRange.$1;
    }

    DateTime queryEnd = weekEnd;
    if (heatmapEnd.isAfter(queryEnd)) queryEnd = heatmapEnd;

    final fromStr = _dateStr(queryStart);
    final toStr = _dateStr(queryEnd);
    final weekTaskCounts = await _weekTaskCounts(weekStart, weekEnd);

    // Call RPC — returns rows for days that have at least one counted session.
    final dynamic rows = await _client.rpc(
      'get_activity_daily',
      params: {'p_from': fromStr, 'p_to': toStr},
    );

    final daily = (rows as List<dynamic>)
        .map((r) => ActivityDailyRowDto.fromJson(r as Map<String, dynamic>))
        .toList();

    final dailyByDateStr = <String, ActivityDailyRowDto>{
      for (final r in daily) r.day: r,
    };

    final semester = semRange == null
        ? null
        : semesterActivity(daily, semRange.$1, semRange.$2);

    // This week total: sum of countedFocusSeconds within [weekStart, weekEnd]
    int weekSeconds = 0;
    for (final r in daily) {
      final d = DateTime.parse(r.day);
      if (!d.isBefore(weekStart) && !d.isAfter(weekEnd)) {
        weekSeconds += r.countedFocusSeconds;
      }
    }

    // 30-day heatmap daily completions: each of the 30 days present, most recent day last
    final completions = List.generate(30, (i) {
      final dayDate = DateTime(
        todayLocal.year,
        todayLocal.month,
        todayLocal.day - (29 - i),
      );
      final dateStr = _dateStr(dayDate);
      final row = dailyByDateStr[dateStr];
      return DailyCompletionDto(
        date: dateStr,
        tasksCompleted: row?.sessions ?? 0,
        focusSeconds: row?.countedFocusSeconds ?? 0,
      );
    });

    // Over every loaded day, not only the heatmap's 30.
    final streak = currentStreak(
      activeDays: {
        for (final r in daily)
          if (r.sessions > 0) DateTime.parse(r.day),
      },
      today: todayLocal,
      from: queryStart,
      weekMinutes: await _studyMinutes(),
      holidays: await _holidaysSince(queryStart),
    );

    return ProgressStatsDto(
      currentStreak: streak,
      tasksCompletedThisWeek: weekTaskCounts.completed,
      tasksPlannedThisWeek: weekTaskCounts.planned,
      focusSecondsThisSemester: semester?.seconds ?? 0,
      focusSecondsThisWeek: weekSeconds,
      focusSecondsToday:
          dailyByDateStr[_dateStr(todayLocal)]?.countedFocusSeconds ?? 0,
      dailyCompletions: completions,
      weekStart: _dateStr(weekStart),
      semesterStart: semRange == null ? null : _dateStr(semRange.$1),
      semesterEnd: semRange == null ? null : _dateStr(semRange.$2),
      semesterMonthlySessions: semester?.monthlySessions ?? const [],
    );
  }

  // The two DSA embeds name their foreign key: dsa_problem_answers also links
  // tasks to dsa_problems, so a bare `dsa_problems(...)` would be ambiguous.
  static const _taskColumns =
      'id, title, topic, timer_seconds, status, user_subject_id, origin, '
      'study_topic_id, study_topics(name), problem_slot, '
      'dsa_problems!tasks_problem_id_fkey(url), '
      'dsa_problem_answers!dsa_problem_answers_task_id_fkey(outcome)';

  /// Today's tasks (device-local date), dropped ones hidden. Tasks Nova
  /// rolled forward carry the new `planned_for`, so they appear here too.
  /// After them come tasks from other days that this device has saved timer
  /// blocks for, pending or missed (see [_carriedTasks]).
  ///
  /// First asks `plan_today` to add today's DSA problem tasks (and move
  /// unfinished ones to today). That call is idempotent and best effort: if
  /// it fails, today's tasks still load.
  @override
  Future<DashboardPlanDto> getPlan() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    await _planToday(today);
    return _fetchPlan(today);
  }

  Future<void> _planToday(DateTime today) async {
    try {
      await _client.rpc(
        'plan_today',
        params: {'p_local_date': _dateStr(today)},
      );
    } catch (_) {
      // No DSA tasks this time; the plan itself must still load.
    }
  }

  Future<DashboardPlanDto> _fetchPlan(DateTime today) async {
    final rows = await _client
        .from('tasks')
        .select(_taskColumns)
        .eq('planned_for', _dateStr(today))
        .neq('status', 'dropped')
        .order('priority', ascending: true);
    final todays = (rows as List<dynamic>)
        .map((r) => _taskFromRow(r as Map<String, dynamic>))
        .toList();
    final carried = await _carriedTasks(_dateStr(today));
    final plan = [...todays, ...carried];
    final planIds = {for (final t in plan) t.id};
    return DashboardPlanDto(
      plan: plan,
      unansweredProblems: [
        for (final t in await _unansweredProblems())
          if (!planIds.contains(t.id)) t,
      ],
    );
  }

  /// Tasks planned for another day that this device holds work for (saved
  /// blocks, or a completion still waiting to sync), still pending or
  /// missed: tapping one resumes its blocks, a missed one can still be
  /// completed from them, and one waiting to sync keeps its label. The saved blocks of tasks that
  /// are done or dropped are forgotten here; nothing else ever deletes them.
  /// A failure here only leaves those tasks out of the list.
  Future<List<DashboardTaskDto>> _carriedTasks(String today) async {
    final savedIds = _locallyHeldTaskIds;
    if (savedIds == null) return const [];
    try {
      final ids = await savedIds();
      if (ids.isEmpty) return const [];
      final rows = await _client
          .from('tasks')
          .select('$_taskColumns, planned_for')
          .inFilter('id', ids.toList())
          .order('planned_for', ascending: true)
          .order('priority', ascending: true);
      final closed = <String>{};
      final carried = <DashboardTaskDto>[];
      for (final r in (rows as List<dynamic>).cast<Map<String, dynamic>>()) {
        final status = r['status'];
        if (status == 'done' || status == 'dropped') {
          closed.add(r['id'] as String);
        } else if (r['planned_for'] != today &&
            (status == 'pending' || status == 'missed')) {
          carried.add(_taskFromRow(r, carriedOver: true));
        }
      }
      if (closed.isNotEmpty) await _forgetSavedBlocks?.call(closed);
      return carried;
    } catch (_) {
      return const [];
    }
  }

  /// `unanswered_problem_tasks`: done problem tasks from any day whose answer
  /// was never given. Best effort: on failure today's plan still loads, and
  /// they are asked about on a later load.
  Future<List<DashboardTaskDto>> _unansweredProblems() async {
    try {
      final dynamic rows = await _client.rpc('unanswered_problem_tasks');
      if (rows is! List) return const [];
      return [
        for (final r in rows.whereType<Map<String, dynamic>>())
          DashboardTaskDto(
            id: r['id'] as String,
            title: r['title'] as String,
            subject: r['topic'] as String,
            timerMinutes: ((r['timer_seconds'] as num) / 60).ceil(),
            completed: true,
            problemSlot: r['problem_slot'] as String?,
            problemUrl: r['url'] as String?,
          ),
      ];
    } catch (_) {
      return const [];
    }
  }

  static DashboardTaskDto _taskFromRow(
    Map<String, dynamic> r, {
    bool carriedOver = false,
  }) => DashboardTaskDto(
    id: r['id'] as String,
    title: r['title'] as String,
    // No join to subject names yet; the topic is the closest label.
    subject: r['topic'] as String,
    timerMinutes: ((r['timer_seconds'] as num) / 60).ceil(),
    completed: r['status'] == 'done',
    fromNova: r['origin'] == 'nova',
    studyTopicId: r['study_topic_id'] as String?,
    studyTopicName: _topicName(r['study_topics']),
    carriedOver: carriedOver,
    problemSlot: r['problem_slot'] as String?,
    problemUrl: _embedded(r['dsa_problems'])?['url'] as String?,
    problemAnswered: _embedded(r['dsa_problem_answers']) != null,
  );

  /// A to-one embed: PostgREST returns an object, or a list of at most one
  /// object when it cannot tell the relation is one-to-one.
  static Map<String, dynamic>? _embedded(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is List && value.isNotEmpty && value.first is Map) {
      return Map<String, dynamic>.from(value.first as Map);
    }
    return null;
  }

  /// The embedded `study_topics(name)`; null when the topic is not linked or
  /// not readable.
  static String? _topicName(Object? embedded) {
    final name = embedded is Map ? embedded['name'] : null;
    return name is String && name.trim().isNotEmpty ? name.trim() : null;
  }

  Future<({int planned, int completed})> _weekTaskCounts(
    DateTime weekStart,
    DateTime weekEnd,
  ) async {
    try {
      final rows = await _client
          .from('tasks')
          .select('status')
          .gte('planned_for', _dateStr(weekStart))
          .lte('planned_for', _dateStr(weekEnd))
          .neq('status', 'dropped');
      final list = rows as List<dynamic>;
      final done = list.where((r) => (r as Map)['status'] == 'done').length;
      return (planned: list.length, completed: done);
    } catch (_) {
      // Task counts must never break the rest of the progress stats.
      return (planned: 0, completed: 0);
    }
  }

  /// Completes [taskId] via the `complete_task` RPC with what the device's
  /// local timer measured, then returns the refreshed plan. The server only
  /// sanity-checks the claim (start within the last 7 days and not more than
  /// 5 minutes in the future, duration covers the task's timer, no overlap
  /// with another session that recorded its start) and caps the logged duration at twice the timer.
  ///
  /// [clientId] is the idempotency key (the activity row id): the caller keeps
  /// it for the whole session and passes the same value on every retry, so a
  /// request that succeeded but whose response was lost comes back as
  /// `already_completed`.
  ///
  /// Throws [TaskCompletionException] for the RPC's business errors, except
  /// TK001 (already done) which is success: the goal state is reached.
  /// Anything else (no response, unknown server error) is rethrown so the
  /// caller can keep the completion queued and retry.
  @override
  Future<DashboardPlanDto> completeTask({
    required String taskId,
    required String clientId,
    required int durationSeconds,
    required DateTime startedAt,
    required DateTime completedOn,
    List<TaskSegment>? segments,
  }) async {
    try {
      await _client.rpc(
        'complete_task',
        params: {
          'p_task_id': taskId,
          'p_client_id': clientId,
          'p_duration_seconds': durationSeconds,
          'p_completed_on': _dateStr(completedOn),
          'p_started_at': startedAt.toUtc().toIso8601String(),
          // Left out (not null) for an old queued completion, so the call is
          // exactly the 5-argument one it was made as.
          if (segments != null)
            'p_segments': segments.map((s) => s.toRpcJson()).toList(),
        },
      );
    } on PostgrestException catch (e) {
      final error = TaskCompletionException.fromCode(e.code, e.message);
      if (error == null) rethrow; // unknown/network: caller retries same id
      if (error.error != TaskCompletionError.alreadyCompleted) throw error;
    }
    final now = DateTime.now();
    return _fetchPlan(DateTime(now.year, now.month, now.day));
  }

  /// Reports one timer block through `log_task_block`. Its business errors
  /// (TK005, 42501, 22003, 22004) are final: [TaskBlockException]. Anything
  /// else (no response, unknown server error) is rethrown so the caller keeps
  /// the block queued and retries with the same id.
  @override
  Future<void> logTaskBlock({
    required String blockId,
    required String taskId,
    required DateTime startedAt,
    required int seconds,
    required String day,
  }) async {
    try {
      await _client.rpc(
        'log_task_block',
        params: {
          'p_block_id': blockId,
          'p_task_id': taskId,
          'p_started_at': startedAt.toUtc().toIso8601String(),
          'p_seconds': seconds,
          'p_completed_on': day,
        },
      );
    } on PostgrestException catch (e) {
      final error = TaskBlockException.fromCode(e.code, e.message);
      if (error == null) rethrow;
      throw error;
    }
  }

  /// Creates a task via the `add_task` RPC with named arguments, then returns
  /// the refreshed plan. `p_planned_for` is the device-local calendar date.
  ///
  /// [clientId] is the idempotency key (becomes `tasks.id`): the caller
  /// generates it once per form open and passes the same value on retry, so a
  /// request that succeeded but whose response was lost creates nothing twice.
  ///
  /// Throws [AddTaskException] for the RPC's known codes; anything else
  /// (network, unknown) is rethrown so the caller can retry with the same key.
  @override
  Future<DashboardPlanDto> addTask({
    required String title,
    required String topic,
    required DateTime plannedFor,
    required int timerSeconds,
    required String clientId,
    String? userSubjectId,
  }) async {
    try {
      await _client.rpc(
        'add_task',
        params: {
          'p_title': title,
          'p_topic': topic,
          'p_planned_for': _dateStr(plannedFor),
          'p_timer_seconds': timerSeconds,
          'p_client_id': clientId,
          'p_user_subject_id': ?userSubjectId,
        },
      );
    } on PostgrestException catch (e) {
      final error = AddTaskException.fromCode(e.code, e.message);
      if (error == null) rethrow;
      throw error;
    }
    final now = DateTime.now();
    return _fetchPlan(DateTime(now.year, now.month, now.day));
  }

  /// The student's own subjects (RLS limits `user_subjects` to their rows),
  /// labelled with the catalog or custom subject name.
  @override
  Future<List<SubjectOptionDto>> getUserSubjects() async {
    // The open semester's subjects, plus older ones with an exam still ahead
    // (they stay in the plan until that exam).
    final today = _now();
    final todayStr = _dateStr(DateTime(today.year, today.month, today.day));
    final open = await _client
        .from('student_semesters')
        .select('label')
        .isFilter('closed_at', null)
        .maybeSingle();
    final openLabel = open?['label'] as String?;
    final rows = await _client
        .from('user_subjects')
        .select(
          'id, semester, subjects(name), custom_subjects(name), '
          'user_subject_exams(exam_date)',
        );
    final byName = <String, (SubjectOptionDto, bool)>{};
    for (final r in rows as List<dynamic>) {
      final m = r as Map<String, dynamic>;
      final name =
          (m['subjects'] as Map<String, dynamic>?)?['name'] ??
          (m['custom_subjects'] as Map<String, dynamic>?)?['name'];
      if (name is! String) continue;
      final isOpen = openLabel != null && m['semester'] == openLabel;
      final examAhead = ((m['user_subject_exams'] as List?) ?? const []).any(
        (e) =>
            ((e as Map)['exam_date'] as String? ?? '').compareTo(todayStr) >= 0,
      );
      if (!isOpen && !examAhead) continue;
      // A retaken subject appears once: the open semester's row wins.
      final seen = byName[name];
      if (seen != null && (seen.$2 || !isOpen)) continue;
      byName[name] = (
        SubjectOptionDto(id: m['id'] as String, name: name),
        isOpen,
      );
    }
    final options = [for (final v in byName.values) v.$1]
      ..sort((a, b) => a.name.compareTo(b.name));
    return options;
  }

  /// Takes [taskId] off the plan via the `remove_task` RPC: a pending or
  /// missed task becomes dropped, one dropped before stays as it is. Nothing
  /// is deleted. [skipTopic] also marks the task's study topic skipped in
  /// the same transaction (a done topic stays done; a topic with no link, or
  /// one the student can no longer see, is left alone and that is still a
  /// success).
  ///
  /// Throws [RemoveTaskException] for the RPC's known codes; anything else
  /// (network, unknown) is rethrown.
  @override
  Future<void> removeTask(String taskId, {bool skipTopic = false}) async {
    try {
      await _client.rpc(
        'remove_task',
        params: {'p_task_id': taskId, 'p_skip_topic': skipTopic},
      );
    } on PostgrestException catch (e) {
      final error = RemoveTaskException.fromCode(e.code);
      if (error == null) rethrow;
      throw error;
    }
  }

  // ---------------------------------------------------------------------------

  static String _dateStr(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

/// A timer block the server refused for good (`log_task_block`), with the
/// reason to show. The block stays on the device and does not count.
class TaskBlockException implements Exception {
  final String message;
  const TaskBlockException(this.message);

  /// Maps a Postgres error code, or null if it is not a final refusal.
  static TaskBlockException? fromCode(String? code, String? raw) {
    final text = raw ?? '';
    switch (code) {
      case 'TK005' when text.contains('overlaps'):
        return const TaskBlockException(
          'It overlaps another session you already logged.',
        );
      case 'TK005' when text.contains('more than 7 days ago'):
        return const TaskBlockException(
          'It reached the server more than 7 days after it was done.',
        );
      case 'TK005' when text.contains('future') || text.contains('day'):
        return const TaskBlockException(
          'Its time didn\'t match the server\'s. Check your phone\'s date '
          'and time.',
        );
      case 'TK005':
        return const TaskBlockException('The server couldn\'t verify it.');
      case '42501':
        return const TaskBlockException('Its task could not be found.');
      case '22003' || '22004':
        return const TaskBlockException('Its record on this phone is invalid.');
    }
    return null;
  }

  @override
  String toString() => 'TaskBlockException: $message';
}

/// Business failures of the `complete_task` RPC (SQLSTATE -> meaning).
enum TaskCompletionError {
  /// TK001 - treated as success by the data source; never thrown.
  alreadyCompleted,

  /// TK002 - the week ended before the task was done.
  missed,

  /// TK003 - the task was dropped from the plan, by Nova or by the student.
  dropped,

  /// TK004 - logged duration shorter than the task's timer.
  durationTooShort,

  /// 42501 - no such task for this user.
  notFound,

  /// TK005 - the server rejected the reported session: start time outside the
  /// last 7 days or more than 5 minutes in the future, duration below the
  /// task's timer, or overlap with another session.
  sessionRejected,
}

class TaskCompletionException implements Exception {
  final TaskCompletionError error;
  final String message;
  const TaskCompletionException(this.error, this.message);

  /// Maps a Postgres error code, or null if it is not a known RPC code.
  static TaskCompletionException? fromCode(String? code, String? raw) {
    switch (code) {
      case 'TK001':
        return const TaskCompletionException(
          TaskCompletionError.alreadyCompleted,
          'This task is already completed.',
        );
      case 'TK002':
        return const TaskCompletionException(
          TaskCompletionError.missed,
          'This task was missed and can no longer be completed.',
        );
      case 'TK003':
        return const TaskCompletionException(
          TaskCompletionError.dropped,
          'This task was removed from your plan.',
        );
      case 'TK004':
        return const TaskCompletionException(
          TaskCompletionError.durationTooShort,
          'Focus for the full timer before completing this task.',
        );
      case '42501':
        return const TaskCompletionException(
          TaskCompletionError.notFound,
          'This task could not be found.',
        );
      case 'TK005' when raw != null && raw.contains('more than 90 days old'):
        return const TaskCompletionException(
          TaskCompletionError.sessionRejected,
          'The first block of this task is more than 90 days old, so the task '
          'can\'t be completed from these blocks. Tap the task to start it '
          'again.',
        );
      case 'TK005':
        return const TaskCompletionException(
          TaskCompletionError.sessionRejected,
          'This session could not be verified, so the task was not marked '
          'done. Check that your device clock is correct, that your last '
          'block is less than 7 days old and that no block overlaps another '
          'session, then tap the task to start it again.',
        );
    }
    return null;
  }

  @override
  String toString() => 'TaskCompletionException($error): $message';
}

/// Business failures of the `add_task` RPC (SQLSTATE -> meaning).
enum AddTaskError {
  /// 28000 - no signed-in user.
  signedOut,

  /// 22004 / 22003 / 22023 - an argument failed validation; [message] is the
  /// server's explanation (e.g. "title must not be empty").
  invalid,

  /// 42501 - the chosen subject is not the caller's.
  subjectNotYours,

  /// 54000 - the week already holds the maximum number of tasks.
  weekFull,
}

class AddTaskException implements Exception {
  final AddTaskError error;
  final String message;
  const AddTaskException(this.error, this.message);

  /// Maps a Postgres error code, or null if it is not a known RPC code.
  static AddTaskException? fromCode(String? code, String? raw) {
    switch (code) {
      case '28000':
        return const AddTaskException(
          AddTaskError.signedOut,
          'You are signed out. Sign in again to add tasks.',
        );
      case '22004':
      case '22003':
      case '22023':
        final detail = raw?.trim();
        return AddTaskException(
          AddTaskError.invalid,
          detail == null || detail.isEmpty ? 'Check the task details.' : detail,
        );
      case '42501':
        return const AddTaskException(
          AddTaskError.subjectNotYours,
          'That subject is not one of yours.',
        );
      case '54000':
        return const AddTaskException(
          AddTaskError.weekFull,
          'You have too many tasks planned that week.',
        );
    }
    return null;
  }

  @override
  String toString() => 'AddTaskException($error): $message';
}

/// Business failures of the `remove_task` RPC (SQLSTATE -> meaning).
enum RemoveTaskError {
  /// 28000 - no signed-in user.
  signedOut,

  /// 42501 - no such task for this user.
  notFound,

  /// TK001 - the task is done; finished work is kept.
  finished,
}

class RemoveTaskException implements Exception {
  final RemoveTaskError error;
  final String message;
  const RemoveTaskException(this.error, this.message);

  /// Maps a Postgres error code, or null if it is not a known RPC code.
  static RemoveTaskException? fromCode(String? code) {
    switch (code) {
      case '28000':
        return const RemoveTaskException(
          RemoveTaskError.signedOut,
          'You are signed out. Sign in again to change your tasks.',
        );
      case '42501':
        return const RemoveTaskException(
          RemoveTaskError.notFound,
          'This task could not be found.',
        );
      case 'TK001':
        return const RemoveTaskException(
          RemoveTaskError.finished,
          'This task is already finished. Finished work is kept in your '
          'history.',
        );
    }
    return null;
  }

  @override
  String toString() => 'RemoveTaskException($error): $message';
}
