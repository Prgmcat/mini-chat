import 'package:flutter_test/flutter_test.dart';
import 'package:mini_chat/core/message_merge.dart';
import 'package:mini_chat/core/models/message.dart';

ChatMessage serverMessage(
  int id, {
  String? clientId,
  String content = 'server',
  int senderId = 2,
  DateTime? createdAt,
}) {
  return ChatMessage(
    id: id,
    conversationId: 7,
    senderId: senderId,
    senderNickname: 'Bob',
    senderAvatarColor: '#E8833A',
    content: content,
    createdAt: createdAt ?? DateTime.utc(2026, 1, 1).add(Duration(seconds: id)),
    clientId: clientId,
  );
}

ChatMessage localMessage(
  String? clientId, {
  DateTime? createdAt,
  MessageStatus status = MessageStatus.pending,
  String content = 'local',
  int senderId = 1,
}) {
  return ChatMessage(
    id: 0,
    conversationId: 7,
    senderId: senderId,
    senderNickname: senderId == 1 ? 'Alice' : 'Bob',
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

    test('同 senderId + 同 clientId 的服务端消息替换本地乐观消息', () {
      final merged = mergeMessages(
        [localMessage('c-1', senderId: 2)],
        [serverMessage(5, clientId: 'c-1', content: 'ack')],
      );

      expect(merged, hasLength(1));
      expect(merged.single.id, 5);
      expect(merged.single.content, 'ack');
      expect(merged.single.clientId, 'c-1');
      expect(merged.single.status, MessageStatus.sent);
    });

    test('不同 senderId 的服务端消息不替换本地 pending', () {
      final merged = mergeMessages(
        [localMessage('c-1', senderId: 2)],
        [serverMessage(5, clientId: 'c-1', senderId: 1)],
      );

      expect(merged.where((message) => message.isServer), hasLength(1));
      expect(merged.where((message) => message.isLocal), hasLength(1));
      final local = merged.firstWhere((message) => message.isLocal);
      expect(local.senderId, 2);
      expect(local.clientId, 'c-1');
      expect(local.status, MessageStatus.pending);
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

  group('reconcileLocalMessages', () {
    final base = DateTime.utc(2026, 1, 1, 8);

    test('两条相同文本只有对应 clientId 的本地消息被移除', () {
      final first = localMessage(
        'c-1',
        content: 'ok',
        senderId: 2,
        createdAt: base.add(const Duration(seconds: 4)),
        status: MessageStatus.failed,
      );
      final confirmed = localMessage(
        'c-2',
        content: 'ok',
        senderId: 2,
        createdAt: base.add(const Duration(seconds: 10)),
      );
      final server = serverMessage(
        10,
        clientId: 'c-2',
        content: 'ok',
        senderId: 2,
        createdAt: base.add(const Duration(seconds: 10)),
      );

      final kept = reconcileLocalMessages(
        serverMessages: [server],
        localMessages: [first, confirmed],
      );

      expect(kept, hasLength(1));
      expect(kept.single.clientId, 'c-1');
      expect(kept.single.status, MessageStatus.failed);
    });

    test('同 senderId + 同 clientId 精确消解为已发送', () {
      final local = localMessage(
        'c-1',
        content: 'ok',
        senderId: 2,
        createdAt: base,
      );
      final history = serverMessage(
        10,
        clientId: 'c-1',
        content: 'ok',
        senderId: 2,
        createdAt: base.add(const Duration(seconds: 2)),
      );

      final kept = reconcileLocalMessages(
        serverMessages: [history],
        localMessages: [local],
      );

      expect(kept, isEmpty);
    });

    test('clientId 相同但 senderId 不同时不消费本地 pending', () {
      final local = localMessage(
        'c-1',
        content: 'ok',
        senderId: 2,
        createdAt: base,
      );
      final otherSender = serverMessage(
        10,
        clientId: 'c-1',
        content: 'ok',
        senderId: 1,
        createdAt: base,
      );

      final kept = reconcileLocalMessages(
        serverMessages: [otherSender],
        localMessages: [local],
      );

      expect(kept, hasLength(1));
      expect(kept.single.clientId, 'c-1');
      expect(kept.single.senderId, 2);
    });

    test('不同发送者的相同文本旧数据不参与模糊匹配', () {
      final local = localMessage(
        null,
        content: 'ok',
        senderId: 2,
        createdAt: base,
      );
      final otherSender = serverMessage(
        10,
        content: 'ok',
        senderId: 1,
        createdAt: base,
      );

      final kept = reconcileLocalMessages(
        serverMessages: [otherSender],
        localMessages: [local],
      );

      expect(kept, hasLength(1));
      expect(kept.single.senderId, 2);
    });

    test('旧历史 clientId=null 不消费带 clientId 的 pending', () {
      final local = localMessage(
        'c-1',
        content: 'ok',
        senderId: 2,
        createdAt: base,
        status: MessageStatus.failed,
      );
      final oldHistory = serverMessage(
        10,
        content: 'ok',
        senderId: 2,
        createdAt: base,
      );

      final kept = reconcileLocalMessages(
        serverMessages: [oldHistory],
        localMessages: [local],
      );

      expect(kept, hasLength(1));
      expect(kept.single.clientId, 'c-1');
      expect(kept.single.status, MessageStatus.failed);
    });

    test('有 clientId 时优先精确匹配，不重复消费同文本本地消息', () {
      final first = localMessage(
        'c-1',
        content: 'ok',
        senderId: 2,
        createdAt: base.add(const Duration(seconds: 5)),
      );
      final second = localMessage(
        'c-2',
        content: 'ok',
        senderId: 2,
        createdAt: base.add(const Duration(seconds: 10)),
      );
      final server = serverMessage(
        10,
        clientId: 'c-2',
        content: 'ok',
        senderId: 2,
        createdAt: base.add(const Duration(seconds: 10)),
      );

      final kept = reconcileLocalMessages(
        serverMessages: [server],
        localMessages: [first, second],
      );

      expect(kept, hasLength(1));
      expect(kept.single.clientId, 'c-1');
    });

    test('clientId 不匹配的服务端消息不参与模糊匹配', () {
      final local = localMessage(
        'c-1',
        content: 'ok',
        senderId: 2,
        createdAt: base,
      );
      final server = serverMessage(
        10,
        clientId: 'other-client',
        content: 'ok',
        senderId: 2,
        createdAt: base.add(const Duration(seconds: 1)),
      );

      final kept = reconcileLocalMessages(
        serverMessages: [server],
        localMessages: [local],
      );

      expect(kept, hasLength(1));
      expect(kept.single.clientId, 'c-1');
    });

    test('本地与历史都没有 clientId 时一对一模糊匹配消费一条', () {
      final local = localMessage(
        null,
        content: 'ok',
        senderId: 2,
        createdAt: base,
      );
      final server = serverMessage(
        10,
        content: 'ok',
        senderId: 2,
        createdAt: base.add(const Duration(seconds: 3)),
      );

      final kept = reconcileLocalMessages(
        serverMessages: [server],
        localMessages: [local],
      );

      expect(kept, isEmpty);
    });

    test('无 clientId 时不同内容、不同发送者或超时都不匹配', () {
      final local = localMessage(
        null,
        content: 'ok',
        senderId: 2,
        createdAt: base,
      );

      expect(
        reconcileLocalMessages(
          serverMessages: [
            serverMessage(10, content: 'no', senderId: 2, createdAt: base),
          ],
          localMessages: [local],
        ),
        hasLength(1),
      );
      expect(
        reconcileLocalMessages(
          serverMessages: [
            serverMessage(10, content: 'ok', senderId: 1, createdAt: base),
          ],
          localMessages: [local],
        ),
        hasLength(1),
      );
      expect(
        reconcileLocalMessages(
          serverMessages: [
            serverMessage(
              10,
              content: 'ok',
              senderId: 2,
              createdAt: base.add(const Duration(seconds: 301)),
            ),
          ],
          localMessages: [local],
        ),
        hasLength(1),
      );
    });

    test('精确匹配与模糊匹配可分别消费不同的本地消息', () {
      final first = localMessage(
        null,
        content: 'ok',
        senderId: 2,
        createdAt: base,
      );
      final second = localMessage(
        'c-2',
        content: 'ok',
        senderId: 2,
        createdAt: base.add(const Duration(seconds: 60)),
      );

      final kept = reconcileLocalMessages(
        serverMessages: [
          serverMessage(
            10,
            clientId: 'c-2',
            content: 'ok',
            senderId: 2,
            createdAt: base.add(const Duration(seconds: 61)),
          ),
          serverMessage(
            11,
            content: 'ok',
            senderId: 2,
            createdAt: base.add(const Duration(seconds: 1)),
          ),
        ],
        localMessages: [first, second],
      );

      expect(kept, isEmpty);
    });

    test('多条本地消息与少量服务端消息：每条服务端最多消费一条', () {
      final locals = [
        localMessage(
          null,
          content: 'ok',
          senderId: 2,
          createdAt: base,
        ),
        localMessage(
          null,
          content: 'ok',
          senderId: 2,
          createdAt: base.add(const Duration(seconds: 1)),
        ),
        localMessage(
          null,
          content: 'ok',
          senderId: 2,
          createdAt: base.add(const Duration(seconds: 2)),
        ),
      ];
      final servers = [
        serverMessage(
          10,
          content: 'ok',
          senderId: 2,
          createdAt: base.add(const Duration(seconds: 1)),
        ),
        serverMessage(
          11,
          content: 'ok',
          senderId: 2,
          createdAt: base.add(const Duration(seconds: 2)),
        ),
      ];

      final kept = reconcileLocalMessages(
        serverMessages: servers,
        localMessages: locals,
      );

      expect(kept, hasLength(1));
      expect(kept.single.createdAt, base);
    });
  });
}
