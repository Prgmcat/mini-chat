import 'package:flutter_test/flutter_test.dart';
import 'package:mini_chat/core/message_merge.dart';
import 'package:mini_chat/core/models/message.dart';

ChatMessage serverMessage(
  int id, {
  String? clientId,
  String content = 'server',
  int senderId = 2,
}) {
  return ChatMessage(
    id: id,
    conversationId: 7,
    senderId: senderId,
    senderNickname: 'Bob',
    senderAvatarColor: '#E8833A',
    content: content,
    createdAt: DateTime.utc(2026, 1, 1).add(Duration(seconds: id)),
    clientId: clientId,
  );
}

ChatMessage localMessage(
  String clientId, {
  DateTime? createdAt,
  MessageStatus status = MessageStatus.pending,
  String content = 'local',
}) {
  return ChatMessage(
    id: 0,
    conversationId: 7,
    senderId: 1,
    senderNickname: 'Alice',
    senderAvatarColor: '#5B8DEF',
    content: content,
    createdAt: createdAt ?? DateTime.utc(2026, 1, 1),
    clientId: clientId,
    status: status,
  );
}

void main() {
  group('mergeMessages', () {
    test('服务端消息按 id 去重并升序', () {
      final merged = mergeMessages(
        [serverMessage(1), serverMessage(3)],
        [serverMessage(2), serverMessage(3, content: 'updated')],
      );

      expect(merged.map((message) => message.id), [1, 2, 3]);
      expect(merged.last.content, 'updated');
    });

    test('带 clientId 的服务端消息替换本地乐观消息', () {
      final merged = mergeMessages(
        [localMessage('c-1')],
        [serverMessage(5, clientId: 'c-1', content: 'ack')],
      );

      expect(merged, hasLength(1));
      expect(merged.single.id, 5);
      expect(merged.single.content, 'ack');
      expect(merged.single.clientId, 'c-1');
      expect(merged.single.status, MessageStatus.sent);
    });

    test('多条本地消息按创建时间追加在服务端消息之后', () {
      final first = localMessage(
        'a',
        createdAt: DateTime.utc(2026, 1, 2),
      );
      final second = localMessage(
        'b',
        createdAt: DateTime.utc(2026, 1, 1),
      );

      final merged = mergeMessages([first], [serverMessage(1), second]);

      expect(merged.map((message) => message.isServer), [true, false, false]);
      expect(merged[1].clientId, 'b');
      expect(merged[2].clientId, 'a');
    });

    test('同一 clientId 的本地状态更新会覆盖旧值', () {
      final pending = localMessage('c-1');
      final failed = pending.copyWith(status: MessageStatus.failed);

      final merged = mergeMessages([pending], [failed]);

      expect(merged, hasLength(1));
      expect(merged.single.status, MessageStatus.failed);
    });

    test('重复 clientId 的本地消息只保留一条', () {
      final merged = mergeMessages(
        [localMessage('c-1')],
        [localMessage('c-1', content: 'newer')],
      );

      expect(merged, hasLength(1));
      expect(merged.single.content, 'newer');
    });
  });

  group('id 边界', () {
    test('lowestServerId / highestServerId 忽略本地消息', () {
      final messages = [
        localMessage('c-1'),
        serverMessage(4),
        serverMessage(9),
      ];

      expect(lowestServerId(messages), 4);
      expect(highestServerId(messages), 9);
    });

    test('没有服务端消息时返回 null', () {
      expect(lowestServerId([localMessage('c-1')]), isNull);
      expect(highestServerId([localMessage('c-1')]), isNull);
      expect(highestServerId(const []), isNull);
    });
  });
}
