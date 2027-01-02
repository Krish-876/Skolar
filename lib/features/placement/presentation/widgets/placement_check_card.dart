import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/glass_background.dart';
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart'
    show signedInUserIdProvider;

import '../../data/placement_forecast_datasource.dart';
import '../../domain/placement.dart';
import '../../domain/placement_forecast.dart';
import '../providers/placement_provider.dart';
import 'placement_widgets.dart';

const placementCheckLoadError = "We couldn't load your placement check.";

/// Shown while something the advice depends on is not known yet.
const askNovaLabel = 'Tell Nova more to get better advice';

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
      // The same see-through card as Weekly analysis.
      child: GlassCard(
        key: const Key('placement-check-card'),
        borderRadius: 24,
        enableBlur: false,
        child: Material(
          type: MaterialType.transparency,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppTheme.md,
              vertical: AppTheme.lg,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The same heading style as "Weekly analysis".
                Text(
                  'Placement check',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: AppTheme.md),
                body,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Remembers, on this phone and per student, what a Placement alert said
/// when it was removed ([PlacementForecast.alertKey]). The alert comes back
/// when that changes.
class PlacementAlertStore {
  const PlacementAlertStore();

  static String _key(String userId) => 'placement_alert.removed_at.$userId';

  Future<String?> removedAt(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_key(userId));
  }

  Future<void> remove(String userId, String alertKey) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key(userId), alertKey);
  }
}

/// Overridable in tests.
final placementAlertStoreProvider = Provider<PlacementAlertStore>(
  (_) => const PlacementAlertStore(),
);

/// What this student's alert said when removed; null when never removed
/// (or when that could not be read: the alert then shows).
final placementAlertRemovedProvider = FutureProvider.autoDispose
    .family<String?, String>((ref, userId) async {
      try {
        return await ref.watch(placementAlertStoreProvider).removedAt(userId);
      } catch (_) {
        return null;
      }
    });

/// "Placement alert" on Home: when placement season usually begins, the
/// hours needed against the hours studied, and, when the student is behind
/// or it could be tight, that first. Follows the same check as
/// [PlacementCheckCard]; while it loads, fails or the student is signed out
/// it takes no space (the Placement check card says so). A long press offers
/// to remove it; it comes back when the verdict or the CGPA warning changes.
class PlacementAlertCard extends ConsumerWidget {
  const PlacementAlertCard({super.key});

  Future<void> _offerRemove(
    BuildContext context,
    WidgetRef ref,
    String userId,
    String alertKey,
  ) async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(
          'Remove this alert?',
          style: placementText(size: 18, weight: FontWeight.w700),
        ),
        content: Text(
          "It may come back later if you don't keep up with your suggested topics.",
          style: placementText(),
        ),
        actions: [
          TextButton(
            style: placementLinkStyle,
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep'),
          ),
          TextButton(
            style: placementLinkStyle,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (remove != true) return;
    try {
      await ref.read(placementAlertStoreProvider).remove(userId, alertKey);
    } catch (_) {
      if (context.mounted) {
        showPlacementSnack(context, "Couldn't remove the alert. Try again.");
      }
      return;
    }
    ref.invalidate(placementAlertRemovedProvider(userId));
    if (context.mounted) showPlacementSnack(context, 'Alert removed.');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userId = ref.watch(signedInUserIdProvider);
    if (userId == null) return const SizedBox.shrink();
    final forecast = ref.watch(placementForecastProvider(userId)).valueOrNull;
    if (forecast == null) return const SizedBox.shrink();
    final removed = ref.watch(placementAlertRemovedProvider(userId));
    // Hidden until the record is read, so a removed alert never flashes.
    if (!removed.hasValue) return const SizedBox.shrink();
    if (removed.value == forecast.alertKey) return const SizedBox.shrink();
    final provisional = forecast.provisional;
    final hours = provisional == null
        ? hoursLine(forecast)
        : provisionalHoursLine(provisional);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Material(
        key: const Key('placement-alert-card'),
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusXl),
          onLongPress: () =>
              _offerRemove(context, ref, userId, forecast.alertKey),
          child: Padding(
            padding: const EdgeInsets.all(AppTheme.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.notifications_active_outlined,
                      color: AppTheme.accentPurple,
                      size: 20,
                    ),
                    const SizedBox(width: AppTheme.sm),
                    Flexible(
                      child: Text(
                        'Placement alert',
                        style: placementText(size: 16, weight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppTheme.smd),
                ..._verdictUpFront(forecast),
                Text(gateLine(forecast), style: placementText(size: 13)),
                if (hours != null) Text(hours, style: placementMuted),
                ..._verdictContext(forecast),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The verdict, on the alert card and its pop-up: a provisional one always
/// with what it is based on; else one that is behind or could be tight.
List<Widget> _verdictUpFront(PlacementForecast forecast) {
  final provisional = forecast.provisional;
  return [
    if (provisional != null) ...[
      Text(
        provisionalLine(provisional),
        style: placementText(weight: FontWeight.w600),
      ),
      Text(provisionalBasisLine, style: placementMuted),
    ] else if (showsOutlookUpFront(forecast))
      Text(
        outlookLine(forecast),
        style: placementText(weight: FontWeight.w600),
      ),
  ];
}

/// Under the hours: a CGPA that is low or not known (whatever the outlook),
/// what the verdict counts, and the next step of a provisional verdict.
List<Widget> _verdictContext(PlacementForecast forecast) {
  final provisional = forecast.provisional != null;
  final next = forecast.nextTopic;
  return [
    for (final line in [
      cgpaWarning(forecast),
      if (provisional || showsOutlookUpFront(forecast)) coverageLine(forecast),
      if (provisional && next != null) 'Next: ${next.title}',
    ])
      if (line != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(line, style: placementMuted),
        ),
  ];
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
        TextButton(
          style: placementLinkStyle,
          onPressed: onRetry,
          child: const Text('Try again'),
        ),
      ],
    );
  }
}

/// The card, shortest first: the next topic and its button, at most one
/// link, then Details, closed until opened. The season and the hours are on
/// [PlacementAlertCard].
class _Body extends ConsumerStatefulWidget {
  final PlacementForecast forecast;
  const _Body({required this.forecast});

  @override
  ConsumerState<_Body> createState() => _BodyState();
}

class _BodyState extends ConsumerState<_Body> {
  bool _details = false;

  @override
  Widget build(BuildContext context) {
    final forecast = widget.forecast;
    final coverage = coverageLine(forecast);
    final cgpa = cgpaLine(forecast);
    final provisional = forecast.provisional;
    final next = forecast.nextTopic;
    final offersStart = next?.offersProgramming ?? false;
    final userId = ref.watch(signedInUserIdProvider);
    final checkLink =
        offersStart &&
        userId != null &&
        ref.watch(hasLevelCheckResultProvider(userId)).valueOrNull == false;
    final urgent = showsOutlookUpFront(forecast);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // A little room under the heading, where the hours bar was.
        const SizedBox(height: AppTheme.md),
        // The next topic on the left, a small arrow to it on the right.
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (next == null)
                    Text(nothingToSuggestLine, style: placementText(size: 16))
                  else ...[
                    if (next.source == NextTopicSource.nextTrack)
                      Text(
                        nextTrackLine,
                        style: placementMuted.copyWith(fontSize: 16),
                      ),
                    Text(
                      next.title,
                      style: placementText(
                        size: next.source == NextTopicSource.nextTrack
                            ? 14
                            : 16,
                      ),
                    ),
                    Text(
                      '${placementTrackName(next.track)} · about '
                      '${next.minutes} min',
                      style: placementMuted,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: AppTheme.smd),
            _NextButton(topic: next),
          ],
        ),
        if (offersStart) const _StartProgrammingLink(),
        if (forecast.missing.isNotEmpty)
          TextButton(
            key: const Key('placement-check-ask-nova'),
            style: _compactLink,
            onPressed: () => context.push(AppRoutes.novaChat),
            child: const Text(askNovaLabel),
          ),
        // The season, the hours and a pace that is behind or tight are on
        // the Placement alert card.
        if (!offersStart) const SizedBox(height: 4),
        TextButton.icon(
          key: const Key('placement-check-details'),
          style: _compactLink.copyWith(
            foregroundColor: WidgetStatePropertyAll(_softWhite),
          ),
          onPressed: () => setState(() => _details = !_details),
          icon: Icon(
            _details ? Icons.expand_less_rounded : Icons.expand_more_rounded,
            size: 18,
          ),
          label: Text(_details ? 'Hide details' : 'Details'),
        ),
        if (_details) ...[
          // A provisional verdict is repeated here with both numbers, so
          // removing the alert never hides the gap.
          if (provisional != null) ...[
            Text(
              provisionalLine(provisional),
              style: placementText(size: 13, weight: FontWeight.w600),
            ),
            Text(provisionalHoursLine(provisional), style: placementMuted),
            Text(provisionalBasisLine, style: placementMuted),
          ] else if (!urgent)
            Text(
              outlookLine(forecast),
              style: placementText(size: 13, weight: FontWeight.w600),
            ),
          if (cgpa != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(cgpa, style: placementMuted),
            ),
          if (coverage != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(coverage, style: placementMuted),
            ),
          if (checkLink)
            TextButton(
              style: _compactLink,
              onPressed: () => context.push(AppRoutes.levelCheck),
              child: const Text(checkLevelLabel),
            ),
        ],
      ],
    );
  }
}

/// Remembers that the Placement alert pop-up was shown since the app opened.
class PlacementAlertShown {
  bool value = false;
}

/// One per app run (not disposed), so the pop-up shows once per opening.
final placementAlertShownProvider = Provider<PlacementAlertShown>(
  (_) => PlacementAlertShown(),
);

/// Shows the Placement alert's lines in a pop-up once each time the app is
/// opened, as soon as the student's placement check has loaded. Takes no
/// space; shows nothing when signed out, while loading or on an error, or
/// when the student removed the alert at this outlook.
class PlacementAlertPopup extends ConsumerWidget {
  const PlacementAlertPopup({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userId = ref.watch(signedInUserIdProvider);
    if (userId == null) return const SizedBox.shrink();
    final forecast = ref.watch(placementForecastProvider(userId)).valueOrNull;
    final removed = ref.watch(placementAlertRemovedProvider(userId));
    final shown = ref.watch(placementAlertShownProvider);
    if (forecast == null || !removed.hasValue || shown.value) {
      return const SizedBox.shrink();
    }
    if (removed.value == forecast.alertKey) return const SizedBox.shrink();
    shown.value = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted) return;
      final provisional = forecast.provisional;
      final hours = provisional == null
          ? hoursLine(forecast)
          : provisionalHoursLine(provisional);
      // Closes only with OK: not by a tap outside it, nor by Back.
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => PopScope(
          canPop: false,
          child: AlertDialog(
            key: const Key('placement-alert-popup'),
            scrollable: true,
            backgroundColor: AppTheme.surface,
            title: Text(
              'Placement alert',
              style: placementText(size: 18, weight: FontWeight.w700),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ..._verdictUpFront(forecast),
                Text(
                  gateLine(forecast),
                  key: const Key('placement-alert-popup-season'),
                  style: placementText(),
                ),
                if (hours != null) ...[
                  const SizedBox(height: 4),
                  _ColouredPart(
                    hours,
                    pattern: RegExp(
                      r'(?<=Needed: about )[\d.]+( to [\d.]+)? h\b',
                    ),
                    color: AppTheme.alertRed,
                    style: placementMuted,
                    key: const Key('placement-alert-popup-hours'),
                  ),
                ],
                ..._verdictContext(forecast),
              ],
            ),
            actions: [
              TextButton(
                style: placementLinkStyle,
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('OK'),
              ),
            ],
          ),
        ),
      );
    });
    return const SizedBox.shrink();
  }
}

/// [line] with the first match of [pattern] (the hours needed) in [color].
class _ColouredPart extends StatelessWidget {
  const _ColouredPart(
    this.line, {
    required this.pattern,
    required this.color,
    required this.style,
    super.key,
  });

  final String line;
  final RegExp pattern;
  final Color color;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final match = pattern.firstMatch(line);
    if (match == null) return Text(line, style: style);
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: line.substring(0, match.start)),
          TextSpan(
            text: match.group(0),
            style: TextStyle(color: color),
          ),
          TextSpan(text: line.substring(match.end)),
        ],
      ),
      style: style,
    );
  }
}

/// White at 70%: Details and the next-topic arrow.
final _softWhite = AppTheme.white.withValues(alpha: 0.7);

final _compactLink = TextButton.styleFrom(
  foregroundColor: placementLinkColor,
  padding: const EdgeInsets.symmetric(horizontal: 4),
  minimumSize: const Size(0, 40),
  visualDensity: VisualDensity.compact,
  textStyle: const TextStyle(fontFamily: 'GoogleSans', fontSize: 13),
);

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

/// "New to coding? Start with Programming", under the next topic while no track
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
      // Smaller, and close to Details under it.
      style: _compactLink.copyWith(
        textStyle: const WidgetStatePropertyAll(
          TextStyle(fontFamily: 'GoogleSans', fontSize: 12),
        ),
        minimumSize: const WidgetStatePropertyAll(Size(0, 32)),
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

  /// A plain ">" arrow. What it does ("Start DSA", "Open topic") is its
  /// tooltip and its screen-reader label.
  @override
  Widget build(BuildContext context) {
    return IconButton(
      key: const Key('placement-check-next'),
      tooltip: nextButtonLabel(widget.topic),
      onPressed: _busy ? null : _go,
      color: _softWhite,
      disabledColor: _softWhite.withValues(alpha: 0.3),
      iconSize: 32,
      icon: const Icon(Icons.chevron_right_rounded),
    );
  }
}
