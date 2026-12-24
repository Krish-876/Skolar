import 'package:Skolar/features/nova_chat/data/models/chat_message_dto.dart';
import 'package:Skolar/features/nova_chat/data/models/proposal_dto.dart';
import 'package:Skolar/features/nova_chat/domain/entities/chat_message_entity.dart';
import 'package:Skolar/features/nova_chat/domain/entities/proposal_entity.dart';

/// One proposal of a saved turn, with its real state now.
class HistoryProposalDto extends ProposalSummaryDto {
  /// "pending" | "confirmed" | "rejected".
  final String status;

  const HistoryProposalDto({
    required super.id,
    required super.turnId,
    required super.kind,
    required super.summary,
    required this.status,
  });

  factory HistoryProposalDto.fromJson(Map<String, dynamic> json) {
    final base = ProposalSummaryDto.fromJson(json);
    return HistoryProposalDto(
      id: base.id,
      turnId: base.turnId,
      kind: base.kind,
      summary: base.summary,
      status: json['status']?.toString() ?? 'pending',
    );
  }
}

/// One saved message from `GET /chat/{user_id}/history`.
class ChatHistoryMessageDto {
  final String id;
  final String turnId;
  final String role;
  final String content;
  final String type;
  final Map<String, dynamic>? data;
  final DateTime? createdAt;
  final List<HistoryProposalDto> proposals;

  const ChatHistoryMessageDto({
    required this.id,
    required this.turnId,
    required this.role,
    required this.content,
    this.type = 'chat',
    this.data,
    this.createdAt,
    this.proposals = const [],
  });

  factory ChatHistoryMessageDto.fromJson(Map<String, dynamic> json) {
    final rawData = json['data'];
    return ChatHistoryMessageDto(
      id: json['id']?.toString() ?? '',
      turnId: json['turn_id']?.toString() ?? '',
      role: json['role']?.toString() ?? 'assistant',
      content: json['content']?.toString() ?? '',
      type: json['type']?.toString() ?? 'chat',
      data: rawData is Map ? Map<String, dynamic>.from(rawData) : null,
      createdAt: DateTime.tryParse(json['created_at']?.toString() ?? ''),
      proposals: [
        for (final p in json['proposals'] as List? ?? const [])
          if (p is Map)
            HistoryProposalDto.fromJson(Map<String, dynamic>.from(p)),
      ],
    );
  }

  /// The turn's proposal state as the card shows it: pending while any is
  /// pending, confirmed when any was confirmed, otherwise rejected. Null when
  /// the turn proposed nothing.
  ProposalTurnStatus? get proposalTurnStatus {
    if (proposals.isEmpty) return null;
    if (proposals.any((p) => p.status == 'pending')) {
      return ProposalTurnStatus.pending;
    }
    if (proposals.any((p) => p.status == 'confirmed')) {
      return ProposalTurnStatus.confirmed;
    }
    return ProposalTurnStatus.rejected;
  }

  /// Rebuilds the same message (and card) the student saw. A payload that no
  /// longer parses falls back to a plain text message instead of failing.
  ChatMessageEntity toEntity() {
    final timestamp = (createdAt ?? DateTime.now()).toLocal();
    final messageId = id.isEmpty ? '$turnId-$role' : id;
    if (role == 'user') {
      return ChatMessageEntity(
        id: messageId,
        role: MessageRole.user,
        content: content,
        timestamp: timestamp,
      );
    }
    final response = NovaChatResponseDto(
      type: type,
      message: content,
      data: data,
      turnId: proposals.isEmpty ? null : turnId,
      pendingProposals: proposals,
    );
    try {
      return response.toEntity(id: messageId).copyWith(timestamp: timestamp);
    } catch (_) {
      return ChatMessageEntity(
        id: messageId,
        role: MessageRole.assistant,
        content: content,
        timestamp: timestamp,
      );
    }
  }
}

class ChatHistoryPageDto {
  final List<ChatHistoryMessageDto> messages;
  final bool hasMore;
  final String? nextBefore;

  const ChatHistoryPageDto({
    this.messages = const [],
    this.hasMore = false,
    this.nextBefore,
  });

  factory ChatHistoryPageDto.fromJson(Map<String, dynamic> json) {
    final messages = <ChatHistoryMessageDto>[];
    for (final m in json['messages'] as List? ?? const []) {
      if (m is! Map) continue;
      try {
        messages.add(
          ChatHistoryMessageDto.fromJson(Map<String, dynamic>.from(m)),
        );
      } catch (_) {
        // One unreadable message is left out; the rest still show.
      }
    }
    return ChatHistoryPageDto(
      messages: messages,
      hasMore: json['has_more'] == true,
      nextBefore: json['next_before']?.toString(),
    );
  }
}
