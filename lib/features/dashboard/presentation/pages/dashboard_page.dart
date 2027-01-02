import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/cg_pull_card.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_focus_tile.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_header.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_quick_actions.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/expandable_progress_card.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/finished_topic_listener.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/problem_answer_widgets.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/weekly_analysis_card.dart';
import 'package:Skolar/features/holiday/presentation/providers/holiday_providers.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart';
import 'package:Skolar/features/placement/presentation/widgets/placement_check_card.dart';
import 'package:Skolar/features/placement_warnings/placement_warnings.dart';
import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';
import 'package:Skolar/features/semesters/presentation/widgets/semester_status_card.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';
import 'package:Skolar/features/study_setup/presentation/widgets/setup_prompt_card.dart';
import 'package:Skolar/features/study_setup/presentation/widgets/upcoming_events_card.dart';

class DashboardPage extends ConsumerStatefulWidget {
  const DashboardPage({super.key});

  @override
  ConsumerState<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends ConsumerState<DashboardPage> {
  final _cardAnchorKey = GlobalKey();
  final _cardKey = GlobalKey<ExpandableProgressCardState>();
  final _expansionProgress = ValueNotifier<double>(0);
  final _scrollController = ScrollController();

  // 20px padding above and below the 76px ring.
  static const double _collapsedCardHeight = 116;

  @override
  void initState() {
    super.initState();
    // A replan after a holiday change that did not get through is tried again.
    if (kDebugMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(holidayReplanRetryProvider)();
      });
    }
  }

  @override
  void dispose() {
    _expansionProgress.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  // Reloads every dashboard data source, then bumps
  // `dashboardRefreshSignalProvider` so the week strip pages itself back to
  // the current week — regardless of which week/month the user had swiped
  // to — instead of a reload leaving it stranded wherever it was.
  Future<void> _onRefresh() async {
    ref.invalidate(progressStatsProvider);
    ref.invalidate(hoursPromptProvider);
    ref.invalidate(studyMinutesProvider);
    ref.invalidate(upcomingEventsProvider);
    ref.invalidate(semestersProvider);
    ref.invalidate(semesterStatusProvider);
    ref.invalidate(openSemesterExamsAheadProvider);
    ref.invalidate(placementForecastProvider);
    ref.invalidate(currentHolidayProvider);
    if (kDebugMode) ref.read(holidayReplanRetryProvider)();
    await Future.wait([
      ref.read(dashboardPlanProvider.notifier).refresh(),
      ref.read(progressStatsProvider.future),
    ]);
    // The widget (and this State's `ref`) can be disposed while the above
    // await is pending — e.g. the user navigates away mid-refresh — so `ref`
    // is no longer safe to touch once we come back from it without checking
    // first.
    if (!mounted) return;
    ref.read(dashboardRefreshSignalProvider.notifier).state++;
  }

  @override
  Widget build(BuildContext context) {
    return PlacementWarningsListener(
      child: FinishedTopicListener(
        child: ProblemQuestionListener(child: _buildPage(context)),
      ),
    );
  }

  Widget _buildPage(BuildContext context) {
    return Stack(
      children: [
        const ColoredBox(color: AppTheme.pureBlack),
        Scaffold(
          backgroundColor: AppTheme.transparent,
          body: SafeArea(
            child: ValueListenableBuilder<double>(
              valueListenable: _expansionProgress,
              builder: (context, progress, child) {
                final opacity = (1 - progress * 1.6).clamp(0.0, 1.0);
                return IgnorePointer(
                  ignoring: progress > 0.05,
                  // Fully faded behind the open card: its animations pause.
                  child: TickerMode(
                    enabled: opacity > 0,
                    // Only ever 0 or 1, neither of which needs an offscreen
                    // layer. The fade between them is a black cover on top
                    // of the page instead: over this plain black background
                    // that gives exactly the same pixels as fading the page,
                    // without drawing the whole page offscreen every frame.
                    child: Opacity(
                      opacity: opacity > 0 ? 1 : 0,
                      child: Transform.translate(
                        offset: Offset(0, -kPageShiftWhileExpanding * progress),
                        child: Stack(
                          fit: StackFit.passthrough,
                          children: [
                            child!,
                            if (opacity > 0 && opacity < 1)
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: ColoredBox(
                                    color: AppTheme.pureBlack.withValues(
                                      alpha: 1 - opacity,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
              child: _buildScaffoldContent(context),
            ),
          ),
        ),
        ExpandableProgressCard(
          key: _cardKey,
          anchorKey: _cardAnchorKey,
          expansionProgress: _expansionProgress,
        ),
      ],
    );
  }

  Widget _buildScaffoldContent(BuildContext context) {
    // DashboardHeader (which contains the week/month StreakStrip toggle) used
    // to be a fixed, non-scrolling sibling above an `Expanded(CustomScrollView)`
    // — so when the month grid made the header taller, it squeezed the
    // Expanded's available height rather than just extending the scroll
    // content, and on a small enough screen that overflowed the outer Column
    // outright ("RenderFlex overflowed..."). It's now the CustomScrollView's
    // own first sliver: the anchor below it is guaranteed to sit immediately
    // below it by ordinary layout flow regardless of how tall the header
    // gets, and a taller header just extends scrollable content instead of
    // budging against a fixed remaining-space budget.
    return RefreshIndicator(
      onRefresh: _onRefresh,
      color: AppTheme.accent,
      backgroundColor: AppTheme.surface,
      child: CustomScrollView(
        controller: _scrollController,
        // `AlwaysScrollableScrollPhysics` (not plain `BouncingScrollPhysics`)
        // so the pull-to-refresh gesture still triggers even on a screen
        // tall enough that this content doesn't overflow it — otherwise
        // there'd be no overscroll for `RefreshIndicator` to detect.
        physics: const AlwaysScrollableScrollPhysics(
          parent: BouncingScrollPhysics(),
        ),
        // Each card gets its own layer. Unlike a ListView's items, a
        // SliverToBoxAdapter's child has none, so without this every visible
        // card was drawn again on every frame of a scroll. With it, scrolling
        // only moves layers that are already drawn.
        slivers: [
          for (final card in <Widget>[
            const DashboardHeader(),
            // The closed progress card is the anchor the expanding card opens
            // from and closes onto; it is measured where it is each time, so
            // it can sit anywhere in this list.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: SizedBox(
                height: _collapsedCardHeight,
                child: Row(
                  children: [
                    Expanded(
                      child: ClosedProgressCard(
                        key: _cardAnchorKey,
                        expansionProgress: _expansionProgress,
                        onDragStart: () => _cardKey.currentState?.startDrag(),
                        onDragUpdate: (d) =>
                            _cardKey.currentState?.dragUpdate(d),
                        onDragEnd: (d) => _cardKey.currentState?.dragEnd(d),
                        onTap: () => _cardKey.currentState?.open(),
                      ),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(child: UpcomingEventsTile()),
                  ],
                ),
              ),
            ),
            const SetupPromptCard(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: const CgPullCard(),
            ),
            // Loads on its own: the rest of Home never waits on it.
            const PlacementCheckCard(),
            // The Placement alert in a pop-up, once each time the app opens.
            const PlacementAlertPopup(),
            // Today's focus time against today's target.
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: DashboardFocusTile(),
            ),
            Padding(
              // Top padding (was 0) matches the same breathing-room bump
              // just given to the anchor above it — the collapsed card now
              // sits with more space below it too, so this card doesn't
              // crowd right up against it.
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: const WeeklyAnalysisCard(),
            ),
            const SemesterStatusCard(),
            const Padding(
              padding: EdgeInsets.only(top: 8, bottom: 8),
              child: DashboardQuickActions(),
            ),
          ])
            SliverToBoxAdapter(child: RepaintBoundary(child: card)),
          const SliverToBoxAdapter(child: SizedBox(height: 96)),
        ],
      ),
    );
  }
}
