/// Route `extra` for opening the focus timer on behalf of one dashboard task.
///
/// The caller must have already opened the server-side timer session
/// (`start_task_session`) before navigating; the timer page auto-starts a
/// fixed-length, uninterrupted countdown and completes the task when it ends.
class FocusTaskArgs {
  final String taskId;
  final Duration duration;
  const FocusTaskArgs({required this.taskId, required this.duration});
}
