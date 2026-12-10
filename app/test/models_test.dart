import 'package:flutter_test/flutter_test.dart';
import 'package:mini_chat/core/models/api_models.dart';
import 'package:mini_chat/core/models/conversation.dart';
import 'package:mini_chat/core/models/message.dart';
import 'package:mini_chat/core/models/user.dart';

void main() {
  group('User', () {
    test('解析协议字段', () {
      final user = User.fromJson(const {
        'id': 1,
        'username': 'alice',
        'nickname': 'Alice',
        'avatarColor': '#5B8DEF',
        'online': true,
      });

      expect(user.id, 1);
      expect(user.username, 'alice');
      expect(user.nickname, 'Alice');
      expect(user.avatarColor, '#5B8DEF');
      expect(user.online, isTrue);
    });

    test('缺失字段使用安全默认值', () {
      final user = User.fromJson(const {'id': '2', 'nickname': 'Bob'});

      expect(user.id, 2);
      expect(user.username, '');
      expect(user.avatarColor, '#5B8DEF');
      expect(user.online, isFalse);
    });

    test('copyWith 只更新在线状态', () {
      const user = User(
        id: 3,
        username: 'carol',
        nickname: 'Carol',
        avatarColor: '#3EBD93',
        online: false,
      );
      final updated = user.copyWith(online: true);

      expect(updated.online, isTrue);
      expect(updated.id, user.id);
      expect(updated.nickname, user.nickname);
    });
  });

  group('ChatMessage', () {
    test('解析协议消息', () {
      final message = ChatMessage.fromJson(const {
        'id': 101,
        'conversationId': 7,
        'senderId': 1,
        'senderNickname': 'Alice',
        'senderAvatarColor': '#5B8DEF',
        'type': 'text',
        'content': '你好',
        'createdAt': '2026-12-10T08:30:00.000Z',
      });

      expect(message.id, 101);
      expect(message.conversationId, 7);
      expect(message.senderId, 1);
      expect(message.senderNickname, 'Alice');
      expect(message.content, '你好');
      expect(message.createdAt, DateTime.utc(2026, 12, 10, 8, 30));
      expect(message.isServer, isTrue);
      expect(message.status, MessageStatus.sent);
    });

    test('WS 消息保留 clientId', () {
      final message = ChatMessage.fromJson(
        const {
          'id': 102,
          'conversationId': 7,
          'senderId': 1,
          'senderNickname': 'Alice',
          'senderAvatarColor': '#5B8DEF',
          'type': 'text',
          'content': 'ack',
          'createdAt': '2026-12-10T08:30:00.000Z',
        },
        clientId: 'client-1',
      );

      expect(message.clientId, 'client-1');
    });

    test('协议 v1.1 历史消息解析 clientId', () {
      final message = ChatMessage.fromJson(const {
        'id': 103,
        'conversationId': 7,
        'senderId': 1,
        'senderNickname': 'Alice',
        'senderAvatarColor': '#5B8DEF',
        'type': 'text',
        'content': 'history',
        'clientId': 'history-client',
        'createdAt': '2026-12-10T08:30:00.000Z',
      });

      expect(message.clientId, 'history-client');
    });

    test('显式 clientId 参数覆盖 JSON 字段', () {
      final message = ChatMessage.fromJson(
        const {
          'id': 104,
          'conversationId': 7,
          'senderId': 1,
          'senderNickname': 'Alice',
          'senderAvatarColor': '#5B8DEF',
          'type': 'text',
          'content': 'override',
          'clientId': 'json-client',
          'createdAt': '2026-12-10T08:30:00.000Z',
        },
        clientId: 'explicit-client',
      );

      expect(message.clientId, 'explicit-client');
    });

    test('缺失或空 clientId 解析为 null', () {
      const base = {
        'id': 105,
        'conversationId': 7,
        'senderId': 1,
        'senderNickname': 'Alice',
        'senderAvatarColor': '#5B8DEF',
        'type': 'text',
        'content': 'legacy',
        'createdAt': '2026-12-10T08:30:00.000Z',
      };

      expect(ChatMessage.fromJson(base).clientId, isNull);
      expect(
        ChatMessage.fromJson({...base, 'clientId': ''}).clientId,
        isNull,
      );
    });

    test('本地消息 id 为 0 且可复制状态', () {
      final local = ChatMessage(
        id: 0,
        conversationId: 7,
        senderId: 1,
        senderNickname: 'Alice',
        senderAvatarColor: '#5B8DEF',
        content: 'pending',
        createdAt: DateTime.utc(2026, 12, 10),
        clientId: 'c-1',
        status: MessageStatus.pending,
      );

      expect(local.isLocal, isTrue);
      expect(local.isServer, isFalse);

      final failed = local.copyWith(status: MessageStatus.failed);
      expect(failed.status, MessageStatus.failed);
      expect(failed.clientId, 'c-1');
      expect(failed.content, 'pending');
    });
  });

  group('Conversation', () {
    Map<String, dynamic> conversationJson({Object? lastMessage}) => {
          'id': 7,
          'type': 'dm',
          'name': null,
          'members': const [
            {
              'id': 1,
              'username': 'alice',
              'nickname': 'Alice',
              'avatarColor': '#5B8DEF',
              'online': true,
            },
            {
              'id': 2,
              'username': 'bob',
              'nickname': 'Bob',
              'avatarColor': '#E8833A',
              'online': false,
            },
          ],
          'lastMessage': lastMessage,
          'unreadCount': 0,
          'updatedAt': '2026-12-10T08:30:00.000Z',
          'createdAt': '2026-12-10T08:00:00.000Z',
        };

    test('解析成员、最后消息与时间', () {
      final conversation = Conversation.fromJson(
        conversationJson(
          lastMessage: const {
            'id': 101,
            'conversationId': 7,
            'senderId': 2,
            'senderNickname': 'Bob',
            'senderAvatarColor': '#E8833A',
            'type': 'text',
            'content': '你好',
            'createdAt': '2026-12-10T08:30:00.000Z',
          },
        ),
      );

      expect(conversation.id, 7);
      expect(conversation.isGroup, isFalse);
      expect(conversation.members, hasLength(2));
      expect(conversation.lastMessage?.id, 101);
      expect(conversation.updatedAt, DateTime.utc(2026, 12, 10, 8, 30));
      expect(conversation.otherMember(1)?.nickname, 'Bob');
      expect(conversation.displayName(1), 'Bob');
    });

    test('lastMessage 为 null 时可解析', () {
      final conversation = Conversation.fromJson(conversationJson());

      expect(conversation.lastMessage, isNull);
      expect(conversation.unreadCount, 0);
    });

    test('群聊使用群名展示', () {
      final conversation = Conversation.fromJson({
        ...conversationJson(),
        'type': 'group',
        'name': '项目讨论',
      });

      expect(conversation.isGroup, isTrue);
      expect(conversation.displayName(1), '项目讨论');
    });
  });

  group('API 响应模型', () {
    test('AuthResult 解析 token 与 user', () {
      final result = AuthResult.fromJson(const {
        'token': 'jwt-token',
        'user': {
          'id': 1,
          'username': 'alice',
          'nickname': 'Alice',
          'avatarColor': '#5B8DEF',
          'online': false,
        },
      });

      expect(result.token, 'jwt-token');
      expect(result.user.username, 'alice');
      expect(result.user.online, isFalse);
    });

    test('MessagePage 解析消息、clientId 与 hasMore', () {
      final page = MessagePage.fromJson(const {
        'messages': [
          {
            'id': 1,
            'conversationId': 7,
            'senderId': 1,
            'senderNickname': 'Alice',
            'senderAvatarColor': '#5B8DEF',
            'type': 'text',
            'content': 'hi',
            'clientId': 'history-1',
            'createdAt': '2026-12-10T08:30:00.000Z',
          },
        ],
        'hasMore': true,
      });

      expect(page.messages, hasLength(1));
      expect(page.messages.first.content, 'hi');
      expect(page.messages.first.clientId, 'history-1');
      expect(page.hasMore, isTrue);
    });
  });
}
