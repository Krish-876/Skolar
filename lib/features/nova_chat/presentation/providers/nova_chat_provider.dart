import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import 'package:Skolar/features/auth/presentation/widgets/mascot_state.dart';
import 'package:Skolar/features/nova_chat/data/datasources/nova_chat_remote_datasource.dart';
import 'package:Skolar/features/nova_chat/data/repositories/nova_chat_repository_impl.dart';
import 'package:Skolar/features/nova_chat/domain/entities/chat_message_entity.dart';
import 'package:Skolar/features/nova_chat/domain/entities/proposal_entity.dart';
import 'package:Skolar/features/nova_chat/domain/repositories/i_nova_chat_repository.dart';
import 'package:Skolar/features/nova_chat/presentation/providers/nova_chat_state.dart';

final novaChatRepositoryProvider = Provider<INovaChatRepository>((ref) {
  return NovaChatRepositoryImpl(remoteDatasource: NovaChatRemoteDatasource());
});

final novaChatProvider =
    StateNotifierProvider.autoDispose<NovaChatNotifier, NovaChatState>((ref) {
      final repo = ref.watch(novaChatRepositoryProvider);
      return NovaChatNotifier(repo);
    });

class NovaChatNotifier extends StateNotifier<NovaChatState> {
  final INovaChatRepository _repository;
  final Uuid _uuid = const Uuid();
  final String? Function() _currentUserId;

  NovaChatNotifier(this._repository, {String? Function()? currentUserId})
    : _currentUserId =
          currentUserId ??
          (() => Supabase.instance.client.auth.currentUser?.id),
      super(const NovaChatState()) {
    _initWelcomeMessage();
    checkHealth();
  }

  void _initWelcomeMessage() {
    final welcomeMsg = ChatMessageEntity(
      id: _uuid.v4(),
      role: MessageRole.assistant,
      content:
          "Hey there! I'm **Nova**, your personal AI study co-pilot.\n\nI have real-time access to your preparation telemetry and syllabus. Ask me questions, test your understanding, or ask me to **generate today's study plan**.",
      timestamp: DateTime.now(),
      status: MessageStatus.sent,
    );
    state = state.copyWith(messages: [welcomeMsg]);

    // Fetch dynamic initial suggestions from the model asynchronously
    _fetchInitialSuggestions();
  }

  Future<void> _fetchInitialSuggestions() async {
    final userId = _getUserId();
    if (userId == null) {
      _setSignedOut();
      return;
    }
    try {
      final suggestions = await _repository.getInitialSuggestions(
        userId: userId,
      );
      _clearSignedOut();
      if (suggestions.isNotEmpty && state.messages.length <= 1) {
        state = state.copyWith(suggestions: suggestions);
      }
    } catch (e) {
      debugPrint('🔴 [NovaChatNotifier] _fetchInitialSuggestions error: $e');
      if (_isSignInAgain(e)) _setSignedOut();
    }
  }

  String? _getUserId() {
    final uid = _currentUserId();
    if (uid != null) debugPrint('🔵 [NovaChatNotifier] Using User ID: $uid');
    return uid;
  }

  void _setSignedOut() {
    state = state.copyWith(
      isSignedOut: true,
      isThinking: false,
      errorMessage: 'Please sign in again.',
      suggestions: const [],
    );
  }

  void _clearSignedOut() {
    if (!state.isSignedOut) return;
    state = state.copyWith(isSignedOut: false, errorMessage: null);
  }

  bool _isSignInAgain(Object error) =>
      error.toString().toLowerCase().contains('please sign in again');

  String? _signedInUserIdOrSetState() {
    final userId = _getUserId();
    if (userId == null) _setSignedOut();
    return userId;
  }

  void setMascotState(MascotState mascotState) {
    state = state.copyWith(mascotState: mascotState);
  }

  Future<void> checkHealth() async {
    if (_signedInUserIdOrSetState() == null) return;
    debugPrint('🔵 [NovaChatNotifier] Checking Nova backend health...');
    try {
      final online = await _repository.checkBackendHealth();
      debugPrint('🟢 [NovaChatNotifier] Health check result: $online');
      state = state.copyWith(isBackendOnline: online);
    } catch (e) {
      if (_isSignInAgain(e)) {
        _setSignedOut();
      } else {
        state = state.copyWith(isBackendOnline: false);
      }
    }
  }

  Future<void> sendMessage(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final userId = _signedInUserIdOrSetState();
    if (userId == null) return;

    debugPrint('🔵 [NovaChatNotifier] sendMessage called with: "$trimmed"');

    final userMsgId = _uuid.v4();
    final userMessage = ChatMessageEntity(
      id: userMsgId,
      role: MessageRole.user,
      content: trimmed,
      timestamp: DateTime.now(),
      status: MessageStatus.sent,
    );

    // Optimistically append user message, dismiss suggestions & set mascot thinking
    state = state.copyWith(
      messages: [...state.messages, userMessage],
      isThinking: true,
      mascotState: MascotState.idle,
      errorMessage: null,
      suggestions: const [],
    );

    try {
      // Special trigger detection if user asks for study plan
      final lower = trimmed.toLowerCase();
      final isStudyPlanRequest =
          lower.contains('study plan') ||
          lower.contains('what should i study') ||
          lower.contains('what do i study') ||
          lower.contains('what to study') ||
          lower.contains('today plan') ||
          lower.contains("today's plan") ||
          lower.contains('todays plan') ||
          lower.contains('daily plan') ||
          lower.contains('study schedule') ||
          lower.contains('study roadmap');

      if (isStudyPlanRequest) {
        debugPrint(
          '🔵 [NovaChatNotifier] Routing to reasoning engine for study plan...',
        );
        await generateStudyPlan(directPrompt: trimmed);
        return;
      }

      debugPrint('🔵 [NovaChatNotifier] Calling repository.sendMessage...');
      final assistantMessage = await _repository.sendMessage(
        userId: userId,
        question: trimmed,
      );
      _clearSignedOut();

      debugPrint(
        '🟢 [NovaChatNotifier] Received assistant response: ${assistantMessage.content}',
      );

      state = state.copyWith(
        messages: [...state.messages, assistantMessage],
        isThinking: false,
        mascotState: MascotState.idle,
        suggestions: assistantMessage.suggestions.isNotEmpty
            ? assistantMessage.suggestions
            : const [
                'Can you explain this further?',
                'Give me a quick quiz on this',
                'Show a practice problem',
              ],
      );
    } catch (e, st) {
      debugPrint('🔴 [NovaChatNotifier] sendMessage Error: $e\n$st');
      if (_isSignInAgain(e)) {
        _setSignedOut();
        return;
      }
      final errorAssistantMsg = ChatMessageEntity(
        id: _uuid.v4(),
        role: MessageRole.assistant,
        content:
            "**Could not complete request**\n\n${e.toString().replaceAll('Exception: ', '')}",
        timestamp: DateTime.now(),
        status: MessageStatus.error,
        errorMessage: e.toString(),
      );

      state = state.copyWith(
        messages: [...state.messages, errorAssistantMsg],
        isThinking: false,
        mascotState: MascotState.lookingAway,
        errorMessage: e.toString(),
      );
    }
  }

  Future<void> generateStudyPlan({String? directPrompt}) async {
    final userId = _signedInUserIdOrSetState();
    if (userId == null) return;
    state = state.copyWith(isThinking: true, errorMessage: null);
    debugPrint('🔵 [NovaChatNotifier] generateStudyPlan started');

    try {
      final plan = await _repository.generateStudyPlan(
        userId: userId,
        triggerType: 'full_pass',
      );
      _clearSignedOut();

      debugPrint(
        '🟢 [NovaChatNotifier] Study plan received: ${plan.items.length} items',
      );

      final assistantMsg = ChatMessageEntity(
        id: _uuid.v4(),
        role: MessageRole.assistant,
        content: plan.summary ?? 'Here is your daily study roadmap:',
        timestamp: DateTime.now(),
        status: MessageStatus.sent,
        responseType: NovaResponseType.plan,
        structuredData: plan,
        suggestions: const [
          'How should I tackle Priority 1 first?',
          'Give me a practice quiz on Priority 1',
          'Adjust my study capacity',
        ],
      );

      state = state.copyWith(
        messages: [...state.messages, assistantMsg],
        isThinking: false,
        latestStudyPlan: plan,
        mascotState: MascotState.idle,
        suggestions: const [
          'How should I tackle Priority 1 first?',
          'Give me a practice quiz on Priority 1',
          'Adjust my study capacity',
        ],
      );
    } catch (e, st) {
      debugPrint('🔴 [NovaChatNotifier] generateStudyPlan Error: $e\n$st');
      if (_isSignInAgain(e)) {
        _setSignedOut();
        return;
      }
      final errorMsg = ChatMessageEntity(
        id: _uuid.v4(),
        role: MessageRole.assistant,
        content: "**Failed to generate study plan**\n\n$e",
        timestamp: DateTime.now(),
        status: MessageStatus.error,
      );

      state = state.copyWith(
        messages: [...state.messages, errorMsg],
        isThinking: false,
        mascotState: MascotState.lookingAway,
      );
    }
  }

  /// Confirms or rejects every proposal staged for one chat turn (spec §5's
  /// batched-per-turn default). Updates only that turn's status - other
  /// pending turns and the message list itself are untouched.
  Future<void> resolveProposalTurn(
    String turnId, {
    required bool confirm,
  }) async {
    final userId = _signedInUserIdOrSetState();
    if (userId == null) return;
    _setTurnStatus(turnId, ProposalTurnStatus.submitting);

    try {
      if (confirm) {
        await _repository.confirmProposalTurn(userId: userId, turnId: turnId);
      } else {
        await _repository.rejectProposalTurn(userId: userId, turnId: turnId);
      }
      _clearSignedOut();
      _setTurnStatus(
        turnId,
        confirm ? ProposalTurnStatus.confirmed : ProposalTurnStatus.rejected,
      );
    } catch (e) {
      debugPrint('🔴 [NovaChatNotifier] resolveProposalTurn Error: $e');
      if (_isSignInAgain(e)) {
        _setSignedOut();
        return;
      }
      // Back to pending so the buttons re-enable and the student can retry.
      _setTurnStatus(turnId, ProposalTurnStatus.pending);
      state = state.copyWith(errorMessage: e.toString());
    }
  }

  void _setTurnStatus(String turnId, ProposalTurnStatus status) {
    state = state.copyWith(
      proposalTurnStatus: {...state.proposalTurnStatus, turnId: status},
    );
  }

  void clearChat() {
    debugPrint('🔵 [NovaChatNotifier] Clearing chat');
    state = state.copyWith(
      messages: [],
      proposalTurnStatus: const {},
      suggestions: const [
        'What do I study today?',
        'Explain Quantum Tunneling in simple terms',
        'Review my weak areas in Thermodynamics',
        'Give me a 30-minute high-yield practice quiz',
      ],
    );
    _initWelcomeMessage();
  }
}
