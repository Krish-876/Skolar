import 'package:Skolar/core/widgets/app_loader.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/routing/app_shell.dart' show kDockInset;
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/domain/entities/student_goal.dart';
import 'package:Skolar/features/dashboard/domain/entities/week_plan.dart';
import 'package:Skolar/features/dashboard/domain/repositories/student_goals_repository.dart';
import 'package:Skolar/features/dashboard/domain/repositories/week_plan_repository.dart';
import 'package:Skolar/features/dashboard/presentation/providers/student_goals_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/week_plan_provider.dart';
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart'
    show ChunkyButton;
import 'package:Skolar/features/placement/domain/placement.dart'
    show placementTrackName;

/// Whether the sheet is open, so a second tap cannot open another.
final _sheetOpenProvider = StateProvider<bool>((ref) => false);

/// Opens "Plan my week" and starts a preview (a dry run: nothing is saved
/// until "Use this plan"). A second tap while the sheet is open does nothing.
Future<void> showPlanWeekSheet(BuildContext context) async {
  final open = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(_sheetOpenProvider.notifier);
  if (open.state) return;
  open.state = true;
  try {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppTheme.surface,
      builder: (_) => const PlanWeekSheet(),
    );
  } finally {
    open.state = false;
  }
}

const _title = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 18,
  fontWeight: FontWeight.w700,
  color: AppTheme.onBackground,
);
const _body = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 14,
  color: AppTheme.onBackground,
  height: 1.35,
);
final _muted = _body.copyWith(
  fontSize: 12,
  color: Colors.white.withValues(alpha: 0.6),
);
final _label = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 11,
  fontWeight: FontWeight.w700,
  color: Colors.white.withValues(alpha: 0.40),
  letterSpacing: 1.1,
);

class PlanWeekSheet extends ConsumerStatefulWidget {
  const PlanWeekSheet({super.key});

  @override
  ConsumerState<PlanWeekSheet> createState() => _PlanWeekSheetState();
}

class _PlanWeekSheetState extends ConsumerState<PlanWeekSheet> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(weekPlanControllerProvider.notifier).preview();
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(weekPlanControllerProvider);
    final controller = ref.read(weekPlanControllerProvider.notifier);
    // The floating nav dock is drawn over the sheet, so the sheet grows by
    // the dock's height and keeps its content and button above it.
    final dockClearance = kDockInset + MediaQuery.viewPaddingOf(context).bottom;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.9,
      ),
      child: Padding(
        padding: EdgeInsets.only(bottom: dockClearance),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 8, 0),
              child: Row(
                children: [
                  const Expanded(child: Text('Plan my week', style: _title)),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(
                      Icons.close_rounded,
                      color: Colors.white54,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: _Body(state: state, controller: controller),
              ),
            ),
            _Footer(state: state, controller: controller),
          ],
        ),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.state, required this.controller});

  final WeekPlanState state;
  final WeekPlanController controller;

  @override
  Widget build(BuildContext context) {
    if (state.step == WeekPlanStep.loadingPreview) {
      return const _Loading();
    }
    if (state.step == WeekPlanStep.saved && state.saved != null) {
      return _SavedView(state: state);
    }
    final plan = state.preview;
    if (plan == null) {
      // The preview failed (or has not started).
      if (state.error == null) return const _Loading();
      return _ErrorNote(kind: state.error!, whileSaving: false);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state.error != null)
          _ErrorNote(kind: state.error!, whileSaving: state.errorWhileSaving),
        if (state.notSaved)
          const _Note(
            icon: Icons.info_outline_rounded,
            text:
                "We couldn't save this plan, so nothing was changed. "
                'You can keep going with the tasks you already have.',
          ),
        _PlanView(plan: plan, onGoalsChanged: controller.preview),
      ],
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Column(
        children: [
          const AppLoader(size: 48),
          const SizedBox(height: 16),
          Text('Planning your week…', style: _muted),
        ],
      ),
    );
  }
}

/// What a request failure means for the student, in plain words.
String weekPlanErrorMessage(WeekPlanErrorKind kind, {required bool saving}) {
  final nothingSaved = saving ? ' Your plan was not saved.' : '';
  return switch (kind) {
    WeekPlanErrorKind.offline =>
      "You seem to be offline. Check your connection and try again.$nothingSaved",
    WeekPlanErrorKind.timeout =>
      saving
          ? "This took too long, so we can't be sure your plan was saved. "
                "Try again: it won't be saved twice."
          : 'This is taking longer than usual. Please try again.',
    WeekPlanErrorKind.conflict =>
      'Your tasks changed while we were saving, so nothing was changed. '
          'Preview again to see a plan that includes them.',
    WeekPlanErrorKind.invalid =>
      "We couldn't plan with your phone's date and time. Check they're "
          'set correctly, then try again.$nothingSaved',
    WeekPlanErrorKind.rateLimited =>
      "You've asked for a few plans in a row. Wait a minute, then try again.$nothingSaved",
    WeekPlanErrorKind.signedOut =>
      'Please sign in again to plan your week.$nothingSaved',
    WeekPlanErrorKind.server =>
      'Something went wrong on our side. Please try again in a moment.$nothingSaved',
    WeekPlanErrorKind.unsyncedCompletions =>
      "Some tasks you finished haven't synced yet, so we can't plan your "
          'week around them. Check your connection, then retry.$nothingSaved',
  };
}

class _ErrorNote extends StatelessWidget {
  const _ErrorNote({required this.kind, required this.whileSaving});

  final WeekPlanErrorKind kind;
  final bool whileSaving;

  @override
  Widget build(BuildContext context) {
    return _Note(
      icon: switch (kind) {
        WeekPlanErrorKind.offline => Icons.wifi_off_rounded,
        WeekPlanErrorKind.unsyncedCompletions => Icons.cloud_off_rounded,
        _ => Icons.error_outline_rounded,
      },
      text: weekPlanErrorMessage(kind, saving: whileSaving),
      color: AppTheme.star,
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.text, this.color});

  final IconData icon;
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? AppTheme.accentPurple;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: c, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: _body)),
        ],
      ),
    );
  }
}

String statusMessage(WeekPlanStatus status) => switch (status) {
  WeekPlanStatus.needsHours =>
    "Let's start with when you like to study. Add your study hours and "
        "we'll plan your week around them.",
  WeekPlanStatus.needsTopics =>
    "There's nothing to plan yet because your exams don't have topics. "
        "Add topics and we'll build your week from them.",
  WeekPlanStatus.onTrack => "You're on track. Here's your next 7 days.",
  WeekPlanStatus.atRisk =>
    "It's a full week, but it fits. Staying close to this plan will keep "
        'you on time.',
  WeekPlanStatus.infeasible =>
    "There's more to do than fits before some dates. This plan fits in as "
        'much as it can.',
};

/// The status line. With no held work it is exactly [statusMessage]; when
/// interview work is held it never says only "You're on track", and when
/// every topic is held it does not ask the student to add topics. With
/// weekly goals ([hasGoals]) and no topics it says the week holds the goals.
String planStatusMessage(WeekPlan plan, {bool hasGoals = false}) {
  if (hasGoals &&
      plan.status == WeekPlanStatus.needsTopics &&
      !plan.hasHeldWork) {
    return "There are no study topics to plan yet, so this week has time for "
        "your weekly goals. Add topics and we'll plan them too.";
  }
  if (!plan.hasHeldWork) return statusMessage(plan.status);
  const notCounted =
      " Some topics aren't counted yet: see what's waiting below.";
  return switch (plan.status) {
    WeekPlanStatus.onTrack => 'Your planned work is on track.$notCounted',
    WeekPlanStatus.needsTopics =>
      "There's nothing Nova can plan this week yet, because your interview "
          "topics are waiting. Here's why.",
    WeekPlanStatus.atRisk ||
    WeekPlanStatus.infeasible => '${statusMessage(plan.status)}$notCounted',
    WeekPlanStatus.needsHours => statusMessage(plan.status),
  };
}

/// One "what is waiting and why" line, in plain words.
class HeldLine {
  final String text;

  /// Topic names that wait for this reason ("Waiting: …").
  final List<String> topics;

  /// True when Nova needs the student's level: show "Tell Nova".
  final bool asksNova;

  const HeldLine(this.text, {this.topics = const [], this.asksNova = false});
}

/// Plain-word lines for one area's waiting topics. Never shows stored values.
List<HeldLine> heldLines(KnowledgeGap gap) {
  final waiting = gap.waiting;
  if (waiting.isEmpty) return const [];
  final area = gap.areaName;
  final questions = area == null
      ? 'Some interview questions'
      : '$area interview questions';
  List<String> named(bool Function(HeldReason) test) => [
    for (final t in waiting)
      if (test(t.reason)) t.name,
  ];

  final lines = <HeldLine>[];
  final unknown = named((r) => r == HeldReason.levelUnknown);
  if (unknown.isNotEmpty) {
    lines.add(
      HeldLine(
        area == null
            ? 'Nova needs to know how much you already know here before it '
                  'plans these interview questions.'
            : 'Nova needs to know how much $area you already know before it '
                  'plans $area interview questions.',
        topics: unknown,
        asksNova: true,
      ),
    );
  }
  final notStarted = named((r) => r == HeldReason.levelNotStarted);
  if (notStarted.isNotEmpty) {
    lines.add(
      HeldLine(
        area == null
            ? '$questions are waiting until you learn the basics.'
            : '$questions are waiting until you learn the $area basics.',
        topics: notStarted,
      ),
    );
  }
  final basics = named(
    (r) => r != HeldReason.levelUnknown && r != HeldReason.levelNotStarted,
  );
  if (basics.isNotEmpty) {
    final missing = gap.missingFoundations;
    lines.add(
      HeldLine(
        missing.isEmpty
            ? '$questions are waiting until you finish the basics first.'
            : '$questions are waiting until you finish: ${missing.join(', ')}.',
        topics: basics,
      ),
    );
  }
  return lines;
}

class _HeldTopics extends StatelessWidget {
  const _HeldTopics({required this.plan});

  final WeekPlan plan;

  @override
  Widget build(BuildContext context) {
    final lines = [for (final g in plan.knowledgeGaps) ...heldLines(g)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('WAITING FOR NOW', style: _label),
        const SizedBox(height: 6),
        if (lines.isEmpty)
          Text(
            "Some interview topics are waiting and aren't counted in this "
            'plan yet.',
            style: _body,
          ),
        for (final l in lines)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('• ${l.text}', style: _body),
                if (l.topics.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 10, top: 2),
                    child: Text(
                      'Waiting: ${l.topics.join(', ')}',
                      style: _muted,
                    ),
                  ),
              ],
            ),
          ),
        if (lines.any((l) => l.asksNova))
          const _LinkButton(
            label: 'Tell Nova',
            icon: Icons.chat_bubble_outline_rounded,
            route: AppRoutes.novaChat,
          ),
      ],
    );
  }
}

class _PlanView extends ConsumerWidget {
  const _PlanView({required this.plan, required this.onGoalsChanged});

  final WeekPlan plan;

  /// Called after a goal is added, edited or deleted: plans again.
  final VoidCallback onGoalsChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final upToDate =
        plan.status != WeekPlanStatus.needsHours && plan.changes.isEmpty;
    final goals = ref.watch(studentGoalsProvider).valueOrNull ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          planStatusMessage(plan, hasGoals: goals.any((g) => !g.paused)),
          style: _body,
        ),
        if (startByMessage(plan) case final startBy?)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(startBy, style: _body),
          ),
        for (final e in plan.behindWeeks.entries)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(behindMessage(e.key, e.value), style: _body),
          ),
        if (plan.hasHeldWork) ...[
          const SizedBox(height: 16),
          _HeldTopics(plan: plan),
        ],
        if (plan.status == WeekPlanStatus.needsHours) ...[
          const SizedBox(height: 12),
          const _LinkButton(
            label: 'Set study hours',
            icon: Icons.edit_calendar_rounded,
            route: AppRoutes.studyHours,
          ),
        ],
        if (plan.examsWithoutTopics.isNotEmpty) ...[
          const SizedBox(height: 16),
          _ExamsWithoutTopics(exams: plan.examsWithoutTopics),
        ],
        if (plan.status == WeekPlanStatus.infeasible) ...[
          const SizedBox(height: 16),
          _Options(options: plan.options),
        ],
        const SizedBox(height: 16),
        _WeeklyGoals(plan: plan, onChanged: onGoalsChanged),
        if (plan.status != WeekPlanStatus.needsHours) ...[
          const SizedBox(height: 16),
          if (upToDate)
            const _Note(
              icon: Icons.check_circle_outline_rounded,
              text: 'Your week is already up to date. Nothing needs to change.',
            )
          else
            _ChangeSummary(changes: plan.changes, saved: false),
          if (plan.hasTasks) _Days(plan: plan),
        ],
      ],
    );
  }
}

/// How long dated work can wait (`start_by`), or null to show nothing.
String? startByMessage(WeekPlan plan) {
  final s = plan.startBy;
  if (s == null) return null;
  final day = DateTime.tryParse(s.date);
  final today = DateTime.tryParse(plan.today);
  if (day == null || today == null || !day.isAfter(today)) {
    return 'Your dated work needs study time from today.';
  }
  final what = s.limitedByLabel.isEmpty
      ? 'some of your dated work'
      : s.limitedByLabel;
  return 'Your dated work can wait until ${DateFormat('EEE d MMM').format(day)}. '
      'Start after that and $what is at risk. This relies on the time '
      'estimates.';
}

/// [track] is shown by its name when it is a known track id, never as the id.
String behindMessage(String track, int weeks) {
  final name = placementTrackName(track) ?? track;
  return 'We moved your $name plan by $weeks ${weeks == 1 ? 'week' : 'weeks'}.';
}

class _LinkButton extends StatelessWidget {
  const _LinkButton({
    required this.label,
    required this.icon,
    required this.route,
  });

  final String label;
  final IconData icon;
  final String route;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: ChunkyButton(
        label: label,
        icon: icon,
        height: 44,
        color: AppTheme.surface,
        border: Border.all(color: AppTheme.onboardingButtonBorder, width: 2),
        shadow: AppTheme.chunkyButtonShadowOutline,
        textColor: AppTheme.onSecondary,
        fontWeight: FontWeight.w600,
        onTap: () {
          final router = GoRouter.of(context);
          Navigator.of(context).pop();
          router.push(route);
        },
      ),
    );
  }
}

const _examNames = {
  'quiz1': 'Quiz 1',
  'midsem': 'Midsem',
  'quiz2': 'Quiz 2',
  'compre': 'Compre',
};

class _ExamsWithoutTopics extends StatelessWidget {
  const _ExamsWithoutTopics({required this.exams});

  final List<ExamWithoutTopics> exams;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('EXAMS WITHOUT TOPICS', style: _label),
        const SizedBox(height: 6),
        for (final e in exams)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Text(
              '${e.subject} · ${_examNames[e.examType] ?? e.examType}'
              '${_dateOrEmpty(e.examDate)}',
              style: _body,
            ),
          ),
        const SizedBox(height: 4),
        const _LinkButton(
          label: 'Add topics in Subjects',
          icon: Icons.menu_book_outlined,
          route: AppRoutes.subjects,
        ),
      ],
    );
  }

  static String _dateOrEmpty(String iso) {
    final d = DateTime.tryParse(iso);
    return d == null ? '' : ' on ${DateFormat('d MMM').format(d)}';
  }
}

class _Options extends StatelessWidget {
  const _Options({required this.options});

  final List<PlanOption> options;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('WHAT WOULD HELP', style: _label),
        const SizedBox(height: 6),
        for (final o in options)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('• ${optionText(o)}', style: _body),
                if (o is MoreMinutesOption)
                  const _LinkButton(
                    label: 'Change study hours',
                    icon: Icons.edit_calendar_rounded,
                    route: AppRoutes.studyHours,
                  ),
              ],
            ),
          ),
        Text(
          options.isEmpty
              ? 'Nothing has been changed.'
              : 'These are only ideas. Nothing changes unless you change it.',
          style: _muted,
        ),
      ],
    );
  }
}

String optionText(PlanOption o) => switch (o) {
  MoreMinutesOption(:final extraMinutesPerDay) =>
    'More minutes: about $extraMinutesPerDay more minutes on each study day '
        'would make it fit.',
  SkipOptionalOption(:final topics) =>
    'Leave out optional topics: ${topics.join(', ')}.',
  MoveDateOption(:final days, :final topics) =>
    'Give ${topics.join(', ')} ${days == 1 ? '1 more day' : '$days more days'}.',
  PauseGoalMinimumsOption(:final goals) =>
    goals.isEmpty
        ? 'Pause your weekly goals: without the time set aside for them, '
              'everything else would fit.'
        : 'Pause your weekly goals: without the time set aside for '
              '${goals.join(', ')}, everything else would fit. Nova won\'t '
              'do this for you. Pause, change or remove a goal under Weekly goals.',
};

/// A goal minimum that did not fit, in plain words.
String goalShortText(GoalShort s) =>
    "${s.goal}: ${minutesLabel(s.minutesShort)} of this goal's weekly time "
    "didn't fit in the next 7 days. Add study time or lower the goal.";

/// "3 h a week".
String goalMinutesLabel(int weeklyMinutes) =>
    '${minutesLabel(weeklyMinutes)} a week';

/// The student's weekly goals, with add, edit, pause, resume and remove.
/// Shown on every preview; a paused goal is marked "Paused", and a goal that
/// did not fit says so.
class _WeeklyGoals extends ConsumerWidget {
  const _WeeklyGoals({required this.plan, required this.onChanged});

  final WeekPlan plan;
  final VoidCallback onChanged;

  Future<void> _edit(
    BuildContext context,
    WidgetRef ref, [
    StudentGoal? goal,
  ]) async {
    final changed = await showGoalSheet(context, goal: goal);
    if (changed == true) {
      ref.invalidate(studentGoalsProvider);
      onChanged();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final goals = ref.watch(studentGoalsProvider);
    final list = goals.valueOrNull ?? const <StudentGoal>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('WEEKLY GOALS', style: _label),
        const SizedBox(height: 6),
        if (goals.hasError && list.isEmpty)
          Text("We couldn't load your weekly goals.", style: _muted)
        else if (goals.isLoading && list.isEmpty)
          Text('Loading your weekly goals…', style: _muted)
        else if (list.isEmpty)
          Text(
            'Set aside time each week for something without topics, like '
            'research or reading. Nova plans it first.',
            style: _muted,
          ),
        for (final g in list)
          InkWell(
            key: ValueKey('goal_${g.id}'),
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            onTap: () => _edit(context, ref, g),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      g.title,
                      style: _body.copyWith(
                        fontWeight: FontWeight.w600,
                        color: g.paused ? Colors.white54 : null,
                      ),
                    ),
                  ),
                  if (g.paused) ...[
                    Text(
                      'Paused',
                      key: ValueKey('goal_paused_${g.id}'),
                      style: _muted.copyWith(color: AppTheme.star),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Text(goalMinutesLabel(g.weeklyMinutes), style: _muted),
                  const SizedBox(width: 6),
                  const Icon(
                    Icons.edit_outlined,
                    size: 18,
                    color: Colors.white54,
                  ),
                ],
              ),
            ),
          ),
        for (final s in plan.goalShorts)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: _Note(
              icon: Icons.hourglass_bottom_rounded,
              text: goalShortText(s),
              color: AppTheme.star,
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: goals.hasError && list.isEmpty
                ? () => ref.invalidate(studentGoalsProvider)
                : () => _edit(context, ref),
            icon: Icon(
              goals.hasError && list.isEmpty
                  ? Icons.refresh_rounded
                  : Icons.add_rounded,
            ),
            label: Text(
              goals.hasError && list.isEmpty
                  ? 'Try again'
                  : 'Add a weekly goal',
            ),
          ),
        ),
      ],
    );
  }
}

/// Opens [GoalSheet] to add a weekly goal, or to edit, pause, resume or
/// remove [goal]. Completes with true when something changed, however the
/// sheet was closed: a goal saved onto a paused goal keeps the sheet open to
/// say so, and the student may then leave by Done, back, a tap outside or a
/// drag.
Future<bool?> showGoalSheet(BuildContext context, {StudentGoal? goal}) async {
  var changed = false;
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: AppTheme.surface,
    builder: (_) => GoalSheet(goal: goal, onChanged: () => changed = true),
  );
  return changed ? true : result;
}

/// Said after adding a goal whose name is a paused goal: its time is set,
/// but it stays paused.
const goalPausedNotice = 'This goal is paused. Resume it to plan time for it.';

/// What a failed goal change means, in plain words.
String goalErrorMessage(StudentGoalException e) => switch (e.kind) {
  StudentGoalErrorKind.duplicateTitle =>
    'You already have a goal with this name.',
  StudentGoalErrorKind.signedOut => 'Please sign in again to change goals.',
  StudentGoalErrorKind.other =>
    "We couldn't save that. Check your connection and try again.",
};

class GoalSheet extends ConsumerStatefulWidget {
  /// Null to add a new goal.
  final StudentGoal? goal;

  /// Told when a change was saved but the sheet stays open (a goal saved onto
  /// a paused goal), so the caller refreshes however the sheet is closed.
  final VoidCallback? onChanged;

  const GoalSheet({super.key, this.goal, this.onChanged});

  @override
  ConsumerState<GoalSheet> createState() => _GoalSheetState();
}

class _GoalSheetState extends ConsumerState<GoalSheet> {
  late final _nameField = TextEditingController(text: widget.goal?.title);
  late final _minutesField = TextEditingController(
    text: widget.goal == null ? '' : '${widget.goal!.weeklyMinutes}',
  );
  bool _saving = false;
  String? _error;

  /// Set when the goal was saved onto a paused goal: the sheet stays open to
  /// say so, and closing it reports the change.
  String? _notice;

  @override
  void dispose() {
    _nameField.dispose();
    _minutesField.dispose();
    super.dispose();
  }

  StudentGoal? _validated() {
    final title = _nameField.text.trim();
    final minutes = int.tryParse(_minutesField.text.trim());
    final String? problem;
    if (title.isEmpty) {
      problem = 'Give it a name.';
    } else if (title.length > goalTitleMaxLength) {
      problem = 'Keep the name to $goalTitleMaxLength characters.';
    } else if (minutes == null ||
        minutes < goalMinWeeklyMinutes ||
        minutes > goalMaxWeeklyMinutes) {
      problem =
          'Minutes a week must be $goalMinWeeklyMinutes to '
          '$goalMaxWeeklyMinutes.';
    } else {
      problem = null;
    }
    setState(() => _error = problem);
    if (problem != null) return null;
    return StudentGoal(
      id: widget.goal?.id,
      title: title,
      weeklyMinutes: minutes!,
    );
  }

  /// Runs [action]; closes the sheet with true unless it fails (the message
  /// is shown) or it returns [GoalSaveResult.savedButPaused] (the notice is).
  Future<void> _run(Future<Object?> Function() action) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final Object? result;
    try {
      result = await action();
    } on StudentGoalException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = goalErrorMessage(e);
      });
      return;
    }
    if (!mounted) return;
    if (result == GoalSaveResult.savedButPaused) {
      widget.onChanged?.call();
      setState(() {
        _saving = false;
        _notice = goalPausedNotice;
      });
      return;
    }
    Navigator.of(context).pop(true);
  }

  StudentGoalsRepository get _repository =>
      ref.read(studentGoalsRepositoryProvider);

  Future<void> _save() async {
    final goal = _validated();
    if (goal == null) return;
    await _run(() => _repository.saveGoal(goal));
  }

  Future<void> _pauseOrResume() async {
    final goal = widget.goal!;
    await _run(
      () => goal.paused
          ? _repository.resumeGoal(goal.id!)
          : _repository.pauseGoal(goal.id!),
    );
  }

  Future<void> _remove() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Remove this goal?', style: _title),
        content: const Text(
          'Nova stops setting time aside for it. Tasks already done stay done, '
          'and Nova still remembers it as one of your goals.',
          style: _body,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text(
              'Remove',
              style: TextStyle(color: AppTheme.wishlist),
            ),
          ),
        ],
      ),
    );
    if (yes == true && mounted) {
      await _run(() => _repository.removeGoal(widget.goal!.id!));
    }
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.goal?.id != null;
    final paused = widget.goal?.paused ?? false;
    final notice = _notice;
    if (notice != null) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Goal saved', style: _title),
              const SizedBox(height: 8),
              Text(notice, key: const Key('goal_notice'), style: _body),
              const SizedBox(height: 16),
              ChunkyButton(
                label: 'Done',
                onTap: () => Navigator.of(context).pop(true),
              ),
            ],
          ),
        ),
      );
    }
    InputDecoration field(String label, {String? hint}) => InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: _muted,
      hintStyle: const TextStyle(color: Colors.white30),
      filled: true,
      fillColor: AppTheme.surfaceLight,
      counterStyle: _muted,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide.none,
      ),
    );
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          20,
          20,
          20 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              editing ? 'Edit weekly goal' : 'Add a weekly goal',
              style: _title,
            ),
            const SizedBox(height: 4),
            Text(
              'Nova sets this much time aside every week, Monday to Sunday, '
              'before it plans your topics. Renaming a goal starts this '
              "week's count again.",
              style: _muted,
            ),
            if (paused) ...[
              const SizedBox(height: 8),
              Text(
                'Paused: Nova plans no time for it until you resume it.',
                style: _body.copyWith(color: AppTheme.star),
              ),
            ],
            const SizedBox(height: 16),
            TextField(
              key: const Key('goal_title'),
              controller: _nameField,
              enabled: !_saving,
              maxLength: goalTitleMaxLength,
              textCapitalization: TextCapitalization.sentences,
              style: _body,
              decoration: field('Name', hint: 'e.g. Research'),
            ),
            TextField(
              key: const Key('goal_minutes'),
              controller: _minutesField,
              enabled: !_saving,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              style: _body,
              decoration: field('Minutes a week', hint: 'e.g. 180 for 3 h'),
            ),
            const SizedBox(height: 12),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  _error!,
                  style: _body.copyWith(color: AppTheme.wishlist),
                ),
              ),
            ChunkyButton(
              label: _saving ? 'Saving…' : 'Save',
              enabled: !_saving,
              onTap: _saving ? null : _save,
            ),
            if (editing) ...[
              const SizedBox(height: 12),
              ChunkyButton(
                label: paused ? 'Resume' : 'Pause',
                icon: paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                enabled: !_saving,
                color: AppTheme.surface,
                border: Border.all(
                  color: AppTheme.onboardingButtonBorder,
                  width: 2,
                ),
                shadow: AppTheme.chunkyButtonShadowOutline,
                textColor: AppTheme.onSecondary,
                fontWeight: FontWeight.w600,
                onTap: _saving ? null : _pauseOrResume,
              ),
              const SizedBox(height: 12),
              ChunkyButton(
                label: 'Remove',
                icon: Icons.remove_circle_outline_rounded,
                enabled: !_saving,
                color: AppTheme.surface,
                border: Border.all(
                  color: AppTheme.wishlist.withValues(alpha: 0.6),
                  width: 2,
                ),
                shadow: AppTheme.chunkyButtonShadowOutline,
                textColor: AppTheme.wishlist,
                fontWeight: FontWeight.w600,
                onTap: _saving ? null : _remove,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// "What changes" in short lines; only the kinds that happen.
List<String> changeLines(WeekPlanChanges c, {required bool saved}) {
  String n(int count, String one, String many) =>
      '$count ${count == 1 ? one : many}';
  return [
    if (c.added.isNotEmpty)
      '${n(c.added.length, 'new task', 'new tasks')} added',
    if (c.moved.isNotEmpty)
      '${n(c.moved.length, 'task', 'tasks')} moved to another day',
    if (c.updated.isNotEmpty)
      '${n(c.updated.length, 'task', 'tasks')} adjusted',
    if (c.dropped.isNotEmpty) '${n(c.dropped.length, 'task', 'tasks')} removed',
    if (c.missed.isNotEmpty)
      '${n(c.missed.length, 'older task', 'older tasks')} cleared from past days',
    if (saved && c.skipped.isNotEmpty)
      '${n(c.skipped.length, 'task', 'tasks')} you finished while saving kept as done',
  ];
}

class _ChangeSummary extends StatelessWidget {
  const _ChangeSummary({required this.changes, required this.saved});

  final WeekPlanChanges changes;
  final bool saved;

  @override
  Widget build(BuildContext context) {
    final lines = changeLines(changes, saved: saved);
    if (lines.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(saved ? 'WHAT CHANGED' : 'WHAT CHANGES', style: _label),
          const SizedBox(height: 6),
          for (final l in lines)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text('• $l', style: _body),
            ),
        ],
      ),
    );
  }
}

class _Days extends StatelessWidget {
  const _Days({required this.plan});

  final WeekPlan plan;

  String _dayLabel(String iso) {
    final d = DateTime.tryParse(iso);
    final today = DateTime.tryParse(plan.today);
    if (d == null) return iso;
    final pretty = DateFormat('EEE d MMM').format(d);
    if (today == null) return pretty;
    final diff = d.difference(today).inDays;
    if (diff == 0) return 'Today · $pretty';
    if (diff == 1) return 'Tomorrow · $pretty';
    return pretty;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final entry in plan.days.entries) ...[
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 6),
            child: Text(_dayLabel(entry.key).toUpperCase(), style: _label),
          ),
          if (entry.value.isEmpty)
            Text('Nothing planned', style: _muted)
          else
            for (final t in entry.value) _TaskRow(task: t),
        ],
      ],
    );
  }
}

String minutesLabel(int minutes) {
  if (minutes < 60) return '$minutes min';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m == 0 ? '$h h' : '$h h $m min';
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({required this.task});

  final WeekPlanTask task;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                task.title,
                style: _body.copyWith(fontWeight: FontWeight.w600),
              ),
              Text(minutesLabel(task.minutes), style: _muted),
              if (task.isStudents)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.accentPurple.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  ),
                  child: Text(
                    'Your task',
                    style: _muted.copyWith(color: AppTheme.accentPurple),
                  ),
                ),
            ],
          ),
          if (task.reason.isNotEmpty && !task.isStudents) ...[
            const SizedBox(height: 2),
            Text(task.reason, style: _muted),
          ],
        ],
      ),
    );
  }
}

class _SavedView extends StatelessWidget {
  const _SavedView({required this.state});

  final WeekPlanState state;

  @override
  Widget build(BuildContext context) {
    final saved = state.saved!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Note(
          icon: Icons.check_circle_outline_rounded,
          text: 'Your week is saved. Your tasks for today are updated.',
        ),
        if (state.savedDiffers)
          const _Note(
            icon: Icons.info_outline_rounded,
            text:
                'A few things changed while saving, so this is the plan '
                'that was saved.',
          ),
        _ChangeSummary(changes: saved.changes, saved: true),
        if (saved.hasTasks) _Days(plan: saved),
      ],
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer({required this.state, required this.controller});

  final WeekPlanState state;
  final WeekPlanController controller;

  @override
  Widget build(BuildContext context) {
    final buttons = <Widget>[];
    final conflict = state.error == WeekPlanErrorKind.conflict;
    if (state.step == WeekPlanStep.saved) {
      buttons.add(
        _Primary(label: 'Done', onPressed: () => Navigator.of(context).pop()),
      );
    } else if (conflict) {
      buttons.add(
        _Primary(label: 'Preview again', onPressed: controller.preview),
      );
    } else if (state.error != null) {
      buttons.add(
        _Primary(
          label: state.error == WeekPlanErrorKind.unsyncedCompletions
              ? 'Retry'
              : 'Try again',
          onPressed: controller.retry,
        ),
      );
    } else if (state.canSave || state.step == WeekPlanStep.saving) {
      buttons.add(
        _Primary(
          label: 'Use this plan',
          busy: state.step == WeekPlanStep.saving,
          onPressed: controller.save,
        ),
      );
    }
    if (buttons.isEmpty) return const SizedBox(height: 12);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: Column(mainAxisSize: MainAxisSize.min, children: buttons),
    );
  }
}

class _Primary extends StatelessWidget {
  const _Primary({
    required this.label,
    required this.onPressed,
    this.busy = false,
  });

  final String label;
  final VoidCallback onPressed;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return ChunkyButton(
      label: busy ? 'Saving…' : label,
      enabled: !busy,
      onTap: busy ? null : onPressed,
    );
  }
}
