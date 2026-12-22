/// Only exams for now; other event types can be added here later.
enum UpcomingEventType { exam }

/// Something dated that is coming up for the student.
class UpcomingEvent {
  final String title;
  final String subtitle;

  /// A calendar date (local midnight), with no time of day.
  final DateTime date;
  final UpcomingEventType type;

  /// The record to edit: `user_subjects.id` for an exam.
  final String sourceId;

  const UpcomingEvent({
    required this.title,
    required this.subtitle,
    required this.date,
    required this.type,
    required this.sourceId,
  });
}

/// [hasPast] tells "never set" apart from "all over"; it is only meaningful
/// when [events] is empty.
typedef UpcomingEvents = ({List<UpcomingEvent> events, bool hasPast});
