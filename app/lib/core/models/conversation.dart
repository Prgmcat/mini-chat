import 'json_utils.dart';
import 'message.dart';
import 'user.dart';

/// 协议 2.3 定义的会话对象。
class Conversation {
  const Conversation({
    required this.id,
    required this.type,
    required this.name,
    required this.members,
    required this.lastMessage,
    required this.unreadCount,
    required this.updatedAt,
    required this.createdAt,
  });

  final int id;
  final String type;
  final String? name;
  final List<User> members;
  final ChatMessage? lastMessage;
  final int unreadCount;
  final DateTime updatedAt;
  final DateTime createdAt;

  bool get isGroup => type == 'group';

  User? otherMember(int currentUserId) {
    for (final member in members) {
      if (member.id != currentUserId) return member;
    }
    return null;
  }

  String displayName(int currentUserId) {
    if (isGroup) {
      final groupName = name?.trim() ?? '';
      return groupName.isEmpty ? '群聊' : groupName;
    }
    return otherMember(currentUserId)?.nickname ?? '私聊';
  }

  factory Conversation.fromJson(Map<String, dynamic> json) {
    final lastRaw = json['lastMessage'];
    return Conversation(
      id: jsonInt(json['id']),
      type: (json['type'] ?? 'dm').toString(),
      name: json['name']?.toString(),
      members: jsonMapList(json['members'])
          .map(User.fromJson)
          .toList(growable: false),
      lastMessage:
          lastRaw == null ? null : ChatMessage.fromJson(jsonMap(lastRaw)),
      unreadCount: jsonInt(json['unreadCount']),
      updatedAt: jsonDate(json['updatedAt']) ?? DateTime.now().toUtc(),
      createdAt: jsonDate(json['createdAt']) ?? DateTime.now().toUtc(),
    );
  }

  Conversation copyWith({
    String? name,
    List<User>? members,
    ChatMessage? lastMessage,
    int? unreadCount,
    DateTime? updatedAt,
  }) {
    return Conversation(
      id: id,
      type: type,
      name: name ?? this.name,
      members: members ?? this.members,
      lastMessage: lastMessage ?? this.lastMessage,
      unreadCount: unreadCount ?? this.unreadCount,
      updatedAt: updatedAt ?? this.updatedAt,
      createdAt: createdAt,
    );
  }

  /// 收到新消息时更新会话。当前打开的会话或自己发送的消息不计未读。
  /// 迟到的旧消息不改变最后消息与未读数。
  Conversation applyIncomingMessage(
    ChatMessage message, {
    required bool isActive,
    required int currentUserId,
  }) {
    if (message.isServer &&
        lastMessage != null &&
        message.id <= lastMessage!.id) {
      return this;
    }
    final shouldIncrement = !isActive && message.senderId != currentUserId;
    return copyWith(
      lastMessage: message,
      updatedAt: message.createdAt,
      unreadCount: shouldIncrement ? unreadCount + 1 : unreadCount,
    );
  }

  Conversation withUnreadCount(int count) => copyWith(unreadCount: count);
}

/// 会话按最近活跃时间降序。
List<Conversation> sortConversations(Iterable<Conversation> conversations) {
  final list = conversations.toList(growable: false);
  list.sort((a, b) {
    final byTime = b.updatedAt.compareTo(a.updatedAt);
    if (byTime != 0) return byTime;
    return b.id.compareTo(a.id);
  });
  return list;
}
