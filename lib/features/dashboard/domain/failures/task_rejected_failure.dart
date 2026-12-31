import '../../../../core/errors/failures.dart';

/// The server understood the request and refused it for good (task dropped,
/// session out of the allowed window, overlapping session, ...). Retrying the
/// same request can never succeed, unlike a [NetworkFailure] or a generic
/// [ServerFailure], which a queued completion should retry.
class TaskRejectedFailure extends Failure {
  const TaskRejectedFailure(super.message);
}

/// `complete_task` said the task is not the signed-in account's (42501). For
/// a completion that records its account this is final; for one queued
/// before completions had an account it only means "not this account's".
class TaskNotOwnedFailure extends TaskRejectedFailure {
  const TaskNotOwnedFailure(super.message);
}
