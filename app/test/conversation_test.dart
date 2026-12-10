import 'package:flutter_test/flutter_test.dart';
import 'package:mini_chat/core/models/conversation.dart';
import 'package:mini_chat/core/models/message.dart';
import 'package:mini_chat/core/models/user.dart';

const User alice = User(
  id: 1,
  username: 'alice',
  nickname: 'Alice',
  avatarColor: '#5B8DEF',
  online: true,
);

const User bob = User(
  id: 2,
  username: 'bob',
  nickname: 'Bob',
  avatarColor: '#E8833A',
  online: false,
);

ChatMessage message(
  int id, {
  int senderId = 2,
  DateTime? createdAt,
}) {
  return ChatMessage(
    id: id,
    conversationId: 7,
    senderId: senderId,
    senderNickname: senderId == 2 ? 'Bob' : 'Alice',
    senderAvatarColor: '#E8833A',
    content: 'msg-$id',
    createdAt: createdAt ?? DateTime.utc(2026, 12, 10, 8, 30),
  );
}

Conversation conversation({
  ChatMessage? lastMessage,
  int unreadCount = 2,
}) {
  final last = lastMessage ?? message(10);
  return Conversation(
    id: 7,
    type: 'dm',
    name: null,
    members: const [alice, bob],
    lastMessage: last,
    unreadCount: unreadCount,
    updatedAt: last.createdAt,
    createdAt: DateTime.utc(2026, 12, 10, 7),
  );
}

void main() {
  group('applyIncomingMessage', () {
    test('非当前会话且对方发送时未读 +1', () {
      final incoming = message(
        11,
        createdAt: DateTime.utc(2026, 12, 10, 9),
      );
      final updated = conversation().applyIncomingMessage(
        incoming,
        isActive: false,
        currentUserId: alice.id,
      );

      expect(updated.unreadCount, 3);
      expect(updated.lastMessage?.id, 11);
      expect(updated.updatedAt, incoming.createdAt);
    });

    test('当前打开的会话不增加未读', () {
      final updated = conversation().applyIncomingMessage(
        message(11),
        isActive: true,
        currentUserId: alice.id,
      );

      expect(updated.unreadCount, 2);
      expect(updated.lastMessage?.id, 11);
    });

    test('自己发送的消息不增加未读', () {
      final updated = conversation().applyIncomingMessage(
        message(11, senderId: alice.id),
        isActive: false,
        currentUserId: alice.id,
      );

      expect(updated.unreadCount, 2);
      expect(updated.lastMessage?.id, 11);
    });

    test('迟到的旧消息不改变最后消息与未读', () {
      final original = conversation();
      final updated = original.applyIncomingMessage(
        message(5),
        isActive: false,
        currentUserId: alice.id,
      );

      expect(updated.unreadCount, original.unreadCount);
      expect(updated.lastMessage?.id, 10);
      expect(updated.updatedAt, original.updatedAt);
    });

    test('没有最后消息时直接写入', () {
      final updated = Conversation(
        id: 7,
        type: 'dm',
        name: null,
        members: const [alice, bob],
        lastMessage: null,
        unreadCount: 0,
        updatedAt: DateTime.utc(2026, 12, 10, 7),
        createdAt: DateTime.utc(2026, 12, 10, 7),
      ).applyIncomingMessage(
        message(11),
        isActive: false,
        currentUserId: alice.id,
      );

      expect(updated.lastMessage?.id, 11);
      expect(updated.unreadCount, 1);
    });
  });

  group('sortConversations', () {
    test('按 updatedAt 降序排列', () {
      Conversation item(int id, DateTime updatedAt) => Conversation(
            id: id,
            type: 'dm',
            name: null,
            members: const [alice, bob],
            lastMessage: null,
            unreadCount: 0,
            updatedAt: updatedAt,
            createdAt: updatedAt,
          );

      final sorted = sortConversations([
        item(1, DateTime.utc(2026, 12, 10, 8)),
        item(2, DateTime.utc(2026, 12, 10, 10)),
        item(3, DateTime.utc(2026, 12, 10, 9)),
      ]);

      expect(sorted.map((conversation) => conversation.id), [2, 3, 1]);
    });
  });

  test('withUnreadCount 清零未读', () {
    expect(conversation().withUnreadCount(0).unreadCount, 0);
  });
}
