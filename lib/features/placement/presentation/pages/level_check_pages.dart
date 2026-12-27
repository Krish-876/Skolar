import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/core/loading/loading_screen.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart'
    show signedInUserIdProvider;

import '../../data/placement_forecast_datasource.dart'
    show ForecastErrorKind, ForecastException;
import 'package:Skolar/features/dashboard/presentation/widgets/plan_week_sheet.dart'
    show showPlanWeekSheet;

import '../../domain/level_check.dart';
import '../../domain/placement.dart' show TrackState, TrackSummary;
import '../../domain/placement_forecast.dart'
    show placementTrackShortNames, startProgrammingLabel;
import '../providers/placement_provider.dart';
import '../widgets/level_check_widgets.dart';
import '../widgets/placement_check_card.dart' show startTrackFromHome;
import '../widgets/placement_widgets.dart';

PreferredSizeWidget _bar(String title) => AppBar(
  backgroundColor: Colors.transparent,
  elevation: 0,
  leading: const BackButton(color: Colors.white),
  title: Text(title, style: placementText(size: 20, weight: FontWeight.bold)),
);

Widget _scaffold(String title, Widget body) => Scaffold(
  backgroundColor: AppTheme.background,
  appBar: _bar(title),
  body: SafeArea(child: body),
);

/// A failed load in plain words: offline, signed out, or try again.
String levelCheckLoadMessage(Object error) => error is ForecastException
    ? switch (error.kind) {
        ForecastErrorKind.offline => placementOfflineError,
        ForecastErrorKind.signedOut => placementSignedOutError,
        ForecastErrorKind.server => placementLoadError,
      }
    : placementErrorMessage(error, fallback: placementLoadError);

Widget _loadError(WidgetRef ref, Object error, ProviderOrFamily provider) =>
    PlacementLoadError(
      message: levelCheckLoadMessage(error),
      onRetry: () => ref.invalidate(provider),
    );

const _pagePadding = EdgeInsets.fromLTRB(
  AppTheme.lg,
  0,
  AppTheme.lg,
  AppTheme.lg,
);

Widget _section(String title) => Padding(
  padding: const EdgeInsets.only(top: AppTheme.md, bottom: AppTheme.sm),
  child: Text(title, style: placementText(size: 16, weight: FontWeight.w700)),
);

void _openPart(BuildContext context, String partId, {bool replace = false}) {
  final route = MaterialPageRoute<void>(
    builder: (_) => LevelCheckPartPage(partId: partId),
  );
  replace
      ? Navigator.of(context).pushReplacement(route)
      : Navigator.of(context).push(route);
}

void _openResult(BuildContext context, {bool replace = false}) {
  final route = MaterialPageRoute<void>(
    builder: (_) => const LevelCheckResultPage(),
  );
  replace
      ? Navigator.of(context).pushReplacement(route)
      : Navigator.of(context).push(route);
}

/// The level check's first screen: what it is, the language (asked when not
/// saved), and where to start, or carry on where the student left off.
class LevelCheckPage extends ConsumerWidget {
  const LevelCheckPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(levelCheckDataProvider);
    final data = async.valueOrNull;
    if (data == null) {
      if (async.hasError) {
        return _scaffold(
          levelCheckTitle,
          _loadError(ref, async.error!, levelCheckDataProvider),
        );
      }
      return const LoadingScreen();
    }
    return _scaffold(levelCheckTitle, _StartBody(data: data));
  }
}

class _StartBody extends ConsumerWidget {
  final LevelCheckData data;
  const _StartBody({required this.data});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userId = ref.watch(signedInUserIdProvider);
    final outcome = data.hasResults && userId != null
        ? ref.watch(levelCheckOutcomeProvider(userId))
        : null;
    final next = data.part(outcome?.valueOrNull?.nextPart);
    final hasLanguage = data.language != null;
    return ListView(
      padding: _pagePadding,
      children: [
        Text(levelCheckIntro, style: placementText()),
        const SizedBox(height: 4),
        Text(levelCheckIntro2, style: placementMuted),
        const SizedBox(height: AppTheme.md),
        CodingLanguagePicker(
          prompt: hasLanguage ? 'Your coding language' : chooseLanguagePrompt,
        ),
        if (data.hasResults) ...[
          _section('Your answers so far'),
          if (outcome != null && outcome.hasError && !outcome.hasValue)
            Row(
              children: [
                Expanded(
                  child: Text(
                    "We couldn't load what your answers show.",
                    style: placementMuted,
                  ),
                ),
                TextButton(
                  style: placementLinkStyle,
                  onPressed: () => ref.invalidate(levelCheckOutcomeProvider),
                  child: const Text('Try again'),
                ),
              ],
            ),
          if (next != null)
            PlacementButton(
              label: 'Carry on: ${next.name}',
              onPressed: hasLanguage ? () => _openPart(context, next.id) : null,
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              style: placementLinkStyle,
              onPressed: () => _openResult(context),
              child: const Text('See what your answers show'),
            ),
          ),
        ],
        _section(pickPartPrompt),
        if (!hasLanguage)
          Padding(
            padding: const EdgeInsets.only(bottom: AppTheme.sm),
            child: Text(
              'Choose your language first, so the problems match it.',
              style: placementMuted,
            ),
          ),
        for (final part in data.parts)
          Padding(
            padding: const EdgeInsets.only(bottom: AppTheme.sm),
            child: _PartTile(
              part: part,
              answered: data.answeredIn(part),
              onTap: hasLanguage ? () => _openPart(context, part.id) : null,
            ),
          ),
        const _StartProgrammingLink(),
      ],
    );
  }
}

class _PartTile extends StatelessWidget {
  final CheckPart part;
  final int answered;
  final VoidCallback? onTap;

  const _PartTile({
    required this.part,
    required this.answered,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final n = part.problems.length;
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppTheme.md),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      part.name,
                      style: placementText(
                        size: 16,
                        weight: FontWeight.w700,
                        color: onTap == null
                            ? AppTheme.white.withValues(alpha: 0.6)
                            : AppTheme.onBackground,
                      ),
                    ),
                    Text(
                      '$n ${n == 1 ? 'problem' : 'problems'} · '
                      '${part.timeText.replaceFirst('About', 'about')}',
                      style: placementMuted,
                    ),
                    if (answered > 0)
                      Text(
                        '$answered of $n answered',
                        style: placementText(size: 13),
                      ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: Colors.white38),
            ],
          ),
        ),
      ),
    );
  }
}

/// "New to coding? Start with Programming": starts the Programming track with
/// the usual flow.
class _StartProgrammingLink extends ConsumerStatefulWidget {
  const _StartProgrammingLink();

  @override
  ConsumerState<_StartProgrammingLink> createState() => _StartProgState();
}

class _StartProgState extends ConsumerState<_StartProgrammingLink> {
  bool _busy = false;

  Future<void> _go() async {
    setState(() => _busy = true);
    try {
      await startTrackFromHome(context, ref, 'programming');
    } catch (e) {
      if (mounted) {
        showPlacementSnack(
          context,
          placementErrorMessage(e, fallback: placementLoadError),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton(
      style: placementLinkStyle,
      onPressed: _busy ? null : _go,
      child: const Text(startProgrammingLabel),
    ),
  );
}

/// One part: each problem with Open and one tap. Every tap is saved at once,
/// so leaving halfway keeps the answers.
class LevelCheckPartPage extends ConsumerWidget {
  final String partId;
  const LevelCheckPartPage({super.key, required this.partId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(levelCheckDataProvider);
    final data = async.valueOrNull;
    if (data == null) {
      if (async.hasError) {
        return _scaffold(
          levelCheckTitle,
          _loadError(ref, async.error!, levelCheckDataProvider),
        );
      }
      return const LoadingScreen();
    }
    final part = data.part(partId);
    if (part == null) {
      return _scaffold(
        levelCheckTitle,
        PlacementLoadError(
          message: 'This part is not available.',
          onRetry: () => Navigator.of(context).pop(),
          retryLabel: 'Go back',
        ),
      );
    }
    final today = indiaToday(ref.watch(levelCheckClockProvider)());
    final answered = data.answeredIn(part);
    final total = part.problems.length;
    return _scaffold(
      part.name,
      ListView(
        padding: _pagePadding,
        children: [
          Text(part.timeText, style: placementText(weight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(aloneMeaning, style: placementText(size: 13)),
          Text(sameDayNote, style: placementMuted),
          const SizedBox(height: AppTheme.md),
          for (final (i, problem) in part.problems.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: AppTheme.sm),
              child: _ProblemCard(
                number: i + 1,
                problem: problem,
                answer: data.answers[problem.id],
                today: today,
              ),
            ),
          const SizedBox(height: AppTheme.sm),
          if (data.allAnswered(part))
            PlacementButton(
              label: seeResultLabel,
              onPressed: () => _openResult(context, replace: true),
            )
          else
            Text(
              '$answered of $total answered. You can stop and carry on later.',
              style: placementMuted,
            ),
        ],
      ),
    );
  }
}

class _ProblemCard extends ConsumerWidget {
  final int number;
  final CheckProblem problem;
  final ProblemAnswer? answer;
  final String today;

  const _ProblemCard({
    required this.number,
    required this.problem,
    required this.answer,
    required this.today,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$number. ${problem.title}',
              style: placementText(size: 15, weight: FontWeight.w600),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                style: placementOutlinedStyle,
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: Text(openProblemLabel(problem.source)),
                onPressed: () => openProblem(context, problem.url),
              ),
            ),
            const SizedBox(height: 4),
            OutcomeTaps(
              answer: answer,
              today: today,
              onTap: (outcome) => ref
                  .read(levelCheckActionsProvider)
                  .saveCheckAnswer(problem.id, outcome),
            ),
          ],
        ),
      ),
    );
  }
}

/// What the answers show: known topics, topics that need one confirming
/// problem, what to study next, then the next part or Stop.
class LevelCheckResultPage extends ConsumerWidget {
  const LevelCheckResultPage({super.key});

  static const title = 'What this shows';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userId = ref.watch(signedInUserIdProvider);
    if (userId == null) return _scaffold(title, const SizedBox.shrink());
    final async = ref.watch(levelCheckOutcomeProvider(userId));
    final data = ref.watch(levelCheckDataProvider).valueOrNull;
    final outcome = async.valueOrNull;
    if (outcome == null) {
      if (async.hasError) {
        return _scaffold(
          title,
          _loadError(ref, async.error!, levelCheckOutcomeProvider(userId)),
        );
      }
      return const LoadingScreen();
    }
    final next = data?.part(outcome.nextPart);
    final notPassed = outcome.parts.values.contains('failed');
    final language = outcome.language;
    final study = [
      for (final id in outcome.failed)
        if (outcome.nameOf(id).isNotEmpty) outcome.nameOf(id),
    ];
    return _scaffold(
      title,
      ListView(
        padding: _pagePadding,
        children: [
          Text(resultLead(outcome), style: placementText(size: 15)),
          if (outcome.known.isNotEmpty) ...[
            _section('What you know'),
            Text(
              'Skolar leaves these out of your plan.',
              style: placementMuted,
            ),
            const SizedBox(height: 4),
            for (final k in outcome.known) _bullet(k.name),
          ],
          if (outcome.likely.isNotEmpty) ...[
            _section('One problem to confirm each'),
            Text(
              'Solve it alone and the topic counts as known. Each is in your '
              'plan as that one problem.',
              style: placementMuted,
            ),
            const SizedBox(height: 4),
            for (final l in outcome.likely) _LikelyRow(topic: l),
          ],
          _section('What to study next'),
          if (study.isNotEmpty) ...[
            for (final s in study) _bullet(s),
            if (notPassed)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(notPassedNote, style: placementMuted),
              ),
          ] else
            Text(
              outcome.likely.isNotEmpty
                  ? 'Start with the confirming problems above.'
                  : 'Your plan picks up the next topics from here.',
              style: placementText(),
            ),
          if (outcome.notForLanguage.isNotEmpty && language != null) ...[
            const SizedBox(height: AppTheme.sm),
            Text(
              'Not needed in ${language.label}: '
              '${outcome.notForLanguage.map((t) => t.name).join(', ')}.',
              style: placementMuted,
            ),
          ],
          const SizedBox(height: AppTheme.lg),
          // The next part first when there is one, then the next real step
          // for the track to begin with, then a small way out.
          if (next != null) ...[
            PlacementButton(
              label: nextPartLabel(next),
              onPressed: () => _openPart(context, next.id, replace: true),
            ),
            const SizedBox(height: AppTheme.sm),
          ],
          NextTrackStep(track: outcome.beginWith, secondary: next != null),
          Center(
            child: TextButton(
              style: placementLinkStyle,
              onPressed: () => Navigator.of(context).pop(),
              child: Text(next != null ? stopLabel : 'Done'),
            ),
          ),
        ],
      ),
    );
  }

  static Widget _bullet(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 2),
    child: Text('• $text', style: placementText()),
  );
}

class _LikelyRow extends StatelessWidget {
  final LikelyTopic topic;
  const _LikelyRow({required this.topic});

  @override
  Widget build(BuildContext context) {
    final problem = topic.problemTitle;
    final minutes = topic.minutes;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppTheme.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(topic.name, style: placementText(weight: FontWeight.w600)),
          if (problem != null)
            Text(
              'Confirm: $problem${minutes == null ? '' : ' · about $minutes min'}',
              style: placementMuted,
            ),
          if (topic.url != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: placementLinkStyle,
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: const Text('Open the problem'),
                onPressed: () => openProblem(context, topic.url!),
              ),
            ),
        ],
      ),
    );
  }
}

/// The next real step for [track] after the check: "Start DSA" when it is not
/// started (without asking a level: the check stands in for it), "Resume DSA"
/// when paused, "Plan my week" when active. [secondary] shows it as an
/// outlined button, under the next part's.
class NextTrackStep extends ConsumerStatefulWidget {
  final String track;
  final bool secondary;

  const NextTrackStep({super.key, required this.track, this.secondary = false});

  @override
  ConsumerState<NextTrackStep> createState() => _NextTrackStepState();
}

class _NextTrackStepState extends ConsumerState<NextTrackStep> {
  bool _busy = false;

  Future<void> _go(TrackSummary track) async {
    setState(() => _busy = true);
    try {
      switch (track.state) {
        case TrackState.notStarted:
          await startTrackFlow(context, ref, track);
        case TrackState.paused:
          await pauseOrResume(context, ref, track);
        case TrackState.active:
          await showPlanWeekSheet(context);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(placementTracksProvider);
    final tracks = async.valueOrNull;
    if (tracks == null) {
      if (!async.hasError) return const SizedBox(height: 48);
      return Row(
        children: [
          Expanded(
            child: Text(
              levelCheckLoadMessage(async.error!),
              style: placementMuted,
            ),
          ),
          TextButton(
            style: placementLinkStyle,
            onPressed: () => ref.invalidate(placementTracksProvider),
            child: const Text('Try again'),
          ),
        ],
      );
    }
    final track = tracks.where((t) => t.track == widget.track).firstOrNull;
    if (track == null) return const SizedBox.shrink();
    final short = placementTrackShortNames[track.track] ?? track.name;
    final label = switch (track.state) {
      TrackState.notStarted => 'Start $short',
      TrackState.paused => 'Resume $short',
      TrackState.active => 'Plan my week',
    };
    final onPressed = _busy ? null : () => _go(track);
    if (!widget.secondary) {
      return PlacementButton(label: label, onPressed: onPressed);
    }
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton(
        style: placementOutlinedStyle,
        onPressed: onPressed,
        child: Text(label),
      ),
    );
  }
}
