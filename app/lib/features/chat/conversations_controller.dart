import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/api_exception.dart';
import '../../core/models/conversation.dart';
import '../../core/models/message.dart';
import '../../core/ws_client.dart';
import '../session/realtime_providers.dart';
import '../session/session_controller.dart';
import 'active_conversation.dart';

class ConversationsState {
  const ConversationsState({
    this.conversations = const <Conversation>[],
    this.loading = false,
    this.error,
    this.loaded = false,
  });

  final List<Conversation> conversations;
  final bool loading;
  final String? error;
  final bool loaded;

  ConversationsState copyWith({
    List<Conversation>? conversations,
    bool? loading,
    String? error,
    bool clearError = false,
    bool? loaded,
  }) {
    return ConversationsState(
      conversations: conversations ?? this.conversations,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
      loaded: loaded ?? this.loaded,
    );
  }
}

final conversationsProvider =
    StateNotifierProvider<ConversationsController, ConversationsState>((ref) {
  final token = ref.watch(sessionProvider.select((state) => state.token));
  final controller = ConversationsController(ref);
  if (token == null || token.isEmpty) return controller;

  final service = ref.watch(realtimeServiceProvider);
  final subscriptions = <StreamSubscription<dynamic>>[
    service.messages.listen(controller.onIncomingMessage),
    service.connection.listen(controller.onConnectionChanged),
  ];
  ref.onDispose(() {
    for (final subscription in subscriptions) {
      subscription.cancel();
    }
  });
  controller.load();
  return controller;
});

class ConversationsController extends StateNotifier<ConversationsState> {
  ConversationsController(this._ref) : super(const ConversationsState());

  final Ref _ref;
  bool _fetching = false;

  ApiClient get _api => _ref.read(apiClientProvider);
  int get _currentUserId => _ref.read(sessionProvider).userId;

  Future<void> load() => _refresh(initial: true);

  Future<void> refresh() => _refresh(initial: false);

  Future<void> _refresh({required bool initial}) async {
    if (_fetching) return;
    _fetching = true;
    if (initial && state.conversations.isEmpty) {
      state = state.copyWith(loading: true, clearError: true);
    }
    try {
      final conversations = await _api.conversations();
      if (!mounted) return;
      state = ConversationsState(
        conversations: sortConversations(conversations),
        loading: false,
        loaded: true,
      );
    } on ApiException catch (error) {
      if (!mounted) return;
      state = state.copyWith(loading: false, error: error.displayMessage);
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(loading: false, error: '无法加载会话列表');
    } finally {
      _fetching = false;
    }
  }

  void onIncomingMessage(ChatMessage message) {
    if (!mounted) return;
    final index = state.conversations.indexWhere(
        (conversation) => conversation.id == message.conversationId);
    if (index < 0) {
      // 可能是刚被加入的新会话，重新拉取列表。
      refresh();
      return;
    }
    final isActive =
        _ref.read(activeConversationProvider) == message.conversationId;
    final updated = state.conversations[index].applyIncomingMessage(
      message,
      isActive: isActive,
      currentUserId: _currentUserId,
    );
    final list = <Conversation>[...state.conversations];
    list[index] = updated;
    state = state.copyWith(conversations: sortConversations(list));
  }

  void onConnectionChanged(WsConnectionStatus status) {
    if (status == WsConnectionStatus.connected) {
      refresh();
    }
  }

  void markReadLocally(int conversationId) {
    if (!mounted) return;
    final index = state.conversations
        .indexWhere((conversation) => conversation.id == conversationId);
    if (index < 0) return;
    if (state.conversations[index].unreadCount == 0) return;
    final list = <Conversation>[...state.conversations];
    list[index] = list[index].withUnreadCount(0);
    state = state.copyWith(conversations: list);
  }

  void upsert(Conversation conversation) {
    if (!mounted) return;
    final list = <Conversation>[
      ...state.conversations.where((item) => item.id != conversation.id),
      conversation,
    ];
    state = state.copyWith(conversations: sortConversations(list));
  }

  Future<Conversation> openDm(int userId) async {
    final conversation = await _api.openDm(userId);
    upsert(conversation);
    return conversation;
  }

  Future<Conversation> createGroup({
    required String name,
    required List<int> memberIds,
  }) async {
    final conversation =
        await _api.createGroup(name: name, memberIds: memberIds);
    upsert(conversation);
    return conversation;
  }
}
