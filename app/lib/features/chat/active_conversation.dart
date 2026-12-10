import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 当前正在聊天页打开的会话 id；用于未读计数与已读上报。
final activeConversationProvider = StateProvider<int?>((ref) => null);
