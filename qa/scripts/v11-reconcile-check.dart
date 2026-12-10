// 协议 v1.1 残余 P2 根除的独立复核（纯 Dart，不依赖 app/test）。
//
// 运行（worktree 根目录）：
//   dart --packages=app/.dart_tool/package_config.json qa/scripts/v11-reconcile-check.dart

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

List<String?> ids(Iterable<ChatMessage> messages) =>
    messages.map((m) => m.clientId).toList(growable: false);

void main() {
  print('## 原残余场景：旧历史 clientId=A + 新 pending clientId=B');
  {
    final oldHistory = history(10, clientId: 'A', content: 'ok', createdAt: base);
    final newPending = local('B', content: 'ok', createdAt: base.add(const Duration(seconds: 60)));
    final kept = reconcileLocalMessages(
      serverMessages: [oldHistory],
      localMessages: [newPending],
    );
    check(kept.length == 1 && kept.single.clientId == 'B', 'B 未被 A 消费，仍然保留', ids(kept).toString());
    check(kept.single.status == MessageStatus.pending, '保留项状态仍为 pending');
  }

  print('## 原残余场景（failed 状态）');
  {
    final oldHistory = history(10, clientId: 'A', content: 'ok', createdAt: base);
    final newFailed = local(
      'B',
      content: 'ok',
      createdAt: base.add(const Duration(seconds: 30)),
      status: MessageStatus.failed,
    );
    final kept = reconcileLocalMessages(
      serverMessages: [oldHistory],
      localMessages: [newFailed],
    );
    check(kept.length == 1 && kept.single.clientId == 'B' && kept.single.status == MessageStatus.failed,
        'failed 的 B 仍可重试', ids(kept).toString());
  }

  print('## 正常场景：pending 与历史 clientId 一致');
  {
    final pending = local('B', content: 'ok', createdAt: base);
    final confirmed = history(10, clientId: 'B', content: 'ok', createdAt: base.add(const Duration(seconds: 4)));
    final kept = reconcileLocalMessages(
      serverMessages: [confirmed],
      localMessages: [pending],
    );
    check(kept.isEmpty, 'clientId 一致的 pending 被精确消解为已发送');
  }

  print('## 两条同文本 pending，仅对应 clientId 的一条被消解');
  {
    final c1 = local('c-1', content: 'ok', createdAt: base);
    final c2 = local('c-2', content: 'ok', createdAt: base.add(const Duration(seconds: 2)));
    final servers = [history(10, clientId: 'c-1', content: 'ok', createdAt: base.add(const Duration(seconds: 1)))];
    final kept = reconcileLocalMessages(serverMessages: servers, localMessages: [c1, c2]);
    check(kept.length == 1 && kept.single.clientId == 'c-2', '只消解 c-1，保留 c-2', ids(kept).toString());
  }

  print('## 历史 clientId 与任何本地消息都不匹配时，不回退模糊匹配');
  {
    final c1 = local('c-1', content: 'ok', createdAt: base);
    final servers = [history(10, clientId: 'other', content: 'ok', createdAt: base)];
    final kept = reconcileLocalMessages(serverMessages: servers, localMessages: [c1]);
    check(kept.length == 1 && kept.single.clientId == 'c-1', 'c-1 保留');
  }

  print('## 双方都无 clientId 的旧数据：一对一模糊匹配仍工作');
  {
    final legacyLocal = local(null, content: 'legacy', createdAt: base);
    final legacyHistory = history(10, content: 'legacy', createdAt: base.add(const Duration(seconds: 3)));
    final kept = reconcileLocalMessages(
      serverMessages: [legacyHistory],
      localMessages: [legacyLocal],
    );
    check(kept.isEmpty, '旧本地/旧历史按同发送者 + 同内容 + 5 分钟消解');

    final localA = local(null, content: 'ok', createdAt: base);
    final localB = local(null, content: 'ok', createdAt: base.add(const Duration(seconds: 2)));
    final oneHistory = history(11, content: 'ok', createdAt: base.add(const Duration(seconds: 1)));
    final keptTwo = reconcileLocalMessages(
      serverMessages: [oneHistory],
      localMessages: [localA, localB],
    );
    check(keptTwo.length == 1, '旧数据一对一：一条历史最多消费一条本地', '${keptTwo.length}');
  }

  print('## 遗留限制：旧历史 clientId=null + 新本地 clientId=B');
  {
    final legacyHistory = history(10, content: 'ok', createdAt: base);
    final newPending = local('B', content: 'ok', createdAt: base.add(const Duration(seconds: 5)));
    final kept = reconcileLocalMessages(
      serverMessages: [legacyHistory],
      localMessages: [newPending],
    );
    check(
      kept.length == 1 && kept.single.clientId == 'B',
      '保守行为：B 不被旧历史消解（可能显示为重复/待重试）',
      ids(kept).toString(),
    );
  }

  print('## 模型解析：ChatMessage.fromJson 的 clientId');
  {
    Map<String, dynamic> json([String? clientId]) => {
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

    check(ChatMessage.fromJson(json('history-client')).clientId == 'history-client', 'REST 历史解析 clientId');
    check(
      ChatMessage.fromJson(json('json-client'), clientId: 'explicit').clientId == 'explicit',
      '显式参数优先于 JSON 字段',
    );
    check(ChatMessage.fromJson(json()).clientId == null, '缺失 clientId → null');
    check(ChatMessage.fromJson(json('')).clientId == null, '空 clientId → null');
  }

  print('## mergeMessages：REST 历史带 clientId 时的去重');
  {
    final pending = local('B', content: 'ok');
    final mergedSame = mergeMessages([pending], [history(10, clientId: 'B', content: 'ok')]);
    check(
      mergedSame.length == 1 && mergedSame.single.isServer && mergedSame.single.id == 10,
      'clientId 一致的历史替换本地 pending',
    );

    final pendingC = local('C', content: 'ok');
    final mergedDiff = mergeMessages([pendingC], [history(10, clientId: 'B', content: 'ok')]);
    check(
      mergedDiff.length == 2 && mergedDiff.last.clientId == 'C',
      'clientId 不一致时保留本地 pending',
    );

    final legacyPending = local('B', content: 'ok');
    final mergedLegacy = mergeMessages([legacyPending], [history(10, content: 'ok')]);
    check(
      mergedLegacy.length == 2 && mergedLegacy.last.clientId == 'B',
      '旧历史（无 clientId）不会在 merge 阶段误删带 clientId 的 pending',
    );
  }

  print('## 断线补拉形态：多条历史 + 未落库 pending');
  {
    final confirmed = local('A', content: 'old', createdAt: base, status: MessageStatus.failed);
    final unsent = local('B', content: 'new', createdAt: base.add(const Duration(seconds: 20)), status: MessageStatus.failed);
    final servers = [
      history(10, clientId: 'A', content: 'old', createdAt: base.add(const Duration(seconds: 1))),
    ];
    final kept = reconcileLocalMessages(serverMessages: servers, localMessages: [confirmed, unsent]);
    check(
      kept.length == 1 && kept.single.clientId == 'B',
      'A 被消解，B 保留可重试',
      ids(kept).toString(),
    );
    final merged = mergeMessages(servers, kept);
    check(
      merged.length == 2 && merged.first.id == 10 && merged.last.clientId == 'B',
      '合并后服务端消息在前、本地 pending 在后',
    );
  }

  print('## 新观察：clientId 精确匹配未绑定发送者');
  {
    final victimPending = local('X', senderId: 1, content: 'mine');
    final otherUserHistory = history(10, clientId: 'X', senderId: 2, content: 'theirs');
    final kept = reconcileLocalMessages(
      serverMessages: [otherUserHistory],
      localMessages: [victimPending],
    );
    final merged = mergeMessages([victimPending], [otherUserHistory]);
    final reproduced = kept.isEmpty && merged.length == 1;
    check(reproduced, '确认：其他发送者复用同一 clientId 会消解本地 pending', ids(kept).toString());
    if (reproduced) {
      observations.add(
        'clientId 精确匹配未校验发送者：同会话成员（或客户端 bug）复用某个 pending 的 clientId 时，'
        'receiving 端会把它当成自己的确认而移除 pending；正常 UUID 碰撞概率可忽略，但可考虑在本地消解时要求 senderId 一致。',
      );
    }
  }

  print('\n${'-' * 56}');
  print('通过 $passed 项，失败 ${failures.length} 项，新观察 ${observations.length} 项。');
  for (final failure in failures) {
    print('  ✗ $failure');
  }
  for (final observation in observations) {
    print('  ! $observation');
  }
  if (failures.isNotEmpty) {
    throw StateError('${failures.length} 项失败');
  }
}
