import 'dart:async';

import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/nova_chat/data/datasources/nova_chat_remote_datasource.dart';
import 'package:Skolar/features/nova_chat/data/models/chat_message_dto.dart';
import 'package:Skolar/features/nova_chat/domain/entities/chat_message_entity.dart';
import 'package:Skolar/features/nova_chat/domain/repositories/i_nova_chat_repository.dart';
import 'package:Skolar/features/nova_chat/presentation/providers/nova_chat_provider.dart';
import 'package:Skolar/features/nova_chat/presentation/widgets/nova_chat_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

const _opening =
    'I can help you plan college and placements. How would you describe '
    'where you are right now with both?';

ChatMessageEntity _reply(Object? open) => NovaChatResponseDto.fromJson({
  'type': 'chat',
  'message': 'How many hours can you study on each day?',
  'open': open,
}).toEntity(id: 'm1');

void main() {
  group('the open button', () {
    for (final route in NovaOpenRoute.values) {
      testWidgets('goes to ${route.path}', (tester) async {
        await _pumpBubble(tester, _reply(route.path));
        final button = find.byKey(const Key('nova-open-screen'));
        expect(button, findsOneWidget);
        expect(find.text(openRouteLabel(route)), findsOneWidget);
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(find.text('at ${route.path}'), findsOneWidget);
      });
    }

    for (final open in <Object?>[
      null,
      '',
      '/settings',
      '/study-hours/../settings',
      'https://example.com',
      7,
      ['/study-hours'],
    ]) {
      testWidgets('is not shown for $open', (tester) async {
        final message = _reply(open);
        expect(message.open, isNull);
        await _pumpBubble(tester, message);
        expect(find.textContaining('How many hours'), findsOneWidget);
        expect(find.byKey(const Key('nova-open-screen')), findsNothing);
      });
    }

    test('offers exactly the three screens the server may name', () {
      expect(NovaOpenRoute.values.map((r) => r.path), [
        AppRoutes.studyHours,
        AppRoutes.levelCheck,
        AppRoutes.profile,
      ]);
    });
  });

  group("Nova's first message", () {
    test('takes the place of the welcome in an empty chat', () async {
      final n = _notifier(_Repo(opening: _opening));
      await _settle();
      expect(n.state.hasOpening, isTrue);
      expect(n.state.messages.single.content, _opening);
      expect(n.state.messages.single.isAssistant, isTrue);
      expect(n.state.suggestions, ['Start']);
    });

    test('none written: the greeting stays', () async {
      final n = _notifier(_Repo());
      await _settle();
      expect(n.state.hasOpening, isFalse);
      expect(n.state.messages.single.content, contains('**Nova**'));
    });

    test('a saved chat gets no new message from Nova', () async {
      final repo = _Repo(
        opening: _opening,
        history: [
          ChatMessageEntity(
            id: 'u1',
            role: MessageRole.user,
            content: 'hello',
            timestamp: DateTime(2026),
          ),
        ],
      );
      final n = _notifier(repo);
      await _settle();
      expect(repo.starterCalls, 0);
      expect(n.state.hasOpening, isFalse);
    });

    test('arriving after the student wrote, it is left out', () async {
      final repo = _Repo(opening: _opening, gate: Completer<void>());
      final n = _notifier(repo);
      await _settle();
      await n.sendMessage('What is a deadlock?');
      repo.gate!.complete();
      await _settle();
      expect(n.state.hasOpening, isFalse);
      expect(n.state.messages.any((m) => m.content == _opening), isFalse);
    });

    test('comes again after the chat is cleared', () async {
      final repo = _Repo(opening: _opening);
      final n = _notifier(repo);
      await _settle();
      await n.sendMessage('hi');
      expect(await n.clearChat(), isTrue);
      await _settle();
      expect(repo.starterCalls, 2);
      expect(n.state.messages.single.content, _opening);
    });
  });

  group('the starter request', () {
    test('reads the opening and the suggestions', () {
      final s = starterFromJson({
        'suggestions': ['A', 'B'],
        'opening': ' $_opening ',
      });
      expect(s.opening, _opening);
      expect(s.suggestions, ['A', 'B']);
    });

    test('an older server sends no opening', () {
      final s = starterFromJson({'suggestions': <String>[]});
      expect(s.opening, isNull);
      expect(s.suggestions, novaFallbackSuggestions);
    });
  });
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 10));

NovaChatNotifier _notifier(_Repo repo) {
  final n = NovaChatNotifier(repo, currentUserId: () => 'user-a');
  addTearDown(n.dispose);
  return n;
}

Future<void> _pumpBubble(WidgetTester tester, ChatMessageEntity message) async {
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => Scaffold(body: NovaChatBubble(message: message)),
      ),
      for (final route in NovaOpenRoute.values)
        GoRoute(
          path: route.path,
          builder: (_, _) => Scaffold(body: Text('at ${route.path}')),
        ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(child: MaterialApp.router(routerConfig: router)),
  );
  await tester.pumpAndSettle();
}

class _Repo implements INovaChatRepository {
  _Repo({this.opening, this.history = const [], this.gate});

  final String? opening;
  final List<ChatMessageEntity> history;
  final Completer<void>? gate;
  int starterCalls = 0;

  @override
  Future<NovaStarterEntity> getStarter({required String userId}) async {
    starterCalls++;
    await gate?.future;
    return NovaStarterEntity(suggestions: const ['Start'], opening: opening);
  }

  @override
  Future<ChatHistoryEntity> loadHistory({required String userId}) async =>
      ChatHistoryEntity(messages: history);

  @override
  Future<void> clearHistory({required String userId}) async {}

  @override
  Future<bool> checkBackendHealth() async => true;

  @override
  Future<ChatMessageEntity> sendMessage({
    required String userId,
    required String question,
  }) async => ChatMessageEntity(
    id: 'a$question',
    role: MessageRole.assistant,
    content: 'Sure.',
    timestamp: DateTime(2026),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
