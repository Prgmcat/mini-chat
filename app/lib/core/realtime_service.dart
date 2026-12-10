import 'dart:async';

import 'package:flutter/foundation.dart';

import 'config.dart';
import 'models/json_utils.dart';
import 'models/message.dart';
import 'ws_client.dart';

class PresenceUpdate {
  const PresenceUpdate({required this.userId, required this.online});

  final int userId;
  final bool online;
}

class RealtimeError {
  const RealtimeError({
    required this.code,
    required this.message,
    this.clientId,
  });

  final String code;
  final String message;
  final String? clientId;
}

/// 解析 WS `message.new` 事件。
///
/// 协议 v1.1：`message.clientId` 为权威值；缺失时回退顶层 `clientId`
///（兼容旧服务端）。`message` 不是对象时返回 null。
ChatMessage? parseMessageNewEvent(Map<String, dynamic> event) {
  final raw = event['message'];
  if (raw is! Map) return null;
  final messageJson = jsonMap(raw);
  final messageClientId = _nonEmptyId(messageJson['clientId']);
  final eventClientId = _nonEmptyId(event['clientId']);
  return ChatMessage.fromJson(
    messageJson,
    clientId: messageClientId ?? eventClientId,
  );
}

String? _nonEmptyId(dynamic value) {
  if (value == null) return null;
  final text = value.toString();
  return text.isEmpty ? null : text;
}

/// 把 WS 原始事件翻译为业务事件流。
class RealtimeService {
  RealtimeService();

  WsClient? _client;
  StreamSubscription<Map<String, dynamic>>? _eventSubscription;

  final StreamController<ChatMessage> _messages =
      StreamController<ChatMessage>.broadcast();
  final StreamController<PresenceUpdate> _presenceUpdates =
      StreamController<PresenceUpdate>.broadcast();
  final StreamController<Set<int>> _onlineSnapshots =
      StreamController<Set<int>>.broadcast();
  final StreamController<WsConnectionStatus> _connection =
      StreamController<WsConnectionStatus>.broadcast();
  final StreamController<RealtimeError> _errors =
      StreamController<RealtimeError>.broadcast();

  final ValueNotifier<WsConnectionStatus> status =
      ValueNotifier<WsConnectionStatus>(WsConnectionStatus.disconnected);

  /// 服务端以 4001 关闭连接（token 失效）时回调。
  void Function()? onUnauthorized;

  Stream<ChatMessage> get messages => _messages.stream;
  Stream<PresenceUpdate> get presenceUpdates => _presenceUpdates.stream;
  Stream<Set<int>> get onlineSnapshots => _onlineSnapshots.stream;
  Stream<WsConnectionStatus> get connection => _connection.stream;
  Stream<RealtimeError> get errors => _errors.stream;

  void connect(String token) {
    if (token.isEmpty) return;
    _client?.dispose();
    final client = WsClient(
      uri: AppConfig.wsUri(token: token),
      onUnauthorized: () => onUnauthorized?.call(),
    );
    _client = client;
    client.statusListenable.addListener(_handleStatusChange);
    _eventSubscription = client.events.listen(_handleEvent);
    status.value = client.status;
    client.connect();
  }

  bool sendMessage({
    required int conversationId,
    required String clientId,
    required String content,
  }) {
    final client = _client;
    if (client == null) return false;
    return client.send({
      'type': 'message.send',
      'clientId': clientId,
      'conversationId': conversationId,
      'content': content,
    });
  }

  void _handleStatusChange() {
    final client = _client;
    if (client == null) return;
    final next = client.status;
    if (next == status.value) return;
    status.value = next;
    _connection.add(next);
  }

  void _handleEvent(Map<String, dynamic> event) {
    switch (event['type']) {
      case 'message.new':
        final message = parseMessageNewEvent(event);
        if (message != null) {
          _messages.add(message);
        }
        break;
      case 'presence.snapshot':
        final ids = <int>{};
        final raw = event['userIds'];
        if (raw is List) {
          for (final item in raw) {
            final id = jsonInt(item);
            if (id > 0) ids.add(id);
          }
        }
        _onlineSnapshots.add(ids);
        break;
      case 'presence.changed':
        final userId = jsonInt(event['userId']);
        if (userId > 0) {
          _presenceUpdates.add(
            PresenceUpdate(userId: userId, online: event['online'] == true),
          );
        }
        break;
      case 'error':
        _errors.add(
          RealtimeError(
            code: (event['code'] ?? 'INTERNAL').toString(),
            message: (event['message'] ?? '').toString(),
            clientId: event['clientId']?.toString(),
          ),
        );
        break;
      default:
        break;
    }
  }

  void dispose() {
    _eventSubscription?.cancel();
    _eventSubscription = null;
    final client = _client;
    _client = null;
    client?.statusListenable.removeListener(_handleStatusChange);
    client?.dispose();
    status.dispose();
    _messages.close();
    _presenceUpdates.close();
    _onlineSnapshots.close();
    _connection.close();
    _errors.close();
  }
}
