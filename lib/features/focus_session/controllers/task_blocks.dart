import 'focus_timer_controller.dart';

/// Length of a task timer block: the Pomodoro focus length (25 minutes).
const int taskBlockSeconds = FocusTimerController.pomodoroFocusDuration;

/// A last piece shorter than this is merged into the block before it, so a
/// 45-minute task is 25 + 20, a 55-minute one 25 + 30 (not 25 + 25 + 5).
const int taskBlockMergeBelowSeconds = FocusTimerController.kTestMode
    ? 2
    : 10 * 60;

/// The break shown after a block that did not finish the task.
const int taskBreakSeconds = FocusTimerController.pomodoroBreakDuration;

/// Length of the next block when [remainingSeconds] of the task are left:
/// a full block, or everything that is left when less than
/// [taskBlockMergeBelowSeconds] would remain after a full block.
int nextTaskBlockSeconds(int remainingSeconds) {
  if (remainingSeconds <= 0) return 0;
  if (remainingSeconds - taskBlockSeconds < taskBlockMergeBelowSeconds) {
    return remainingSeconds;
  }
  return taskBlockSeconds;
}

/// Every block of a task of [totalSeconds], in order.
List<int> taskBlockPlan(int totalSeconds) {
  final blocks = <int>[];
  var left = totalSeconds;
  while (left > 0) {
    final next = nextTaskBlockSeconds(left);
    blocks.add(next);
    left -= next;
  }
  return blocks;
}
