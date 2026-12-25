import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/core/config/environment.dart';
import 'package:Skolar/core/errors/failures.dart';
import 'package:Skolar/core/network/supabase_auth_interceptor.dart';

/// The PYQ service (past papers: Exam Prediction, Mock Tests, PYQ upload) is
/// optional in staging and production. A build without PYQ_API_BASE_URL says
/// "Not available yet" on those screens and sends no request.

/// Whether this build has a PYQ server. Tests override it.
final pyqAvailableProvider = Provider<bool>(
  (_) => Environment.currentEnvironment().hasPyq,
);

const pyqNotAvailableTitle = 'Not available yet';
const pyqNotAvailableMessage =
    'Practice from past papers is coming soon. Everything else in Skolar '
    'works as usual.';

enum PyqErrorKind { notAvailable, unreachable, slow, server, rejected }

/// A PYQ request that failed, or that was never sent because this build has
/// no PYQ server. [message] is plain enough to show to a student.
class PyqException implements Exception {
  const PyqException(this.kind, {this.status});

  final PyqErrorKind kind;

  /// The HTTP status when the server answered (a 4xx for [rejected]).
  final int? status;

  String get message => switch (kind) {
    PyqErrorKind.notAvailable => pyqNotAvailableTitle,
    PyqErrorKind.unreachable =>
      "Couldn't reach the question service. Check your internet connection, "
          'then try again.',
    PyqErrorKind.slow =>
      'The question service is taking too long. Please try again in a moment.',
    PyqErrorKind.server =>
      'The question service is having trouble right now. Please try again '
          'in a few minutes.',
    PyqErrorKind.rejected =>
      "That didn't work. Check what you entered, then try again.",
  };

  @override
  String toString() => message;
}

/// The [PyqException] for a failed PYQ request.
PyqException pyqExceptionFrom(DioException e) {
  switch (e.type) {
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.receiveTimeout:
      return const PyqException(PyqErrorKind.slow);
    case DioExceptionType.connectionError:
      return const PyqException(PyqErrorKind.unreachable);
    default:
      break;
  }
  final status = e.response?.statusCode;
  if (status == null) return const PyqException(PyqErrorKind.unreachable);
  if (status >= 500) {
    return PyqException(PyqErrorKind.server, status: status);
  }
  return PyqException(PyqErrorKind.rejected, status: status);
}

/// Plain words for any PYQ failure: never a URL, status line or exception.
String pyqErrorMessage(Object error) {
  if (error is PyqException) return error.message;
  if (error is PleaseSignInAgainException) return error.toString();
  if (error is Failure) return error.message; // already plain (repositories)
  if (error.toString().toLowerCase().contains('please sign in again')) {
    return const PleaseSignInAgainException().toString();
  }
  return 'Something went wrong. Please try again.';
}

/// Shown instead of a PYQ screen when this build has no PYQ server.
class PyqNotAvailableView extends StatelessWidget {
  const PyqNotAvailableView({super.key});

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.hourglass_empty_rounded, size: 48),
            SizedBox(height: 16),
            Text(
              pyqNotAvailableTitle,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            SizedBox(height: 8),
            Text(
              pyqNotAvailableMessage,
              textAlign: TextAlign.center,
              style: TextStyle(height: 1.4),
            ),
          ],
        ),
      ),
    );
  }
}
