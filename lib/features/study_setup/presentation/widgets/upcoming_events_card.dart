import 'package:Skolar/features/road_ahead/presentation/widgets/road_ahead_home_card.dart';
import 'package:Skolar/core/widgets/app_loader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/routing/app_shell.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/glass_background.dart';
import 'package:Skolar/features/deadline_reminders/deadline_reminders.dart';

import '../../domain/entities/study_setup.dart';
import '../../domain/entities/upcoming_event.dart';
import '../providers/study_setup_provider.dart';
import 'exam_dates.dart';
import 'gate_sheet.dart';

const _shownOnCard = 3;

/// The half-width dashboard tile only has room for two; tapping it opens
/// the full card with the rest.
const _shownOnTile = 2;

TextStyle _style(double size, Color color, [FontWeight? weight]) => TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: size,
  color: color,
  fontWeight: weight,
);

/// How long is left for [event], in the row's [size]: "Missed" for a gate
/// past its date, never a negative count. Urgent and missed are emphasised.
Text _countdown(UpcomingEvent event, DateTime today, double size) {
  if (isMissed(event, today)) {
    return Text(
      'Missed',
      style: _style(size, AppTheme.wishlist, FontWeight.bold),
    );
  }
  final days = daysUntil(event.date, today);
  final urgent = isUrgent(event, today);
  return Text(
    switch (days) {
      0 => 'Today',
      1 => 'Tomorrow',
      _ => 'in $days days',
    },
    style: _style(
      size,
      urgent ? AppTheme.accent : AppTheme.onBackground2,
      urgent ? FontWeight.bold : FontWeight.w500,
    ),
  );
}

/// The permanent dashboard card for what is coming up.
class UpcomingEventsCard extends ConsumerWidget {
  const UpcomingEventsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(upcomingEventsProvider);
    final today = ref.watch(todayProvider);
    // Guards against yesterday's list while the new day is still loading.
    final savedAt = async.valueOrNull?.savedAt;
    final loaded = async.valueOrNull?.data.events;
    final events = loaded == null ? null : cardOrder(loaded, today);

    // Loading and errors come first: neither may look like "no dates set".
    if (async.isLoading && (events == null || events.isEmpty)) {
      return const _CardShell(
        child: Padding(
          padding: EdgeInsets.all(18),
          child: Center(child: AppLoader(size: 22)),
        ),
      );
    }
    if ((async.hasError && !async.isLoading) || events == null) {
      return _CardShell(
        child: ListTile(
          title: Text(
            'Could not load your exams and deadlines.',
            style: _style(13, AppTheme.onBackground),
          ),
          trailing: TextButton(
            onPressed: () => ref.invalidate(upcomingEventsProvider),
            child: const Text('Retry'),
          ),
        ),
      );
    }
    // Saved data can be out of date, so never invite the student to add
    // dates on the strength of it.
    if (events.isEmpty && savedAt != null) {
      return _CardShell(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
              child: Text(
                'No upcoming exams or deadlines saved.',
                style: _style(13, AppTheme.onBackground),
              ),
            ),
            _OfflineNote(savedAt: savedAt, today: today),
          ],
        ),
      );
    }
    if (events.isEmpty) {
      // A non-empty list filtered to nothing means they have all just passed.
      final data = async.requireValue.data;
      final hasPast = data.hasPast || data.events.isNotEmpty;
      return _CardShell(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(
                Icons.event_outlined,
                color: AppTheme.accentPurple,
              ),
              title: Text(
                hasPast ? 'Add your next exam date' : 'Set exam dates',
                style: _style(15, AppTheme.onBackground, FontWeight.w600),
              ),
              subtitle: Text(
                'See how many days you have left to prepare, or add a '
                'registration or form deadline.',
                style: _style(12, AppTheme.onBackground2),
              ),
              trailing: const _AddGateButton(),
              onTap: () => context.push(AppRoutes.subjects),
            ),
            const RemindersSwitch(),
          ],
        ),
      );
    }

    return _CardShell(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 6, 6, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Upcoming events',
                    style: _style(15, AppTheme.onBackground, FontWeight.w600),
                  ),
                ),
                IconButton(
                  tooltip: 'Add exam date',
                  icon: const Icon(
                    Icons.add_rounded,
                    color: AppTheme.progressRing,
                  ),
                  onPressed: () => context.push(AppRoutes.subjects),
                ),
                const _AddGateButton(),
              ],
            ),
          ),
          const RemindersSwitch(),
          if (savedAt != null) _OfflineNote(savedAt: savedAt, today: today),
          for (final (i, event) in events.take(_shownOnCard).indexed) ...[
            if (i > 0) _ruledLine,
            _EventRow(event: event, today: today),
          ],
          if (events.length > _shownOnCard)
            TextButton(
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                useSafeArea: true,
                backgroundColor: AppTheme.surface,
                builder: (_) => const _AllEventsSheet(),
              ),
              child: const Text('View all'),
            ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }
}

/// The faint rule between events, like the lines of a notebook.
final _ruledLine = Divider(
  height: 1,
  thickness: 1,
  color: AppTheme.white.withValues(alpha: 0.12),
);

/// One event on [UpcomingEventsTile]: its name beside its countdown.
class _TileEventRow extends StatelessWidget {
  final UpcomingEvent event;
  final DateTime today;

  const _TileEventRow({required this.event, required this.today});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        children: [
          Expanded(
            child: Text(
              event.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _style(12, AppTheme.onBackground, FontWeight.w600),
            ),
          ),
          const SizedBox(width: 6),
          _countdown(event, today, 11),
        ],
      ),
    );
  }
}

/// Half-width summary of [UpcomingEventsCard] showing the next two events,
/// shaped like the closed progress card it sits beside. Tapping it opens the full card.
class UpcomingEventsTile extends ConsumerWidget {
  const UpcomingEventsTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(upcomingEventsProvider);
    final today = ref.watch(todayProvider);
    final loaded = async.valueOrNull?.data.events;
    final events = loaded == null ? null : cardOrder(loaded, today);
    final next = events == null || events.isEmpty ? null : events.first;

    void openCard() => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppTheme.surface,
      // The dock is drawn over the sheet, so keep the card clear of it.
      builder: (sheetContext) => SingleChildScrollView(
        padding: EdgeInsets.only(
          top: 8,
          bottom: kDockInset + MediaQuery.viewPaddingOf(sheetContext).bottom,
        ),
        // The road ahead sits at the bottom, below the events.
        child: const Column(
          mainAxisSize: MainAxisSize.min,
          children: [UpcomingEventsCard(), RoadAheadHomeCard()],
        ),
      ),
    );

    // Same order as the full card: loading and errors must not look like
    // "no dates set".
    final String headline;
    String? detail;
    VoidCallback? onTap = openCard;
    if (async.isLoading && next == null) {
      headline = 'Loading…';
      onTap = null;
    } else if ((async.hasError && !async.isLoading) || events == null) {
      headline = 'Could not load';
      detail = 'Tap to retry';
      onTap = () => ref.invalidate(upcomingEventsProvider);
    } else if (next == null) {
      headline = async.valueOrNull?.savedAt != null
          ? 'Nothing saved'
          : 'Set exam dates';
    } else {
      headline = next.title;
    }

    return GlassCard(
      borderRadius: 20,
      enableBlur: false,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.0,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.center,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // Shrinks rather than cuts off on a narrow screen.
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      'Upcoming events',
                      style: _style(17, AppTheme.onBackground, FontWeight.w700),
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (next != null)
                    for (final (i, event)
                        in events!.take(_shownOnTile).indexed) ...[
                      if (i > 0) _ruledLine,
                      _TileEventRow(event: event, today: today),
                    ]
                  else ...[
                    const SizedBox(height: 4),
                    Text(
                      headline,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: _style(12, AppTheme.onBackground, FontWeight.w600),
                    ),
                    if (detail != null)
                      Text(detail, style: _style(11, AppTheme.onBackground2)),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OfflineNote extends ConsumerWidget {
  final DateTime savedAt;
  final DateTime today;

  const _OfflineNote({required this.savedAt, required this.today});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final time = DateFormat(
      daysUntil(savedAt, today) == 0 ? 'h:mm a' : 'd MMM, h:mm a',
    ).format(savedAt);
    return Padding(
      padding: const EdgeInsets.only(left: 18, right: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              "Couldn't refresh, last updated $time",
              style: _style(12, AppTheme.onBackground2),
            ),
          ),
          TextButton(
            onPressed: () => ref.invalidate(upcomingEventsProvider),
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}

/// Turns deadline reminders, the weekly check-in and placement warnings on or
/// off on this device.
class RemindersSwitch extends ConsumerWidget {
  const RemindersSwitch({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(remindersEnabledProvider);
    final on = enabled.valueOrNull ?? true;
    final access = ref.watch(notificationAccessProvider).valueOrNull;
    final row = MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 10, 0),
        child: Row(
          children: [
            Icon(
              on
                  ? Icons.notifications_active_outlined
                  : Icons.notifications_off_outlined,
              size: 18,
              color: AppTheme.onBackground2,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Reminders',
                    style: _style(13, AppTheme.onBackground2, FontWeight.w500),
                  ),
                  Text(
                    'Deadlines, weekly check-in and placement warnings',
                    style: _style(12, AppTheme.onBackground2),
                  ),
                ],
              ),
            ),
            Switch(
              value: on,
              activeThumbColor: AppTheme.accentPurple,
              onChanged: enabled.hasValue
                  ? (value) =>
                        ref.read(remindersEnabledProvider.notifier).set(value)
                  : null,
            ),
          ],
        ),
      ),
    );
    if (!on || !enabled.hasValue) return row;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        row,
        if (access == NotificationAccess.off ||
            access == NotificationAccess.blocked)
          _NotificationsOffNote(blocked: access == NotificationAccess.blocked),
      ],
    );
  }
}

/// Under the switch when reminders are on but the phone hides them.
class _NotificationsOffNote extends ConsumerWidget {
  /// The system prompt may not show again: point to the phone's settings.
  final bool blocked;

  const _NotificationsOffNote({required this.blocked});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(44, 0, 10, 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Notifications are off for Skolar',
                  style: _style(12, AppTheme.star, FontWeight.w600),
                ),
                if (blocked)
                  Text(
                    'Turn them on in your phone settings.',
                    style: _style(12, AppTheme.onBackground2),
                  ),
              ],
            ),
          ),
          if (!blocked)
            TextButton(
              onPressed: () =>
                  ref.read(notificationAccessProvider.notifier).request(),
              child: const Text('Allow'),
            ),
        ],
      ),
    );
  }
}

class _AddGateButton extends StatelessWidget {
  const _AddGateButton();

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Add deadline',
    icon: const Icon(Icons.flag_outlined, color: AppTheme.accentPurple),
    onPressed: () => showGateSheet(context),
  );
}

/// Same background as the All-Round Development card.
class _CardShell extends StatelessWidget {
  final Widget child;
  const _CardShell({required this.child});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      // The page behind is plain black, so a blur would cost frames and
      // change nothing.
      child: GlassCard(
        borderRadius: 24,
        enableBlur: false,
        // Lets tap ripples paint above the card's tint.
        child: Material(type: MaterialType.transparency, child: child),
      ),
    );
  }
}

class _EventRow extends StatelessWidget {
  final UpcomingEvent event;
  final DateTime today;

  const _EventRow({required this.event, required this.today});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => switch (event.type) {
        UpcomingEventType.exam => showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          backgroundColor: AppTheme.surface,
          builder: (_) => ExamDatesSheet(
            userSubjectId: event.sourceId,
            subjectName: event.title,
          ),
        ),
        UpcomingEventType.gate => showGateSheet(context, gate: event.gate),
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    event.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _style(14, AppTheme.onBackground, FontWeight.w600),
                  ),
                  Text(
                    '${event.subtitle} · ${DateFormat('EEE, d MMM').format(event.date)}',
                    style: _style(12, AppTheme.onBackground2),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            _countdown(event, today, 13),
          ],
        ),
      ),
    );
  }
}

class _AllEventsSheet extends ConsumerWidget {
  const _AllEventsSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(upcomingEventsProvider);
    final today = ref.watch(todayProvider);
    final events = cardOrder(
      async.valueOrNull?.data.events ?? const <UpcomingEvent>[],
      today,
    );
    final savedAt = async.valueOrNull?.savedAt;

    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(vertical: 16),
      children: [
        if (savedAt != null) _OfflineNote(savedAt: savedAt, today: today),
        for (final event in events) ...[
          _EventRow(event: event, today: today),
          _ruledLine,
        ],
      ],
    );
  }
}
