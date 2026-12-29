import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/features/placement/domain/placement_forecast.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/features/dashboard/data/datasources/dashboard_supabase_datasource.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/week_plan_provider.dart';
import 'package:Skolar/features/focus_session/controllers/local_task_timer.dart';
import 'package:Skolar/features/focus_session/data/models/pending_completion.dart';
import 'package:Skolar/features/focus_session/services/task_timer_store.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _store = TaskTimerStore();

PendingCompletion _pending({String clientId = 'uuid-1'}) => PendingCompletion(
  taskId: 'task-1',
  clientId: clientId,
  startedAt: DateTime.utc(2026, 12, 21, 9),
  durationSeconds: 1500,
  completedOn: '2026-12-21',
);

/// A fake PostgREST that can be offline, failing, or healthy.
class _Server {
  bool offline = false;
  String? rpcErrorCode;
  String rpcErrorMessage = 'x';
  final rpcBodies = <Map<String, dynamic>>[];
  final rpcNames = <String>[];
  List<Map<String, dynamic>> planRows = [];

  /// Answer to the query for tasks this device has saved blocks for
  /// (`id=in.(...)`).
  List<Map<String, dynamic>> savedTaskRows = [];
  final tableQueries = <Uri>[];

  Future<http.Response> handle(http.Request r) async {
    final isRpc = r.url.path.contains('/rpc/');
    if (isRpc && offline) throw http.ClientException('offline');
    http.Response resp;
    if (isRpc) {
      rpcBodies.add(jsonDecode(r.body) as Map<String, dynamic>);
      rpcNames.add(r.url.pathSegments.last);
      resp = rpcErrorCode != null
          ? http.Response(
              jsonEncode({
                'code': rpcErrorCode,
                'message': rpcErrorMessage,
                'details': null,
              }),
              400,
              headers: {'content-type': 'application/json'},
            )
          : http.Response(
              jsonEncode({'success': true}),
              200,
              headers: {'content-type': 'application/json'},
            );
    } else {
      tableQueries.add(r.url);
      final byIds = r.url.queryParameters['id']?.startsWith('in.') ?? false;
      resp = http.Response(
        jsonEncode(byIds ? savedTaskRows : planRows),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    return http.Response(
      resp.body,
      resp.statusCode,
      request: r,
      headers: resp.headers,
    );
  }
}

const _forecast = PlacementForecast(
  outlook: ForecastOutlook.unknown,
  gate: null,
  weeksToGate: null,
  topicsLeft: 1,
  placementHoursPerWeek: null,
  hoursPerWeekNeeded: null,
);

const _stats = ProgressStats(
  tasksCompletedThisWeek: 0,
  tasksPlannedThisWeek: 1,
  focusSecondsThisSemester: 0,
  focusSecondsThisWeek: 0,
  focusSecondsToday: 0,
  dailyCompletions: [],
  currentStreak: 0,
);

({
  ProviderContainer container,
  int Function() statsBuilds,
  int Function() forecastBuilds,
})
_setup(_Server s) {
  var builds = 0;
  var forecasts = 0;
  final client = SupabaseClient(
    'http://localhost',
    'anon-key',
    httpClient: MockClient(s.handle),
  );
  final container = ProviderContainer(
    overrides: [
      dashboardDataSourceProvider.overrideWithValue(
        DashboardSupabaseDataSource(
          client,
          locallyHeldTaskIds: () => locallyHeldTaskIds(_store),
          forgetSavedBlocks: _store.removeProgress,
        ),
      ),
      progressStatsProvider.overrideWith((ref) async {
        builds++;
        return _stats;
      }),
      placementForecastProvider.overrideWith((ref, userId) async {
        forecasts++;
        return _forecast;
      }),
    ],
  );
  addTearDown(container.dispose);
  // Home shows the Placement check: keep it alive as the card would.
  container.listen(placementForecastProvider('user-1'), (_, _) {});
  return (
    container: container,
    statsBuilds: () => builds,
    forecastBuilds: () => forecasts,
  );
}

Map<String, dynamic> _row(
  String status, {
  String id = 'task-1',
  String? plannedFor,
}) => {
  'id': id,
  'title': 'Revise DSA',
  'topic': 'Algorithms',
  'timer_seconds': 1500,
  'status': status,
  'user_subject_id': null,
  'planned_for': ?plannedFor,
};

/// A completion made of two blocks, as the timer queues it.
PendingCompletion _blockPending() => PendingCompletion(
  taskId: 'task-1',
  clientId: 'uuid-b',
  startedAt: DateTime.utc(2026, 12, 28, 9),
  durationSeconds: 2700,
  completedOn: '2026-12-29',
  segments: [
    TaskSegment(startedAt: DateTime.utc(2026, 12, 28, 9), seconds: 1500),
    TaskSegment(startedAt: DateTime.utc(2026, 12, 29, 10), seconds: 1200),
  ],
);

TaskProgress _progress(String taskId) => TaskProgress(
  taskId: taskId,
  clientId: 'uuid-$taskId',
  segments: [
    TaskSegment(startedAt: DateTime.utc(2026, 12, 27, 9), seconds: 1500),
  ],
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LocalTaskTimer.debugResetRecovery();
  });

  group('finished timers sync with the same UUID', () {
    test('offline: stays queued and labelled, then syncs unchanged', () async {
      final s = _Server()..offline = true;
      final t = _setup(s);
      await _store.addPending(_pending());
      await t.container.read(progressStatsProvider.future);
      final n = t.container.read(dashboardPlanProvider.notifier);

      final first = await n.syncPending();
      expect(first.synced, isEmpty);
      await t.container.read(placementForecastProvider('user-1').future);
      expect(t.forecastBuilds(), 1, reason: 'nothing synced: no reload');
      expect(first.remaining.single.clientId, 'uuid-1');
      expect(t.container.read(pendingCompletionTaskIdsProvider), {'task-1'});
      expect(await _store.loadPending(), hasLength(1));

      s
        ..offline = false
        ..planRows = [_row('done')];
      final second = await n.syncPending();
      expect(second.synced.single.clientId, 'uuid-1');
      expect(t.container.read(pendingCompletionTaskIdsProvider), isEmpty);
      expect(await _store.loadPending(), isEmpty);
      expect(
        t.container.read(dashboardPlanProvider).value!.tasks.single.completed,
        isTrue,
      );
      await t.container.read(progressStatsProvider.future);
      expect(t.statsBuilds(), 2, reason: 'weekly counts must be re-fetched');
      await t.container.read(placementForecastProvider('user-1').future);
      expect(
        t.forecastBuilds(),
        2,
        reason: 'a saved timer is focused time the Placement check counts',
      );

      // The one request that reached the server carried the original UUID,
      // start time and duration.
      expect(s.rpcBodies.single['p_client_id'], 'uuid-1');
      expect(s.rpcBodies.single['p_duration_seconds'], 1500);
      expect(
        DateTime.parse(s.rpcBodies.single['p_started_at'] as String),
        DateTime.utc(2026, 12, 21, 9),
      );
    });

    test('a server error keeps it queued for retry', () async {
      final s = _Server()..rpcErrorCode = 'XX000';
      final t = _setup(s);
      await _store.addPending(_pending());
      final report = await t.container
          .read(dashboardPlanProvider.notifier)
          .syncPending();
      expect(report.remaining, hasLength(1));
      expect(report.rejected, isEmpty);
      expect(await _store.loadPending(), hasLength(1));
    });

    test('a final refusal (TK005) leaves the queue and is surfaced', () async {
      final s = _Server()..rpcErrorCode = 'TK005';
      final t = _setup(s);
      await _store.addPending(_pending());
      final report = await t.container
          .read(dashboardPlanProvider.notifier)
          .syncPending();
      expect(report.rejected.single.message, contains('could not be verified'));
      expect(await _store.loadPending(), isEmpty);
      expect(t.container.read(pendingCompletionTaskIdsProvider), isEmpty);
      expect(
        t.container.read(taskActionErrorProvider),
        contains('could not be verified'),
      );
    });

    test('surfaceRejections: false leaves reporting to the caller', () async {
      final s = _Server()..rpcErrorCode = 'TK005';
      final t = _setup(s);
      await _store.addPending(_pending());
      await t.container
          .read(dashboardPlanProvider.notifier)
          .syncPending(surfaceRejections: false);
      expect(t.container.read(taskActionErrorProvider), isNull);
    });
  });

  group('after an app restart', () {
    test('queued completions are sent when the plan loads', () async {
      final s = _Server()..planRows = [_row('done')];
      await _store.addPending(_pending());
      final t = _setup(s);
      await t.container.read(dashboardPlanProvider.future);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(s.rpcBodies.single['p_client_id'], 'uuid-1');
      expect(await _store.loadPending(), isEmpty);
    });

    test('a block left running is discarded; saved blocks are kept', () async {
      await _store.saveProgress(_progress('task-1'));
      await _store.saveActive(
        ActiveTaskTimer(
          taskId: 'task-1',
          clientId: 'uuid-task-1',
          startedAt: DateTime.utc(2026, 12, 28, 9),
          plannedSeconds: 1200,
        ),
      );
      final s = _Server()..planRows = [_row('pending')];
      final t = _setup(s);
      await t.container.read(dashboardPlanProvider.future);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(await _store.loadActive(), isNull);
      expect((await _store.loadProgress('task-1'))!.savedSeconds, 1500);
      expect(s.rpcBodies, isEmpty);
      expect(
        t.container.read(taskActionErrorProvider),
        allOf(contains('current block was discarded'), contains('25 min')),
      );
      expect(
        t.container.read(savedTaskBlocksProvider)['task-1']!.savedSeconds,
        1500,
        reason: 'the task list shows 25 of 25+ min',
      );
    });

    test('a timer left running is reset, never resumed', () async {
      await _store.saveActive(
        ActiveTaskTimer(
          taskId: 'task-1',
          clientId: 'uuid-9',
          startedAt: DateTime.utc(2026, 12, 21, 9),
          plannedSeconds: 1500,
        ),
      );
      final s = _Server();
      final t = _setup(s);
      await t.container.read(dashboardPlanProvider.future);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(await _store.loadActive(), isNull);
      expect(s.rpcBodies, isEmpty, reason: 'an interrupted timer is not sent');
      expect(
        t.container.read(taskActionErrorProvider),
        contains('current block was discarded'),
      );
    });
  });

  group('blocks through the offline queue', () {
    test(
      'offline: the block completion waits, then goes out with p_segments',
      () async {
        final s = _Server()..offline = true;
        final t = _setup(s);
        await _store.addPending(_blockPending());
        final n = t.container.read(dashboardPlanProvider.notifier);

        expect((await n.syncPending()).remaining.single.clientId, 'uuid-b');
        expect(t.container.read(pendingCompletionTaskIdsProvider), {'task-1'});

        s
          ..offline = false
          ..planRows = [_row('done')];
        expect((await n.syncPending()).synced.single.clientId, 'uuid-b');
        expect(await _store.loadPending(), isEmpty);

        final body = s.rpcBodies.single;
        expect(body['p_client_id'], 'uuid-b');
        expect(body['p_duration_seconds'], 2700);
        expect(
          DateTime.parse(body['p_started_at'] as String),
          DateTime.utc(2026, 12, 28, 9),
        );
        expect(body['p_completed_on'], '2026-12-29');
        final segments = (body['p_segments'] as List).cast<Map>();
        expect(segments.map((e) => e['seconds']), [1500, 1200]);
        expect(segments.map((e) => DateTime.parse(e['started_at'] as String)), [
          DateTime.utc(2026, 12, 28, 9),
          DateTime.utc(2026, 12, 29, 10),
        ]);
      },
    );

    test(
      'a completion queued before blocks existed is sent the old way',
      () async {
        final s = _Server()..planRows = [_row('done')];
        final t = _setup(s);
        await _store.addPending(_pending());
        await t.container.read(dashboardPlanProvider.notifier).syncPending();
        expect(s.rpcBodies.single.containsKey('p_segments'), isFalse);
        expect(s.rpcBodies.single['p_client_id'], 'uuid-1');
      },
    );

    test('a first block over 90 days old gets its own message', () async {
      final s = _Server()
        ..rpcErrorCode = 'TK005'
        ..rpcErrorMessage =
            'First block 2026-09-01 09:00:00+00 is more than 90 days old';
      final t = _setup(s);
      await _store.addPending(_blockPending());
      final report = await t.container
          .read(dashboardPlanProvider.notifier)
          .syncPending();
      expect(report.rejected.single.message, contains('more than 90 days old'));
      expect(report.rejected.single.message, contains('first block'));
    });
  });

  group('tasks with saved blocks', () {
    test(
      'an earlier pending or missed task with saved blocks is listed',
      () async {
        await _store.saveProgress(_progress('task-old'));
        await _store.saveProgress(_progress('task-missed'));
        final s = _Server()
          ..planRows = [_row('pending')]
          ..savedTaskRows = [
            _row('pending', id: 'task-old', plannedFor: '2026-12-20'),
            _row('missed', id: 'task-missed', plannedFor: '2026-12-01'),
          ];
        final t = _setup(s);
        final plan = await t.container.read(dashboardPlanProvider.future);

        expect(plan.tasks.map((t) => t.id), [
          'task-1',
          'task-old',
          'task-missed',
        ]);
        expect(plan.tasks.first.carriedOver, isFalse);
        expect(plan.tasks.skip(1).every((t) => t.carriedOver), isTrue);
        expect(plan.remainingTasks, hasLength(3));
        final byIds = s.tableQueries.where(
          (u) => u.queryParameters['id']?.startsWith('in.') ?? false,
        );
        expect(byIds.single.queryParameters['id'], contains('task-old'));
      },
    );

    test(
      'saved blocks of done or dropped tasks are forgotten, missed kept',
      () async {
        await _store.saveProgress(_progress('task-done'));
        await _store.saveProgress(_progress('task-dropped'));
        await _store.saveProgress(_progress('task-missed'));
        final s = _Server()
          ..savedTaskRows = [
            _row('done', id: 'task-done', plannedFor: '2026-12-20'),
            _row('dropped', id: 'task-dropped', plannedFor: '2026-12-20'),
            _row('missed', id: 'task-missed', plannedFor: '2026-12-01'),
          ];
        final t = _setup(s);
        final plan = await t.container.read(dashboardPlanProvider.future);

        expect(plan.tasks.map((t) => t.id), ['task-missed']);
        expect((await _store.loadAllProgress()).keys, ['task-missed']);
      },
    );

    test(
      'an earlier task whose completion is still queued stays listed',
      () async {
        // The last block queued the completion and removed the saved blocks;
        // the server is unreachable, so the task is still pending there.
        await _store.addPending(
          PendingCompletion(
            taskId: 'task-old',
            clientId: 'uuid-old',
            startedAt: DateTime.utc(2026, 12, 20, 9),
            durationSeconds: 1500,
            completedOn: '2026-12-29',
          ),
        );
        final s = _Server()
          ..offline = true
          ..planRows = [_row('pending')]
          ..savedTaskRows = [
            _row('pending', id: 'task-old', plannedFor: '2026-12-20'),
          ];
        final t = _setup(s);
        final plan = await t.container.read(dashboardPlanProvider.future);

        expect(plan.tasks.map((t) => t.id), ['task-1', 'task-old']);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(
          t.container.read(pendingCompletionTaskIdsProvider),
          contains('task-old'),
          reason: 'shown as "Saved, will sync"',
        );
      },
    );

    test('saved minutes still update after a pull-to-refresh', () async {
      final s = _Server()..planRows = [_row('pending')];
      final t = _setup(s);
      final notifier = t.container.read(dashboardPlanProvider.notifier);
      await t.container.read(dashboardPlanProvider.future);
      await notifier.refresh();

      await _store.saveProgress(_progress('task-1'));
      await notifier.reloadSavedBlocks();
      expect(
        t.container.read(savedTaskBlocksProvider)['task-1']?.savedSeconds,
        1500,
      );
    });

    test('no saved blocks: no extra query', () async {
      final s = _Server()..planRows = [_row('pending')];
      final t = _setup(s);
      await t.container.read(dashboardPlanProvider.future);
      expect(
        s.tableQueries.where(
          (u) => u.queryParameters['id']?.startsWith('in.') ?? false,
        ),
        isEmpty,
      );
    });
  });

  group('before planning the week', () {
    test('offline: reports unsynced and keeps the completion', () async {
      final s = _Server()..offline = true;
      final t = _setup(s);
      await _store.addPending(_pending());
      expect(await t.container.read(weekPlanSyncProvider)(), isFalse);
      expect(s.rpcBodies, isEmpty);
      expect(await _store.loadPending(), hasLength(1));
    });

    test('a server error: reports unsynced', () async {
      final s = _Server()..rpcErrorCode = 'XX000';
      final t = _setup(s);
      await _store.addPending(_pending());
      expect(await t.container.read(weekPlanSyncProvider)(), isFalse);
      expect(await _store.loadPending(), hasLength(1));
    });

    test('sends the queue and reports synced', () async {
      final s = _Server()..planRows = [_row('done')];
      final t = _setup(s);
      await _store.addPending(_pending());
      expect(await t.container.read(weekPlanSyncProvider)(), isTrue);
      expect(s.rpcBodies.single['p_client_id'], 'uuid-1');
      expect(await _store.loadPending(), isEmpty);
    });

    test('a completion refused for good does not block planning', () async {
      final s = _Server()..rpcErrorCode = 'TK005';
      final t = _setup(s);
      await _store.addPending(_pending());
      expect(await t.container.read(weekPlanSyncProvider)(), isTrue);
      expect(await _store.loadPending(), isEmpty);
    });

    test('an empty queue is synced', () async {
      final t = _setup(_Server());
      expect(await t.container.read(weekPlanSyncProvider)(), isTrue);
    });
  });

  group('saved blocks are reported one by one', () {
    PendingBlock block(String id, {String? day = '2026-12-28'}) => PendingBlock(
      blockId: id,
      taskId: 'task-1',
      segment: TaskSegment(
        startedAt: DateTime.utc(2026, 12, 28, 9),
        seconds: 1500,
        day: day,
      ),
    );

    test('offline: stays queued; online: sent with its id and day', () async {
      final s = _Server()..offline = true;
      final t = _setup(s);
      await _store.addBlock(block('block-1'));
      await t.container.read(progressStatsProvider.future);
      final n = t.container.read(dashboardPlanProvider.notifier);

      expect(await n.syncBlocks(), isTrue, reason: 'still waiting');
      expect(await _store.loadBlocks(), hasLength(1));
      await t.container.read(progressStatsProvider.future);
      expect(t.statsBuilds(), 1, reason: 'nothing synced: no reload');

      s.offline = false;
      expect(await n.syncBlocks(), isFalse);
      expect(s.rpcNames, ['log_task_block']);
      expect(s.rpcBodies.single, {
        'p_block_id': 'block-1',
        'p_task_id': 'task-1',
        'p_started_at': '2026-12-28T09:00:00.000Z',
        'p_seconds': 1500,
        'p_day': '2026-12-28',
      });
      expect(await _store.loadBlocks(), isEmpty);
      await t.container.read(progressStatsProvider.future);
      await t.container.read(placementForecastProvider('user-1').future);
      expect(t.statsBuilds(), 2, reason: 'the block counts: stats reload');
      expect(t.forecastBuilds(), 2, reason: 'and so does the forecast');
    });

    test(
      'a block saved without a day is sent with its local end date',
      () async {
        final s = _Server();
        final t = _setup(s);
        await _store.addBlock(block('block-1', day: null));
        await t.container.read(dashboardPlanProvider.notifier).syncBlocks();
        final end = DateTime.utc(2026, 12, 28, 9, 25).toLocal();
        expect(s.rpcBodies.single['p_day'], LocalTaskTimer.localDay(end));
      },
    );

    test('refused for good: dropped silently, nothing shown', () async {
      final s = _Server()..rpcErrorCode = 'TK005';
      final t = _setup(s);
      await _store.addBlock(block('block-1'));
      final n = t.container.read(dashboardPlanProvider.notifier);
      expect(await n.syncBlocks(), isFalse);
      expect(await _store.loadBlocks(), isEmpty);
      expect(t.container.read(taskActionErrorProvider), isNull);
    });

    test('an unknown server error keeps the block for a retry', () async {
      final s = _Server()..rpcErrorCode = 'XX000';
      final t = _setup(s);
      await _store.addBlock(block('block-1'));
      final n = t.container.read(dashboardPlanProvider.notifier);
      expect(await n.syncBlocks(), isTrue);
      expect((await _store.loadBlocks()).single.blockId, 'block-1');
    });

    test('blocks go out before completions, all with their own ids', () async {
      final s = _Server();
      final t = _setup(s);
      await _store.addBlock(block('block-1'));
      await _store.addPending(_blockPending());
      await t.container.read(dashboardPlanProvider.notifier).syncPending();
      expect(s.rpcNames, ['log_task_block', 'complete_task']);
      expect(s.rpcBodies.first['p_block_id'], 'block-1');
      expect(s.rpcBodies.last['p_client_id'], 'uuid-b');
      expect(await _store.loadBlocks(), isEmpty);
      expect(await _store.loadPending(), isEmpty);
    });

    test('a completion sends each block\'s day in p_segments', () async {
      final s = _Server();
      final t = _setup(s);
      await _store.addPending(
        PendingCompletion(
          taskId: 'task-1',
          clientId: 'uuid-d',
          startedAt: DateTime.utc(2026, 12, 28, 9),
          durationSeconds: 2700,
          completedOn: '2026-12-29',
          segments: [
            TaskSegment(
              startedAt: DateTime.utc(2026, 12, 28, 9),
              seconds: 1500,
              day: '2026-12-28',
            ),
            TaskSegment(
              startedAt: DateTime.utc(2026, 12, 29, 10),
              seconds: 1200,
              day: '2026-12-29',
            ),
          ],
        ),
      );
      await t.container.read(dashboardPlanProvider.notifier).syncPending();
      expect(s.rpcBodies.single['p_segments'], [
        {
          'started_at': '2026-12-28T09:00:00.000Z',
          'seconds': 1500,
          'day': '2026-12-28',
        },
        {
          'started_at': '2026-12-29T10:00:00.000Z',
          'seconds': 1200,
          'day': '2026-12-29',
        },
      ]);
    });
  });
}
