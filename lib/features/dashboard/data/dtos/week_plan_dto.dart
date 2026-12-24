import '../../domain/entities/week_plan.dart';

/// Parses the `POST /study-plan/{user_id}/week` response body.
///
/// Throws [FormatException] when a required field is missing or the wrong
/// type, so a malformed response is never shown as a plan.
WeekPlan weekPlanFromJson(Map<String, dynamic> json) {
  final rawDays = _map(json['days'], 'days');
  final keys = rawDays.keys.toList()..sort();
  final days = <String, List<WeekPlanTask>>{
    for (final k in keys)
      k: _list(
        rawDays[k],
        'days.$k',
      ).map((t) => _task(_map(t, 'task'))).toList(growable: false),
  };

  final rawBehind = json['behind_weeks'];
  final behind = <String, int>{};
  if (rawBehind is Map) {
    rawBehind.forEach((k, v) {
      if (v is num && v > 0) behind[k.toString()] = v.toInt();
    });
  }

  return WeekPlan(
    status: _status(json['status']),
    today: _str(json['today'], 'today'),
    until: _str(json['until'], 'until'),
    days: days,
    changes: _changes(_map(json['changes'], 'changes')),
    examsWithoutTopics: [
      for (final e in json['exams_without_topics'] as List? ?? const [])
        if (e is Map)
          ExamWithoutTopics(
            subject: e['subject']?.toString() ?? 'A subject',
            examType: e['exam_type']?.toString() ?? '',
            examDate: e['exam_date']?.toString() ?? '',
          ),
    ],
    behindWeeks: behind,
    options: [
      for (final o in json['options'] as List? ?? const [])
        if (o is Map) ?_option(o),
    ],
    minutesShort: (json['minutes_short'] as num?)?.toInt() ?? 0,
    saved: json['saved'] == true,
    dryRun: json['dry_run'] != false,
    knowledgeGaps: _knowledgeGaps(json['knowledge_gaps']),
    heldNotCounted: _heldNotCounted(json['warnings']),
    goalShorts: _goalShorts(json['warnings']),
    startBy: _startBy(json['start_by']),
  );
}

/// `start_by`, best effort: missing or malformed means nothing is shown.
StartBy? _startBy(Object? raw) {
  if (raw is! Map) return null;
  final date = raw['date'];
  final limit = raw['limited_by'];
  if (date is! String || DateTime.tryParse(date) == null || limit is! Map) {
    return null;
  }
  final label = limit['label'];
  final day = limit['date'];
  return StartBy(
    date: date,
    limitedByLabel: label is String ? label.trim() : '',
    limitedByDate: day is String ? day : '',
  );
}

/// `goal_minimum_short` warnings, best effort: a malformed one is left out.
List<GoalShort> _goalShorts(Object? warnings) {
  if (warnings is! List) return const [];
  return [
    for (final w in warnings)
      if (w is Map &&
          w['code'] == 'goal_minimum_short' &&
          w['goal'] is String &&
          (w['goal'] as String).trim().isNotEmpty &&
          w['minutes_short'] is num &&
          (w['minutes_short'] as num) > 0)
        GoalShort(
          goal: (w['goal'] as String).trim(),
          minutesShort: (w['minutes_short'] as num).toInt(),
        ),
  ];
}

/// `knowledge_gaps`, best effort: a missing or malformed value (or entry) is
/// left out, never a reason to refuse the plan.
List<KnowledgeGap> _knowledgeGaps(Object? raw) {
  if (raw is! List) return const [];
  final out = <KnowledgeGap>[];
  for (final g in raw) {
    if (g is! Map) continue;
    final held = <HeldTopic>[];
    for (final h in g['held_topics'] is List ? g['held_topics'] as List : []) {
      if (h is! Map) continue;
      final name = h['name'];
      if (name is! String || name.trim().isEmpty) continue;
      held.add(
        HeldTopic(
          name: name.trim(),
          reason: _heldReason(h['reason']),
          hasKeptTask: h['has_kept_task'] == true,
        ),
      );
    }
    final missing = <String>[
      for (final f
          in g['missing_foundations'] is List
              ? g['missing_foundations'] as List
              : [])
        if (f is Map && f['name'] is String && (f['name'] as String).isNotEmpty)
          (f['name'] as String).trim(),
    ];
    final area = g['track_name'];
    out.add(
      KnowledgeGap(
        areaName: area is String && area.trim().isNotEmpty ? area.trim() : null,
        heldTopics: held,
        missingFoundations: missing,
      ),
    );
  }
  return out;
}

HeldReason _heldReason(Object? v) => switch (v) {
  'foundations_not_done' => HeldReason.foundationsNotDone,
  'prerequisite_held' => HeldReason.prerequisiteHeld,
  'level_unknown' => HeldReason.levelUnknown,
  'level_not_started' => HeldReason.levelNotStarted,
  _ => HeldReason.other,
};

int _heldNotCounted(Object? warnings) {
  if (warnings is! List) return 0;
  for (final w in warnings) {
    if (w is Map && w['code'] == 'held_topics_not_counted') {
      final n = w['count'];
      return n is num && n > 0 ? n.toInt() : 0;
    }
  }
  return 0;
}

WeekPlanStatus _status(Object? v) => switch (v) {
  'needs_hours' => WeekPlanStatus.needsHours,
  'needs_topics' => WeekPlanStatus.needsTopics,
  'on_track' => WeekPlanStatus.onTrack,
  'at_risk' => WeekPlanStatus.atRisk,
  'infeasible' => WeekPlanStatus.infeasible,
  _ => throw FormatException('Unknown plan status: $v'),
};

WeekPlanTask _task(Map<String, dynamic> t) => WeekPlanTask(
  id: _str(t['id'], 'task.id'),
  day: _str(t['day'], 'task.day'),
  title: _str(t['title'], 'task.title'),
  subject: t['subject'] as String?,
  studyTopicId: t['study_topic_id'] as String?,
  minutes: (t['minutes'] as num?)?.toInt() ?? 0,
  fixed: t['fixed'] == true,
  isStudents: t['source'] == 'student',
  reason: t['reason']?.toString() ?? '',
);

WeekPlanChanges _changes(Map<String, dynamic> c) {
  List<String> ids(String key) => [
    for (final x in c[key] as List? ?? const []) x.toString(),
  ];
  return WeekPlanChanges(
    added: ids('added'),
    moved: [
      for (final m in c['moved'] as List? ?? const [])
        if (m is Map)
          WeekPlanMove(
            id: m['id'].toString(),
            from: m['from'].toString(),
            to: m['to'].toString(),
          ),
    ],
    updated: ids('updated'),
    dropped: ids('dropped'),
    missed: ids('missed'),
    skipped: ids('skipped'),
    unchanged: (c['unchanged'] as num?)?.toInt() ?? 0,
  );
}

/// Unknown kinds are left out: the UI only shows options it can explain.
PlanOption? _option(Map<dynamic, dynamic> o) {
  List<String> names() => [
    for (final x in o['topics'] as List? ?? const []) x.toString(),
  ];
  return switch (o['kind']) {
    'more_minutes' => MoreMinutesOption(
      (o['extra_minutes_per_day'] as num?)?.toInt() ?? 0,
    ),
    'skip_optional' => SkipOptionalOption(names()),
    'move_date' => MoveDateOption(
      days: (o['days'] as num?)?.toInt() ?? 0,
      topics: names(),
    ),
    'pause_goal_minimums' => PauseGoalMinimumsOption([
      for (final x in o['goals'] as List? ?? const []) x.toString(),
    ]),
    _ => null,
  };
}

Map<String, dynamic> _map(Object? v, String field) {
  if (v is Map) return Map<String, dynamic>.from(v);
  throw FormatException('Expected an object for $field');
}

List<dynamic> _list(Object? v, String field) {
  if (v is List) return v;
  throw FormatException('Expected a list for $field');
}

String _str(Object? v, String field) {
  if (v is String) return v;
  throw FormatException('Expected text for $field');
}
