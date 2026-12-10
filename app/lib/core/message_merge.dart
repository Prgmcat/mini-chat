import 'models/message.dart';

/// 合并消息并保证：
/// - 服务端消息按 id 升序、按 id 去重；
/// - 带 clientId 的服务端消息替换对应的本地乐观消息；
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
        (existing) => existing.clientId == message.clientId,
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
        locals.removeWhere((local) => local.clientId == message.clientId);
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
