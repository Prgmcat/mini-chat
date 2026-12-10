import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 管理当前打开的聊天页栈，栈顶即活跃会话。
///
/// 使用栈而不是单一 id 的原因：
/// - 快速从 A 打开 B 再返回 A 时，B 的延迟 leave 只会移除 B，A 自动恢复为活跃；
/// - 页面卸载的延迟清理不会误清后进入的会话；
/// - 同一个会话重复 enter 不会在栈中产生重复项。
class ActiveConversationController extends StateNotifier<int?> {
  ActiveConversationController() : super(null);

  final List<int> _stack = <int>[];

  void enter(int conversationId) {
    _stack.remove(conversationId);
    _stack.add(conversationId);
    if (state != conversationId) {
      state = conversationId;
    }
  }

  void leave(int conversationId) {
    final removed = _stack.remove(conversationId);
    if (!removed) return;
    final next = _stack.isEmpty ? null : _stack.last;
    if (next != state) {
      state = next;
    }
  }

  bool contains(int conversationId) => _stack.contains(conversationId);

  int get stackSize => _stack.length;
}

/// 当前聊天页栈顶的会话 id；无打开会话时为 null。
final activeConversationProvider =
    StateNotifierProvider<ActiveConversationController, int?>((ref) {
  return ActiveConversationController();
});
