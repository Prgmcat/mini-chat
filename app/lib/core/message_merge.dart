import 'models/message.dart';

/// 合并消息并保证：
/// - 服务端消息按 id 升序、按 id 去重；
/// - 服务端消息按 `(senderId, clientId)` 替换对应的本地乐观消息
///   （`clientId` 是发送者维度的幂等键，不同发送者不得互相消解）；
/// - 本地 pending / failed 消息按创建时间排在服务端消息之后。
List<ChatMessage> mergeMessages(
  Iterable<ChatMessage> current,
  Iterable<ChatMessage> incoming,
) {
  final serverById = <int, ChatMessage>{};
  final locals = <ChatMessage>[];

  void addLocal(ChatMessage message) {
    if (message.clientId != null) {
      final index = locals.indexWhere(
        (existing) =>
            existing.clientId == message.clientId &&
            existing.senderId == message.senderId,
      );
      if (index >= 0) {
        locals[index] = message;
        return;
      }
    }
    locals.add(message);
  }

  for (final message in current) {
    if (message.isServer) {
      serverById[message.id] = message;
    } else {
      locals.add(message);
    }
  }

  for (final message in incoming) {
    if (message.isServer) {
      serverById[message.id] = message;
      if (message.clientId != null) {
        locals.removeWhere(
          (local) =>
              local.senderId == message.senderId &&
              local.clientId == message.clientId,
        );
      }
    } else {
      addLocal(message);
    }
  }

  final servers = serverById.values.toList()
    ..sort((a, b) => a.id.compareTo(b.id));
  locals.sort((a, b) => a.createdAt.compareTo(b.createdAt));
  return <ChatMessage>[...servers, ...locals];
}

/// 用服务端历史消解本地乐观消息，返回仍需保留的本地消息。
///
/// 规则（协议 v1.2）：
/// - 精确匹配必须同时满足 `senderId` 与 `clientId` 相同（`clientId` 是发送者维度的幂等键），
///   每条服务端消息最多消费一条本地消息；
/// - 带 `clientId` 的本地消息不得参与模糊匹配，避免被旧历史（`clientId` 为 null）误消解；
/// - 仅当服务端与本地消息都没有 `clientId` 时，才做一次一对一模糊匹配
///   （同发送者 + 同内容 + 5 分钟内），且优先消费时间最接近的那条本地消息；
/// - 每条服务端消息最多消费一条本地消息，避免相同文本的多条 pending 被一并丢弃。
List<ChatMessage> reconcileLocalMessages({
  required Iterable<ChatMessage> serverMessages,
  required Iterable<ChatMessage> localMessages,
}) {
  final server = serverMessages
      .where((message) => message.isServer)
      .toList(growable: false);
  final locals =
      localMessages.where((message) => message.isLocal).toList(growable: false);
  if (server.isEmpty || locals.isEmpty) return locals;

  final consumedLocals = <int>{};

  // 1) (senderId, clientId) 精确关联优先；clientId 是发送者维度的幂等键。
  for (final serverMessage in server) {
    final clientId = serverMessage.clientId;
    if (!_hasClientId(serverMessage)) continue;
    for (var index = 0; index < locals.length; index++) {
      if (consumedLocals.contains(index)) continue;
      final local = locals[index];
      if (local.senderId != serverMessage.senderId) continue;
      if (local.clientId == clientId) {
        consumedLocals.add(index);
        break;
      }
    }
  }

  // 2) 仅当服务端与本地消息都没有 clientId 时，才做一对一模糊匹配。
  const int maxDeltaSeconds = 300;
  for (final serverMessage in server) {
    if (_hasClientId(serverMessage)) continue;

    int? bestIndex;
    var bestDelta = maxDeltaSeconds + 1;
    for (var index = 0; index < locals.length; index++) {
      if (consumedLocals.contains(index)) continue;
      final local = locals[index];
      // 带 clientId 的本地消息只能通过精确匹配消解。
      if (_hasClientId(local)) continue;
      if (local.senderId != serverMessage.senderId) continue;
      if (local.content != serverMessage.content) continue;
      final delta =
          serverMessage.createdAt.difference(local.createdAt).inSeconds.abs();
      if (delta > maxDeltaSeconds) continue;
      if (delta < bestDelta) {
        bestDelta = delta;
        bestIndex = index;
      }
    }
    if (bestIndex != null) consumedLocals.add(bestIndex);
  }

  return <ChatMessage>[
    for (var index = 0; index < locals.length; index++)
      if (!consumedLocals.contains(index)) locals[index],
  ];
}

bool _hasClientId(ChatMessage message) {
  final clientId = message.clientId;
  return clientId != null && clientId.isNotEmpty;
}

int? lowestServerId(Iterable<ChatMessage> messages) {
  int? lowest;
  for (final message in messages) {
    if (!message.isServer) continue;
    if (lowest == null || message.id < lowest) lowest = message.id;
  }
  return lowest;
}

int? highestServerId(Iterable<ChatMessage> messages) {
  int? highest;
  for (final message in messages) {
    if (!message.isServer) continue;
    if (highest == null || message.id > highest) highest = message.id;
  }
  return highest;
}
