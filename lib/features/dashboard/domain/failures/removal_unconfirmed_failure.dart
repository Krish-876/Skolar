import '../../../../core/errors/failures.dart';

/// A removal whose outcome is unknown: no answer came back (offline, timed
/// out, the connection dropped, a gateway gave up waiting for the database),
/// so the server may or may not have removed the task. Never reported as
/// "not deleted": only a refusal from the server means that. A repeated
/// removal is harmless, so it can simply be asked again.
class RemovalUnconfirmedFailure extends Failure {
  const RemovalUnconfirmedFailure(super.message);
}
