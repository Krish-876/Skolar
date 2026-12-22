import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Overridable in tests.
final setupClockProvider = Provider<DateTime Function()>((_) => DateTime.now);

/// The device's local date. Changes at midnight while the app is open, and is
/// checked again on resume because timers can stall in the background.
final todayProvider = NotifierProvider.autoDispose<TodayNotifier, DateTime>(
  TodayNotifier.new,
);

class TodayNotifier extends AutoDisposeNotifier<DateTime> {
  @override
  DateTime build() {
    final now = ref.watch(setupClockProvider)();
    final midnight = DateTime(now.year, now.month, now.day + 1);
    final timer = Timer(
      midnight.difference(now) + const Duration(seconds: 1),
      ref.invalidateSelf,
    );
    final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
    ref.onDispose(() {
      timer.cancel();
      lifecycle.dispose();
    });
    return DateTime(now.year, now.month, now.day);
  }

  // Resuming on the same day must not refetch anything.
  @override
  bool updateShouldNotify(DateTime previous, DateTime next) => previous != next;
}
