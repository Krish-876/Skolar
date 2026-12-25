import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/plan_week_sheet.dart'
    show showPlanWeekSheet;
import 'package:url_launcher/url_launcher.dart';
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart'
    show ChunkyButton;

import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart'
    show signedInUserIdProvider;

import '../../domain/level_check.dart';
import '../../domain/placement.dart';
import '../providers/placement_provider.dart';
import '../pages/level_check_pages.dart' show LevelCheckPage;
import 'level_check_widgets.dart';

TextStyle placementText({
  double size = 14,
  FontWeight weight = FontWeight.w400,
  Color color = AppTheme.onBackground,
}) => TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: size,
  fontWeight: weight,
  color: color,
  height: 1.35,
);

final placementMuted = placementText(
  size: 13,
  color: Colors.white.withValues(alpha: 0.6),
);

/// Buttons in placement screens are the app's [ChunkyButton] with its own
/// colours (light purple, default text colour); a chosen chip matches them.
/// Links are set here rather than taken from the app theme, whose deep purple
/// is hard to read: [AppTheme.accentPurple] on [AppTheme.surface] is 6.4:1,
/// above WCAG AA's 4.5:1 (a test checks).
const placementButtonColor = AppTheme.accentPurple;
const placementButtonText = AppTheme.onPrimary;
const placementLinkColor = AppTheme.accentPurple;

/// The app's normal chunky button in placement screens. Full width unless
/// [width] is given (as it must be inside a row or a dialog's actions).
/// Without [onPressed] it is shown dimmed.
class PlacementButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final double height;
  final double? width;

  const PlacementButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.height = 48,
    this.width,
  });

  @override
  Widget build(BuildContext context) {
    final button = ChunkyButton(
      label: label,
      onTap: onPressed,
      enabled: onPressed != null,
      icon: icon,
      height: height,
    );
    return width == null ? button : SizedBox(width: width, child: button);
  }
}

final placementLinkStyle = TextButton.styleFrom(
  foregroundColor: placementLinkColor,
);

final placementOutlinedStyle = OutlinedButton.styleFrom(
  foregroundColor: placementLinkColor,
  side: BorderSide(color: placementLinkColor.withValues(alpha: 0.6)),
);

/// A load that failed (or a page that is gone): what happened, in plain
/// words, and one action.
class PlacementLoadError extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  final String retryLabel;

  const PlacementLoadError({
    super.key,
    required this.message,
    required this.onRetry,
    this.retryLabel = 'Try again',
  });

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(AppTheme.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.cloud_off_rounded, size: 40, color: Colors.white54),
          const SizedBox(height: AppTheme.md),
          Text(message, textAlign: TextAlign.center, style: placementText()),
          const SizedBox(height: AppTheme.sm),
          TextButton(
            style: placementLinkStyle,
            onPressed: onRetry,
            child: Text(retryLabel),
          ),
        ],
      ),
    ),
  );
}

void showPlacementSnack(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Opens a link in the phone's browser, outside the app. Tests replace it.
@visibleForTesting
Future<bool> Function(Uri url) openStudyLinkInBrowser = (url) =>
    launchUrl(url, mode: LaunchMode.externalApplication);

/// Opens [link] outside the app, or says so if it could not. Only https links
/// are opened.
Future<bool> openStudyLink(BuildContext context, StudyLink link) async {
  final uri = Uri.tryParse(link.url);
  var opened = false;
  if (uri != null && uri.scheme == 'https') {
    opened = await openStudyLinkInBrowser(uri).catchError((Object _) => false);
  }
  if (!opened && context.mounted) {
    showPlacementSnack(context, "Couldn't open the link. Try the backup link.");
  }
  return opened;
}

/// Opens a problem's page outside the app, or says so if it could not. Only
/// https links are opened.
Future<bool> openProblem(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  var opened = false;
  if (uri != null && uri.scheme == 'https') {
    opened = await openStudyLinkInBrowser(uri).catchError((Object _) => false);
  }
  if (!opened && context.mounted) {
    showPlacementSnack(context, "Couldn't open the problem. Please try again.");
  }
  return opened;
}

/// "Open on LeetCode"
String openProblemLabel(String? source) =>
    source == null || source.isEmpty ? 'Open' : 'Open on $source';

/// "Open on GeeksforGeeks"
String openLabel(StudyLink link) =>
    link.source == null ? 'Open the study page' : 'Open on ${link.source}';

/// A line in the topics area that opens Placement prep. No request is made
/// until it is tapped.
class PlacementPrepLine extends StatelessWidget {
  const PlacementPrepLine({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppTheme.lg,
        0,
        AppTheme.lg,
        AppTheme.sm,
      ),
      child: Material(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusXl),
          onTap: () => context.push(AppRoutes.placementPrep),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppTheme.md,
              vertical: AppTheme.smd,
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.work_outline_rounded,
                  color: AppTheme.accentPurple,
                  size: 20,
                ),
                const SizedBox(width: AppTheme.smd),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Placement prep',
                        style: placementText(weight: FontWeight.w600),
                      ),
                      Text(
                        'Interview tracks you can choose to start',
                        style: placementMuted,
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right_rounded, color: Colors.white38),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "How well do you know Operating Systems?" Returns the choice, or null when
/// the student closed it.
Future<KnowledgeLevel?> askKnowledgeLevel(
  BuildContext context,
  String trackName, {
  KnowledgeLevel? current,
}) async {
  final choice = await _askLevel(context, trackName, current: current);
  return choice is KnowledgeLevel ? choice : null;
}

/// The start flow's "Check your level" choice.
const _checkLevelChoice = 'check-level';

/// The level choices; with [offerLevelCheck], also "Check your level", which
/// returns [_checkLevelChoice].
Future<Object?> _askLevel(
  BuildContext context,
  String trackName, {
  KnowledgeLevel? current,
  bool offerLevelCheck = false,
}) => showDialog<Object>(
  context: context,
  builder: (dialogContext) => SimpleDialog(
    backgroundColor: AppTheme.surface,
    title: Text(
      'How well do you know $trackName?',
      style: placementText(size: 18, weight: FontWeight.w700),
    ),
    contentPadding: const EdgeInsets.fromLTRB(0, 12, 0, 16),
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
        child: Text(
          'This only decides when interview topics are planned. You can '
          'change it later.',
          style: placementMuted,
        ),
      ),
      for (final level in KnowledgeLevel.values)
        SimpleDialogOption(
          onPressed: () => Navigator.of(dialogContext).pop(level),
          child: Row(
            children: [
              Icon(
                level == current
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 20,
                color: AppTheme.accentPurple,
              ),
              const SizedBox(width: 12),
              Text(level.label, style: placementText(size: 15)),
            ],
          ),
        ),
      if (offerLevelCheck)
        SimpleDialogOption(
          onPressed: () => Navigator.of(dialogContext).pop(_checkLevelChoice),
          child: Row(
            children: [
              const Icon(
                Icons.quiz_outlined,
                size: 20,
                color: placementLinkColor,
              ),
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  'Not sure? $levelCheckTitle',
                  style: placementText(size: 15, color: placementLinkColor),
                ),
              ),
            ],
          ),
        ),
    ],
  ),
);

/// Whether the level check stands in for the stated level of [track]: true
/// for Programming and DSA once the student has any level-check result.
/// Null when that could not be read.
Future<bool?> _levelCheckDecides(WidgetRef ref, String track) async {
  if (track != 'programming' && track != 'dsa') return false;
  try {
    return await ref.read(levelCheckDataSourceProvider).hasCheckResult();
  } catch (_) {
    return null;
  }
}

/// Start: asks the level first when it is unknown, saves, then offers Plan my
/// week. Nothing is planned unless the student asks for it. For Programming
/// and DSA the level is not asked once the student has a level-check result
/// (the planner then goes by the check); with none, "Check your level" is
/// offered next to the levels.
Future<void> startTrackFlow(
  BuildContext context,
  WidgetRef ref,
  TrackSummary track,
) async {
  KnowledgeLevel? chosen;
  if (track.level == null) {
    final checked = await _levelCheckDecides(ref, track.track);
    if (!context.mounted) return;
    if (checked != true) {
      final choice = await _askLevel(
        context,
        track.name,
        offerLevelCheck:
            checked == false &&
            (track.track == 'programming' || track.track == 'dsa'),
      );
      if (!context.mounted) return;
      if (choice == _checkLevelChoice) {
        await Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const LevelCheckPage()));
        return;
      }
      if (choice is! KnowledgeLevel) return; // closed: nothing is saved
      chosen = choice;
    }
  }
  final error = await ref
      .read(placementActionsProvider)
      .start(track.track, level: chosen);
  if (!context.mounted) return;
  if (error != null) return showPlacementSnack(context, error);
  final plan = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Text(
        'You started ${track.name}',
        style: placementText(size: 18, weight: FontWeight.w700),
      ),
      content: Text(
        "Your plan hasn't changed yet. Plan your week to include these "
        'topics.',
        style: placementText(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('Not now'),
        ),
        PlacementButton(
          label: 'Plan my week',
          width: 140,
          height: 44,
          onPressed: () => Navigator.of(dialogContext).pop(true),
        ),
      ],
    ),
  );
  if (plan == true && context.mounted) await showPlanWeekSheet(context);
}

Future<void> pauseOrResume(
  BuildContext context,
  WidgetRef ref,
  TrackSummary track,
) async {
  final actions = ref.read(placementActionsProvider);
  final paused = track.state == TrackState.paused;
  final error = paused
      ? await actions.resume(track.track)
      : await actions.pause(track.track);
  if (!context.mounted) return;
  showPlacementSnack(
    context,
    error ??
        (paused
            ? '${track.name} resumed. Plan your week to include it again.'
            : '${track.name} paused. Your progress is kept.'),
  );
}

Future<void> changeLevel(
  BuildContext context,
  WidgetRef ref,
  TrackSummary track,
) async {
  final level = await askKnowledgeLevel(
    context,
    track.name,
    current: track.level,
  );
  if (level == null || !context.mounted) return;
  final error = await ref
      .read(placementActionsProvider)
      .setLevel(track.track, level);
  if (!context.mounted) return;
  showPlacementSnack(context, error ?? 'Saved: ${level.label}.');
}

/// The button that starts, pauses or resumes [track].
class TrackActionButton extends ConsumerStatefulWidget {
  final TrackSummary track;
  const TrackActionButton({super.key, required this.track});

  @override
  ConsumerState<TrackActionButton> createState() => _TrackActionButtonState();
}

class _TrackActionButtonState extends ConsumerState<TrackActionButton> {
  bool _busy = false;

  Future<void> _go() async {
    setState(() => _busy = true);
    try {
      if (widget.track.state == TrackState.notStarted) {
        await startTrackFlow(context, ref, widget.track);
      } else {
        await pauseOrResume(context, ref, widget.track);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = switch (widget.track.state) {
      TrackState.notStarted => 'Start',
      TrackState.active => 'Pause',
      TrackState.paused => 'Resume',
    };
    final onPressed = _busy ? null : _go;
    return widget.track.state == TrackState.active
        ? OutlinedButton(onPressed: onPressed, child: Text(label))
        : PlacementButton(
            label: label,
            width: 104,
            height: 40,
            onPressed: onPressed,
          );
  }
}

/// One line about where the student is with the track.
String trackStateText(TrackSummary t) => switch (t.state) {
  TrackState.notStarted => startExplanation,
  TrackState.paused => pausedExplanation,
  TrackState.active => 'Started. Plan my week includes these topics.',
};

/// A topic: its links, which open outside the app, and "Mark as done" with
/// optional proof.
class TrackTopicSheet extends ConsumerStatefulWidget {
  final String track;
  final TrackTopic topic;
  final String? waiting;

  const TrackTopicSheet({
    super.key,
    required this.track,
    required this.topic,
    this.waiting,
  });

  @override
  ConsumerState<TrackTopicSheet> createState() => _TrackTopicSheetState();
}

class _TrackTopicSheetState extends ConsumerState<TrackTopicSheet> {
  final _url = TextEditingController();
  final _note = TextEditingController();
  String? _error;
  bool _saving = false;

  TrackTopic get topic => widget.topic;

  @override
  void dispose() {
    _url.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save(Future<String?> Function() change, String done) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await change();
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _saving = false;
        _error = error;
      });
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context).pop();
    messenger?.showSnackBar(SnackBar(content: Text(done)));
  }

  void _markDone() {
    final problem = proofProblem(url: _url.text, note: _note.text);
    if (problem != null) return setState(() => _error = problem);
    _save(
      () => ref
          .read(placementActionsProvider)
          .markDone(
            widget.track,
            topic.id,
            proofUrl: _url.text,
            proofNote: _note.text,
          ),
      '${topic.name} is marked as done.',
    );
  }

  InputDecoration _field(String label, String hint) => InputDecoration(
    labelText: label,
    hintText: hint,
    filled: true,
    fillColor: Colors.white.withValues(alpha: 0.05),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppTheme.radiusLg),
    ),
  );

  /// What the level check says about this topic, in plain words.
  static String? standingText(
    TopicStanding? standing,
    CodingLanguage? language,
  ) => switch (standing) {
    TopicStanding.known =>
      'You know this, from your level check. It stays out of your plan.',
    TopicStanding.likelyKnown =>
      'Likely known: solve the first problem below alone to confirm it.',
    TopicStanding.notForLanguage =>
      'Not needed in ${language?.label ?? 'your language'}: this topic is '
          'only for C++.',
    TopicStanding.failed =>
      'From your level check: worth learning properly before moving on.',
    null => null,
  };

  @override
  Widget build(BuildContext context) {
    final primary = topic.primaryLink;
    final backup = topic.backupLink;
    final checked = widget.track == 'programming' || widget.track == 'dsa';
    final language = checked
        ? ref.watch(codingLanguageProvider).valueOrNull
        : null;
    final userId = checked ? ref.watch(signedInUserIdProvider) : null;
    final outcome = userId != null
        ? ref.watch(levelCheckOutcomeProvider(userId)).valueOrNull
        : null;
    final standing = outcome?.standingOf(topic.id);
    final likely = outcome?.likelyOf(topic.id);
    final practice = topic.practiceFor(language?.apiValue);
    // The confirming problem first, then the rest in order.
    if (likely?.problemId != null) {
      final i = practice.indexWhere((p) => p.id == likely!.problemId);
      if (i > 0) practice.insert(0, practice.removeAt(i));
    }
    final standingLine = standingText(standing, language);
    final moveOn = topic.moveOnCheckFor(language?.apiValue);
    final cppSteps =
        widget.track == 'programming' &&
        language != null &&
        language != CodingLanguage.cpp;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        20,
        20,
        12 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              topic.name,
              style: placementText(size: 18, weight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              '${topic.status.label} · ${estimateText(topic.minutes)}',
              style: placementMuted,
            ),
            if (widget.waiting != null) ...[
              const SizedBox(height: 8),
              Text(widget.waiting!, style: placementText(size: 13)),
            ],
            if (standingLine != null) ...[
              const SizedBox(height: 8),
              Text(
                standingLine,
                style: placementText(size: 13, weight: FontWeight.w600),
              ),
            ],
            for (final (label, text) in [
              ('Why it matters', topic.whyItMatters),
              ('How deep', topic.howDeep),
              ('What to skip', topic.whatToSkip),
              ('Move on when', moveOn),
            ])
              if (text != null) _Note(label: label, text: text),
            if (cppSteps) ...[
              const SizedBox(height: 8),
              Text(
                'The beginner steps are written in C++ for now. The ideas are '
                'the same in ${language.label}.',
                style: placementMuted,
              ),
            ],
            const SizedBox(height: 16),
            Text(
              'Skolar links to free pages. It does not host the lessons.',
              style: placementMuted,
            ),
            const SizedBox(height: 8),
            if (primary == null && backup == null)
              Text('No link for this topic yet.', style: placementText())
            else ...[
              if (primary != null)
                PlacementButton(
                  label: openLabel(primary),
                  icon: Icons.open_in_new_rounded,
                  onPressed: () => openStudyLink(context, primary),
                ),
              if (backup != null)
                TextButton.icon(
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: Text(
                    backup.source == null
                        ? 'Backup link'
                        : 'Backup: ${backup.source}',
                  ),
                  onPressed: () => openStudyLink(context, backup),
                ),
            ],
            if (practice.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text(
                'Practice problems',
                style: placementText(size: 15, weight: FontWeight.w700),
              ),
              Text('$aloneMeaning $sameDayNote', style: placementMuted),
              const SizedBox(height: 8),
              for (final p in practice)
                _PracticeRow(
                  key: ValueKey('practice-${p.id}'),
                  problem: p,
                  confirms: p.id == likely?.problemId,
                ),
            ],
            const SizedBox(height: 16),
            if (topic.done) ...[
              Text('Done', style: placementText(weight: FontWeight.w600)),
              if (topic.proofUrl != null)
                Text('Proof: ${topic.proofUrl}', style: placementMuted),
              if (topic.proofNote != null)
                Text('Note: ${topic.proofNote}', style: placementMuted),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _saving
                    ? null
                    : () => _save(
                        () => ref
                            .read(placementActionsProvider)
                            .markNotDone(widget.track, topic.id),
                        '${topic.name} is back to To do.',
                      ),
                child: const Text('Mark as not done'),
              ),
            ] else ...[
              Text(
                'Finished it? Add proof if you like: a link to your notes or '
                'solved problems, or a short note.',
                style: placementMuted,
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _url,
                keyboardType: TextInputType.url,
                decoration: _field('Proof link (optional)', 'https://…'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _note,
                maxLines: 3,
                maxLength: maxProofNoteLength,
                decoration: _field('Note (optional)', 'What you did'),
              ),
              PlacementButton(
                label: 'Mark as done',
                onPressed: _saving ? null : _markDone,
              ),
            ],
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _error!,
                  style: placementText(size: 13, color: AppTheme.wishlist),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  final String label;
  final String text;
  const _Note({required this.label, required this.text});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: placementText(size: 13, weight: FontWeight.w700)),
        Text(text, style: placementText(size: 13)),
      ],
    ),
  );
}

/// A linked problem: Open, and the same one tap as the level check. Today's
/// tap can be changed; a tap on another day adds a new one.
class _PracticeRow extends ConsumerWidget {
  final PracticeProblem problem;
  final bool confirms;
  const _PracticeRow({
    super.key,
    required this.problem,
    required this.confirms,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final today = indiaToday(ref.watch(levelCheckClockProvider)());
    final answers = ref.watch(practiceAnswersProvider).valueOrNull ?? const [];
    final mine = [
      for (final a in answers)
        if (a.resourceId == problem.id) a,
    ];
    final todays = mine.where((a) => a.recordedOn == today).firstOrNull;
    final last = mine.firstOrNull;
    final minutes = problem.minutes;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (confirms)
            Text(
              'Confirms this topic',
              style: placementText(
                size: 12,
                weight: FontWeight.w700,
                color: placementLinkColor,
              ),
            ),
          Text(problem.title, style: placementText(weight: FontWeight.w600)),
          Text(
            [
              ?problem.source,
              if (minutes != null) 'about $minutes min',
            ].join(' · '),
            style: placementMuted,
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
          OutcomeTaps(
            answer: todays,
            today: today,
            onTap: (outcome) => ref
                .read(levelCheckActionsProvider)
                .savePracticeAnswer(problem.id, outcome, today: todays),
          ),
          if (todays == null && last != null)
            Text(
              'Last time (${last.recordedOn}): ${last.outcome.label}',
              style: placementMuted,
            ),
        ],
      ),
    );
  }
}
