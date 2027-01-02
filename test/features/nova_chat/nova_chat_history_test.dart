import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/features/nova_chat/data/datasources/nova_chat_remote_datasource.dart';
import 'package:Skolar/features/nova_chat/data/models/chat_history_dto.dart';
import 'package:Skolar/features/nova_chat/domain/entities/chat_message_entity.dart';
import 'package:Skolar/features/nova_chat/domain/entities/proposal_entity.dart';
import 'package:Skolar/features/nova_chat/domain/entities/study_plan_entity.dart';
import 'package:Skolar/features/nova_chat/domain/repositories/i_nova_chat_repository.dart';
import 'package:Skolar/features/nova_chat/presentation/providers/nova_chat_provider.dart';

Map<String, dynamic> _msg(
  String id,
  String role,
  String content, {
  String type = 'chat',
  Map<String, dynamic>? data,
  List<Map<String, dynamic>> proposals = const [],
  String turn = 't1',
}) => {
  'id': id,
  'turn_id': turn,
  'role': role,
  'content': content,
  'type': type,
  'data': data,
  'created_at': '2026-12-24T10:00:00+00:00',
  'proposals': proposals,
};

Map<String, dynamic> _proposal(
  String id,
  String status, {
  String turn = 't1',
}) => {
  'id': id,
  'turn_id': turn,
  'kind': 'standing_flag',
  'summary': 'Remember: buffer DBMS',
  'status': status,
};

void main() {
  group('history rebuild', () {
    test('rebuilds every card type', () {
      final page = ChatHistoryPageDto.fromJson({
        'messages': [
          _msg('1', 'user', 'plan my day'),
          _msg(
            '2',
            'assistant',
            'Exams first',
            type: 'plan',
            data: {
              'summary': 'Exams first',
              'items': [
                {
                  'priority': 1,
                  'subject': 'DBMS',
                  'task': 'revise normalization',
                  'reason': 'midsem',
                },
              ],
            },
          ),
          _msg(
            '3',
            'assistant',
            'Quiz time',
            type: 'quiz',
            data: {
              'title': 'Joins',
              'questions': [
                {
                  'question': 'Which join?',
                  'options': ['A', 'B', 'C', 'D'],
                  'correct_index': 1,
                  'explanation': 'Because',
                },
              ],
            },
          ),
          _msg(
            '4',
            'assistant',
            'Cards',
            type: 'flashcard',
            data: {
              'title': 'Deck',
              'cards': [
                {'front': 'BCNF', 'back': 'Boyce-Codd'},
              ],
            },
          ),
          _msg(
            '5',
            'assistant',
            'Try this',
            type: 'practice_problem',
            data: {
              'title': 'Paging',
              'topic': 'OS',
              'difficulty': 'Hard',
              'problem_statement': 'Compute',
              'hints': ['Think'],
              'solution': '42',
            },
          ),
          _msg('6', 'assistant', 'Plain answer'),
        ],
        'has_more': false,
      });
      final m = page.messages.map((d) => d.toEntity()).toList();
      expect(m[0].role, MessageRole.user);
      expect(m[0].content, 'plan my day');
      expect(m[1].responseType, NovaResponseType.plan);
      final plan = m[1].structuredData as StudyPlanEntity;
      expect(plan.items.single.task, 'revise normalization');
      expect(m[2].responseType, NovaResponseType.quiz);
      expect(
        (m[2].structuredData as QuizEntity).questions.single.correctIndex,
        1,
      );
      expect(m[3].responseType, NovaResponseType.flashcard);
      expect(
        (m[3].structuredData as FlashcardEntity).cards.single.front,
        'BCNF',
      );
      expect(m[4].responseType, NovaResponseType.practiceProblem);
      expect((m[4].structuredData as PracticeProblemEntity).solution, '42');
      expect(m[5].responseType, NovaResponseType.chat);
      expect(m[5].structuredData, isNull);
      expect(m.map((e) => e.id).toSet().length, 6);
    });

    test('a payload that no longer parses falls back to text', () {
      final dto = ChatHistoryMessageDto.fromJson(
        _msg(
          '1',
          'assistant',
          'Old quiz',
          type: 'quiz',
          data: {
            'questions': ['not a map'],
          },
        ),
      );
      final e = dto.toEntity();
      expect(e.content, 'Old quiz');
      expect(e.responseType, NovaResponseType.chat);
    });

    test('proposal cards get their real state', () {
      ProposalTurnStatus? status(List<String> states) =>
          ChatHistoryMessageDto.fromJson(
            _msg(
              '1',
              'assistant',
              'ok',
              proposals: [
                for (var i = 0; i < states.length; i++)
                  _proposal('p$i', states[i]),
              ],
            ),
          ).proposalTurnStatus;
      expect(status(['pending']), ProposalTurnStatus.pending);
      expect(status(['confirmed']), ProposalTurnStatus.confirmed);
      expect(status(['rejected']), ProposalTurnStatus.rejected);
      expect(status(['confirmed', 'pending']), ProposalTurnStatus.pending);
      expect(status([]), isNull);

      final e = ChatHistoryMessageDto.fromJson(
        _msg('1', 'assistant', 'ok', proposals: [_proposal('p1', 'pending')]),
      ).toEntity();
      expect(e.proposalTurnId, 't1');
      expect(e.pendingProposals.single.id, 'p1');
    });
  });

  group('notifier', () {
    test('shows the saved chat after the welcome message', () async {
      final repo = _FakeRepo()
        ..history = ChatHistoryEntity(
          messages: [
            _user('q'),
            _assistant('a', turnId: 't9'),
          ],
          proposalTurnStatus: const {'t9': ProposalTurnStatus.confirmed},
        );
      final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
      addTearDown(n.dispose);
      await _settle();
      expect(n.state.messages.map((m) => m.content).skip(1), ['q', 'a']);
      expect(n.state.statusForTurn('t9'), ProposalTurnStatus.confirmed);
      expect(n.state.hasSavedHistory, isTrue);
    });

    test('a failed history load leaves a working chat', () async {
      final repo = _FakeRepo()..historyError = Exception('down');
      final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
      addTearDown(n.dispose);
      await _settle();
      expect(n.state.messages, hasLength(1)); // the welcome message
      expect(n.state.isLoadingHistory, isFalse);
      await n.sendMessage('hello');
      expect(n.state.messages.last.content, 'I can help with that.');
      expect(n.state.messages.last.status, MessageStatus.sent);
    });

    test(
      'clear chat clears the screen only when the delete succeeds',
      () async {
        final repo = _FakeRepo()
          ..history = ChatHistoryEntity(
            messages: [_user('q'), _assistant('a')],
          );
        final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
        addTearDown(n.dispose);
        await _settle();

        repo.clearError = Exception('down');
        expect(await n.clearChat(), isFalse);
        expect(n.state.messages, hasLength(3));
        expect(n.state.errorMessage, isNotNull);

        repo.clearError = null;
        expect(await n.clearChat(), isTrue);
        expect(repo.clearCalls, 2);
        expect(n.state.messages, hasLength(1));
        expect(n.state.messages.single.isUser, isFalse);
      },
    );

    test(
      'a reply still in flight when the chat is cleared is dropped',
      () async {
        final repo = _FakeRepo();
        final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
        addTearDown(n.dispose);
        await _settle();
        repo.reply = Completer<ChatMessageEntity>();
        final sending = n.sendMessage('slow question');
        await _settle();
        expect(await n.clearChat(), isTrue);
        repo.reply!.complete(_assistant('late answer'));
        await sending;
        expect(
          n.state.messages.map((m) => m.content),
          isNot(contains('late answer')),
        );
        expect(n.state.messages, hasLength(1));
      },
    );

    test(
      'nothing is sent or planned while the chat is being cleared',
      () async {
        final repo = _FakeRepo()..clearGate = Completer<void>();
        final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
        addTearDown(n.dispose);
        await _settle();
        final clearing = n.clearChat();
        expect(n.state.isClearing, isTrue);
        final before = n.state.messages.length;

        await n.sendMessage('a question');
        await n.sendMessage("What's my study plan?");
        await n.generateStudyPlan(directPrompt: 'plan my day');
        expect(repo.sendCalls, 0);
        expect(repo.planCalls, 0);
        expect(n.state.messages, hasLength(before));
        expect(n.state.isThinking, isFalse);

        repo.clearGate!.complete();
        expect(await clearing, isTrue);
        expect(n.state.isClearing, isFalse);
        await n.sendMessage('after the clear');
        expect(repo.sendCalls, 1);
      },
    );

    test('an expired session while clearing resets isClearing', () async {
      final repo = _FakeRepo()
        ..history = ChatHistoryEntity(messages: [_user('q'), _assistant('a')])
        ..clearError = Exception('Please sign in again.');
      final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
      addTearDown(n.dispose);
      await _settle();
      expect(await n.clearChat(), isFalse);
      expect(n.state.isClearing, isFalse);
      expect(n.state.isSignedOut, isTrue);
      expect(n.state.messages, hasLength(3)); // nothing was deleted
    });

    test('no suggestions call when a saved chat exists', () async {
      final repo = _FakeRepo()
        ..history = ChatHistoryEntity(messages: [_user('q'), _assistant('a')]);
      final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
      addTearDown(n.dispose);
      await _settle();
      await _settle();
      expect(repo.suggestionCalls, 0);
    });

    test(
      'suggestions are asked for with no history or a failed load',
      () async {
        for (final failing in [false, true]) {
          final repo = _FakeRepo();
          if (failing) repo.historyError = Exception('down');
          final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
          addTearDown(n.dispose);
          await _settle();
          await _settle();
          expect(repo.suggestionCalls, 1);
          expect(n.state.suggestions, ['Start']);
        }
      },
    );

    test('the welcome message says what Nova really sees', () async {
      final n = NovaChatNotifier(_FakeRepo(), currentUserId: () => 'user-a');
      addTearDown(n.dispose);
      final welcome = n.state.messages.first.content;
      expect(welcome, contains('subjects, exams, tasks and focus time'));
      expect(welcome.toLowerCase(), isNot(contains('telemetry')));
      expect(welcome.toLowerCase(), isNot(contains('real-time')));
    });

    test('the daily limit shows a clear, friendly message', () async {
      final repo = _FakeRepo()..sendError = const NovaLimitReachedException();
      final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
      addTearDown(n.dispose);
      await _settle();
      await n.sendMessage('hello');
      expect(n.state.messages.last.content, NovaLimitReachedException.message);
      expect(n.state.messages.last.content, isNot(contains('Could not')));

      repo.planResult = const StudyPlanEntity(
        items: [],
        stale: true,
        rateLimited: true,
      );
      await n.sendMessage("What's my study plan?");
      expect(n.state.messages.last.content, NovaLimitReachedException.message);
      expect(n.state.messages.last.responseType, NovaResponseType.chat);
    });

    test('fallback suggestions suit any student', () {
      final all = novaFallbackSuggestions.join(' ').toLowerCase();
      expect(all, isNot(contains('quantum')));
      expect(all, isNot(contains('thermodynamics')));
      expect(novaFallbackSuggestions, hasLength(4));
    });

    test('plan requests send the student text as the question', () async {
      final repo = _FakeRepo();
      final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
      addTearDown(n.dispose);
      await _settle();
      await n.sendMessage('What should I study today?');
      expect(repo.planQuestion, 'What should I study today?');
      expect(n.state.messages.last.responseType, NovaResponseType.plan);
    });
  });
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

ChatMessageEntity _user(String text) => ChatMessageEntity(
  id: 'u-$text',
  role: MessageRole.user,
  content: text,
  timestamp: DateTime(2026),
);

ChatMessageEntity _assistant(String text, {String? turnId}) =>
    ChatMessageEntity(
      id: 'a-$text',
      role: MessageRole.assistant,
      content: text,
      timestamp: DateTime(2026),
      proposalTurnId: turnId,
    );

class _FakeRepo implements INovaChatRepository {
  ChatHistoryEntity history = const ChatHistoryEntity();
  Object? historyError;
  Object? clearError;
  int clearCalls = 0;
  String? planQuestion;
  Completer<ChatMessageEntity>? reply;

  @override
  Future<ChatHistoryEntity> loadHistory({required String userId}) async {
    if (historyError != null) throw historyError!;
    return history;
  }

  @override
  Future<void> clearHistory({required String userId}) async {
    clearCalls++;
    if (clearGate != null) await clearGate!.future;
    if (clearError != null) throw clearError!;
  }

  Completer<void>? clearGate;
  int sendCalls = 0;
  int planCalls = 0;

  @override
  Future<ChatMessageEntity> sendMessage({
    required String userId,
    required String question,
  }) async {
    sendCalls++;
    if (sendError != null) throw sendError!;
    if (reply != null) return reply!.future;
    return _assistant('I can help with that.');
  }

  @override
  Future<StudyPlanEntity> generateStudyPlan({
    required String userId,
    String triggerType = 'full_pass',
    String? question,
  }) async {
    planCalls++;
    planQuestion = question;
    return planResult;
  }

  int suggestionCalls = 0;
  Object? sendError;
  StudyPlanEntity planResult = const StudyPlanEntity(
    items: [],
    summary: 'Plan',
  );

  @override
  Future<NovaStarterEntity> getStarter({required String userId}) async {
    suggestionCalls++;
    return const NovaStarterEntity(suggestions: ['Start']);
  }

  @override
  Future<bool> checkBackendHealth() async => true;

  @override
  Future<Map<String, dynamic>> getStudentFacts({
    required String userId,
  }) async => const {};

  @override
  Future<List<PendingProposalEntity>> getPendingProposals({
    required String userId,
  }) async => const [];

  @override
  Future<ProposalResolutionEntity> confirmProposal({
    required String userId,
    required String proposalId,
  }) => throw UnimplementedError();

  @override
  Future<ProposalResolutionEntity> rejectProposal({
    required String userId,
    required String proposalId,
  }) => throw UnimplementedError();

  @override
  Future<List<ProposalResolutionEntity>> confirmProposalTurn({
    required String userId,
    required String turnId,
  }) async => const [];

  @override
  Future<List<ProposalResolutionEntity>> rejectProposalTurn({
    required String userId,
    required String turnId,
  }) async => const [];
}
