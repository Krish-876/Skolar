import 'package:uuid/uuid.dart';
import 'package:Skolar/features/nova_chat/data/datasources/nova_chat_remote_datasource.dart';
import 'package:Skolar/features/nova_chat/domain/entities/chat_message_entity.dart';
import 'package:Skolar/features/nova_chat/domain/entities/proposal_entity.dart';
import 'package:Skolar/features/nova_chat/domain/entities/study_plan_entity.dart';
import 'package:Skolar/features/nova_chat/domain/repositories/i_nova_chat_repository.dart';

class NovaChatRepositoryImpl implements INovaChatRepository {
  final INovaChatRemoteDatasource _remoteDatasource;
  final Uuid _uuid;

  NovaChatRepositoryImpl({
    INovaChatRemoteDatasource? remoteDatasource,
    Uuid? uuid,
  }) : _remoteDatasource = remoteDatasource ?? NovaChatRemoteDatasource(),
       _uuid = uuid ?? const Uuid();

  @override
  Future<ChatMessageEntity> sendMessage({
    required String userId,
    required String question,
  }) async {
    final responseDto = await _remoteDatasource.sendMessage(
      userId: userId,
      question: question,
    );

    return responseDto.toEntity(id: _uuid.v4());
  }

  @override
  Future<StudyPlanEntity> generateStudyPlan({
    required String userId,
    String triggerType = 'full_pass',
    String? question,
  }) async {
    final planDto = await _remoteDatasource.runReasoning(
      userId: userId,
      triggerType: triggerType,
      question: question,
    );
    return planDto.toEntity();
  }

  @override
  Future<ChatHistoryEntity> loadHistory({required String userId}) async {
    final page = await _remoteDatasource.getHistory(userId: userId);
    final statuses = <String, ProposalTurnStatus>{};
    final messages = <ChatMessageEntity>[];
    for (final m in page.messages) {
      messages.add(m.toEntity());
      final status = m.proposalTurnStatus;
      if (status != null) statuses[m.turnId] = status;
    }
    return ChatHistoryEntity(messages: messages, proposalTurnStatus: statuses);
  }

  @override
  Future<void> clearHistory({required String userId}) =>
      _remoteDatasource.deleteHistory(userId: userId);

  @override
  Future<Map<String, dynamic>> getStudentFacts({required String userId}) async {
    return _remoteDatasource.getFacts(userId: userId);
  }

  @override
  Future<List<String>> getInitialSuggestions({required String userId}) async {
    return _remoteDatasource.getInitialSuggestions(userId: userId);
  }

  @override
  Future<bool> checkBackendHealth() async {
    return _remoteDatasource.checkHealth();
  }

  @override
  Future<List<PendingProposalEntity>> getPendingProposals({
    required String userId,
  }) async {
    final dtos = await _remoteDatasource.getPendingProposals(userId: userId);
    return dtos.map((d) => d.toPendingEntity()).toList();
  }

  @override
  Future<ProposalResolutionEntity> confirmProposal({
    required String userId,
    required String proposalId,
  }) async {
    final dto = await _remoteDatasource.confirmProposal(
      userId: userId,
      proposalId: proposalId,
    );
    return dto.toEntity();
  }

  @override
  Future<ProposalResolutionEntity> rejectProposal({
    required String userId,
    required String proposalId,
  }) async {
    final dto = await _remoteDatasource.rejectProposal(
      userId: userId,
      proposalId: proposalId,
    );
    return dto.toEntity();
  }

  @override
  Future<List<ProposalResolutionEntity>> confirmProposalTurn({
    required String userId,
    required String turnId,
  }) async {
    final dtos = await _remoteDatasource.confirmProposalTurn(
      userId: userId,
      turnId: turnId,
    );
    return dtos.map((d) => d.toEntity()).toList();
  }

  @override
  Future<List<ProposalResolutionEntity>> rejectProposalTurn({
    required String userId,
    required String turnId,
  }) async {
    final dtos = await _remoteDatasource.rejectProposalTurn(
      userId: userId,
      turnId: turnId,
    );
    return dtos.map((d) => d.toEntity()).toList();
  }
}
