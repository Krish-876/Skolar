import 'dart:async';

import 'package:Skolar/features/dashboard/data/dtos/week_plan_dto.dart';
import 'package:Skolar/features/dashboard/domain/entities/student_goal.dart';
import 'package:Skolar/features/dashboard/domain/repositories/student_goals_repository.dart';
import 'package:Skolar/features/dashboard/domain/entities/week_plan.dart';
import 'package:Skolar/features/dashboard/domain/repositories/week_plan_repository.dart';

/// A response body shaped exactly like `WeekPlanResponse` in
/// backend/nova/api/routers/study_plan.py.
Map<String, dynamic> planJson({
  String status = 'on_track',
  Map<String, List<Map<String, dynamic>>>? days,
  Map<String, dynamic>? changes,
  List<Map<String, dynamic>> examsWithoutTopics = const [],
  Map<String, int> behindWeeks = const {},
  List<Map<String, dynamic>> options = const [],
  List<Map<String, dynamic>> warnings = const [],
  bool saved = false,
  bool dryRun = true,
  Map<String, dynamic>? startBy,
}) => {
  'status': status,
  'today': '2026-12-22',
  'until': '2026-12-28',
  'days':
      days ??
      {
        '2026-12-22': [
          taskJson('a1', '2026-12-22', 'Graphs: BFS', 45),
          taskJson(
            's1',
            '2026-12-22',
            'Lab record',
            30,
            source: 'student',
            reason: '',
          ),
        ],
        '2026-12-23': [taskJson('a2', '2026-12-23', 'Graphs: DFS', 60)],
        '2026-12-24': <Map<String, dynamic>>[],
      },
  'changes':
      changes ??
      {
        'added': ['a1', 'a2'],
        'moved': [
          {'id': 'm1', 'from': '2026-12-21', 'to': '2026-12-23'},
        ],
        'updated': <String>[],
        'dropped': ['d1'],
        'missed': <String>[],
        'skipped': <String>[],
        'unchanged': 1,
      },
  'exams_without_topics': examsWithoutTopics,
  'behind_weeks': behindWeeks,
  'options': options,
  'warnings': warnings,
  'minutes_short': 0,
  'saved': saved,
  'dry_run': dryRun,
  'why_log_id': saved ? 'why-1' : null,
  'start_by': startBy,
};

Map<String, dynamic> taskJson(
  String id,
  String day,
  String title,
  int minutes, {
  String source = 'nova',
  String reason = 'CS F211 Midsem is in 5 days',
}) => {
  'id': id,
  'day': day,
  'title': title,
  'subject': 'DSA',
  'study_topic_id': source == 'nova' ? 'topic-$id' : null,
  'minutes': minutes,
  'fixed': source == 'student',
  'source': source,
  'reason': reason,
};

const emptyChanges = {
  'added': <String>[],
  'moved': <Map<String, dynamic>>[],
  'updated': <String>[],
  'dropped': <String>[],
  'missed': <String>[],
  'skipped': <String>[],
  'unchanged': 3,
};

WeekPlan plan({
  String status = 'on_track',
  Map<String, List<Map<String, dynamic>>>? days,
  Map<String, dynamic>? changes,
  List<Map<String, dynamic>> examsWithoutTopics = const [],
  Map<String, int> behindWeeks = const {},
  List<Map<String, dynamic>> options = const [],
  List<Map<String, dynamic>> warnings = const [],
  bool saved = false,
  bool dryRun = true,
  Map<String, dynamic>? startBy,
}) => weekPlanFromJson(
  planJson(
    status: status,
    days: days,
    changes: changes,
    examsWithoutTopics: examsWithoutTopics,
    behindWeeks: behindWeeks,
    options: options,
    warnings: warnings,
    saved: saved,
    dryRun: dryRun,
    startBy: startBy,
  ),
);

class PlanCall {
  final String localNow;
  final String requestId;
  final bool dryRun;
  PlanCall(this.localNow, this.requestId, this.dryRun);
}

/// Records each call and answers from [onPreview] / [onSave]. When [gate] is
/// set, every answer waits for it.
class FakeWeekPlanRepository implements WeekPlanRepository {
  final calls = <PlanCall>[];
  FutureOr<WeekPlan> Function() onPreview = () => plan();
  FutureOr<WeekPlan> Function() onSave = () => plan(saved: true, dryRun: false);
  Completer<void>? gate;

  @override
  Future<WeekPlan> planWeek({
    required String localNow,
    required String requestId,
    required bool dryRun,
  }) async {
    calls.add(PlanCall(localNow, requestId, dryRun));
    await gate?.future;
    return dryRun ? onPreview() : onSave();
  }
}

Never failWith(WeekPlanErrorKind kind) => throw WeekPlanException(kind);

/// Weekly goals in memory. [fail] makes every call throw it.
class FakeStudentGoalsRepository implements StudentGoalsRepository {
  FakeStudentGoalsRepository([List<StudentGoal>? goals])
    : goals = goals ?? <StudentGoal>[];

  final List<StudentGoal> goals;
  final saved = <StudentGoal>[];
  final deleted = <String>[];
  StudentGoalException? fail;
  var _ids = 0;

  @override
  Future<List<StudentGoal>> getGoals() async {
    if (fail != null) throw fail!;
    return List.of(goals);
  }

  @override
  Future<void> saveGoal(StudentGoal goal) async {
    if (fail != null) throw fail!;
    saved.add(goal);
    final i = goals.indexWhere((g) => g.id != null && g.id == goal.id);
    final stored = StudentGoal(
      id: goal.id ?? 'goal-${++_ids}',
      title: goal.title,
      weeklyMinutes: goal.weeklyMinutes,
    );
    if (i >= 0) {
      goals[i] = stored;
    } else {
      goals.add(stored);
    }
  }

  @override
  Future<void> deleteGoal(String goalId) async {
    if (fail != null) throw fail!;
    deleted.add(goalId);
    goals.removeWhere((g) => g.id == goalId);
  }
}
