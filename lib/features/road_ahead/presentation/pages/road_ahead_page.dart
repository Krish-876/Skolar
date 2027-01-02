import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/study_setup/domain/entities/upcoming_event.dart';
import 'package:Skolar/features/study_setup/presentation/widgets/gate_sheet.dart';

import '../../domain/road_ahead.dart';
import '../providers/road_ahead_providers.dart';

const _heading = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 13,
  fontWeight: FontWeight.w700,
  letterSpacing: 0.8,
  color: AppTheme.accentPurple,
);
const _title = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 16,
  fontWeight: FontWeight.w600,
  color: AppTheme.onBackground,
);
const _body = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 14,
  color: AppTheme.onBackground,
  height: 1.4,
);
final _muted = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 13,
  color: Colors.white.withValues(alpha: 0.65),
  height: 1.35,
);

String _day(DateTime d) => DateFormat('d MMM yyyy').format(d);

/// Opens a source link in the phone's browser. Tests replace it.
@visibleForTesting
Future<bool> Function(Uri url) openRoadAheadLink = (url) =>
    launchUrl(url, mode: LaunchMode.externalApplication);

/// Read-only: what usually comes next at the student's college, placed by
/// the open semester into Now, Next and Later, with past entries under a
/// collapsed "Earlier".
class RoadAheadPage extends ConsumerWidget {
  const RoadAheadPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(roadAheadProvider);
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        title: const Text(
          'Road ahead',
          style: TextStyle(
            fontFamily: 'GoogleSans',
            color: Colors.white,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
      body: view.when(
        // Reading a bundled asset takes moments; no loader animation.
        loading: () => const SizedBox.shrink(),
        error: (_, _) => const _Message(
          key: Key('road-ahead-error'),
          text: "Couldn't load the road ahead. Try again later.",
        ),
        data: (v) => switch (v.plan) {
          RoadAheadOtherCampus() => const _Message(
            key: Key('road-ahead-other-campus'),
            text: 'Not available for your campus yet.',
          ),
          RoadAheadNoSemester() => _Message(
            key: const Key('road-ahead-no-semester'),
            text:
                'Set up your current semester in Settings to see what '
                'comes next.',
            action: TextButton(
              key: const Key('road-ahead-open-settings'),
              onPressed: () => context.push(AppRoutes.settings),
              child: const Text('Open Settings'),
            ),
          ),
          final RoadAheadPlaced placed => _Placed(
            placed: placed,
            onBreak: v.onBreakBefore != null,
          ),
        },
      ),
    );
  }
}

class _Message extends StatelessWidget {
  final String text;
  final Widget? action;

  const _Message({super.key, required this.text, this.action});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(text, style: _body, textAlign: TextAlign.center),
            ?action,
          ],
        ),
      ),
    );
  }
}

class _Placed extends ConsumerStatefulWidget {
  final RoadAheadPlaced placed;
  final bool onBreak;

  const _Placed({required this.placed, required this.onBreak});

  @override
  ConsumerState<_Placed> createState() => _PlacedState();
}

class _PlacedState extends ConsumerState<_Placed> {
  bool _showEarlier = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.placed;
    final today = ref.watch(roadAheadClockProvider)();
    Iterable<Widget> section(String name, List<RoadEntry> entries) sync* {
      if (entries.isEmpty) return;
      yield Padding(
        padding: const EdgeInsets.fromLTRB(4, AppTheme.lg, 4, AppTheme.sm),
        child: Text(name.toUpperCase(), style: _heading),
      );
      for (final e in entries) {
        yield _EntryCard(entry: e, today: today);
      }
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 48),
      children: [
        Text(
          widget.onBreak
              ? 'On break before ${p.open}. What usually comes next at your '
                    'college, with ${p.open} as now.'
              : 'What usually comes next at your college, for ${p.open}.',
          key: const Key('road-ahead-intro'),
          style: _muted,
        ),
        ...section('Now', p.now),
        ...section('Next', p.next),
        ...section('Later', p.later),
        if (p.earlier.isNotEmpty) ...[
          const SizedBox(height: AppTheme.md),
          // A plain toggle: ExpansionTile animates.
          TextButton.icon(
            key: const Key('road-ahead-earlier'),
            style: TextButton.styleFrom(
              alignment: Alignment.centerLeft,
              foregroundColor: AppTheme.accentPurple,
            ),
            onPressed: () => setState(() => _showEarlier = !_showEarlier),
            icon: Icon(
              _showEarlier
                  ? Icons.expand_less_rounded
                  : Icons.expand_more_rounded,
            ),
            label: Text(
              _showEarlier ? 'Hide earlier' : 'Earlier (${p.earlier.length})',
            ),
          ),
          if (_showEarlier)
            for (final e in p.earlier) _EntryCard(entry: e, today: today),
        ],
      ],
    );
  }
}

class _EntryCard extends StatelessWidget {
  final RoadEntry entry;
  final DateTime today;

  const _EntryCard({required this.entry, required this.today});

  Future<void> _open(BuildContext context, String url) async {
    final uri = Uri.tryParse(url);
    var opened = false;
    if (uri != null && uri.scheme == 'https') {
      opened = await openRoadAheadLink(uri).catchError((Object _) => false);
    }
    if (!opened && context.mounted) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(const SnackBar(content: Text("Couldn't open the link.")));
    }
  }

  @override
  Widget build(BuildContext context) {
    final e = entry;
    return Padding(
      key: Key('road-entry-${e.id}'),
      padding: const EdgeInsets.only(bottom: AppTheme.smd),
      child: Material(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(e.title, style: _title),
              const SizedBox(height: 2),
              Text(e.when, style: _muted),
              const SizedBox(height: AppTheme.sm),
              Text(e.body, style: _body),
              const SizedBox(height: AppTheme.sm),
              Text(
                '${roadStatusLabel(e.status)} · Checked ${_day(e.checkedOn)}',
                style: _muted,
              ),
              if (e.sourceUrl != null || e.canAddDeadline(today))
                Wrap(
                  spacing: AppTheme.sm,
                  children: [
                    if (e.sourceUrl != null)
                      TextButton.icon(
                        key: Key('road-source-${e.id}'),
                        onPressed: () => _open(context, e.sourceUrl!),
                        icon: const Icon(Icons.open_in_new_rounded, size: 18),
                        label: const Text('Source'),
                      ),
                    if (e.canAddDeadline(today))
                      TextButton.icon(
                        key: Key('road-add-deadline-${e.id}'),
                        onPressed: () => showGateSheet(
                          context,
                          // Unsaved (no id): the form opens as "Add a
                          // deadline" with these filled in. Nothing is saved
                          // until the student taps Save.
                          gate: StudentGate(
                            title: e.title,
                            kind: GateKind.other,
                            dueDate: e.closesOn!,
                            sourceUrl: e.sourceUrl,
                          ),
                        ),
                        icon: const Icon(Icons.alarm_add_rounded, size: 18),
                        label: const Text('Add deadline'),
                      ),
                  ],
                )
              else
                const SizedBox(height: AppTheme.sm),
            ],
          ),
        ),
      ),
    );
  }
}
