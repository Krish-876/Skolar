import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:Skolar/core/config/environment.dart';
import 'package:Skolar/core/network/supabase_auth_interceptor.dart';
import 'package:Skolar/features/nova_chat/data/models/chat_history_dto.dart';
import 'package:Skolar/features/nova_chat/data/models/chat_message_dto.dart';
import 'package:Skolar/features/nova_chat/data/models/proposal_dto.dart';
import 'package:Skolar/features/nova_chat/data/models/study_plan_dto.dart';
import 'package:Skolar/features/nova_chat/domain/entities/chat_message_entity.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Starter prompts that suit any student, when Nova can't make personal ones.
const novaFallbackSuggestions = [
  'What should I study today?',
  'Help me prepare for my next exam',
  'Quiz me on a topic I find hard',
  'Explain a tricky concept simply',
];

/// Nova's AI request limit (per minute or per day) was reached.
class NovaLimitReachedException implements Exception {
  const NovaLimitReachedException();

  static const message =
      "Nova has used up its AI requests for now. Please try again later. "
      'Your chat and plans are safe.';

  @override
  String toString() => message;
}

/// Why Nova's server could not answer.
enum NovaUnavailableKind { unreachable, slow, down }

/// Nova's server could not be reached, took too long, or is down (a 5xx
/// from it or from the host in front of it). Its [message] is plain enough
/// to show to a student; the chat offers to try again.
class NovaUnavailableException implements Exception {
  const NovaUnavailableException(this.kind);

  final NovaUnavailableKind kind;

  String get message => switch (kind) {
    NovaUnavailableKind.unreachable =>
      "Couldn't reach Nova. Check your internet connection, then try again.",
    NovaUnavailableKind.slow =>
      'Nova is taking too long to answer. Please try again in a moment.',
    NovaUnavailableKind.down =>
      "Nova's server is having trouble right now. Please try again in a "
          'few minutes.',
  };

  @override
  String toString() => message;
}

/// The [NovaUnavailableException] for a failed request, or null when the
/// failure is something else (a 4xx answer, for example).
NovaUnavailableException? novaUnavailableFrom(DioException e) {
  switch (e.type) {
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.receiveTimeout:
      return const NovaUnavailableException(NovaUnavailableKind.slow);
    case DioExceptionType.connectionError:
      return const NovaUnavailableException(NovaUnavailableKind.unreachable);
    case DioExceptionType.unknown when e.response == null:
      return const NovaUnavailableException(NovaUnavailableKind.unreachable);
    default:
      break;
  }
  final status = e.response?.statusCode;
  if (status != null && status >= 500) {
    return const NovaUnavailableException(NovaUnavailableKind.down);
  }
  return null;
}

abstract class INovaChatRemoteDatasource {
  Future<NovaChatResponseDto> sendMessage({
    required String userId,
    required String question,
  });

  Future<StudyPlanDto> runReasoning({
    required String userId,
    String triggerType = 'full_pass',
    String? question,
  });

  /// The newest saved chat messages, oldest first. Throws when it fails.
  Future<ChatHistoryPageDto> getHistory({required String userId});

  /// Deletes the saved chat. Throws when it fails.
  Future<void> deleteHistory({required String userId});

  Future<Map<String, dynamic>> getFacts({required String userId});

  Future<NovaStarterEntity> getStarter({required String userId});

  Future<bool> checkHealth();

  Future<List<PendingProposalDto>> getPendingProposals({
    required String userId,
  });

  Future<ProposalResolutionDto> confirmProposal({
    required String userId,
    required String proposalId,
  });

  Future<ProposalResolutionDto> rejectProposal({
    required String userId,
    required String proposalId,
  });

  Future<List<ProposalResolutionDto>> confirmProposalTurn({
    required String userId,
    required String turnId,
  });

  Future<List<ProposalResolutionDto>> rejectProposalTurn({
    required String userId,
    required String turnId,
  });
}

/// GET /chat/{user_id}/suggestions. An older server sends no opening.
NovaStarterEntity starterFromJson(Map<dynamic, dynamic> json) {
  final suggestions = [
    for (final s in (json['suggestions'] as List?) ?? const []) s.toString(),
  ];
  final opening = json['opening'];
  return NovaStarterEntity(
    suggestions: suggestions.isNotEmpty ? suggestions : novaFallbackSuggestions,
    opening: opening is String && opening.trim().isNotEmpty
        ? opening.trim()
        : null,
  );
}

/// The Nova API client: the backend base URL, Nova's timeouts and the
/// Supabase bearer token (refreshed once on a 401). Shared by Nova chat and
/// every other caller of the Nova backend, so they all authenticate the same
/// way. Pass [dio] to attach the auth interceptor to an existing client.
Dio createNovaApiClient({Dio? dio}) {
  final client =
      dio ??
      Dio(
        BaseOptions(
          baseUrl: Environment.currentEnvironment().apiBaseUrl,
          connectTimeout: const Duration(seconds: 25),
          receiveTimeout: const Duration(seconds: 45),
          headers: {'Content-Type': 'application/json'},
        ),
      );
  client.interceptors.add(SupabaseAuthInterceptor(dio: client));
  return client;
}

class NovaChatRemoteDatasource implements INovaChatRemoteDatasource {
  final Dio _dio;
  final String _baseUrl;

  NovaChatRemoteDatasource({Dio? dio})
    : _baseUrl = Environment.currentEnvironment().apiBaseUrl,
      _dio = createNovaApiClient(dio: dio);

  String _authenticatedUserId() {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    final accessToken =
        Supabase.instance.client.auth.currentSession?.accessToken;
    if (userId == null || accessToken == null) {
      throw const PleaseSignInAgainException();
    }
    return userId;
  }

  @override
  Future<NovaChatResponseDto> sendMessage({
    required String userId,
    required String question,
  }) async {
    final effectiveUserId = _authenticatedUserId();
    final fullUrl = '$_baseUrl/chat/$effectiveUserId';
    debugPrint('🔵 [NovaChatDatasource] Sending message to: $fullUrl');

    try {
      final response = await _dio.post(
        '/chat/$effectiveUserId',
        data: {'question': question},
      );

      debugPrint(
        '🟢 [NovaChatDatasource] Response status: ${response.statusCode}',
      );

      if (response.statusCode == 200 && response.data != null) {
        final data = response.data;
        if (data is Map) {
          return NovaChatResponseDto.fromJson(Map<String, dynamic>.from(data));
        }
        return NovaChatResponseDto(type: 'chat', message: data.toString());
      }

      throw Exception('Unexpected server response: ${response.statusCode}');
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      if (e.response?.statusCode == 429 &&
          e.response?.headers.value('x-nova-limit') != null) {
        throw const NovaLimitReachedException();
      }
      debugPrint('🔴 [NovaChatDatasource] DioException type: ${e.type}');
      debugPrint('🔴 [NovaChatDatasource] DioException message: ${e.message}');
      debugPrint('🔴 [NovaChatDatasource] DioException error: ${e.error}');
      final unavailable = novaUnavailableFrom(e);
      if (unavailable != null) throw unavailable;
      if (e.response != null) {
        debugPrint(
          '🔴 [NovaChatDatasource] Response status: ${e.response?.statusCode}',
        );
        debugPrint(
          '🔴 [NovaChatDatasource] Response body: ${e.response?.data}',
        );
        final data = e.response?.data;
        final errorMsg = data is Map
            ? (data['detail']?.toString() ?? data.toString())
            : (data?.toString() ?? e.message);
        throw Exception('Nova Error ($errorMsg)');
      }
      throw const NovaUnavailableException(NovaUnavailableKind.unreachable);
    } catch (e, st) {
      debugPrint('🔴 [NovaChatDatasource] Error: $e\n$st');
      rethrow;
    }
  }

  @override
  Future<StudyPlanDto> runReasoning({
    required String userId,
    String triggerType = 'full_pass',
    String? question,
  }) async {
    final effectiveUserId = _authenticatedUserId();
    debugPrint(
      '🔵 [NovaChatDatasource] runReasoning for $effectiveUserId with trigger: $triggerType',
    );

    try {
      final response = await _dio.post(
        '/reasoning/$effectiveUserId/run',
        data: {
          'trigger_type': triggerType,
          if (question != null && question.trim().isNotEmpty)
            'question': question.trim(),
        },
      );

      debugPrint(
        '🟢 [NovaChatDatasource] Reasoning status: ${response.statusCode}',
      );
      if (response.statusCode == 200 && response.data != null) {
        return StudyPlanDto.fromJson(response.data as Map<String, dynamic>);
      }
      throw Exception('Failed to generate reasoning study plan.');
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      debugPrint(
        '🔴 [NovaChatDatasource] Reasoning DioException: ${e.message}',
      );
      final unavailable = novaUnavailableFrom(e);
      if (unavailable != null) throw unavailable;
      if (e.response != null) {
        debugPrint(
          '🔴 [NovaChatDatasource] Reasoning response data: ${e.response?.data}',
        );
        final data = e.response?.data;
        final detail = data is Map
            ? (data['detail']?.toString() ?? data.toString())
            : (data?.toString() ?? e.message);
        throw Exception('Reasoning request failed: $detail');
      }
      throw const NovaUnavailableException(NovaUnavailableKind.unreachable);
    }
  }

  @override
  Future<ChatHistoryPageDto> getHistory({required String userId}) async {
    final effectiveUserId = _authenticatedUserId();
    try {
      final response = await _dio.get('/chat/$effectiveUserId/history');
      final data = response.data;
      if (response.statusCode == 200 && data is Map) {
        return ChatHistoryPageDto.fromJson(Map<String, dynamic>.from(data));
      }
      throw Exception('Unexpected history response: ${response.statusCode}');
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      debugPrint(
        '🔴 [NovaChatDatasource] getHistory failed: ${e.response?.statusCode}',
      );
      throw Exception('Could not load chat history');
    }
  }

  @override
  Future<void> deleteHistory({required String userId}) async {
    final effectiveUserId = _authenticatedUserId();
    try {
      await _dio.delete('/chat/$effectiveUserId/history');
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      debugPrint(
        '🔴 [NovaChatDatasource] deleteHistory failed: ${e.response?.statusCode}',
      );
      throw Exception('Could not clear chat history');
    }
  }

  @override
  Future<Map<String, dynamic>> getFacts({required String userId}) async {
    final effectiveUserId = _authenticatedUserId();
    try {
      final response = await _dio.get('/facts/$effectiveUserId');
      if (response.statusCode == 200 && response.data is Map) {
        return response.data as Map<String, dynamic>;
      }
      return {};
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      debugPrint('🔴 [NovaChatDatasource] getFacts Error: $e');
      return {};
    }
  }

  @override
  Future<NovaStarterEntity> getStarter({required String userId}) async {
    final effectiveUserId = _authenticatedUserId();
    try {
      final response = await _dio.get('/chat/$effectiveUserId/suggestions');
      if (response.statusCode == 200 && response.data is Map) {
        return starterFromJson(response.data as Map);
      }
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      debugPrint('🔴 [NovaChatDatasource] getStarter Error: $e');
    }

    return const NovaStarterEntity(suggestions: novaFallbackSuggestions);
  }

  @override
  Future<bool> checkHealth() async {
    _authenticatedUserId();
    try {
      debugPrint('🔵 [NovaChatDatasource] Checking health at $_baseUrl/health');
      final response = await _dio.get('/health');
      debugPrint(
        '🟢 [NovaChatDatasource] Health status: ${response.statusCode}, data: ${response.data}',
      );
      return response.statusCode == 200;
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      debugPrint('🔴 [NovaChatDatasource] Health check failed: $e');
      return false;
    }
  }

  String _proposalErrorMessage(DioException e) {
    if (e.response != null) {
      final data = e.response?.data;
      return data is Map
          ? (data['detail']?.toString() ?? data.toString())
          : (data?.toString() ?? e.message ?? 'Unknown error');
    }
    return e.message ?? 'Unable to reach Nova backend';
  }

  @override
  Future<List<PendingProposalDto>> getPendingProposals({
    required String userId,
  }) async {
    final effectiveUserId = _authenticatedUserId();
    try {
      final response = await _dio.get('/proposals/$effectiveUserId/pending');
      if (response.statusCode == 200 && response.data is Map) {
        final raw = response.data['proposals'] as List<dynamic>? ?? [];
        return raw
            .map(
              (p) => PendingProposalDto.fromJson(
                Map<String, dynamic>.from(p as Map),
              ),
            )
            .toList();
      }
      return [];
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      debugPrint('🔴 [NovaChatDatasource] getPendingProposals Error: $e');
      throw Exception(
        'Could not load pending proposals (${_proposalErrorMessage(e)})',
      );
    }
  }

  @override
  Future<ProposalResolutionDto> confirmProposal({
    required String userId,
    required String proposalId,
  }) async {
    final effectiveUserId = _authenticatedUserId();
    try {
      final response = await _dio.post(
        '/proposals/$effectiveUserId/$proposalId/confirm',
      );
      return ProposalResolutionDto.fromJson(
        response.data as Map<String, dynamic>,
      );
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      debugPrint('🔴 [NovaChatDatasource] confirmProposal Error: $e');
      throw Exception('Could not confirm (${_proposalErrorMessage(e)})');
    }
  }

  @override
  Future<ProposalResolutionDto> rejectProposal({
    required String userId,
    required String proposalId,
  }) async {
    final effectiveUserId = _authenticatedUserId();
    try {
      final response = await _dio.post(
        '/proposals/$effectiveUserId/$proposalId/reject',
      );
      return ProposalResolutionDto.fromJson(
        response.data as Map<String, dynamic>,
      );
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      debugPrint('🔴 [NovaChatDatasource] rejectProposal Error: $e');
      throw Exception('Could not reject (${_proposalErrorMessage(e)})');
    }
  }

  @override
  Future<List<ProposalResolutionDto>> confirmProposalTurn({
    required String userId,
    required String turnId,
  }) async {
    final effectiveUserId = _authenticatedUserId();
    try {
      final response = await _dio.post(
        '/proposals/$effectiveUserId/turn/$turnId/confirm',
      );
      final raw = response.data['resolutions'] as List<dynamic>? ?? [];
      return raw
          .map(
            (r) => ProposalResolutionDto.fromJson(
              Map<String, dynamic>.from(r as Map),
            ),
          )
          .toList();
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      debugPrint('🔴 [NovaChatDatasource] confirmProposalTurn Error: $e');
      throw Exception('Could not confirm (${_proposalErrorMessage(e)})');
    }
  }

  @override
  Future<List<ProposalResolutionDto>> rejectProposalTurn({
    required String userId,
    required String turnId,
  }) async {
    final effectiveUserId = _authenticatedUserId();
    try {
      final response = await _dio.post(
        '/proposals/$effectiveUserId/turn/$turnId/reject',
      );
      final raw = response.data['resolutions'] as List<dynamic>? ?? [];
      return raw
          .map(
            (r) => ProposalResolutionDto.fromJson(
              Map<String, dynamic>.from(r as Map),
            ),
          )
          .toList();
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      debugPrint('🔴 [NovaChatDatasource] rejectProposalTurn Error: $e');
      throw Exception('Could not reject (${_proposalErrorMessage(e)})');
    }
  }
}
