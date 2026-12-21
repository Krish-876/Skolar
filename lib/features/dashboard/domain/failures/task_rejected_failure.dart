import '../../../../core/errors/failures.dart';

/// The server understood the request and refused it for good (task dropped,
/// session out of the allowed window, overlapping session, ...). Retrying the
/// same request can never succeed, unlike a [NetworkFailure] or a generic
/// [ServerFailure], which a queued completion should retry.
class TaskRejectedFailure extends Failure {
  const TaskRejectedFailure(super.message);
}
