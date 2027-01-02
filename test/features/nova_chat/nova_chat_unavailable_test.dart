import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:Skolar/features/nova_chat/data/datasources/nova_chat_remote_datasource.dart';
import 'package:Skolar/features/nova_chat/domain/entities/chat_message_entity.dart';
import 'package:Skolar/features/nova_chat/domain/entities/proposal_entity.dart';
import 'package:Skolar/features/nova_chat/domain/entities/study_plan_entity.dart';
import 'package:Skolar/features/nova_chat/domain/repositories/i_nova_chat_repository.dart';
import 'package:Skolar/features/nova_chat/presentation/providers/nova_chat_provider.dart';
import 'package:Skolar/features/nova_chat/presentation/widgets/nova_chat_bubble.dart';

const _down = NovaUnavailableException(NovaUnavailableKind.down);

DioException _dio(DioExceptionType type, {int? status}) {
  final options = RequestOptions(path: '/chat/user-a');
  return DioException(
    requestOptions: options,
    type: type,
    response: status == null
        ? null
        : Response<dynamic>(requestOptions: options, statusCode: status),
  );
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

List<ChatMessageEntity> _errors(NovaChatNotifier n) =>
    n.state.messages.where((m) => m.status == MessageStatus.error).toList();

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  group('novaUnavailableFrom', () {
    test('timeouts mean slow', () {
      for (final type in [
        DioExceptionType.connectionTimeout,
        DioExceptionType.sendTimeout,
        DioExceptionType.receiveTimeout,
      ]) {
        expect(novaUnavailableFrom(_dio(type))?.kind, NovaUnavailableKind.slow);
      }
    });

    test('no connection means unreachable', () {
      expect(
        novaUnavailableFrom(_dio(DioExceptionType.connectionError))?.kind,
        NovaUnavailableKind.unreachable,
      );
      expect(
        novaUnavailableFrom(_dio(DioExceptionType.unknown))?.kind,
        NovaUnavailableKind.unreachable,
      );
    });

    test('a 5xx from the server or its host means down', () {
      for (final status in [500, 502, 503, 504]) {
        expect(
          novaUnavailableFrom(
            _dio(DioExceptionType.badResponse, status: status),
          )?.kind,
          NovaUnavailableKind.down,
        );
      }
    });

    test('a 4xx is not an outage', () {
      for (final status in [400, 401, 403, 422, 429]) {
        expect(
          novaUnavailableFrom(
            _dio(DioExceptionType.badResponse, status: status),
          ),
          isNull,
        );
      }
    });

    test('messages are plain: no URLs, server names or tooling', () {
      for (final kind in NovaUnavailableKind.values) {
        final m = NovaUnavailableException(kind).message;
        expect(m, contains('Nova'));
        expect(m, contains('try again'));
        for (final word in ['http', 'uvicorn', 'adb', 'backend', 'Exception']) {
          expect(m, isNot(contains(word)));
        }
      }
    });
  });

  group('chat when the server is down or slow', () {
    test('says so plainly and offers to try again', () async {
      final repo = _FakeRepo()..sendFailure = _down;
      final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
      addTearDown(n.dispose);
      await _settle();

      await n.sendMessage('Explain deadlocks');

      final error = _errors(n).single;
      expect(error.content, _down.message);
      expect(error.canRetry, isTrue);
      expect(n.state.isBackendOnline, isFalse);
      expect(n.state.isThinking, isFalse);
    });

    test(
      'try again resends the question once and replaces the error',
      () async {
        final repo = _FakeRepo()..sendFailure = _down;
        final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
        addTearDown(n.dispose);
        await _settle();
        await n.sendMessage('Explain deadlocks');
        final errorId = _errors(n).single.id;

        repo.sendFailure = null;
        await n.retry(errorId);

        expect(repo.sentQuestions, ['Explain deadlocks', 'Explain deadlocks']);
        expect(_errors(n), isEmpty);
        final users = n.state.messages.where((m) => m.isUser).toList();
        expect(users.map((m) => m.content), ['Explain deadlocks']);
        expect(n.state.messages.last.content, 'I can help with that.');
        expect(n.state.isBackendOnline, isTrue);
      },
    );

    test('a retry that fails again shows one new error to retry', () async {
      final repo = _FakeRepo()
        ..sendFailure = const NovaUnavailableException(
          NovaUnavailableKind.slow,
        );
      final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
      addTearDown(n.dispose);
      await _settle();
      await n.sendMessage('Explain deadlocks');
      final first = _errors(n).single.id;

      await n.retry(first);
      await n.retry(first); // the old button does nothing now

      expect(repo.sentQuestions, hasLength(2));
      final errors = _errors(n);
      expect(errors, hasLength(1));
      expect(errors.single.id, isNot(first));
      expect(errors.single.canRetry, isTrue);
    });

    test('any other failure is plain too, with no server details', () async {
      final repo = _FakeRepo()
        ..sendFailure = Exception('Nova Error (Chat generation failed. id 42)');
      final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
      addTearDown(n.dispose);
      await _settle();
      await n.sendMessage('Explain deadlocks');

      final error = _errors(n).single;
      expect(
        error.content,
        "Nova couldn't answer that this time. Please try again.",
      );
      expect(error.canRetry, isTrue);
      expect(n.state.isBackendOnline, isTrue); // the server did answer
    });

    test('the AI limit message offers no retry', () async {
      final repo = _FakeRepo()..sendFailure = const NovaLimitReachedException();
      final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
      addTearDown(n.dispose);
      await _settle();
      await n.sendMessage('Explain deadlocks');

      final error = _errors(n).single;
      expect(error.content, NovaLimitReachedException.message);
      expect(error.canRetry, isFalse);
    });

    test('a study plan that fails can be made again', () async {
      final repo = _FakeRepo()..planFailure = _down;
      final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
      addTearDown(n.dispose);
      await _settle();

      await n.sendMessage("What's my study plan?");
      final error = _errors(n).single;
      expect(error.content, _down.message);
      expect(error.canRetry, isTrue);

      repo.planFailure = null;
      await n.retry(error.id);

      expect(repo.planQuestions, [
        "What's my study plan?",
        "What's my study plan?",
      ]);
      expect(_errors(n), isEmpty);
      expect(n.state.messages.where((m) => m.isUser), hasLength(1));
      expect(n.state.messages.last.responseType, NovaResponseType.plan);
    });

    test(
      'a plan asked for without a question is retried the same way',
      () async {
        final repo = _FakeRepo()..planFailure = _down;
        final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
        addTearDown(n.dispose);
        await _settle();

        await n.generateStudyPlan();
        repo.planFailure = null;
        await n.retry(_errors(n).single.id);

        expect(repo.planQuestions, [null, null]);
        expect(_errors(n), isEmpty);
      },
    );

    test('a retry while signed out keeps the question on screen', () async {
      String? userId = 'user-a';
      final repo = _FakeRepo()..sendFailure = _down;
      final n = NovaChatNotifier(repo, currentUserId: () => userId);
      addTearDown(n.dispose);
      await _settle();
      await n.sendMessage('Explain deadlocks');
      final errorId = _errors(n).single.id;

      userId = null;
      await n.retry(errorId);

      expect(n.state.isSignedOut, isTrue);
      expect(n.state.messages.where((m) => m.isUser), hasLength(1));
      expect(_errors(n).single.id, errorId);
      expect(repo.sentQuestions, hasLength(1));
    });

    test('clearing the chat drops pending retries', () async {
      final repo = _FakeRepo()..sendFailure = _down;
      final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
      addTearDown(n.dispose);
      await _settle();
      await n.sendMessage('Explain deadlocks');
      final errorId = _errors(n).single.id;

      expect(await n.clearChat(), isTrue);
      await n.retry(errorId);

      expect(repo.sentQuestions, hasLength(1));
    });
  });

  testWidgets('the error bubble shows Try again, which resends', (
    tester,
  ) async {
    final repo = _FakeRepo()..sendFailure = _down;
    late NovaChatNotifier notifier;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          novaChatProvider.overrideWith((ref) {
            return notifier = NovaChatNotifier(
              repo,
              currentUserId: () => 'user-a',
            );
          }),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                final messages = ref.watch(novaChatProvider).messages;
                return ListView(
                  children: [
                    for (final m in messages)
                      NovaChatBubble(key: ValueKey(m.id), message: m),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await notifier.sendMessage('Explain deadlocks');
    await tester.pumpAndSettle();
    expect(find.text(_down.message), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);

    repo.sendFailure = null;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(repo.sentQuestions, hasLength(2));
    expect(find.text('Try again'), findsNothing);
    expect(find.text('I can help with that.'), findsOneWidget);
  });
}

class _FakeRepo implements INovaChatRepository {
  Object? sendFailure;
  Object? planFailure;
  final sentQuestions = <String>[];
  final planQuestions = <String?>[];

  @override
  Future<ChatMessageEntity> sendMessage({
    required String userId,
    required String question,
  }) async {
    sentQuestions.add(question);
    final failure = sendFailure;
    if (failure != null) throw failure;
    return ChatMessageEntity(
      id: 'reply-${sentQuestions.length}',
      role: MessageRole.assistant,
      content: 'I can help with that.',
      timestamp: DateTime.now(),
    );
  }

  @override
  Future<StudyPlanEntity> generateStudyPlan({
    required String userId,
    String triggerType = 'full_pass',
    String? question,
  }) async {
    planQuestions.add(question);
    final failure = planFailure;
    if (failure != null) throw failure;
    return const StudyPlanEntity(items: [], summary: 'Your plan');
  }

  @override
  Future<ChatHistoryEntity> loadHistory({required String userId}) async =>
      const ChatHistoryEntity();

  @override
  Future<void> clearHistory({required String userId}) async {}

  @override
  Future<Map<String, dynamic>> getStudentFacts({
    required String userId,
  }) async => const {};

  @override
  Future<NovaStarterEntity> getStarter({required String userId}) async =>
      const NovaStarterEntity();

  @override
  Future<bool> checkBackendHealth() async => true;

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
  }) => throw UnimplementedError();

  @override
  Future<List<ProposalResolutionEntity>> rejectProposalTurn({
    required String userId,
    required String turnId,
  }) => throw UnimplementedError();
}
