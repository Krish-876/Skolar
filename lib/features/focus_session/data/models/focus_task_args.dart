/// Route `extra` for opening the focus timer on behalf of one dashboard task.
///
/// Nothing has to happen on the server first: the timer page loads the task's
/// saved blocks from the device and starts its next block locally
/// ([duration] is the task's whole timer). The page also pops with one of
/// these when the student switches to another task from a break.
class FocusTaskArgs {
  final String taskId;
  final Duration duration;
  const FocusTaskArgs({required this.taskId, required this.duration});
}
