import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart'
    show signedInUserIdProvider;

import '../../data/placement_forecast_datasource.dart';
import '../../domain/placement.dart';
import '../../domain/placement_forecast.dart';
import '../providers/placement_provider.dart';
import 'placement_widgets.dart';

const placementCheckLoadError = "We couldn't load your placement check.";

/// The Placement check at the top of Home, for every student: what is coming
/// (the usual next gate), where they stand, and one topic to do next. Loading
/// and errors stay inside the card, so the rest of Home never waits on it.
/// Takes no space when signed out. It follows the signed-in user: after a
/// switch of account it shows "Checking" until that student's own check
/// loads, never the previous one.
class PlacementCheckCard extends ConsumerWidget {
  const PlacementCheckCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userId = ref.watch(signedInUserIdProvider);
    if (userId == null) return const SizedBox.shrink();
    final async = ref.watch(placementForecastProvider(userId));
    final forecast = async.valueOrNull;
    final Widget body;
    if (forecast != null) {
      body = _Body(forecast: forecast);
    } else if (async.hasError) {
      final error = async.error;
      if (error is ForecastException &&
          error.kind == ForecastErrorKind.signedOut) {
        return const SizedBox.shrink();
      }
      body = _Problem(
        message:
            error is ForecastException &&
                error.kind == ForecastErrorKind.offline
            ? placementOfflineError
            : placementCheckLoadError,
        onRetry: () => ref.invalidate(placementForecastProvider(userId)),
      );
    } else {
      body = Text('Checking your placement prep…', style: placementMuted);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Material(
        key: const Key('placement-check-card'),
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
        child: Padding(
          padding: const EdgeInsets.all(AppTheme.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.work_outline_rounded,
                    color: AppTheme.accentPurple,
                    size: 20,
                  ),
                  const SizedBox(width: AppTheme.sm),
                  Text(
                    'Placement check',
                    style: placementText(size: 16, weight: FontWeight.w700),
                  ),
                ],
              ),
              const SizedBox(height: AppTheme.sm),
              body,
            ],
          ),
        ),
      ),
    );
  }
}

class _Problem extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const _Problem({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: Text(message, style: placementMuted)),
        TextButton(onPressed: onRetry, child: const Text('Try again')),
      ],
    );
  }
}

class _Label extends StatelessWidget {
  final String text;
  const _Label(this.text);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: AppTheme.smd, bottom: 2),
    child: Text(
      text.toUpperCase(),
      style: placementText(
        size: 11,
        weight: FontWeight.w700,
        color: Colors.white.withValues(alpha: 0.45),
      ),
    ),
  );
}

class _Body extends StatelessWidget {
  final PlacementForecast forecast;
  const _Body({required this.forecast});

  @override
  Widget build(BuildContext context) {
    final hours = hoursLine(forecast);
    final coverage = coverageLine(forecast);
    final next = forecast.nextTopic;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Label("What's coming"),
        Text(gateLine(forecast), style: placementText()),
        const _Label('Where you stand'),
        Text(
          outlookLine(forecast),
          style: placementText(weight: FontWeight.w600),
        ),
        if (hours != null) Text(hours, style: placementMuted),
        if (coverage != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(coverage, style: placementMuted),
          ),
        const _Label('Next'),
        if (next == null)
          Text(nothingToSuggestLine, style: placementText())
        else ...[
          if (next.source == NextTopicSource.nextTrack)
            Text(nextTrackLine, style: placementMuted),
          Text(next.title, style: placementText(weight: FontWeight.w600)),
          Text(
            '${placementTrackName(next.track)} · about ${next.minutes} min',
            style: placementMuted,
          ),
        ],
        const SizedBox(height: AppTheme.sm),
        _NextButton(topic: next),
        if (next?.offersProgramming ?? false) const _StartProgrammingLink(),
      ],
    );
  }
}

/// Starts [track] with the usual start flow (level question, then the Plan my
/// week offer). A track that turns out to be started already (paused, or
/// started on another phone) opens its page instead, where it can be resumed.
/// Throws when the tracks cannot be loaded.
Future<void> startTrackFromHome(
  BuildContext context,
  WidgetRef ref,
  String track,
) async {
  final tracks = await ref.read(placementDataSourceProvider).loadTracks();
  if (!context.mounted) return;
  final summary = tracks.where((t) => t.track == track).firstOrNull;
  if (summary == null) return showPlacementSnack(context, placementLoadError);
  if (summary.state != TrackState.notStarted) {
    context.push(AppRoutes.placementTrack, extra: track);
    return;
  }
  await startTrackFlow(context, ref, summary);
}

/// "New to coding? Start with Programming", under the button while no track
/// is started.
class _StartProgrammingLink extends ConsumerStatefulWidget {
  const _StartProgrammingLink();

  @override
  ConsumerState<_StartProgrammingLink> createState() =>
      _StartProgrammingLinkState();
}

class _StartProgrammingLinkState extends ConsumerState<_StartProgrammingLink> {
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
  Widget build(BuildContext context) {
    return TextButton(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        visualDensity: VisualDensity.compact,
        textStyle: const TextStyle(fontFamily: 'GoogleSans', fontSize: 13),
      ),
      onPressed: _busy ? null : _go,
      child: const Text(startProgrammingLabel),
    );
  }
}

/// Track active: opens the topic. Not started: starts it with the usual start
/// flow. Paused: opens the track's page, where it can be resumed. Nothing
/// named: opens Placement prep.
class _NextButton extends ConsumerStatefulWidget {
  final NextTopic? topic;
  const _NextButton({required this.topic});

  @override
  ConsumerState<_NextButton> createState() => _NextButtonState();
}

class _NextButtonState extends ConsumerState<_NextButton> {
  bool _busy = false;

  Future<void> _go() async {
    final topic = widget.topic;
    if (topic == null) {
      context.push(AppRoutes.placementPrep);
      return;
    }
    setState(() => _busy = true);
    try {
      switch (topic.trackState) {
        case TrackState.active:
          await _openTopic(topic);
        case TrackState.notStarted:
          await _startTrack(topic.track);
        case TrackState.paused:
          context.push(AppRoutes.placementTrack, extra: topic.track);
      }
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

  Future<void> _startTrack(String track) =>
      startTrackFromHome(context, ref, track);

  Future<void> _openTopic(NextTopic next) async {
    final detail = await ref
        .read(placementDataSourceProvider)
        .loadTrack(next.track);
    if (!mounted) return;
    final topic = detail.byId(next.id);
    if (topic == null) {
      context.push(AppRoutes.placementTrack, extra: next.track);
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppTheme.surface,
      builder: (_) => TrackTopicSheet(
        track: next.track,
        topic: topic,
        waiting: detail.waitingText(topic),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FilledButton(
      style: FilledButton.styleFrom(backgroundColor: AppTheme.primary),
      onPressed: _busy ? null : _go,
      child: Text(nextButtonLabel(widget.topic)),
    );
  }
}
