import 'dart:async';
import 'dart:ui' show VoidCallback;

import 'focus_timer_controller.dart';

/// The window after the user minimizes the app (or is otherwise interrupted)
/// during a focus phase: come back within [duration] and the session goes on,
/// otherwise [onExpired] cancels it and the timer resets to 0.
///
/// This is the single implementation behind both free and task sessions. It
/// runs entirely on the device. [duration] defaults to
/// [FocusTimerController.exitGracePeriod]; nothing else defines the value.
class ExitGracePeriod {
  ExitGracePeriod({this.duration = FocusTimerController.exitGracePeriod});

  final Duration duration;
  Timer? _timer;

  bool get isActive => _timer?.isActive ?? false;

  /// Starts (or restarts) the window.
  void start(VoidCallback onExpired) {
    cancel();
    _timer = Timer(duration, () {
      _timer = null;
      onExpired();
    });
  }

  /// The user came back (or the session ended some other way).
  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}
