import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;
import 'package:Skolar/core/errors/either.dart';
import 'package:Skolar/core/errors/failures.dart';
import 'package:Skolar/features/study_setup/data/repository_impl/study_setup_repository_impl.dart'
    show studySetupNetworkError, studySetupServerError;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/entities/study_topic.dart';
import '../../domain/repositories/study_topics_repository.dart';
import '../datasources/study_topics_datasource.dart';

const topicLimitError =
    'You have reached the limit of $maxOwnTopics topics. '
    'Removed topics count towards it too.';
const topicCheckError =
    'A name can be at most $maxTopicNameLength characters and a time '
    '$minTopicMinutes to $maxTopicMinutes minutes.';
const topicForbiddenError = 'You can only change your own topics.';
const topicSignedOutError = 'You are signed out. Sign in and try again.';

class StudyTopicsRepositoryImpl implements StudyTopicsRepository {
  final StudyTopicsDataSource dataSource;
  const StudyTopicsRepositoryImpl(this.dataSource);

  Future<Either<Failure, T>> _guard<T>(Future<T> Function() run) async {
    try {
      return Right(await run());
    } on TimeoutException {
      return Left(NetworkFailure(studySetupNetworkError));
    } on http.ClientException {
      return Left(NetworkFailure(studySetupNetworkError));
    } on PostgrestException catch (e) {
      debugPrint('study topics request failed: ${e.code} ${e.message}');
      return Left(
        ServerFailure(switch (e.code) {
          '54000' => topicLimitError,
          '23514' => topicCheckError,
          '42501' => topicForbiddenError,
          _ => studySetupServerError,
        }),
      );
    } on StateError {
      return Left(ServerFailure(topicSignedOutError));
    } catch (e) {
      debugPrint('study topics request failed: $e');
      return Left(ServerFailure(studySetupServerError));
    }
  }

  @override
  Future<Either<Failure, TopicsSnapshot>> getTopics(TopicSubject subject) =>
      _guard(() => dataSource.getTopics(subject));

  @override
  Future<Either<Failure, void>> addTopics(
    TopicSubject subject,
    List<StudyTopic> topics,
  ) => _guard(() => dataSource.addTopics(subject, topics));

  @override
  Future<Either<Failure, void>> updateTopic(StudyTopic topic) =>
      _guard(() => dataSource.updateTopic(topic));

  @override
  Future<Either<Failure, void>> saveOrder(
    TopicSubject subject,
    List<StudyTopic> topics,
  ) => _guard(() => dataSource.saveOrder(subject, topics));

  @override
  Future<Either<Failure, void>> setActive(String topicId, bool active) =>
      _guard(() => dataSource.setActive(topicId, active));

  @override
  Future<Either<Failure, void>> setStatus(String topicId, TopicStatus status) =>
      _guard(() => dataSource.setStatus(topicId, status));
}
