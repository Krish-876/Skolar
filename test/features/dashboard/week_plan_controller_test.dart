import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/features/dashboard/domain/repositories/week_plan_repository.dart';
import 'package:Skolar/features/dashboard/presentation/providers/week_plan_provider.dart';

import 'week_plan_fixtures.dart';

class _Harness {
  final repo = FakeWeekPlanRepository();
  var ids = 0;
  var refreshes = 0;
  late final controller = WeekPlanController(
    repository: repo,
    clock: () => DateTime(2026, 12, 22, 21, 5),
    newRequestId: () => 'req-${++ids}',
    afterSave: () async => refreshes++,
  );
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
}
