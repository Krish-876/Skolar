import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/features/dashboard/domain/entities/week_plan.dart';
import 'package:Skolar/features/dashboard/domain/repositories/week_plan_repository.dart';
import 'package:Skolar/features/dashboard/presentation/providers/week_plan_provider.dart';

import 'week_plan_fixtures.dart';

class _Harness {
  final repo = FakeWeekPlanRepository();
  var ids = 0;
  var refreshes = 0;

  /// Calls to the offline completion sync, and what the next one reports
  /// (true: nothing left in the queue). A throw stands for unreadable storage.
  var syncs = 0;
  FutureOr<bool> Function() onSync = () => true;

  /// The order of sync and planner calls, e.g. ['sync', 'preview'].
  final order = <String>[];

  late final controller = WeekPlanController(
    repository: _Recording(repo, order),
    clock: () => DateTime(2026, 12, 22, 21, 5),
    newRequestId: () => 'req-${++ids}',
    afterSave: () async => refreshes++,
    syncCompletions: () async {
      syncs++;
      order.add('sync');
      return onSync();
    },
  );
}

class _Recording implements WeekPlanRepository {
  _Recording(this.inner, this.order);
  final WeekPlanRepository inner;
  final List<String> order;

  @override
  Future<WeekPlan> planWeek({
    required String localNow,
    required String requestId,
    required bool dryRun,
  }) {
    order.add(dryRun ? 'preview' : 'save');
    return inner.planWeek(
      localNow: localNow,
      requestId: requestId,
      dryRun: dryRun,
    );
  }
}

void main() {
  test('preview is a dry run; save reuses its request_id', () async {
    final h = _Harness();
    await h.controller.preview();
    expect(h.controller.state.step, WeekPlanStep.preview);
    expect(h.controller.state.canSave, isTrue);

    await h.controller.save();

    expect(h.repo.calls.map((c) => c.dryRun), [true, false]);
    expect(h.repo.calls.map((c) => c.requestId), ['req-1', 'req-1']);
    // local_now always carries an offset.
    expect(
      h.repo.calls.every((c) => RegExp(r'[+-]\d\d:\d\d$').hasMatch(c.localNow)),
      isTrue,
    );
    expect(h.controller.state.step, WeekPlanStep.saved);
    expect(h.controller.state.savedDiffers, isFalse);
    expect(h.refreshes, 1);
  });

  test(
    'every retry reuses the request_id; a new preview makes a new one',
    () async {
      final h = _Harness();
      h.repo.onPreview = () => failWith(WeekPlanErrorKind.timeout);
      await h.controller.preview();
      expect(h.controller.state.error, WeekPlanErrorKind.timeout);
      await h.controller.retry();
      h.repo.onPreview = () => plan();
      await h.controller.retry();

      h.repo.onSave = () => failWith(WeekPlanErrorKind.offline);
      await h.controller.save();
      await h.controller.retry();
      h.repo.onSave = () => plan(saved: true, dryRun: false);
      await h.controller.retry();

      expect(h.repo.calls.map((c) => c.requestId).toSet(), {'req-1'});
      expect(h.repo.calls.map((c) => c.dryRun), [
        true,
        true,
        true,
        false,
        false,
        false,
      ]);
      expect(h.controller.state.step, WeekPlanStep.saved);

      await h.controller.preview();
      expect(h.repo.calls.last.requestId, 'req-2');
    },
  );

  test('double taps send one request', () async {
    final h = _Harness();
    h.repo.gate = Completer<void>();
    final a = h.controller.preview();
    final b = h.controller.preview();
    h.repo.gate!.complete();
    await Future.wait([a, b]);
    expect(h.repo.calls, hasLength(1));

    h.repo.gate = Completer<void>();
    final s1 = h.controller.save();
    final s2 = h.controller.save();
    final s3 = h.controller.retry();
    expect(h.controller.state.step, WeekPlanStep.saving);
    h.repo.gate!.complete();
    await Future.wait([s1, s2, s3]);
    expect(h.repo.calls.where((c) => !c.dryRun), hasLength(1));
    expect(h.refreshes, 1);
  });

  test('a saved plan that differs from the preview is the one shown', () async {
    final h = _Harness();
    await h.controller.preview();
    h.repo.onSave = () => plan(
      saved: true,
      dryRun: false,
      days: {
        '2026-12-22': [taskJson('a1', '2026-12-22', 'Graphs: BFS', 30)],
      },
    );
    await h.controller.save();
    final s = h.controller.state;
    expect(s.step, WeekPlanStep.saved);
    expect(s.savedDiffers, isTrue);
    expect(s.saved!.days['2026-12-22']!.single.minutes, 30);
  });

  for (final kind in WeekPlanErrorKind.values) {
    test('a failed save (${kind.name}) is never shown as saved', () async {
      final h = _Harness();
      await h.controller.preview();
      h.repo.onSave = () => failWith(kind);
      await h.controller.save();
      final s = h.controller.state;
      expect(s.step, WeekPlanStep.preview);
      expect(s.saved, isNull);
      expect(s.error, kind);
      expect(s.errorWhileSaving, isTrue);
      expect(s.preview, isNotNull); // the preview stays on screen
      expect(h.refreshes, 0);
    });
  }

  test('an answered save that did not save is not shown as saved', () async {
    final h = _Harness();
    await h.controller.preview();
    h.repo.onSave = () => plan(saved: false, dryRun: false);
    await h.controller.save();
    expect(h.controller.state.step, WeekPlanStep.preview);
    expect(h.controller.state.notSaved, isTrue);
    expect(h.refreshes, 0);
  });

  test('nothing to change: no save is possible or sent', () async {
    final h = _Harness();
    h.repo.onPreview = () => plan(changes: emptyChanges);
    await h.controller.preview();
    expect(h.controller.state.canSave, isFalse);
    await h.controller.save();
    expect(h.repo.calls.where((c) => !c.dryRun), isEmpty);
  });

  test('needs_hours cannot be saved', () async {
    final h = _Harness();
    h.repo.onPreview = () => plan(status: 'needs_hours');
    await h.controller.preview();
    expect(h.controller.state.canSave, isFalse);
  });

  test('409 then preview again starts over with a new request_id', () async {
    final h = _Harness();
    await h.controller.preview();
    h.repo.onSave = () => failWith(WeekPlanErrorKind.conflict);
    await h.controller.save();
    expect(h.controller.state.error, WeekPlanErrorKind.conflict);
    await h.controller.preview();
    expect(h.controller.state.error, isNull);
    expect(h.repo.calls.last.requestId, 'req-2');
    expect(h.repo.calls.last.dryRun, isTrue);
  });

  group('offline completions sync before the planner', () {
    test('before every preview and every save', () async {
      final h = _Harness();
      await h.controller.preview();
      await h.controller.save();
      await h.controller.preview();
      expect(h.order, ['sync', 'preview', 'sync', 'save', 'sync', 'preview']);
    });

    test('unsynced: preview says so and the planner is not called', () async {
      final h = _Harness()..onSync = () => false;
      await h.controller.preview();
      final s = h.controller.state;
      expect(s.step, WeekPlanStep.idle);
      expect(s.error, WeekPlanErrorKind.unsyncedCompletions);
      expect(s.errorWhileSaving, isFalse);
      expect(h.repo.calls, isEmpty);

      // Retry syncs again, then previews.
      h.onSync = () => true;
      await h.controller.retry();
      expect(h.order, ['sync', 'sync', 'preview']);
      expect(h.controller.state.step, WeekPlanStep.preview);
      expect(h.controller.state.error, isNull);
    });

    test('unsynced: save says so, keeps the preview, does not save', () async {
      final h = _Harness();
      await h.controller.preview();
      h.onSync = () => false;
      await h.controller.save();
      final s = h.controller.state;
      expect(s.step, WeekPlanStep.preview);
      expect(s.preview, isNotNull);
      expect(s.error, WeekPlanErrorKind.unsyncedCompletions);
      expect(s.errorWhileSaving, isTrue);
      expect(h.repo.calls.where((c) => !c.dryRun), isEmpty);
      expect(h.refreshes, 0);

      // Retry syncs again, then saves with the same request_id.
      h.onSync = () => true;
      await h.controller.retry();
      expect(h.order, ['sync', 'preview', 'sync', 'sync', 'save']);
      expect(h.repo.calls.map((c) => c.requestId).toSet(), {'req-1'});
      expect(h.controller.state.step, WeekPlanStep.saved);
    });

    test('a sync that throws counts as unsynced', () async {
      final h = _Harness()..onSync = () => throw Exception('storage');
      await h.controller.preview();
      expect(h.controller.state.error, WeekPlanErrorKind.unsyncedCompletions);
      expect(h.repo.calls, isEmpty);
    });

    test('shows loading while syncing', () async {
      final gate = Completer<bool>();
      final h = _Harness()..onSync = () => gate.future;
      final f = h.controller.preview();
      expect(h.controller.state.step, WeekPlanStep.loadingPreview);
      // A second tap while syncing sends nothing more.
      await h.controller.preview();
      gate.complete(true);
      await f;
      expect(h.syncs, 1);
      expect(h.repo.calls, hasLength(1));
    });
  });
}
