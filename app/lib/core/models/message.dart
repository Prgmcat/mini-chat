import 'json_utils.dart';

enum MessageStatus {
  /// 已获得服务端确认。
  sent,

  /// 乐观插入，等待服务端确认。
  pending,

  /// 发送失败，可点击重试。
  failed,
}

/// 协议 2.2 定义的消息对象。本地乐观消息 [id] 为 0。
class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.conversationId,
    required this.senderId,
    required this.senderNickname,
    required this.senderAvatarColor,
    required this.content,
    required this.createdAt,
    this.type = 'text',
    this.clientId,
    this.status = MessageStatus.sent,
  });

  final int id;
  final int conversationId;
  final int senderId;
  final String senderNickname;
  final String senderAvatarColor;
  final String type;
  final String content;
  final DateTime createdAt;

  /// WS 发送时客户端生成、由服务端原样回传。
  final String? clientId;

  /// 仅本地状态，服务端消息恒为 [MessageStatus.sent]。
  final MessageStatus status;

  bool get isServer => id > 0;
  bool get isLocal => id <= 0;

  factory ChatMessage.fromJson(
    Map<String, dynamic> json, {
    String? clientId,
    MessageStatus status = MessageStatus.sent,
  }) {
    return ChatMessage(
      id: jsonInt(json['id']),
      conversationId: jsonInt(json['conversationId']),
      senderId: jsonInt(json['senderId']),
      senderNickname: (json['senderNickname'] ?? '').toString(),
      senderAvatarColor: (json['senderAvatarColor'] ?? '#5B8DEF').toString(),
      type: (json['type'] ?? 'text').toString(),
      content: (json['content'] ?? '').toString(),
      createdAt: jsonDate(json['createdAt']) ?? DateTime.now().toUtc(),
      clientId: clientId,
      status: status,
    );
  }

  ChatMessage copyWith({
    int? id,
    String? content,
    String? clientId,
    MessageStatus? status,
  }) {
    return ChatMessage(
      id: id ?? this.id,
      conversationId: conversationId,
      senderId: senderId,
      senderNickname: senderNickname,
      senderAvatarColor: senderAvatarColor,
      type: type,
      content: content ?? this.content,
      createdAt: createdAt,
      clientId: clientId ?? this.clientId,
      status: status ?? this.status,
    );
  }

  @override
  String toString() =>
      'ChatMessage(id: $id, conversationId: $conversationId, senderId: $senderId, '
      'clientId: $clientId, status: $status)';
}
