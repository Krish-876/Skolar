import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/plan_week_sheet.dart'
    show showPlanWeekSheet;
import 'package:url_launcher/url_launcher.dart';

import '../../domain/placement.dart';
import '../providers/placement_provider.dart';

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
}) => showDialog<KnowledgeLevel>(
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
    ],
  ),
);

/// Start: asks the level first when it is unknown, saves, then offers Plan my
/// week. Nothing is planned unless the student asks for it.
Future<void> startTrackFlow(
  BuildContext context,
  WidgetRef ref,
  TrackSummary track,
) async {
  KnowledgeLevel? chosen;
  if (track.level == null) {
    chosen = await askKnowledgeLevel(context, track.name);
    if (chosen == null) return; // closed: nothing is saved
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
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppTheme.primary),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('Plan my week'),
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
        : FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.primary),
            onPressed: onPressed,
            child: Text(label),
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

  @override
  Widget build(BuildContext context) {
    final primary = topic.primaryLink;
    final backup = topic.backupLink;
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
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.primary,
                  ),
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  label: Text(openLabel(primary)),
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
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                ),
                onPressed: _saving ? null : _markDone,
                child: const Text('Mark as done'),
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
