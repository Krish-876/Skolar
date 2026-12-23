import 'package:Skolar/core/errors/either.dart';
import 'package:Skolar/core/errors/failures.dart';

import '../entities/study_topic.dart';

abstract class StudyTopicsRepository {
  Future<Either<Failure, TopicsSnapshot>> getTopics(TopicSubject subject);
  Future<Either<Failure, void>> addTopics(
    TopicSubject subject,
    List<StudyTopic> topics,
  );
  Future<Either<Failure, void>> updateTopic(StudyTopic topic);
  Future<Either<Failure, void>> saveOrder(
    TopicSubject subject,
    List<StudyTopic> topics,
  );
  Future<Either<Failure, void>> setActive(String topicId, bool active);
  Future<Either<Failure, void>> setStatus(String topicId, TopicStatus status);
}
