import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/api_client.dart';
import '../../core/api_exception.dart';
import '../../core/message_merge.dart';
import '../../core/models/conversation.dart';
import '../../core/models/message.dart';
import '../../core/realtime_service.dart';
import '../../core/ws_client.dart';
import '../session/realtime_providers.dart';
import '../session/session_controller.dart';
import 'conversations_controller.dart';

class ChatState {
  const ChatState({
    this.conversation,
    this.messages = const <ChatMessage>[],
    this.loading = true,
    this.loadingOlder = false,
    this.hasMore = false,
    this.error,
  });

  final Conversation? conversation;
  final List<ChatMessage> messages;
  final bool loading;
  final bool loadingOlder;
  final bool hasMore;

  /// 仅用于首次加载失败。
  final String? error;

  ChatState copyWith({
    Conversation? conversation,
    List<ChatMessage>? messages,
    bool? loading,
    bool? loadingOlder,
    bool? hasMore,
    String? error,
    bool clearError = false,
  }) {
    return ChatState(
      conversation: conversation ?? this.conversation,
      messages: messages ?? this.messages,
      loading: loading ?? this.loading,
      loadingOlder: loadingOlder ?? this.loadingOlder,
      hasMore: hasMore ?? this.hasMore,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

final chatControllerProvider = StateNotifierProvider.autoDispose
    .family<ChatController, ChatState, int>((ref, conversationId) {
  final token = ref.watch(sessionProvider.select((state) => state.token));
  final service = ref.watch(realtimeServiceProvider);
  final controller = ChatController(ref: ref, conversationId: conversationId);
  final subscriptions = <StreamSubscription<dynamic>>[
    service.messages.listen(controller.onRealtimeMessage),
    service.errors.listen(controller.onRealtimeError),
    service.connection.listen(controller.onConnectionChanged),
  ];
  ref.onDispose(() {
    for (final subscription in subscriptions) {
      subscription.cancel();
    }
    controller.shutdown();
  });
  if (token != null && token.isNotEmpty) {
    controller.start();
  }
  return controller;
});

class ChatController extends StateNotifier<ChatState> {
  ChatController({required Ref ref, required this.conversationId})
      : _ref = ref,
        super(const ChatState());

  /// 重连补拉时最多向前翻的页数，避免异常情况下无限翻页。
  static const int maxBackfillPages = 20;

  final Ref _ref;
  final int conversationId;
  final Map<String, Timer> _ackTimers = <String, Timer>{};

  bool _started = false;
  bool _everLoaded = false;
  bool _shuttingDown = false;
  bool _attached = true;

  /// 聊天页当前是否仍在树上（用于忽略页面卸载后的实时事件）。
  bool get isAttached => _attached;

  /// 聊天页重新可见时调用；补拉离开期间可能错过的消息。
  void attach() {
    if (!mounted || _attached) return;
    _attached = true;
    if (_everLoaded) {
      _syncAfterReconnect();
    }
  }

  /// 聊天页从树上移除时调用。只修改普通字段，不触发 provider 通知。
  void detach() {
    _attached = false;
    for (final timer in _ackTimers.values) {
      timer.cancel();
    }
    _ackTimers.clear();
  }

  ApiClient get _api => _ref.read(apiClientProvider);
  int get _currentUserId => _ref.read(sessionProvider).userId;

  void start() {
    if (_started) return;
    _started = true;
    final cached = _conversationFromList();
    if (cached != null) {
      state = state.copyWith(conversation: cached);
    }
    _load();
  }

  Conversation? _conversationFromList() {
    for (final conversation in _ref.read(conversationsProvider).conversations) {
      if (conversation.id == conversationId) return conversation;
    }
    return null;
  }

  Future<void> retryLoad() => _load();

  Future<void> _load() async {
    state =
        state.copyWith(loading: true, clearError: true, loadingOlder: false);
    try {
      final conversation =
          state.conversation ?? await _api.conversation(conversationId);
      final page = await _api.messages(conversationId, limit: 30);
      if (!mounted || _shuttingDown) return;
      state = ChatState(
        conversation: conversation,
        messages: mergeMessages(state.messages, page.messages),
        loading: false,
        hasMore: page.hasMore,
      );
      _everLoaded = true;
      _reconcileLocalWithServer();
      await _markReadUpToLatest();
    } on ApiException catch (error) {
      if (!mounted) return;
      state = state.copyWith(loading: false, error: error.displayMessage);
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(loading: false, error: '加载聊天记录失败，请检查网络');
    }
  }

  Future<void> loadOlder() async {
    if (!mounted || state.loading || state.loadingOlder || !state.hasMore) {
      return;
    }
    final lowest = lowestServerId(state.messages);
    if (lowest == null) return;
    state = state.copyWith(loadingOlder: true);
    try {
      final page = await _api.messages(
        conversationId,
        beforeId: lowest,
        limit: 30,
      );
      if (!mounted) return;
      state = state.copyWith(
        messages: mergeMessages(state.messages, page.messages),
        loadingOlder: false,
        hasMore: page.hasMore,
      );
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(loadingOlder: false);
    }
  }

  Future<void> send(String rawContent) async {
    final content = rawContent.trim();
    if (content.isEmpty || content.runes.length > 2000) return;
    final me = _ref.read(sessionProvider).user;
    final clientId = const Uuid().v4();
    final local = ChatMessage(
      id: 0,
      conversationId: conversationId,
      senderId: me?.id ?? _currentUserId,
      senderNickname: me?.nickname ?? '',
      senderAvatarColor: me?.avatarColor ?? '#5B8DEF',
      content: content,
      createdAt: DateTime.now().toUtc(),
      clientId: clientId,
      status: MessageStatus.pending,
    );
    state = state.copyWith(
      messages: mergeMessages(state.messages, <ChatMessage>[local]),
    );
    _dispatch(clientId, content);
  }

  Future<void> retryMessage(ChatMessage message) async {
    final clientId = message.clientId;
    if (clientId == null || message.isServer) return;
    final local = _findLocal(clientId);
    if (local == null) return;
    _updateLocalStatus(clientId, MessageStatus.pending);
    _dispatch(clientId, local.content);
  }

  void _dispatch(String clientId, String content) {
    final service = _ref.read(realtimeServiceProvider);
    final sent = service.sendMessage(
      conversationId: conversationId,
      clientId: clientId,
      content: content,
    );
    if (!sent) {
      _updateLocalStatus(clientId, MessageStatus.failed);
      return;
    }
    _startAckTimer(clientId);
  }

  void onRealtimeMessage(ChatMessage message) {
    if (!_attached || !mounted || message.conversationId != conversationId) {
      return;
    }
    state = state.copyWith(
      messages: mergeMessages(state.messages, <ChatMessage>[message]),
    );
    final clientId = message.clientId;
    if (clientId != null) {
      _ackTimers.remove(clientId)?.cancel();
    }
    if (message.senderId != _currentUserId && message.isServer) {
      _markRead(message.id);
    }
  }

  void onRealtimeError(RealtimeError error) {
    final clientId = error.clientId;
    if (!_attached || !mounted || clientId == null) return;
    final local = _findLocal(clientId);
    if (local == null) return;
    _ackTimers.remove(clientId)?.cancel();
    _updateLocalStatus(clientId, MessageStatus.failed);
  }

  void onConnectionChanged(WsConnectionStatus status) {
    if (!_attached || !mounted) return;
    if (status == WsConnectionStatus.connected && _everLoaded) {
      _syncAfterReconnect();
    }
  }

  Future<void> _syncAfterReconnect() async {
    try {
      final previousHighest = highestServerId(state.messages);
      final previousLowest = lowestServerId(state.messages);
      var page = await _api.messages(conversationId, limit: 30);
      final collected = <ChatMessage>[...page.messages];

      // 离线消息可能超过一页，持续向前翻页：
      // - 本地已有服务端消息时，翻到与本地最新消息衔接即可；
      // - 空会话没有锚点（previousHighest == null），需要一直翻到会话开头，
      //   否则最早的消息会永久缺失在本次会话内。
      var guard = 0;
      while (page.hasMore && guard < maxBackfillPages) {
        final pageLowest = lowestServerId(page.messages);
        if (pageLowest == null) break;
        if (previousHighest != null && pageLowest <= previousHighest) break;
        page = await _api.messages(
          conversationId,
          beforeId: pageLowest,
          limit: 30,
        );
        collected.addAll(page.messages);
        guard++;
      }

      if (!_attached || !mounted) return;
      final pageLowest = lowestServerId(page.messages);
      final reachedLocalHistory = previousHighest != null &&
          pageLowest != null &&
          pageLowest <= previousHighest;
      // 补拉后是否还有更早的消息可加载：
      // - 因安全上限停下时，page.hasMore 仍表示还有未取的消息；
      // - 已与本地历史衔接时，只有翻过了本地最早一条，page.hasMore 才描述
      //   最终状态里更早的消息；否则最早一条没有变化，沿用补拉前的 hasMore。
      final bool hasMore;
      if (!reachedLocalHistory ||
          (previousLowest != null && pageLowest <= previousLowest)) {
        hasMore = page.hasMore;
      } else {
        hasMore = state.hasMore;
      }
      state = state.copyWith(
        messages: mergeMessages(state.messages, collected),
        hasMore: hasMore,
      );
      _reconcileLocalWithServer();
      await _markReadUpToLatest();
    } catch (_) {
      // 重连补拉失败时下一条 WS 消息会继续补齐。
    }
  }

  /// 断线期间发出的消息在历史里没有 clientId，用内容 + 发送时间一对一近似匹配，
  /// 避免服务端其实已落库时本地乐观消息重复显示，同时不误删相同文本的其他 pending。
  void _reconcileLocalWithServer() {
    final server = <ChatMessage>[];
    final locals = <ChatMessage>[];
    for (final message in state.messages) {
      if (message.isServer) {
        server.add(message);
      } else {
        locals.add(message);
      }
    }
    if (server.isEmpty || locals.isEmpty) return;

    final kept = reconcileLocalMessages(
      serverMessages: server,
      localMessages: locals,
    );
    if (kept.length == locals.length) return;
    state = state.copyWith(messages: mergeMessages(server, kept));
  }

  Future<void> _markReadUpToLatest() async {
    final highest = highestServerId(state.messages);
    if (highest != null) {
      await _markRead(highest);
    }
  }

  Future<void> _markRead(int messageId) async {
    if (!_attached || !mounted) return;
    _ref.read(conversationsProvider.notifier).markReadLocally(conversationId);
    try {
      await _api.markRead(conversationId, messageId);
    } catch (_) {
      // 已读上报失败不影响本地阅读。
    }
  }

  ChatMessage? _findLocal(String clientId) {
    for (final message in state.messages) {
      if (!message.isServer && message.clientId == clientId) return message;
    }
    return null;
  }

  void _updateLocalStatus(String clientId, MessageStatus status) {
    final local = _findLocal(clientId);
    if (local == null) return;
    if (local.status == status) return;
    state = state.copyWith(
      messages: mergeMessages(
        state.messages,
        <ChatMessage>[local.copyWith(status: status)],
      ),
    );
  }

  void _startAckTimer(String clientId) {
    _ackTimers.remove(clientId)?.cancel();
    _ackTimers[clientId] = Timer(const Duration(seconds: 20), () {
      _ackTimers.remove(clientId);
      final local = _findLocal(clientId);
      if (local != null && local.status == MessageStatus.pending) {
        _updateLocalStatus(clientId, MessageStatus.failed);
      }
    });
  }

  void shutdown() {
    _shuttingDown = true;
    for (final timer in _ackTimers.values) {
      timer.cancel();
    }
    _ackTimers.clear();
  }
}
