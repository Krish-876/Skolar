import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/utils/local_time.dart';
import '../../../dashboard/presentation/providers/week_plan_provider.dart';
import '../../data/holiday_repository.dart';
import '../../domain/holiday.dart';

/// Overridable in tests.
final holidayRepositoryProvider = Provider<HolidayRepository>(
  (ref) => HolidaySupabaseRepository(Supabase.instance.client),
);

/// The holiday that is on now, or null. Invalidate after a start or end.
final currentHolidayProvider = FutureProvider<Holiday?>(
  (ref) => ref.watch(holidayRepositoryProvider).current(),
);

/// Remembers that a replan after a holiday change did not get through, so the
/// next time Home opens it is tried again.
class HolidayReplanStore {
  const HolidayReplanStore();

  static const _key = 'holiday.replan_pending';

  Future<bool> isPending() async =>
      (await SharedPreferences.getInstance()).getBool(_key) ?? false;

  Future<void> setPending(bool pending) async {
    final prefs = await SharedPreferences.getInstance();
    if (pending) {
      await prefs.setBool(_key, true);
    } else {
      await prefs.remove(_key);
    }
  }
}

/// Overridable in tests.
final holidayReplanStoreProvider = Provider<HolidayReplanStore>(
  (ref) => const HolidayReplanStore(),
);

enum HolidayReplan {
  /// Nova planned the week again.
  done,

  /// Nova could not be reached (or offline completions are still waiting):
  /// the replan is tried again the next time Home opens.
  later,
}

/// After a holiday starts or ends: plans the week again (a saved plan, no
/// preview), then reloads Home. Never throws. Home is reloaded either way,
/// for the streak and the "Holiday" label.
final holidayReplanProvider = Provider<Future<HolidayReplan> Function()>(
  (ref) => () async {
    final store = ref.read(holidayReplanStoreProvider);
    var result = HolidayReplan.later;
    try {
      await store.setPending(true);
      if (await ref.read(weekPlanSyncProvider)()) {
        await ref
            .read(weekPlanRepositoryProvider)
            .planWeek(
              localNow: isoWithOffset(ref.read(weekPlanClockProvider)()),
              requestId: ref.read(weekPlanIdProvider)(),
              dryRun: false,
            );
        result = HolidayReplan.done;
        await store.setPending(false);
      }
    } catch (e) {
      debugPrint('Holiday replan did not get through: $e');
    }
    try {
      await ref.read(weekPlanAfterSaveProvider)();
    } catch (_) {
      // The dashboard shows its own errors.
    }
    return result;
  },
);

/// Run when Home opens: repeats a replan that did not get through earlier.
/// Never throws.
final holidayReplanRetryProvider = Provider<Future<void> Function()>(
  (ref) => () async {
    try {
      if (await ref.read(holidayReplanStoreProvider).isPending()) {
        await ref.read(holidayReplanProvider)();
      }
    } catch (_) {}
  },
);

enum HolidayChangeKind { started, ended }

/// The outcome of turning holiday mode on or off, for the message shown.
class HolidayChangeResult {
  final HolidayChangeKind kind;
  final HolidayReplan replan;

  const HolidayChangeResult(this.kind, this.replan);

  String get message {
    final what = kind == HolidayChangeKind.started
        ? 'Holiday mode is on.'
        : 'Holiday mode is off.';
    return replan == HolidayReplan.done
        ? '$what Your week has been replanned.'
        : "$what Nova couldn't update your plan right now; it will update later.";
  }
}

/// Turns holiday mode on or off, then replans. Throws [HolidayException]
/// when the change itself is refused: nothing changed then.
final holidayActionsProvider = Provider<HolidayActions>(HolidayActions.new);

class HolidayActions {
  HolidayActions(this._ref);
  final Ref _ref;

  Future<HolidayChangeResult> start(HolidayChoice choice) async {
    await _ref.read(holidayRepositoryProvider).start(choice);
    return _changed(HolidayChangeKind.started);
  }

  Future<HolidayChangeResult> end() async {
    await _ref.read(holidayRepositoryProvider).end();
    return _changed(HolidayChangeKind.ended);
  }

  Future<HolidayChangeResult> _changed(HolidayChangeKind kind) async {
    _ref.invalidate(currentHolidayProvider);
    final replan = await _ref.read(holidayReplanProvider)();
    return HolidayChangeResult(kind, replan);
  }
}
