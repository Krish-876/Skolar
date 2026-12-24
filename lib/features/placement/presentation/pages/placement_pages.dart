import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/loading/loading_screen.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/study_topics/presentation/widgets/study_topics_widgets.dart'
    show TopicsLoadError;

import '../../domain/placement.dart';
import '../providers/placement_provider.dart';
import '../widgets/placement_widgets.dart';

PreferredSizeWidget _bar(String title) => AppBar(
  backgroundColor: Colors.transparent,
  elevation: 0,
  leading: const BackButton(color: Colors.white),
  title: Text(title, style: placementText(size: 20, weight: FontWeight.bold)),
);

/// Placement prep: the tracks that have topics. Nothing is added to a plan
/// until the student starts a track.
class PlacementPrepPage extends ConsumerWidget {
  const PlacementPrepPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(placementTracksProvider);
    final tracks = async.valueOrNull;
    final Widget body;
    if (tracks != null) {
      body = _list(context, tracks);
    } else if (async.hasError) {
      body = TopicsLoadError(
        message: placementErrorMessage(
          async.error!,
          fallback: placementLoadError,
        ),
        onRetry: () => ref.invalidate(placementTracksProvider),
      );
    } else {
      return const LoadingScreen();
    }
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: _bar('Placement prep'),
      body: SafeArea(child: body),
    );
  }

  Widget _list(BuildContext context, List<TrackSummary> tracks) => ListView(
    padding: const EdgeInsets.fromLTRB(
      AppTheme.lg,
      0,
      AppTheme.lg,
      AppTheme.lg,
    ),
    children: [
      Text(
        'Tracks for interview preparation. Skolar links to free pages for '
        'each topic. Start a track when you want it in your plan.',
        style: placementMuted,
      ),
      const SizedBox(height: AppTheme.md),
      if (tracks.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: AppTheme.xl),
          child: Text(
            'No tracks are ready yet.',
            textAlign: TextAlign.center,
            style: placementMuted,
          ),
        ),
      for (final t in tracks)
        Padding(
          padding: const EdgeInsets.only(bottom: AppTheme.sm),
          child: TrackCard(track: t),
        ),
    ],
  );
}

class TrackCard extends StatelessWidget {
  final TrackSummary track;
  const TrackCard({super.key, required this.track});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
        onTap: () => context.push(AppRoutes.placementTrack, extra: track.track),
        child: Padding(
          padding: const EdgeInsets.all(AppTheme.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      track.name,
                      style: placementText(size: 16, weight: FontWeight.w700),
                    ),
                  ),
                  TrackActionButton(track: track),
                ],
              ),
              const SizedBox(height: 4),
              Text(topicCountText(track), style: placementText(size: 13)),
              Text(estimateText(track.totalMinutes), style: placementMuted),
              const SizedBox(height: 6),
              Text(trackStateText(track), style: placementMuted),
            ],
          ),
        ),
      ),
    );
  }
}

/// One track: its topics in order, basics then interview prep.
class TrackPage extends ConsumerWidget {
  final String track;
  const TrackPage({super.key, required this.track});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = placementTrackName(track);
    if (name == null) {
      return Scaffold(
        backgroundColor: AppTheme.background,
        appBar: _bar('Placement prep'),
        body: TopicsLoadError(
          message: 'This track is not available.',
          onRetry: () => context.pop(),
          retryLabel: 'Go back',
        ),
      );
    }
    final async = ref.watch(trackDetailProvider(track));
    final detail = async.valueOrNull;
    final Widget body;
    if (detail != null) {
      body = _TrackBody(detail: detail);
    } else if (async.hasError) {
      body = TopicsLoadError(
        message: placementErrorMessage(
          async.error!,
          fallback: placementLoadError,
        ),
        onRetry: () => ref.invalidate(trackDetailProvider(track)),
      );
    } else {
      return const LoadingScreen();
    }
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: _bar(name),
      body: SafeArea(child: body),
    );
  }
}

class _TrackBody extends ConsumerWidget {
  final TrackDetail detail;
  const _TrackBody({required this.detail});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = detail.summary;
    final done = detail.topics.where((t) => t.done).length;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppTheme.lg,
        0,
        AppTheme.lg,
        AppTheme.lg,
      ),
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$done of ${s.topicCount} done',
                    style: placementText(weight: FontWeight.w600),
                  ),
                  Text(estimateText(s.totalMinutes), style: placementMuted),
                ],
              ),
            ),
            TrackActionButton(track: s),
          ],
        ),
        const SizedBox(height: 6),
        Text(trackStateText(s), style: placementMuted),
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: Text(
                'Your level: ${s.level?.label ?? 'not set yet'}',
                style: placementText(size: 13),
              ),
            ),
            TextButton(
              onPressed: () => changeLevel(context, ref, s),
              child: Text(s.level == null ? 'Set' : 'Change'),
            ),
          ],
        ),
        _Group(title: 'Basics', topics: detail.foundations, detail: detail),
        _Group(
          title: 'Interview prep',
          topics: detail.interview,
          detail: detail,
        ),
      ],
    );
  }
}

class _Group extends StatelessWidget {
  final String title;
  final List<TrackTopic> topics;
  final TrackDetail detail;

  const _Group({
    required this.title,
    required this.topics,
    required this.detail,
  });

  @override
  Widget build(BuildContext context) {
    if (topics.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: AppTheme.md, bottom: AppTheme.sm),
          child: Text(
            title.toUpperCase(),
            style: placementText(
              size: 11,
              weight: FontWeight.w700,
              color: Colors.white.withValues(alpha: 0.45),
            ),
          ),
        ),
        for (final t in topics)
          Padding(
            padding: const EdgeInsets.only(bottom: AppTheme.sm),
            child: TrackTopicTile(
              key: ValueKey(t.id),
              topic: t,
              waiting: detail.waitingText(t),
              track: detail.summary.track,
            ),
          ),
      ],
    );
  }
}

class TrackTopicTile extends StatelessWidget {
  final String track;
  final TrackTopic topic;
  final String? waiting;

  const TrackTopicTile({
    super.key,
    required this.track,
    required this.topic,
    this.waiting,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.white.withValues(alpha: 0.03),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          backgroundColor: AppTheme.surface,
          builder: (_) =>
              TrackTopicSheet(track: track, topic: topic, waiting: waiting),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                topic.done ? Icons.check_circle_rounded : Icons.circle_outlined,
                size: 20,
                color: topic.done ? AppTheme.accentPurple : Colors.white38,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      topic.name,
                      style: placementText(weight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${topic.status.label} · about ${topic.minutes} min',
                      style: placementMuted,
                    ),
                    if (waiting != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(waiting!, style: placementText(size: 13)),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
