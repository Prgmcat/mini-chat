import 'package:flutter_test/flutter_test.dart';
import 'package:mini_chat/core/realtime_service.dart';

Map<String, dynamic> messageJson({String? clientId}) {
  return <String, dynamic>{
    'id': 101,
    'conversationId': 7,
    'senderId': 1,
    'senderNickname': 'Alice',
    'senderAvatarColor': '#5B8DEF',
    'type': 'text',
    'content': '你好',
    'createdAt': '2026-12-10T08:30:00.000Z',
    if (clientId != null) 'clientId': clientId,
  };
}

void main() {
  group('parseMessageNewEvent', () {
    test('协议 v1.1：优先使用 message.clientId', () {
      final message = parseMessageNewEvent({
        'type': 'message.new',
        'clientId': 'top-level',
        'message': messageJson(clientId: 'authoritative'),
      });

      expect(message, isNotNull);
      expect(message!.clientId, 'authoritative');
      expect(message.id, 101);
      expect(message.conversationId, 7);
      expect(message.content, '你好');
    });

    test('message.clientId 缺失时回退顶层 clientId', () {
      final message = parseMessageNewEvent({
        'type': 'message.new',
        'clientId': 'top-level',
        'message': messageJson(),
      });

      expect(message!.clientId, 'top-level');
    });

    test('message.clientId 为空时回退顶层 clientId', () {
      final message = parseMessageNewEvent({
        'type': 'message.new',
        'clientId': 'top-level',
        'message': messageJson(clientId: ''),
      });

      expect(message!.clientId, 'top-level');
    });

    test('两者都缺失时 clientId 为 null', () {
      final message = parseMessageNewEvent({
        'type': 'message.new',
        'message': messageJson(),
      });

      expect(message!.clientId, isNull);
    });

    test('message 不是对象时返回 null', () {
      expect(
        parseMessageNewEvent({
          'type': 'message.new',
          'message': 'oops',
        }),
        isNull,
      );
    });
  });
}
