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

  /// Bumped by a successful clear: a reply or history load that started
  /// before it is dropped instead of bringing deleted messages back.
  int _chatEpoch = 0;

  /// Error replies that offer "Try again", by message id: the question to
  /// send again, or null to make the study plan again.
  final Map<String, String?> _retries = {};

  NovaChatNotifier(this._repository, {String? Function()? currentUserId})
    : _currentUserId =
          currentUserId ??
          (() => Supabase.instance.client.auth.currentUser?.id),
      super(const NovaChatState()) {
    _initWelcomeMessage();
    _loadHistoryThenStarter();
    checkHealth();
  }

  /// Starter suggestions and Nova's first message cost a model call, so they
  /// are asked for only when
  /// there is no saved chat to continue (or it could not be loaded).
  Future<void> _loadHistoryThenStarter() async {
    await loadHistory();
    if (!mounted || state.hasSavedHistory || state.isSignedOut) return;
    await _fetchStarter();
  }

  /// Loads the saved chat and shows it after the welcome message, with every
  /// card rebuilt and each proposal in its real state. A failure leaves the
  /// chat empty and working.
  Future<void> loadHistory() async {
    final userId = _getUserId();
    if (userId == null) return;
    final epoch = _chatEpoch;
    state = state.copyWith(isLoadingHistory: true);
    try {
      final history = await _repository.loadHistory(userId: userId);
      if (!mounted || epoch != _chatEpoch) return;
      if (history.messages.isEmpty) {
        state = state.copyWith(isLoadingHistory: false);
        return;
      }
      final current = state.messages;
      final welcome = current.isNotEmpty && !current.first.isUser
          ? [current.first]
          : const <ChatMessageEntity>[];
      // Anything sent while the history was loading stays after it.
      final sentSince = current.skip(welcome.length);
      state = state.copyWith(
        isLoadingHistory: false,
        hasSavedHistory: true,
        messages: [...welcome, ...history.messages, ...sentSince],
        proposalTurnStatus: {
          ...history.proposalTurnStatus,
          ...state.proposalTurnStatus,
        },
      );
    } catch (e) {
      debugPrint('🔴 [NovaChatNotifier] loadHistory failed');
      if (!mounted) return;
      if (_isSignInAgain(e)) {
        _setSignedOut();
        return;
      }
      state = state.copyWith(isLoadingHistory: false);
    }
  }

  void _initWelcomeMessage() {
    final welcomeMsg = ChatMessageEntity(
      id: _uuid.v4(),
      role: MessageRole.assistant,
      content:
          "Hey there! I'm **Nova**, your study co-pilot.\n\nI can see your subjects, exams, tasks and focus time. Ask me questions, test yourself, or ask me to **make today's study plan**.",
      timestamp: DateTime.now(),
      status: MessageStatus.sent,
    );
    state = state.copyWith(messages: [welcomeMsg]);
  }

  Future<void> _fetchStarter() async {
    final userId = _getUserId();
    if (userId == null) {
      _setSignedOut();
      return;
    }
    try {
      final epoch = _chatEpoch;
      final starter = await _repository.getStarter(userId: userId);
      if (!mounted || epoch != _chatEpoch) return;
      _clearSignedOut();
      // The student wrote first: nothing is put before their message.
      if (state.messages.length > 1) return;
      final opening = starter.opening;
      state = state.copyWith(
        suggestions: starter.suggestions.isNotEmpty
            ? starter.suggestions
            : null,
        hasOpening: opening != null,
        messages: opening == null
            ? null
            : [
                ChatMessageEntity(
                  id: _uuid.v4(),
                  role: MessageRole.assistant,
                  content: opening,
                  timestamp: DateTime.now(),
                ),
              ],
      );
    } catch (e) {
      debugPrint('🔴 [NovaChatNotifier] _fetchStarter error: $e');
      if (!mounted) return;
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
      isClearing: false,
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
    // A message sent while the chat is being cleared would be lost or
    // saved into the history that is being deleted.
    if (state.isClearing) return;
    final userId = _signedInUserIdOrSetState();
    if (userId == null) return;

    final epoch = _chatEpoch;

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
        await generateStudyPlan(directPrompt: trimmed, epoch: epoch);
        return;
      }

      debugPrint('🔵 [NovaChatNotifier] Calling repository.sendMessage...');
      final assistantMessage = await _repository.sendMessage(
        userId: userId,
        question: trimmed,
      );
      if (!mounted || epoch != _chatEpoch) return; // cleared meanwhile
      _clearSignedOut();

      state = state.copyWith(
        messages: [...state.messages, assistantMessage],
        isThinking: false,
        isBackendOnline: true,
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
      if (!mounted || epoch != _chatEpoch) return;
      if (_isSignInAgain(e)) {
        _setSignedOut();
        return;
      }
      final canRetry = e is! NovaLimitReachedException;
      final errorAssistantMsg = ChatMessageEntity(
        id: _uuid.v4(),
        role: MessageRole.assistant,
        content: novaFailureText(e, plan: false),
        timestamp: DateTime.now(),
        status: MessageStatus.error,
        errorMessage: e.toString(),
        canRetry: canRetry,
      );
      if (canRetry) _retries[errorAssistantMsg.id] = trimmed;

      state = state.copyWith(
        messages: [...state.messages, errorAssistantMsg],
        isThinking: false,
        isBackendOnline: e is NovaUnavailableException ? false : null,
        mascotState: MascotState.lookingAway,
        errorMessage: e.toString(),
      );
    }
  }

  Future<void> generateStudyPlan({String? directPrompt, int? epoch}) async {
    if (state.isClearing) return;
    final userId = _signedInUserIdOrSetState();
    if (userId == null) return;
    final startEpoch = epoch ?? _chatEpoch;
    state = state.copyWith(isThinking: true, errorMessage: null);
    debugPrint('🔵 [NovaChatNotifier] generateStudyPlan started');

    try {
      final plan = await _repository.generateStudyPlan(
        userId: userId,
        triggerType: 'full_pass',
        question: directPrompt,
      );
      if (!mounted || startEpoch != _chatEpoch) return; // cleared meanwhile
      _clearSignedOut();

      debugPrint(
        '🟢 [NovaChatNotifier] Study plan received: ${plan.items.length} items',
      );

      // Limit reached: say so plainly; show the last plan if there is one.
      final limited = plan.rateLimited;
      final assistantMsg = ChatMessageEntity(
        id: _uuid.v4(),
        role: MessageRole.assistant,
        content: limited
            ? NovaLimitReachedException.message
            : (plan.summary ?? 'Here is your daily study roadmap:'),
        timestamp: DateTime.now(),
        status: MessageStatus.sent,
        responseType: limited && plan.items.isEmpty
            ? NovaResponseType.chat
            : NovaResponseType.plan,
        structuredData: limited && plan.items.isEmpty ? null : plan,
        suggestions: const [
          'How should I tackle Priority 1 first?',
          'Give me a practice quiz on Priority 1',
          'Adjust my study capacity',
        ],
      );

      state = state.copyWith(
        messages: [...state.messages, assistantMsg],
        isThinking: false,
        isBackendOnline: true,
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
      if (!mounted || startEpoch != _chatEpoch) return;
      if (_isSignInAgain(e)) {
        _setSignedOut();
        return;
      }
      final errorMsg = ChatMessageEntity(
        id: _uuid.v4(),
        role: MessageRole.assistant,
        content: novaFailureText(e, plan: true),
        timestamp: DateTime.now(),
        status: MessageStatus.error,
        canRetry: true,
      );
      _retries[errorMsg.id] = directPrompt;

      state = state.copyWith(
        messages: [...state.messages, errorMsg],
        isThinking: false,
        isBackendOnline: e is NovaUnavailableException ? false : null,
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
      var saved = false;
      if (confirm) {
        final resolutions = await _repository.confirmProposalTurn(
          userId: userId,
          turnId: turnId,
        );
        // A knowledge level older than one saved since is not applied: when
        // nothing was saved, the card says so instead of "Remembered."
        saved = resolutions.isEmpty || resolutions.any((r) => r.confirmed);
      } else {
        await _repository.rejectProposalTurn(userId: userId, turnId: turnId);
      }
      _clearSignedOut();
      _setTurnStatus(
        turnId,
        saved ? ProposalTurnStatus.confirmed : ProposalTurnStatus.rejected,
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

  /// "Try again" on an error reply: removes it (and the question it answered,
  /// which is sent again) and repeats the request.
  Future<void> retry(String messageId) async {
    if (state.isThinking || state.isClearing) return;
    if (!_retries.containsKey(messageId)) return;
    // Signed out: keep the question and its error on screen.
    if (_signedInUserIdOrSetState() == null) return;
    final prompt = _retries.remove(messageId);
    final messages = [...state.messages];
    final i = messages.indexWhere((m) => m.id == messageId);
    if (i < 0) return;
    messages.removeAt(i);
    if (prompt != null &&
        i > 0 &&
        messages[i - 1].isUser &&
        messages[i - 1].content == prompt) {
      messages.removeAt(i - 1);
    }
    state = state.copyWith(messages: messages);
    if (prompt != null) {
      await sendMessage(prompt);
    } else {
      await generateStudyPlan();
    }
  }

  /// Deletes the saved chat on the server, then clears the screen. Returns
  /// false, and leaves the screen as it was, when the delete fails.
  Future<bool> clearChat() async {
    final userId = _signedInUserIdOrSetState();
    if (userId == null) return false;
    state = state.copyWith(isClearing: true);
    try {
      await _repository.clearHistory(userId: userId);
    } catch (e) {
      debugPrint('🔴 [NovaChatNotifier] clearChat failed');
      if (!mounted) return false;
      if (_isSignInAgain(e)) {
        _setSignedOut();
        return false;
      }
      state = state.copyWith(
        isClearing: false,
        errorMessage: "Couldn't clear the chat. Please try again.",
      );
      return false;
    }
    if (!mounted) return true;
    _chatEpoch++;
    _retries.clear();
    state = state.copyWith(
      messages: [],
      proposalTurnStatus: const {},
      isThinking: false,
      isClearing: false,
      hasSavedHistory: false,
      hasOpening: false,
      suggestions: novaFallbackSuggestions,
    );
    _initWelcomeMessage();
    _fetchStarter(); // cached on the server for 6 hours
    return true;
  }
}

/// What the chat says when a request fails: plain words, no server details.
String novaFailureText(Object error, {required bool plan}) {
  if (error is NovaUnavailableException) return error.message;
  if (error is NovaLimitReachedException) {
    return NovaLimitReachedException.message;
  }
  return plan
      ? "Nova couldn't make your study plan this time. Please try again."
      : "Nova couldn't answer that this time. Please try again.";
}
