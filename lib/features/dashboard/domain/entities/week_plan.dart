/// The weekly study plan from `POST /study-plan/{user_id}/week`.
///
/// Pure Dart: what the server proposes (dry run) or saved, in the shape the
/// UI needs. Parsing lives in `week_plan_dto.dart`.
library;

enum WeekPlanStatus { needsHours, needsTopics, onTrack, atRisk, infeasible }

class WeekPlanTask {
  final String id;

  /// ISO yyyy-MM-dd, the student's local date.
  final String day;
  final String title;
  final String? subject;
  final String? studyTopicId;
  final int minutes;
  final bool fixed;

  /// True for the student's own task (`source == "student"`): the planner
  /// plans around it and never moves it.
  final bool isStudents;
  final String reason;

  const WeekPlanTask({
    required this.id,
    required this.day,
    required this.title,
    required this.minutes,
    required this.fixed,
    required this.isStudents,
    required this.reason,
    this.subject,
    this.studyTopicId,
  });

  /// Whether two tasks would look different to the student.
  bool sameAs(WeekPlanTask o) =>
      id == o.id &&
      day == o.day &&
      title == o.title &&
      minutes == o.minutes &&
      isStudents == o.isStudents;
}

class WeekPlanMove {
  final String id;
  final String from;
  final String to;
  const WeekPlanMove({required this.id, required this.from, required this.to});
}

class WeekPlanChanges {
  final List<String> added;
  final List<WeekPlanMove> moved;
  final List<String> updated;
  final List<String> dropped;
  final List<String> missed;

  /// Tasks the student finished while the plan was being saved.
  final List<String> skipped;
  final int unchanged;

  const WeekPlanChanges({
    this.added = const [],
    this.moved = const [],
    this.updated = const [],
    this.dropped = const [],
    this.missed = const [],
    this.skipped = const [],
    this.unchanged = 0,
  });

  /// Whether saving would write anything. `skipped` and `unchanged` are not
  /// changes the student asked for.
  bool get isEmpty =>
      added.isEmpty &&
      moved.isEmpty &&
      updated.isEmpty &&
      dropped.isEmpty &&
      missed.isEmpty;
}

class ExamWithoutTopics {
  final String subject;

  /// `quiz1`, `midsem`, `quiz2` or `compre`.
  final String examType;

  /// ISO yyyy-MM-dd.
  final String examDate;

  const ExamWithoutTopics({
    required this.subject,
    required this.examType,
    required this.examDate,
  });
}

/// One computed way out of an infeasible plan. Shown as information only.
sealed class PlanOption {
  const PlanOption();
}

class MoreMinutesOption extends PlanOption {
  final int extraMinutesPerDay;
  const MoreMinutesOption(this.extraMinutesPerDay);
}

class SkipOptionalOption extends PlanOption {
  final List<String> topics;
  const SkipOptionalOption(this.topics);
}

class MoveDateOption extends PlanOption {
  final int days;
  final List<String> topics;
  const MoveDateOption({required this.days, required this.topics});
}

/// The plan would fit without the weekly goal minimums of [goals]. Nova
/// never pauses them itself: the student can change or delete a goal.
class PauseGoalMinimumsOption extends PlanOption {
  final List<String> goals;
  const PauseGoalMinimumsOption(this.goals);
}

/// A weekly goal whose minimum did not fully fit in the plan's 7 days (the
/// `goal_minimum_short` warning).
class GoalShort {
  final String goal;
  final int minutesShort;
  const GoalShort({required this.goal, required this.minutesShort});
}

/// Why an interview topic is waiting (from the plan's `knowledge_gaps`).
enum HeldReason {
  /// Its basics (foundation topics) are not done yet.
  foundationsNotDone,

  /// It builds on another interview topic that is waiting.
  prerequisiteHeld,

  /// Nova doesn't know how much the student knows of this area yet.
  levelUnknown,

  /// The student said they have never learnt this area.
  levelNotStarted,

  /// A reason this app version doesn't know.
  other,
}

class HeldTopic {
  final String name;
  final HeldReason reason;

  /// True when a task of this topic is still in the plan (so it is counted).
  final bool hasKeptTask;

  const HeldTopic({
    required this.name,
    required this.reason,
    this.hasKeptTask = false,
  });
}

/// One area with interview topics waiting.
class KnowledgeGap {
  /// Short name to show ("OS"), or null for an area the app has no name for.
  /// Never the stored track id.
  final String? areaName;
  final List<HeldTopic> heldTopics;

  /// Names of the unfinished basics; unnamed ones are left out.
  final List<String> missingFoundations;

  const KnowledgeGap({
    this.areaName,
    this.heldTopics = const [],
    this.missingFoundations = const [],
  });

  /// Held topics with nothing in the plan: the work that is not counted.
  List<HeldTopic> get waiting =>
      heldTopics.where((t) => !t.hasKeptTask).toList(growable: false);
}

/// The latest day the student can start dated work (exam and target dates),
/// doing none of it before, and the plan stays on track (`start_by`). Based on
/// the time estimates.
class StartBy {
  /// ISO yyyy-MM-dd.
  final String date;

  /// The date at risk when starting a day later: its name ("DSA Quiz 1", or a
  /// topic's name for its own target date) and its day (ISO yyyy-MM-dd).
  final String limitedByLabel;
  final String limitedByDate;

  const StartBy({
    required this.date,
    required this.limitedByLabel,
    required this.limitedByDate,
  });
}

class WeekPlan {
  final WeekPlanStatus status;

  /// ISO yyyy-MM-dd: the first and last day of the plan.
  final String today;
  final String until;

  /// Day (ISO yyyy-MM-dd) to its tasks, in date order.
  final Map<String, List<WeekPlanTask>> days;
  final WeekPlanChanges changes;
  final List<ExamWithoutTopics> examsWithoutTopics;

  /// Track name to whole weeks behind; only tracks that are behind.
  final Map<String, int> behindWeeks;
  final List<PlanOption> options;
  final int minutesShort;
  final bool saved;
  final bool dryRun;

  /// Areas with interview topics held back. Empty when nothing is held.
  final List<KnowledgeGap> knowledgeGaps;

  /// How many held topics are not counted in this plan
  /// (the `held_topics_not_counted` warning); 0 when none.
  final int heldNotCounted;

  /// Weekly goals whose minimum did not fully fit. Empty when every goal fit
  /// (or there are no goals).
  final List<GoalShort> goalShorts;

  /// Null when the plan is not on track, has no exam or target dates, or
  /// there are no study hours.
  final StartBy? startBy;

  const WeekPlan({
    required this.status,
    required this.today,
    required this.until,
    required this.days,
    required this.changes,
    this.examsWithoutTopics = const [],
    this.behindWeeks = const {},
    this.options = const [],
    this.minutesShort = 0,
    this.saved = false,
    this.dryRun = true,
    this.knowledgeGaps = const [],
    this.heldNotCounted = 0,
    this.goalShorts = const [],
    this.startBy,
  });

  bool get hasTasks => days.values.any((d) => d.isNotEmpty);

  /// Whether some interview work is left out of this plan.
  bool get hasHeldWork =>
      heldNotCounted > 0 || knowledgeGaps.any((g) => g.waiting.isNotEmpty);

  /// Whether [other] shows the student the same week: same days, and on each
  /// day the same tasks in the same order with the same minutes.
  bool sameTasksAs(WeekPlan other) {
    final keys = {...days.keys, ...other.days.keys};
    for (final k in keys) {
      final a = days[k] ?? const [];
      final b = other.days[k] ?? const [];
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!a[i].sameAs(b[i])) return false;
      }
    }
    return true;
  }
}
