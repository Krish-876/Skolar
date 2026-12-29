import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/features/placement/domain/placement_forecast.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Comes with shared_preferences; used to make writes fail.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:Skolar/features/dashboard/data/datasources/dashboard_supabase_datasource.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart'
    show SignedInUserId, signedInUserIdProvider;
import 'package:Skolar/features/dashboard/presentation/providers/week_plan_provider.dart';
import 'package:Skolar/features/focus_session/controllers/local_task_timer.dart';
import 'package:Skolar/features/focus_session/data/models/pending_completion.dart';
import 'package:Skolar/features/focus_session/services/task_timer_store.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// The signed-in account in these tests, and its records.
const _me = 'user-1';
const _store = TaskTimerStore.forAccount(_me);

/// The signed-in account, which a test can switch ([_Account.set]).
class _Account extends SignedInUserId {
  _Account(this._first);
  final String? _first;

  @override
  String? build() => _first;

  void set(String? id) => state = id;
}

/// Prefs whose writes report failure (setString returns false) while
/// [failing] is set, or only for keys containing [failingKey].
class _FailingPrefs extends InMemorySharedPreferencesStore {
  _FailingPrefs() : super.empty();
  bool failing = false;
  String? failingKey;

  static _FailingPrefs install() {
    final prefs = _FailingPrefs();
    SharedPreferences.setMockInitialValues({}); // drops the cached instance
    SharedPreferencesStorePlatform.instance = prefs;
    return prefs;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (failing) return false;
    if (failingKey != null && key.contains(failingKey!)) return false;
    return super.setValue(valueType, key, value);
  }
}

/// A monotonic clock the test moves by hand.
class _Clock implements ElapsedClock {
  _Clock(this._now);
  final Duration Function() _now;
  Duration _total = Duration.zero;
  Duration? _mark;

  @override
  void start() => _mark ??= _now();

  @override
  void stop() {
    if (_mark != null) {
      _total += _now() - _mark!;
      _mark = null;
    }
  }

  @override
  void reset() {
    _total = Duration.zero;
    if (_mark != null) _mark = _now();
  }

  @override
  Duration get elapsed =>
      _total + (_mark == null ? Duration.zero : _now() - _mark!);
}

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

  /// RPC bodies and names, apart from the DSA calls that loading the plan
  /// makes (plan_today, unanswered_problem_tasks), which answer empty.
  final rpcBodies = <Map<String, dynamic>>[];
  final rpcNames = <String>[];

  /// When set, only this RPC answers with [rpcErrorCode].
  String? rpcErrorOnly;

  /// Runs while an RPC is in flight (e.g. the account changes meanwhile).
  void Function()? duringRpc;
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
      final name = r.url.pathSegments.last;
      if (name == 'plan_today' || name == 'unanswered_problem_tasks') {
        return http.Response(
          name == 'plan_today' ? '{}' : '[]',
          200,
          request: r,
          headers: {'content-type': 'application/json'},
        );
      }
      rpcBodies.add(jsonDecode(r.body) as Map<String, dynamic>);
      rpcNames.add(name);
      duringRpc?.call();
      final fails =
          rpcErrorCode != null &&
          (rpcErrorOnly == null || rpcErrorOnly == name);
      resp = fails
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
_setup(_Server s, {String? user = _me, String? Function()? live}) {
  var builds = 0;
  var forecasts = 0;
  final client = SupabaseClient(
    'http://localhost',
    'anon-key',
    httpClient: MockClient(s.handle),
  );
  late final ProviderContainer container;
  container = ProviderContainer(
    overrides: [
      dashboardDataSourceProvider.overrideWithValue(
        DashboardSupabaseDataSource(
          client,
          locallyHeldTaskIds: () =>
              locallyHeldTaskIds(container.read(taskTimerStoreProvider)),
          forgetSavedBlocks: (ids) =>
              container.read(taskTimerStoreProvider).removeProgress(ids),
        ),
      ),
      signedInUserIdProvider.overrideWith(() => _Account(user)),
      // The client's live session: the signed-in account unless a test
      // says otherwise (an account switch the auth stream has not told yet).
      liveUserIdProvider.overrideWithValue(
        live ?? () => container.read(signedInUserIdProvider),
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

  group('records belong to the account that made them', () {
    const a = TaskTimerStore.forAccount('user-a');
    const b = TaskTimerStore.forAccount('user-b');

    _Account account(ProviderContainer c) =>
        c.read(signedInUserIdProvider.notifier) as _Account;

    /// Signs [id] in and lets its plan load and its startup sync run.
    Future<void> signIn(ProviderContainer c, String? id) async {
      account(c).set(id);
      if (id != null) await c.read(dashboardPlanProvider.future);
      await pumpEventQueue();
    }

    /// A 25-min block account A did offline: saved and waiting to be sent.
    Future<void> blockOfA() async {
      final seg = TaskSegment(
        startedAt: DateTime.utc(2026, 12, 29, 9),
        seconds: 1500,
        id: 'block-a',
        day: '2026-12-29',
      );
      await a.saveProgress(
        TaskProgress(taskId: 'task-a', clientId: 'uuid-a', segments: [seg]),
      );
      await a.addBlock(
        PendingBlock(blockId: 'block-a', taskId: 'task-a', segment: seg),
      );
    }

    test('A saves offline, signs out, B syncs, A signs back in: the block is '
        'still sent and counted', () async {
      final s = _Server()..offline = true;
      final t = _setup(s, user: 'user-a');
      await signIn(t.container, 'user-a');
      await blockOfA();
      await t.container.read(dashboardPlanProvider.notifier).syncPending();
      expect(await a.loadBlocks(), hasLength(1), reason: 'offline: kept');

      await signIn(t.container, null); // sign-out clears nothing
      s.offline = false;
      s.rpcNames.clear();
      s.tableQueries.clear();
      await signIn(t.container, 'user-b');
      await t.container.read(dashboardPlanProvider.notifier).syncPending();
      expect(s.rpcNames, isEmpty, reason: "B never sends A's block");
      expect(
        s.tableQueries.where((q) => q.queryParameters.containsKey('id')),
        isEmpty,
        reason: "B's plan does not ask for A's tasks",
      );
      expect(t.container.read(savedTaskBlocksProvider), isEmpty);
      expect(await b.loadBlocks(), isEmpty);
      expect(await a.loadBlocks(), hasLength(1), reason: 'A\'s, untouched');
      expect(await a.loadProgress('task-a'), isNotNull);

      await signIn(t.container, 'user-a');
      expect(s.rpcNames, ['log_task_block']);
      expect(s.rpcBodies.single['p_block_id'], 'block-a');
      expect(s.rpcBodies.single['p_completed_on'], '2026-12-29');
      expect(await a.loadBlocks(), isEmpty);
      expect((await a.loadProgress('task-a'))!.segments.single.logged, isTrue);
      expect(
        t.container.read(savedTaskBlocksProvider)['task-a']!.savedSeconds,
        1500,
      );
    });

    test('the account changes while a block is in flight: the answer is not '
        'applied and the block is kept', () async {
      final s = _Server()
        ..rpcErrorCode =
            '42501' // what B's session gets for A's task
        ..rpcErrorOnly = 'log_task_block';
      final t = _setup(s, user: 'user-a');
      await signIn(t.container, 'user-a');
      await blockOfA();
      s.duringRpc = () => account(t.container).set('user-b');
      await t.container.read(dashboardPlanProvider.notifier).syncPending();

      final kept = await a.loadBlocks();
      expect(kept.single.blockId, 'block-a');
      expect(kept.single.refused, isNull, reason: 'never refused for good');
      expect((await a.loadProgress('task-a'))!.refusedSegments, isEmpty);
      expect(t.container.read(taskActionErrorProvider), isNull);
    });

    test('the live session already changed: nothing of A is sent', () async {
      final s = _Server();
      String? live = 'user-b'; // switched; the auth stream not heard yet
      final t = _setup(s, user: 'user-a', live: () => live);
      await signIn(t.container, 'user-a');
      await blockOfA();
      await t.container.read(dashboardPlanProvider.notifier).syncPending();
      expect(s.rpcNames, isEmpty);
      expect(await a.loadBlocks(), hasLength(1));
    });

    test('an unowned queued completion that gets 42501 is kept for other '
        'accounts, never deleted or refused', () async {
      // Queued before completions had an account.
      const device = TaskTimerStore();
      await device.addPending(_pending());
      final s = _Server()
        ..rpcErrorCode = '42501'
        ..rpcErrorMessage = 'not your task';
      final t = _setup(s, user: 'user-b');
      await signIn(t.container, 'user-b');
      final report = await t.container
          .read(dashboardPlanProvider.notifier)
          .syncPending();
      expect(report.rejected, isEmpty);
      expect(t.container.read(taskActionErrorProvider), isNull);
      final stored = (await device.loadPending()).single;
      expect(stored.clientId, 'uuid-1');
      expect(stored.notOwnedBy, ['user-b']);

      // B does not try it again; A still does, and it goes through.
      s.rpcNames.clear();
      await t.container.read(dashboardPlanProvider.notifier).syncPending();
      expect(s.rpcNames, isEmpty);
      s
        ..rpcErrorCode = null
        ..planRows = [_row('done')];
      await signIn(t.container, 'user-a');
      expect(s.rpcNames, ['complete_task']);
      expect(await device.loadPending(), isEmpty);
    });

    test('an owned completion that gets 42501 is refused as before', () async {
      final s = _Server()..rpcErrorCode = '42501';
      final t = _setup(s, user: 'user-a');
      await signIn(t.container, 'user-a');
      await a.addPending(_pending());
      final report = await t.container
          .read(dashboardPlanProvider.notifier)
          .syncPending(surfaceRejections: false);
      expect(report.rejected.single.completion.clientId, 'uuid-1');
      expect(await a.loadPending(), isEmpty);
    });
  });

  group('a saved block is reported at once', () {
    // The timer screen opens task timers through openTaskTimer and only
    // calls start/finishBlock/retrySave; nothing here calls syncPending.
    late Duration mono;
    late DateTime wall;

    LocalTaskTimer open(DashboardPlanNotifier n, {int planned = 2700}) =>
        n.openTaskTimer(
          taskId: 'task-1',
          plannedSeconds: planned,
          clockFactory: () => _Clock(() => mono),
          now: () => wall,
        );

    Future<void> runBlock(LocalTaskTimer t) async {
      await t.start();
      final d = Duration(seconds: t.blockSeconds);
      mono += d;
      wall = wall.add(d);
    }

    /// The plan is loaded and its startup sync is over: nothing was sent.
    Future<DashboardPlanNotifier> ready(_Server s, ProviderContainer c) async {
      await c.read(dashboardPlanProvider.future);
      await pumpEventQueue();
      expect(s.rpcNames, isEmpty);
      return c.read(dashboardPlanProvider.notifier);
    }

    setUp(() {
      mono = Duration.zero;
      wall = DateTime(2026, 12, 29, 9);
    });

    test('a block before the last is sent when it finishes', () async {
      final s = _Server()..planRows = [_row('pending')];
      final t = _setup(s);
      final n = await ready(s, t.container);
      final timer = open(n);

      await runBlock(timer);
      final r = (await timer.finishBlock())!;
      expect(r.completion, isNull, reason: 'not the last block');
      await pumpEventQueue();

      expect(s.rpcNames, ['log_task_block']);
      expect(s.rpcBodies.single['p_block_id'], r.segment.id);
      expect(s.rpcBodies.single['p_completed_on'], '2026-12-29');
      expect(s.rpcBodies.single['p_seconds'], 1500);
      expect(await _store.loadBlocks(), isEmpty);
      expect(
        (await _store.loadProgress('task-1'))!.segments.single.logged,
        isTrue,
      );
    });

    test('a block saved by "Save again" is sent', () async {
      final prefs = _FailingPrefs.install();
      final s = _Server()..planRows = [_row('pending')];
      final t = _setup(s);
      final n = await ready(s, t.container);
      final timer = open(n);

      await runBlock(timer);
      prefs.failing = true;
      expect((await timer.finishBlock())!.saved, isFalse);
      await pumpEventQueue();
      expect(s.rpcNames, isEmpty, reason: 'nothing saved, nothing sent');

      prefs.failing = false;
      expect(await timer.retrySave(), isNull);
      await pumpEventQueue();
      expect(s.rpcNames, ['log_task_block']);
    });

    test('the last block whose completion failed to queue is sent', () async {
      final prefs = _FailingPrefs.install();
      final s = _Server()..planRows = [_row('pending')];
      final t = _setup(s);
      final n = await ready(s, t.container);
      final timer = open(n, planned: 1500); // one block: the last

      await runBlock(timer);
      prefs.failingKey = 'task_timer.pending';
      final r = (await timer.finishBlock())!;
      expect(r.saved, isTrue);
      expect(r.completionFailed, isTrue);
      await pumpEventQueue();

      // The block goes first. (SharedPreferences keeps a failed write in its
      // in-memory copy, so the completion may follow it in this process.)
      expect(s.rpcNames.first, 'log_task_block');
      expect(s.rpcNames.where((n) => n == 'log_task_block'), hasLength(1));
    });

    test('the last block is left to the completion delivery', () async {
      final s = _Server()..planRows = [_row('pending')];
      final t = _setup(s);
      final n = await ready(s, t.container);
      final timer = open(n, planned: 1500);

      await runBlock(timer);
      expect((await timer.finishBlock())!.completion, isNotNull);
      await pumpEventQueue();
      // The timer screen syncs it in _deliverCompletion and reads that
      // report; a second sync here could take the completion from it.
      expect(s.rpcNames, isEmpty);
    });
  });

  group('blocks reported one by one', () {
    PendingBlock block(String id, DateTime start, int seconds, String day) =>
        PendingBlock(
          blockId: id,
          taskId: 'task-1',
          segment: TaskSegment(
            startedAt: start,
            seconds: seconds,
            id: id,
            day: day,
          ),
        );

    Future<void> queueMondayWednesday() async {
      final mon = block(
        'b-1',
        DateTime.utc(2026, 12, 28, 9),
        1500,
        '2026-12-28',
      );
      final wed = block(
        'b-2',
        DateTime.utc(2026, 12, 30, 9),
        1200,
        '2026-12-30',
      );
      await _store.addBlock(mon);
      await _store.addBlock(wed);
      await _store.addPending(
        PendingCompletion(
          taskId: 'task-1',
          clientId: 'uuid-b',
          startedAt: mon.segment.startedAt,
          durationSeconds: 2700,
          completedOn: '2026-12-30',
          segments: [mon.segment, wed.segment],
        ),
      );
    }

    test(
      'each block is sent with its own day, before the completion',
      () async {
        final s = _Server()..planRows = [_row('done')];
        final t = _setup(s);
        await queueMondayWednesday();
        final report = await t.container
            .read(dashboardPlanProvider.notifier)
            .syncPending();
        expect(report.synced.single.clientId, 'uuid-b');
        expect(s.rpcNames, [
          'log_task_block',
          'log_task_block',
          'complete_task',
        ]);
        expect(s.rpcBodies[0], {
          'p_block_id': 'b-1',
          'p_task_id': 'task-1',
          'p_started_at': '2026-12-28T09:00:00.000Z',
          'p_seconds': 1500,
          'p_completed_on': '2026-12-28',
        });
        expect(s.rpcBodies[1]['p_completed_on'], '2026-12-30');
        final segments = (s.rpcBodies[2]['p_segments'] as List).cast<Map>();
        expect(segments.map((e) => (e['id'], e['day'])), [
          ('b-1', '2026-12-28'),
          ('b-2', '2026-12-30'),
        ]);
        expect(await _store.loadBlocks(), isEmpty);
      },
    );

    test('offline: nothing is lost; the same block ids go out later', () async {
      final s = _Server()..offline = true;
      final t = _setup(s);
      await queueMondayWednesday();
      final n = t.container.read(dashboardPlanProvider.notifier);
      expect((await n.syncPending()).remaining.single.clientId, 'uuid-b');
      expect(await _store.loadBlocks(), hasLength(2));

      s
        ..offline = false
        ..planRows = [_row('done')];
      await n.syncPending();
      expect(
        s.rpcBodies
            .where((b) => b.containsKey('p_block_id'))
            .map((b) => b['p_block_id']),
        ['b-1', 'b-2'],
      );
    });

    test('a refused block is kept, the completion withdrawn, the student '
        'told', () async {
      final s = _Server()
        ..rpcErrorCode = 'TK005'
        ..rpcErrorOnly = 'log_task_block'
        ..rpcErrorMessage = 'Block overlaps another completed session';
      final t = _setup(s);
      await queueMondayWednesday();
      final report = await t.container
          .read(dashboardPlanProvider.notifier)
          .syncPending();
      expect(s.rpcNames, ['log_task_block', 'log_task_block']);
      expect(report.refusedBlocks, hasLength(2));
      expect(await _store.loadPending(), isEmpty);
      expect(
        (await _store.loadBlocks()).every((b) => b.refused != null),
        isTrue,
        reason: 'kept on the device, never deleted silently',
      );
      final shown = t.container.read(taskActionErrorProvider)!;
      expect(shown, contains('25-min block wasn\'t counted'));
      expect(shown, contains('overlaps another session'));
    });

    test('a server error on a block is retried, not refused', () async {
      final s = _Server()
        ..rpcErrorCode = 'XX000'
        ..rpcErrorOnly = 'log_task_block';
      final t = _setup(s);
      await queueMondayWednesday();
      final report = await t.container
          .read(dashboardPlanProvider.notifier)
          .syncPending();
      expect(report.refusedBlocks, isEmpty);
      expect(report.remaining, hasLength(1));
      expect(
        (await _store.loadBlocks()).every((b) => b.refused == null),
        isTrue,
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
}
