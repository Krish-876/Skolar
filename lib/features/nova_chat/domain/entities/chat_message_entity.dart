import 'package:Skolar/features/nova_chat/domain/entities/proposal_entity.dart';

enum MessageRole { user, assistant, system }

enum MessageStatus { sending, sent, error }

enum NovaResponseType { chat, quiz, plan, flashcard, practiceProblem }

// ── Quiz Entities ─────────────────────────────────────────────────────────────
class QuizQuestionEntity {
  final String question;
  final List<String> options;
  final int correctIndex;
  final String explanation;

  const QuizQuestionEntity({
    required this.question,
    required this.options,
    required this.correctIndex,
    required this.explanation,
  });
}

class QuizEntity {
  final String title;
  final List<QuizQuestionEntity> questions;

  const QuizEntity({required this.title, required this.questions});
}

// ── Flashcard Entities ────────────────────────────────────────────────────────
class FlashcardItemEntity {
  final String front;
  final String back;
  final String? keyTakeaway;

  const FlashcardItemEntity({
    required this.front,
    required this.back,
    this.keyTakeaway,
  });
}

class FlashcardEntity {
  final String title;
  final List<FlashcardItemEntity> cards;

  const FlashcardEntity({required this.title, required this.cards});
}

// ── Practice Problem Entities ────────────────────────────────────────────────
class PracticeProblemEntity {
  final String title;
  final String topic;
  final String difficulty;
  final String problemStatement;
  final List<String> hints;
  final String solution;

  const PracticeProblemEntity({
    required this.title,
    required this.topic,
    required this.difficulty,
    required this.problemStatement,
    required this.hints,
    required this.solution,
  });
}

// ── Screens Nova can point to ────────────────────────────────────────────────
/// The app screens a reply may offer as one button. The same list as
/// OPEN_ROUTES in backend/nova/schemas/api.py; any other route is ignored.
enum NovaOpenRoute {
  studyHours('/study-hours'),
  levelCheck('/placement/level-check'),
  profile('/profile');

  const NovaOpenRoute(this.path);

  /// The same as the AppRoutes constant.
  final String path;

  /// Null for anything that is not one of the three screens.
  static NovaOpenRoute? fromApi(Object? value) {
    for (final route in values) {
      if (route.path == value) return route;
    }
    return null;
  }
}

/// What an empty chat starts with: questions to tap, and Nova's own first
/// message (null when there is none: the usual greeting stays).
class NovaStarterEntity {
  final List<String> suggestions;
  final String? opening;

  const NovaStarterEntity({this.suggestions = const [], this.opening});
}

// ── Unified Chat Message Entity ──────────────────────────────────────────────
class ChatMessageEntity {
  final String id;
  final MessageRole role;
  final String content;
  final DateTime timestamp;
  final MessageStatus status;
  final String? errorMessage;
  final NovaResponseType responseType;
  final dynamic
  structuredData; // QuizEntity | StudyPlanEntity | FlashcardEntity | PracticeProblemEntity
  final List<String> suggestions;
  // Set only when this turn proposed one or more facts to remember
  // (spec §5) - groups them for a single batched confirm/reject.
  final String? proposalTurnId;
  final List<ProposalSummaryEntity> pendingProposals;
  // An error reply that can be retried: the chat shows "Try again" under it.
  final bool canRetry;
  // The one screen this reply offers to open, if any.
  final NovaOpenRoute? open;

  const ChatMessageEntity({
    required this.id,
    required this.role,
    required this.content,
    required this.timestamp,
    this.status = MessageStatus.sent,
    this.errorMessage,
    this.responseType = NovaResponseType.chat,
    this.structuredData,
    this.suggestions = const [],
    this.proposalTurnId,
    this.pendingProposals = const [],
    this.canRetry = false,
    this.open,
  });

  bool get isUser => role == MessageRole.user;
  bool get isAssistant => role == MessageRole.assistant;

  ChatMessageEntity copyWith({
    String? id,
    MessageRole? role,
    String? content,
    DateTime? timestamp,
    MessageStatus? status,
    String? errorMessage,
    NovaResponseType? responseType,
    dynamic structuredData,
    List<String>? suggestions,
    String? proposalTurnId,
    List<ProposalSummaryEntity>? pendingProposals,
    bool? canRetry,
    NovaOpenRoute? open,
  }) {
    return ChatMessageEntity(
      id: id ?? this.id,
      role: role ?? this.role,
      content: content ?? this.content,
      timestamp: timestamp ?? this.timestamp,
      status: status ?? this.status,
      errorMessage: errorMessage ?? this.errorMessage,
      responseType: responseType ?? this.responseType,
      structuredData: structuredData ?? this.structuredData,
      suggestions: suggestions ?? this.suggestions,
      proposalTurnId: proposalTurnId ?? this.proposalTurnId,
      pendingProposals: pendingProposals ?? this.pendingProposals,
      canRetry: canRetry ?? this.canRetry,
      open: open ?? this.open,
    );
  }
}
