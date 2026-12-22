import 'package:Skolar/shared/models/exam_type.dart';

/// Limits from the study_topics CHECK constraints and the per-student trigger
/// in supabase/migrations/20261222120000_study_topics_and_apply_study_plan.sql.
const maxTopicNameLength = 120;
const minTopicMinutes = 1;
const maxTopicMinutes = 6000;
const maxOwnTopics = 500;
const defaultTopicMinutes = 60;

/// The enrolled subject the topics belong to: exactly one id is set.
typedef TopicSubject = ({String? subjectId, String? customSubjectId});

enum TopicStatus {
  todo('todo', 'To do'),
  inProgress('in_progress', 'In progress'),
  done('done', 'Done'),
  skipped('skipped', 'Skipped');

  const TopicStatus(this.apiValue, this.label);
  final String apiValue;
  final String label;

  static TopicStatus fromApi(Object? value) => TopicStatus.values.firstWhere(
    (s) => s.apiValue == value,
    orElse: () => TopicStatus.todo,
  );
}

/// The exams a topic can belong to; null is "No exam".
const topicExams = <ExamType?>[
  ExamType.quiz1,
  ExamType.midsem,
  ExamType.quiz2,
  ExamType.compre,
  null,
];

ExamType? examFromApi(Object? value) {
  for (final type in topicExams) {
    if (type != null && type.apiValue == value) return type;
  }
  return null;
}

/// What the screen needs: the subject's active topics, and how many own
/// topics the student has in all (removed ones too: they count towards
/// [maxOwnTopics]).
typedef TopicsSnapshot = ({List<StudyTopic> topics, int ownTopicCount});

class StudyTopic {
  final String id;
  final String name;
  final int estMinutes;
  final ExamType? exam;
  final int sortOrder;
  final TopicStatus status;

  const StudyTopic({
    required this.id,
    required this.name,
    required this.estMinutes,
    required this.exam,
    required this.sortOrder,
    this.status = TopicStatus.todo,
  });

  StudyTopic copyWith({
    String? name,
    int? estMinutes,
    ExamType? Function()? exam,
    int? sortOrder,
    TopicStatus? status,
  }) => StudyTopic(
    id: id,
    name: name ?? this.name,
    estMinutes: estMinutes ?? this.estMinutes,
    exam: exam != null ? exam() : this.exam,
    sortOrder: sortOrder ?? this.sortOrder,
    status: status ?? this.status,
  );
}
