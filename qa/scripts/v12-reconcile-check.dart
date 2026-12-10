// 协议 v1.2 sender 限定独立复核（纯 Dart，不依赖 app/test）。
//
// 运行（worktree 根目录）：
//   dart --packages=app/.dart_tool/package_config.json qa/scripts/v12-reconcile-check.dart

import 'package:mini_chat/core/message_merge.dart';
import 'package:mini_chat/core/models/message.dart';

int passed = 0;
final List<String> failures = [];
final List<String> observations = [];

void check(bool cond, String label, [String detail = '']) {
  if (cond) {
    passed += 1;
    print('  ✓ $label');
  } else {
    failures.add('$label${detail.isEmpty ? '' : ' — $detail'}');
    print('  ✗ $label${detail.isEmpty ? '' : ' — $detail'}');
  }
}

final DateTime base = DateTime.utc(2026, 1, 1, 8);

ChatMessage local(
  String? clientId, {
  String content = 'ok',
  int senderId = 1,
  DateTime? createdAt,
  MessageStatus status = MessageStatus.pending,
}) {
  return ChatMessage(
    id: 0,
    conversationId: 7,
    senderId: senderId,
    senderNickname: senderId == 1 ? 'Alice' : 'Bob',
    senderAvatarColor: '#5B8DEF',
    content: content,
    createdAt: createdAt ?? base,
    clientId: clientId,
    status: status,
  );
}

ChatMessage history(
  int id, {
  String? clientId,
  String content = 'ok',
  int senderId = 1,
  DateTime? createdAt,
}) {
  return ChatMessage(
    id: id,
    conversationId: 7,
    senderId: senderId,
    senderNickname: senderId == 1 ? 'Alice' : 'Bob',
    senderAvatarColor: '#5B8DEF',
    content: content,
    createdAt: createdAt ?? base.add(Duration(seconds: id)),
    clientId: clientId,
  );
}

List<String> labels(Iterable<ChatMessage> messages) =>
    messages.map((m) => 'sender=${m.senderId}:client=${m.clientId}:id=${m.id}').toList(growable: false);

void main() {
  print('## clientId 相同、senderId 不同：不消费本地 pending');
  {
    final pending = local('X', senderId: 1, content: 'mine');
    final otherSender = history(10, clientId: 'X', senderId: 2, content: 'theirs');
    final kept = reconcileLocalMessages(
      serverMessages: [otherSender],
      localMessages: [pending],
    );
    check(kept.length == 1 && kept.single.senderId == 1, 'reconcile 保留本地 pending', labels(kept).toString());

    final merged = mergeMessages([pending], [otherSender]);
    check(
      merged.where((m) => m.isLocal).length == 1 && merged.where((m) => m.isServer).length == 1,
      'mergeMessages 保留本地 pending 与服务端消息',
      labels(merged).toString(),
    );
    check(
      merged.firstWhere((m) => m.isLocal).status == MessageStatus.pending,
      '本地 pending 状态未被改变',
    );
  }

  print('## 同 senderId + 同 clientId：精确消解');
  {
    final pending = local('X', senderId: 1, content: 'mine');
    final confirmed = history(10, clientId: 'X', senderId: 1, content: 'mine');
    final kept = reconcileLocalMessages(
      serverMessages: [confirmed],
      localMessages: [pending],
    );
    check(kept.isEmpty, 'pending 被消解');

    final merged = mergeMessages([pending], [confirmed]);
    check(
      merged.length == 1 && merged.single.isServer && merged.single.status == MessageStatus.sent,
      'mergeMessages 用服务端消息替换本地 pending',
      labels(merged).toString(),
    );
  }

  print('## 同 senderId + 同 clientId、内容不同（服务端首写生效）');
  {
    final pending = local('X', senderId: 1, content: 'retry content');
    final confirmed = history(10, clientId: 'X', senderId: 1, content: 'original content');
    final kept = reconcileLocalMessages(
      serverMessages: [confirmed],
      localMessages: [pending],
    );
    check(kept.isEmpty, '仍按 (senderId, clientId) 精确消解（幂等键优先于内容）');
    final merged = mergeMessages([pending], [confirmed]);
    check(
      merged.length == 1 && merged.single.content == 'original content',
      '显示服务端首次写入的内容',
    );
  }

  print('## 多条本地消息：仅同 sender+clientId 的一条被消费');
  {
    final sameKey = local('shared', senderId: 1, content: 'a');
    final otherSenderSameKey = local('shared', senderId: 2, content: 'b');
    final server = history(10, clientId: 'shared', senderId: 1, content: 'a');
    final kept = reconcileLocalMessages(
      serverMessages: [server],
      localMessages: [sameKey, otherSenderSameKey],
    );
    check(kept.length == 1 && kept.single.senderId == 2, 'sender=2 的本地消息保留', labels(kept).toString());
  }

  print('## 服务端两条同 clientId、不同 sender：只消费自己的');
  {
    final ownPending = local('X', senderId: 1, content: 'mine');
    final servers = [
      history(10, clientId: 'X', senderId: 2, content: 'theirs'),
      history(11, clientId: 'X', senderId: 1, content: 'mine'),
    ];
    final kept = reconcileLocalMessages(serverMessages: servers, localMessages: [ownPending]);
    check(kept.isEmpty, '自己的服务端消息消费自己的 pending，他人同 key 不干扰');
    final merged = mergeMessages([ownPending], servers);
    check(merged.where((m) => m.isLocal).isEmpty, 'mergeMessages 同样只消费自己的 pending');
  }

  print('## 旧数据模糊匹配仍限定同发送者');
  {
    final legacyLocal = local(null, senderId: 2, content: 'legacy');
    final sameSender = history(10, content: 'legacy', senderId: 2, createdAt: base.add(const Duration(seconds: 3)));
    check(
      reconcileLocalMessages(serverMessages: [sameSender], localMessages: [legacyLocal]).isEmpty,
      '同发送者 + 同内容 + 5 分钟内 → 消解',
    );

    final otherSender = history(11, content: 'legacy', senderId: 1, createdAt: base.add(const Duration(seconds: 3)));
    final keptOther = reconcileLocalMessages(serverMessages: [otherSender], localMessages: [legacyLocal]);
    check(keptOther.length == 1 && keptOther.single.senderId == 2, '不同发送者 → 不消解', labels(keptOther).toString());
  }

  print('## 本地 pending 去重也按 (senderId, clientId)');
  {
    final first = local('shared', senderId: 1, content: 'a');
    final second = local('shared', senderId: 2, content: 'b');
    final merged = mergeMessages([first], [second]);
    check(
      merged.length == 2 && merged.where((m) => m.isLocal).length == 2,
      '同 clientId 不同 sender 的两条本地消息都保留',
      labels(merged).toString(),
    );

    final updated = local('shared', senderId: 1, content: 'a2', status: MessageStatus.failed);
    final mergedUpdate = mergeMessages([first], [updated]);
    check(
      mergedUpdate.length == 1 && mergedUpdate.single.content == 'a2' && mergedUpdate.single.status == MessageStatus.failed,
      '同 sender+clientId 的本地状态更新覆盖旧值',
    );
  }

  print('## 原残余 P2 仍保持修复（同 sender、不同 clientId）');
  {
    final old = history(10, clientId: 'A', senderId: 1, content: 'ok', createdAt: base);
    final pending = local('B', senderId: 1, content: 'ok', createdAt: base.add(const Duration(seconds: 60)));
    final kept = reconcileLocalMessages(serverMessages: [old], localMessages: [pending]);
    check(kept.length == 1 && kept.single.clientId == 'B', 'B 不被 A 消费', labels(kept).toString());
  }

  print('## 断线补拉形态：自己确认 + 他人同 key + 未落库项');
  {
    final confirmed = local('A', senderId: 1, content: 'old');
    final unsent = local('B', senderId: 1, content: 'new', status: MessageStatus.failed);
    final servers = [
      history(10, clientId: 'A', senderId: 1, content: 'old'),
      history(11, clientId: 'B', senderId: 2, content: 'other user same key'),
    ];
    final kept = reconcileLocalMessages(serverMessages: servers, localMessages: [confirmed, unsent]);
    check(
      kept.length == 1 && kept.single.clientId == 'B' && kept.single.senderId == 1,
      'A 消解；他人 sender 的 B 不消解自己的 B',
      labels(kept).toString(),
    );
    final merged = mergeMessages(servers, kept);
    check(
      merged.where((m) => m.isLocal).length == 1 &&
        merged.where((m) => m.isServer).length == 2,
      '合并后保留两条服务端消息与一条本地 failed',
      labels(merged).toString(),
    );
  }

  print('## 观察：幂等键不包含 content');
  {
    observations.add(
      '服务端按 (senderId, clientId) 首写生效；同一 key 携带不同 content 重试会返回首次内容，'
      '客户端应以服务端返回内容为准（本次独立复现通过，属协议定义行为）。',
    );
  }

  print('\n${'-' * 56}');
  print('通过 $passed 项，失败 ${failures.length} 项，观察 ${observations.length} 项。');
  for (final failure in failures) {
    print('  ✗ $failure');
  }
  for (final observation in observations) {
    print('  · $observation');
  }
  if (failures.isNotEmpty) {
    throw StateError('${failures.length} 项失败');
  }
}
