import 'study_setup.dart';

enum UpcomingEventType { exam, gate }

/// The kinds of window a student can enter; [name] is the stored value.
enum GateKind { registration, proposal, form, other }

String gateKindLabel(GateKind kind) => switch (kind) {
  GateKind.registration => 'Registration',
  GateKind.proposal => 'Proposal',
  GateKind.form => 'Form',
  GateKind.other => 'Deadline',
};

const gateTitleMaxLength = 120;
const gateMaxLeadDays = 180;
const gateDefaultLeadDays = 7;

/// A deadline the student entered: a registration, proposal or form window
/// that closes on [dueDate]. A row of `student_gates`.
class StudentGate {
  /// Null until it has been saved.
  final String? id;
  final String title;
  final GateKind kind;

  /// The last day the window is open (local midnight).
  final DateTime dueDate;

  /// How many days ahead of [dueDate] it starts to count as urgent.
  final int leadDays;
  final String? sourceUrl;

  /// The day the student last confirmed the date at [sourceUrl].
  final DateTime? checkedOn;

  /// The goal (a `career_units` row of this student) the deadline belongs
  /// to, if any.
  final String? careerUnitId;

  const StudentGate({
    this.id,
    required this.title,
    required this.kind,
    required this.dueDate,
    this.leadDays = gateDefaultLeadDays,
    this.sourceUrl,
    this.checkedOn,
    this.careerUnitId,
  });

  factory StudentGate.fromRow(Map<String, dynamic> row) => StudentGate(
    id: row['id'] as String,
    title: row['title'] as String,
    kind: GateKind.values.asNameMap()[row['kind']] ?? GateKind.other,
    dueDate: DateTime.parse(row['due_date'] as String),
    leadDays: (row['lead_days'] as num?)?.toInt() ?? gateDefaultLeadDays,
    sourceUrl: row['source_url'] as String?,
    checkedOn: row['checked_on'] == null
        ? null
        : DateTime.parse(row['checked_on'] as String),
    careerUnitId: row['career_unit_id'] as String?,
  );

  /// The columns the student edits, as a `student_gates` row.
  Map<String, dynamic> toRow() => {
    'title': title.trim(),
    'kind': kind.name,
    'due_date': plainDate(dueDate),
    'lead_days': leadDays,
    'source_url': sourceUrl,
    'checked_on': checkedOn == null ? null : plainDate(checkedOn!),
    'career_unit_id': careerUnitId,
  };
}

/// Something dated that is coming up for the student.
class UpcomingEvent {
  final String title;
  final String subtitle;

  /// A calendar date (local midnight), with no time of day.
  final DateTime date;
  final UpcomingEventType type;

  /// The record to edit: `user_subjects.id` for an exam, `student_gates.id`
  /// for a gate.
  final String sourceId;

  /// The whole gate, so it can be edited; null for an exam.
  final StudentGate? gate;

  const UpcomingEvent({
    required this.title,
    required this.subtitle,
    required this.date,
    required this.type,
    required this.sourceId,
    this.gate,
  });

  factory UpcomingEvent.fromGate(StudentGate gate) => UpcomingEvent(
    title: gate.title,
    subtitle: gateKindLabel(gate.kind),
    date: gate.dueDate,
    type: UpcomingEventType.gate,
    sourceId: gate.id!,
    gate: gate,
  );
}

/// Exams are urgent this many days out.
const examUrgentDays = 3;

/// A gate whose last day has passed but that the student has not marked done
/// or deleted. Exams are never missed: past exams are simply not shown.
bool isMissed(UpcomingEvent event, DateTime today) =>
    event.type == UpcomingEventType.gate && daysUntil(event.date, today) < 0;

/// Whether [event] should be flagged on [today]: an exam within
/// [examUrgentDays], a gate within its own lead days. Anything already past
/// is not urgent; a past gate is [isMissed] instead.
bool isUrgent(UpcomingEvent event, DateTime today) {
  final days = daysUntil(event.date, today);
  return days >= 0 &&
      days <=
          switch (event.type) {
            UpcomingEventType.exam => examUrgentDays,
            UpcomingEventType.gate =>
              event.gate?.leadDays ?? gateDefaultLeadDays,
          };
}

/// Whether [event] still belongs on the card on [today]: anything from today
/// on, and missed gates until they are marked done or deleted.
bool isShown(UpcomingEvent event, DateTime today) =>
    daysUntil(event.date, today) >= 0 || isMissed(event, today);

/// The events to show, in card order: urgent open items by date, then missed
/// gates newest first, then the rest by date. So an open window is never
/// pushed off the card by later exams or by old missed ones. Stable for ties.
List<UpcomingEvent> cardOrder(Iterable<UpcomingEvent> events, DateTime today) {
  int rank(UpcomingEvent e) => isUrgent(e, today)
      ? 0
      : isMissed(e, today)
      ? 1
      : 2;
  final shown = [
    for (final (i, e) in events.indexed)
      if (isShown(e, today)) (i: i, e: e, rank: rank(e)),
  ];
  shown.sort((a, b) {
    if (a.rank != b.rank) return a.rank.compareTo(b.rank);
    final byDate = a.rank == 1
        ? b.e.date.compareTo(a.e.date)
        : a.e.date.compareTo(b.e.date);
    return byDate != 0 ? byDate : a.i.compareTo(b.i);
  });
  return [for (final x in shown) x.e];
}

/// [hasPast] tells "never set" apart from "all over"; it is only meaningful
/// when [events] is empty.
typedef UpcomingEvents = ({List<UpcomingEvent> events, bool hasPast});
