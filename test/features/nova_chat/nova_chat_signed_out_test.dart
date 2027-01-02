import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/features/nova_chat/domain/entities/chat_message_entity.dart';
import 'package:Skolar/features/nova_chat/domain/entities/proposal_entity.dart';
import 'package:Skolar/features/nova_chat/domain/entities/study_plan_entity.dart';
import 'package:Skolar/features/nova_chat/domain/repositories/i_nova_chat_repository.dart';
import 'package:Skolar/features/nova_chat/presentation/providers/nova_chat_provider.dart';

void main() {
  test(
    'does not call Nova and exposes signed-out state without a user',
    () async {
      final repository = _RecordingNovaRepository();
      final notifier = NovaChatNotifier(repository, currentUserId: () => null);
      addTearDown(notifier.dispose);

      await notifier.sendMessage('Can you help me study?');

      expect(notifier.state.isSignedOut, isTrue);
      expect(notifier.state.errorMessage, 'Please sign in again.');
      expect(repository.backendCalls, 0);
      expect(
        notifier.state.messages.where(
          (message) => message.role == MessageRole.user,
        ),
        isEmpty,
      );
    },
  );

  test(
    'clears signed-out state after a later authenticated request succeeds',
    () async {
      String? userId;
      final repository = _RecordingNovaRepository();
      final notifier = NovaChatNotifier(
        repository,
        currentUserId: () => userId,
      );
      addTearDown(notifier.dispose);

      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.isSignedOut, isTrue);

      userId = 'user-a';
      await notifier.sendMessage('Can you help me study?');

      expect(notifier.state.isSignedOut, isFalse);
      expect(notifier.state.errorMessage, isNull);
    },
  );

  test('keeps signed-out state when the recovery request fails', () async {
    String? userId;
    final repository = _RecordingNovaRepository();
    final notifier = NovaChatNotifier(repository, currentUserId: () => userId);
    addTearDown(notifier.dispose);

    await Future<void>.delayed(Duration.zero);
    userId = 'user-a';
    repository.sendMessageFailure = Exception('Please sign in again.');
    await notifier.sendMessage('Can you help me study?');

    expect(notifier.state.isSignedOut, isTrue);
    expect(notifier.state.errorMessage, 'Please sign in again.');
  });
}

class _RecordingNovaRepository implements INovaChatRepository {
  int backendCalls = 0;
  Object? sendMessageFailure;

  @override
  Future<NovaStarterEntity> getStarter({required String userId}) async {
    backendCalls++;
    return const NovaStarterEntity();
  }

  @override
  Future<bool> checkBackendHealth() async {
    backendCalls++;
    return true;
  }

  @override
  Future<ChatMessageEntity> sendMessage({
    required String userId,
    required String question,
  }) async {
    backendCalls++;
    final failure = sendMessageFailure;
    if (failure != null) throw failure;
    return ChatMessageEntity(
      id: 'assistant-message',
      role: MessageRole.assistant,
      content: 'I can help with that.',
      timestamp: DateTime.now(),
      status: MessageStatus.sent,
    );
  }

  @override
  Future<StudyPlanEntity> generateStudyPlan({
    required String userId,
    String triggerType = 'full_pass',
    String? question,
  }) async {
    backendCalls++;
    throw UnimplementedError();
  }

  @override
  Future<ChatHistoryEntity> loadHistory({required String userId}) async {
    backendCalls++;
    return const ChatHistoryEntity();
  }

  @override
  Future<void> clearHistory({required String userId}) async {
    backendCalls++;
  }

  @override
  Future<Map<String, dynamic>> getStudentFacts({required String userId}) async {
    backendCalls++;
    return const {};
  }

  @override
  Future<List<PendingProposalEntity>> getPendingProposals({
    required String userId,
  }) async {
    backendCalls++;
    return const [];
  }

  @override
  Future<ProposalResolutionEntity> confirmProposal({
    required String userId,
    required String proposalId,
  }) async {
    backendCalls++;
    throw UnimplementedError();
  }

  @override
  Future<ProposalResolutionEntity> rejectProposal({
    required String userId,
    required String proposalId,
  }) async {
    backendCalls++;
    throw UnimplementedError();
  }

  @override
  Future<List<ProposalResolutionEntity>> confirmProposalTurn({
    required String userId,
    required String turnId,
  }) async {
    backendCalls++;
    return const [];
  }

  @override
  Future<List<ProposalResolutionEntity>> rejectProposalTurn({
    required String userId,
    required String turnId,
  }) async {
    backendCalls++;
    return const [];
  }
}
