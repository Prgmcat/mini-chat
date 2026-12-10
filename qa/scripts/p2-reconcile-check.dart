// P2-2 独立复核：直接调用 app/lib/core/message_merge.dart 的纯函数，
// 不依赖 app/test 中的用例，也不修改 app/ 代码。
//
// 运行（在 worktree 根目录）：
//   dart --packages=app/.dart_tool/package_config.json qa/scripts/p2-reconcile-check.dart
//
// 说明：`reconcileLocalMessages` 的 5 分钟无 clientId 模糊匹配是产品现存行为。
// 本脚本最后一个场景专门复现协调者提到的残余风险，并把它标记为 RISK（不是 pass/fail）。

import 'package:mini_chat/core/message_merge.dart';
import 'package:mini_chat/core/models/message.dart';

int passed = 0;
final List<String> failures = [];
final List<String> risks = [];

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
  String clientId, {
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

ChatMessage server(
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
  print('## 两条相同文本：一条已确认、一条未确认');
  {
    final unsent = local('c-1', createdAt: base.add(const Duration(seconds: 4)), status: MessageStatus.failed);
    final confirmed = local('c-2', createdAt: base.add(const Duration(seconds: 10)));
    final servers = [server(10, content: 'ok', createdAt: base.add(const Duration(seconds: 10)))];
    final kept = reconcileLocalMessages(serverMessages: servers, localMessages: [unsent, confirmed]);
    check(kept.length == 1 && kept.single.clientId == 'c-1', '只移除最接近的一条，保留 failed 项', ids(kept).toString());
    check(kept.single.status == MessageStatus.failed, '保留项仍为 failed，可重试', kept.single.status.name);
  }

  print('## clientId 精确匹配优先');
  {
    final first = local('c-1', createdAt: base.add(const Duration(seconds: 5)));
    final second = local('c-2', createdAt: base.add(const Duration(seconds: 10)));
    final servers = [server(10, clientId: 'c-2', content: 'ok', createdAt: base.add(const Duration(seconds: 10)))];
    final kept = reconcileLocalMessages(serverMessages: servers, localMessages: [first, second]);
    check(kept.length == 1 && kept.single.clientId == 'c-1', '只消费 clientId 对应的 c-2', ids(kept).toString());
  }

  print('## 服务端 clientId 不匹配时不回退到模糊匹配');
  {
    final item = local('c-1', createdAt: base);
    final servers = [server(10, clientId: 'other', content: 'ok', createdAt: base.add(const Duration(seconds: 1)))];
    final kept = reconcileLocalMessages(serverMessages: servers, localMessages: [item]);
    check(kept.length == 1 && kept.single.clientId == 'c-1', '本地 c-1 保留', ids(kept).toString());
  }

  print('## 无 clientId：一对一、时间最近优先');
  {
    final l1 = local('c-1', createdAt: base);
    final l2 = local('c-2', createdAt: base.add(const Duration(seconds: 60)));
    final servers = [server(10, content: 'ok', createdAt: base.add(const Duration(seconds: 1)))];
    final kept = reconcileLocalMessages(serverMessages: servers, localMessages: [l1, l2]);
    check(kept.length == 1 && kept.single.clientId == 'c-2', '消费时间最近的 c-1，保留 c-2', ids(kept).toString());
  }

  print('## 多条服务端消息各消费一条');
  {
    final locals = [
      local('c-1', createdAt: base),
      local('c-2', createdAt: base.add(const Duration(seconds: 1))),
      local('c-3', createdAt: base.add(const Duration(seconds: 2))),
    ];
    final servers = [
      server(10, content: 'ok', createdAt: base.add(const Duration(seconds: 1))),
      server(11, content: 'ok', createdAt: base.add(const Duration(seconds: 2))),
    ];
    final kept = reconcileLocalMessages(serverMessages: servers, localMessages: locals);
    check(kept.length == 1 && kept.single.clientId == 'c-1', '3 本地 + 2 服务端 → 只保留 1 条', ids(kept).toString());
  }

  print('## 不匹配的边界');
  {
    final item = local('c-1', createdAt: base);
    check(
      reconcileLocalMessages(
        serverMessages: [server(10, content: 'no', createdAt: base)],
        localMessages: [item],
      ).length ==
          1,
      '不同内容不匹配',
    );
    check(
      reconcileLocalMessages(
        serverMessages: [server(10, content: 'ok', senderId: 2, createdAt: base)],
        localMessages: [item],
      ).length ==
          1,
      '不同发送者不匹配',
    );
    check(
      reconcileLocalMessages(
        serverMessages: [server(10, content: 'ok', createdAt: base.add(const Duration(seconds: 301)))],
        localMessages: [item],
      ).length ==
          1,
      '超过 5 分钟不匹配',
    );
  }

  print('## 正常单条匹配（无回归）');
  {
    final item = local('c-1', createdAt: base);
    final servers = [server(10, content: 'ok', createdAt: base.add(const Duration(seconds: 2)))];
    final kept = reconcileLocalMessages(serverMessages: servers, localMessages: [item]);
    check(kept.isEmpty, '单条本地消息被对应历史消费');
  }

  print('## 断线补拉形态：历史 + 未落库项');
  {
    final confirmed = local('c-1', content: 'old', createdAt: base);
    final unsent = local('c-2', content: 'new', createdAt: base.add(const Duration(seconds: 20)), status: MessageStatus.failed);
    final servers = [
      server(10, content: 'old', createdAt: base.add(const Duration(seconds: 1))),
    ];
    final kept = reconcileLocalMessages(serverMessages: servers, localMessages: [confirmed, unsent]);
    check(kept.length == 1 && kept.single.clientId == 'c-2', '历史只消费 old，new 保留可重试', ids(kept).toString());
    final merged = mergeMessages(servers, kept);
    check(merged.length == 2 && merged.first.id == 10 && merged.last.clientId == 'c-2', '合并后服务端消息在前、本地项在后');
  }

  print('## mergeMessages 既有 clientId 去重（无回归）');
  {
    final localMessage = local('c-1', content: 'hello');
    final merged = mergeMessages(
      [localMessage],
      [server(10, clientId: 'c-1', content: 'hello')],
    );
    check(merged.length == 1 && merged.single.isServer && merged.single.id == 10, '带 clientId 的确认替换本地乐观消息');
  }

  print('## 同 clientId 多条本地消息的防御行为');
  {
    final duplicate1 = local('dup', createdAt: base);
    final duplicate2 = local('dup', createdAt: base.add(const Duration(seconds: 1)));
    final kept = reconcileLocalMessages(
      serverMessages: [server(10, clientId: 'dup', createdAt: base)],
      localMessages: [duplicate1, duplicate2],
    );
    check(kept.length == 1, '一条服务端消息最多消费一条同 clientId 本地消息', ids(kept).toString());
  }

  print('## 残余风险：此前成功发送过的相同文本');
  {
    // S0 是 5 分钟窗口内此前成功发送的历史消息（无 clientId）；
    // L1 是用户刚在断线期间发出的同内容消息，实际未落库。
    final previouslySent = server(10, content: 'ok', createdAt: base);
    final newPending = local('c-new', content: 'ok', createdAt: base.add(const Duration(seconds: 60)));
    final kept = reconcileLocalMessages(
      serverMessages: [previouslySent],
      localMessages: [newPending],
    );
    if (kept.isEmpty) {
      risks.add(
        '同一发送者 + 同内容 + 5 分钟内存在更早的成功历史消息时，新发的未落库 pending 会被模糊匹配消费；'
        '一对一保证不会把多条全部删除，但这一条会从 UI 消失（需重试/历史核对）。',
      );
      print('  ! RISK 已复现：旧历史消息 S0 消费了新 pending L1（kept 为空）');
    } else {
      print('  · 未复现：新 pending 被保留（kept=${ids(kept)}）');
    }
  }

  print('\n${'-' * 56}');
  print('通过 $passed 项，失败 ${failures.length} 项，残余风险 ${risks.length} 项。');
  for (final failure in failures) {
    print('  ✗ $failure');
  }
  for (final risk in risks) {
    print('  ! $risk');
  }
  if (failures.isNotEmpty) {
    throw StateError('${failures.length} 项失败');
  }
}
