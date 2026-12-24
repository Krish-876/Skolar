import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/dashboard/data/dtos/week_plan_dto.dart';
import 'package:Skolar/features/dashboard/domain/entities/week_plan.dart';
import 'package:Skolar/features/dashboard/presentation/providers/week_plan_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_quick_actions.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/plan_week_sheet.dart';

import 'week_plan_fixtures.dart';

Map<String, dynamic> osGap({
  String? trackName = 'OS',
  String reason = 'foundations_not_done',
  bool kept = false,
  String level = 'learning',
}) => {
  'track': 'os',
  'track_name': trackName,
  'level': level,
  'held_topics': [
    {
      'id': 'i1',
      'name': 'OS interview questions',
      'reason': reason,
      'has_kept_task': kept,
    },
  ],
  'missing_foundations': [
    {
      'id': 'f1',
      'name': 'Processes',
      'status': 'todo',
      'minutes': 60,
      'in_plan': true,
    },
    {
      'id': 'f2',
      'name': 'Memory',
      'status': 'not_started',
      'minutes': 60,
      'in_plan': false,
    },
    {
      'id': 'f3',
      'name': null,
      'status': 'unavailable',
      'minutes': null,
      'in_plan': false,
    },
  ],
  'foundation_minutes': 120,
  'foundation_minutes_complete': false,
};

WeekPlan heldPlan({
  String status = 'on_track',
  List<Object?> gaps = const [],
  List<Object?> warnings = const [],
  Map<String, List<Map<String, dynamic>>>? days,
}) {
  final json = planJson(status: status, days: days)
    ..['knowledge_gaps'] = gaps
    ..['warnings'] = warnings;
  return weekPlanFromJson(json);
}

const _notCounted = {'code': 'held_topics_not_counted', 'count': 1};

Future<void> _pumpSheet(WidgetTester tester, WeekPlan preview) async {
  final repo = FakeWeekPlanRepository()..onPreview = () => preview;
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(
          body: Center(child: DashboardQuickActions(showDevTools: false)),
        ),
      ),
      for (final path in [
        AppRoutes.studyHours,
        AppRoutes.subjects,
        AppRoutes.novaChat,
      ])
        GoRoute(
          path: path,
          builder: (_, _) => Scaffold(body: Text('screen $path')),
        ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        weekPlanSyncProvider.overrideWithValue(() async => true),
        weekPlanRepositoryProvider.overrideWithValue(repo),
        weekPlanClockProvider.overrideWithValue(
          () => DateTime(2026, 12, 22, 9),
        ),
        weekPlanIdProvider.overrideWithValue(() => 'req-1'),
        weekPlanAfterSaveProvider.overrideWithValue(() async {}),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.tap(find.text('Plan my week'));
  await tester.pumpAndSettle();
}

List<String> _sheetTexts(WidgetTester tester) => tester
    .widgetList<Text>(
      find.descendant(
        of: find.byType(PlanWeekSheet),
        matching: find.byType(Text),
      ),
    )
    .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
    .toList();

void _expectNoRawValues(WidgetTester tester) {
  final all = _sheetTexts(tester).join('\n');
  for (final raw in [
    'not_started',
    'foundations_not_done',
    'level_unknown',
    'level_not_started',
    'prerequisite_held',
    'held_topics_not_counted',
    'unavailable',
    'system_design',
    "'os'",
  ]) {
    expect(all.contains(raw), isFalse, reason: 'raw value $raw shown');
  }
}

void main() {
  group('parsing', () {
    test('reads gaps and the not-counted warning', () {
      final p = heldPlan(gaps: [osGap()], warnings: [_notCounted]);
      expect(p.heldNotCounted, 1);
      expect(p.knowledgeGaps.single.areaName, 'OS');
      expect(p.knowledgeGaps.single.missingFoundations, [
        'Processes',
        'Memory',
      ]);
      expect(
        p.knowledgeGaps.single.heldTopics.single.reason,
        HeldReason.foundationsNotDone,
      );
      expect(p.hasHeldWork, isTrue);
    });

    test('missing or malformed values never break the plan', () {
      for (final bad in <Object?>[
        null,
        'nope',
        42,
        [null, 'x', 1],
        [
          {'held_topics': 'x', 'missing_foundations': 7, 'track_name': 3},
        ],
        [
          {
            'held_topics': [
              {'name': null},
              'x',
              {'name': '  '},
            ],
          },
        ],
      ]) {
        final json = planJson()
          ..['knowledge_gaps'] = bad
          ..['warnings'] = bad;
        final p = weekPlanFromJson(json);
        expect(p.hasTasks, isTrue);
        expect(p.hasHeldWork, isFalse, reason: '$bad');
      }
      final noKeys = planJson()
        ..remove('knowledge_gaps')
        ..remove('warnings');
      expect(weekPlanFromJson(noKeys).knowledgeGaps, isEmpty);
    });

    test('a held topic that keeps its task is counted', () {
      expect(heldPlan(gaps: [osGap(kept: true)]).hasHeldWork, isFalse);
    });
  });

  group('sheet', () {
    testWidgets('no gaps: the sheet is exactly as before', (tester) async {
      await _pumpSheet(tester, plan());
      final before = _sheetTexts(tester);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();

      await _pumpSheet(tester, heldPlan());
      expect(_sheetTexts(tester), before);
      expect(find.text("You're on track. Here's your next 7 days."), findsOne);
      expect(find.text('WAITING FOR NOW'), findsNothing);
    });

    testWidgets('some topics held: says what waits and why', (tester) async {
      await _pumpSheet(
        tester,
        heldPlan(gaps: [osGap()], warnings: [_notCounted]),
      );
      expect(
        find.text("You're on track. Here's your next 7 days."),
        findsNothing,
      );
      expect(
        find.textContaining('Your planned work is on track.'),
        findsOneWidget,
      );
      expect(find.textContaining("aren't counted yet"), findsOneWidget);
      expect(
        find.text(
          '• OS interview questions are waiting until you finish: '
          'Processes, Memory.',
        ),
        findsOneWidget,
      );
      expect(find.text('Waiting: OS interview questions'), findsOneWidget);
      expect(find.text('Tell Nova'), findsNothing);
      _expectNoRawValues(tester);
    });

    testWidgets('unknown level: asks for it and opens Nova chat', (
      tester,
    ) async {
      await _pumpSheet(
        tester,
        heldPlan(
          gaps: [osGap(reason: 'level_unknown', level: 'unknown')],
          warnings: [_notCounted],
        ),
      );
      expect(
        find.textContaining('Nova needs to know how much OS you already know'),
        findsOneWidget,
      );
      _expectNoRawValues(tester);
      await tester.ensureVisible(find.text('Tell Nova'));
      await tester.tap(find.text('Tell Nova'));
      await tester.pumpAndSettle();
      expect(find.text('screen ${AppRoutes.novaChat}'), findsOneWidget);
    });

    testWidgets('never learnt, and an area with no known name', (tester) async {
      await _pumpSheet(
        tester,
        heldPlan(
          gaps: [
            osGap(reason: 'level_not_started', level: 'not_started'),
            osGap(trackName: null),
          ],
          warnings: [
            {'code': 'held_topics_not_counted', 'count': 2},
          ],
        ),
      );
      expect(
        find.text(
          '• OS interview questions are waiting until you learn the OS basics.',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('Some interview questions are waiting'),
        findsOneWidget,
      );
      _expectNoRawValues(tester);
    });

    testWidgets('all topics held: does not ask to add topics', (tester) async {
      await _pumpSheet(
        tester,
        heldPlan(
          status: 'needs_topics',
          gaps: [osGap()],
          warnings: [_notCounted],
          days: {'2026-12-22': <Map<String, dynamic>>[]},
        ),
      );
      final all = _sheetTexts(tester).join('\n');
      expect(all.contains('Add topics'), isFalse);
      expect(all.toLowerCase().contains('add topics'), isFalse);
      expect(find.textContaining('interview topics are waiting'), findsOne);
      expect(find.textContaining('until you finish: Processes'), findsOne);
      _expectNoRawValues(tester);
    });
  });
}
