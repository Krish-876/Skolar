import 'package:Skolar/features/nova_chat/domain/entities/chat_message_entity.dart';
import 'package:Skolar/features/nova_chat/domain/entities/proposal_entity.dart';
import 'package:Skolar/features/nova_chat/domain/entities/study_plan_entity.dart';

/// The saved chat: messages oldest first, and the proposal state of every
/// turn that proposed something.
class ChatHistoryEntity {
  final List<ChatMessageEntity> messages;
  final Map<String, ProposalTurnStatus> proposalTurnStatus;

  const ChatHistoryEntity({
    this.messages = const [],
    this.proposalTurnStatus = const {},
  });
}

abstract class INovaChatRepository {
  Future<ChatMessageEntity> sendMessage({
    required String userId,
    required String question,
  });

  Future<StudyPlanEntity> generateStudyPlan({
    required String userId,
    String triggerType = 'full_pass',
    String? question,
  });

  /// The saved chat, oldest first, with each proposed turn's real state.
  /// Throws when it cannot be loaded.
  Future<ChatHistoryEntity> loadHistory({required String userId});

  /// Deletes the saved chat on the server. Throws when it fails.
  Future<void> clearHistory({required String userId});

  Future<Map<String, dynamic>> getStudentFacts({required String userId});

  /// What to show in an empty chat.
  Future<NovaStarterEntity> getStarter({required String userId});

  Future<bool> checkBackendHealth();

  Future<List<PendingProposalEntity>> getPendingProposals({
    required String userId,
  });

  Future<ProposalResolutionEntity> confirmProposal({
    required String userId,
    required String proposalId,
  });

  Future<ProposalResolutionEntity> rejectProposal({
    required String userId,
    required String proposalId,
  });

  Future<List<ProposalResolutionEntity>> confirmProposalTurn({
    required String userId,
    required String turnId,
  });

  Future<List<ProposalResolutionEntity>> rejectProposalTurn({
    required String userId,
    required String turnId,
  });
}
