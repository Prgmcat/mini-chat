import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mini_chat/core/api_client.dart';
import 'package:mini_chat/core/models/api_models.dart';
import 'package:mini_chat/core/models/conversation.dart';
import 'package:mini_chat/core/models/message.dart';
import 'package:mini_chat/core/models/user.dart';
import 'package:mini_chat/core/realtime_service.dart';
import 'package:mini_chat/core/token_store.dart';
import 'package:mini_chat/core/ws_client.dart';
import 'package:mini_chat/features/chat/chat_controller.dart';
import 'package:mini_chat/features/session/realtime_providers.dart';
import 'package:mini_chat/features/session/session_controller.dart';

const int _conversationId = 7;

const User _alice = User(
  id: 1,
  username: 'alice',
  nickname: 'Alice',
  avatarColor: '#5B8DEF',
  online: true,
);

const User _bob = User(
  id: 2,
  username: 'bob',
  nickname: 'Bob',
  avatarColor: '#E8833A',
  online: true,
);

class _MemoryTokenStore extends TokenStore {
  _MemoryTokenStore(this._value) : super(const FlutterSecureStorage());

  String? _value;

  @override
  String? get token => _value;

  @override
  Future<String?> read() async => _value;

  @override
  Future<void> save(String value) async => _value = value;

  @override
  Future<void> clear() async => _value = null;
}

ChatMessage _serverMessage(int id) {
  final sender = id.isEven ? _bob : _alice;
  return ChatMessage(
    id: id,
    conversationId: _conversationId,
    senderId: sender.id,
    senderNickname: sender.nickname,
    senderAvatarColor: sender.avatarColor,
    content: 'message-$id',
    createdAt: DateTime.utc(2026, 12, 10, 8).add(Duration(seconds: id)),
  );
}

List<ChatMessage> _serverMessages(int firstId, int lastId) {
  return <ChatMessage>[
    for (var id = firstId; id <= lastId; id++) _serverMessage(id),
  ];
}

/// 按服务端语义分页：返回最新的 [limit] 条（id 升序），`hasMore` 表示还有更早的消息。
class _PagedApiClient extends ApiClient {
  _PagedApiClient() : super(tokenStore: _MemoryTokenStore('test-token'));

  List<ChatMessage> serverMessages = const <ChatMessage>[];
  int pageRequests = 0;

  @override
  Future<User> me() async => _alice;

  @override
  Future<List<Conversation>> conversations() async => const <Conversation>[];

  @override
  Future<Conversation> conversation(int conversationId) async {
    return Conversation(
      id: conversationId,
      type: 'dm',
      name: null,
      members: const <User>[_alice, _bob],
      lastMessage: null,
      unreadCount: 0,
      updatedAt: DateTime.utc(2026, 12, 10, 8),
      createdAt: DateTime.utc(2026, 12, 10, 7),
    );
  }

  @override
  Future<MessagePage> messages(
    int conversationId, {
    int? beforeId,
    int limit = 30,
  }) async {
    pageRequests++;
    final older = beforeId == null
        ? serverMessages
        : serverMessages.where((message) => message.id < beforeId).toList();
    final start = older.length > limit ? older.length - limit : 0;
    return MessagePage(
      messages: older.sublist(start),
      hasMore: start > 0,
    );
  }

  @override
  Future<void> markRead(int conversationId, int messageId) async {}
}

class _FakeRealtimeService extends RealtimeService {
  final StreamController<ChatMessage> _messages =
      StreamController<ChatMessage>.broadcast();
  final StreamController<WsConnectionStatus> _connection =
      StreamController<WsConnectionStatus>.broadcast();
  final StreamController<RealtimeError> _errors =
      StreamController<RealtimeError>.broadcast();

  @override
  Stream<ChatMessage> get messages => _messages.stream;

  @override
  Stream<WsConnectionStatus> get connection => _connection.stream;

  @override
  Stream<RealtimeError> get errors => _errors.stream;

  @override
  bool sendMessage({
    required int conversationId,
    required String clientId,
    required String content,
  }) {
    return true;
  }

  void emitConnection(WsConnectionStatus status) => _connection.add(status);

  @override
  void dispose() {
    _messages.close();
    _connection.close();
    _errors.close();
    super.dispose();
  }
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
  String reason = 'condition',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw TimeoutException('timed out waiting for $reason');
}

class _Harness {
  _Harness({required this.api, required this.realtime}) {
    container = ProviderContainer(
      overrides: [
        tokenStoreProvider.overrideWithValue(_MemoryTokenStore('test-token')),
        apiClientProvider.overrideWithValue(api),
        realtimeServiceProvider.overrideWith((ref) {
          ref.onDispose(realtime.dispose);
          return realtime;
        }),
      ],
    );
    container.read(sessionProvider);
  }

  final _PagedApiClient api;
  final _FakeRealtimeService realtime;
  late final ProviderContainer container;

  Future<ChatController> openChat() async {
    await _waitUntil(
      () => container.read(sessionProvider).isAuthenticated,
      reason: 'session restore',
    );
    final subscription = container.listen<ChatState>(
      chatControllerProvider(_conversationId),
      (_, __) {},
    );
    addTearDown(subscription.close);
    await _waitUntil(
      () => !container.read(chatControllerProvider(_conversationId)).loading,
      reason: 'initial chat load',
    );
    return container.read(chatControllerProvider(_conversationId).notifier);
  }

  ChatState get chatState =>
      container.read(chatControllerProvider(_conversationId));

  Future<void> reconnect() async {
    realtime.emitConnection(WsConnectionStatus.connected);
  }

  void dispose() => container.dispose();
}

void main() {
  test('空会话重连补拉 >30 条后全部可见，hasMore 与分页一致', () async {
    final api = _PagedApiClient();
    final harness = _Harness(api: api, realtime: _FakeRealtimeService());
    addTearDown(harness.dispose);

    await harness.openChat();
    expect(harness.chatState.messages, isEmpty);
    expect(harness.chatState.hasMore, isFalse);

    // 断线期间服务端持久化了 31 条消息。
    api.serverMessages = _serverMessages(1, 31);
    await harness.reconnect();
    await _waitUntil(
      () => harness.chatState.messages.length == 31,
      reason: 'backfill all 31 messages',
    );

    final state = harness.chatState;
    expect(state.messages.map((message) => message.id), [
      for (var id = 1; id <= 31; id++) id,
    ]);
    expect(state.hasMore, isFalse);
  });

  test('补拉到安全上限后 hasMore=true，loadOlder 能拉回缺失区间', () async {
    final api = _PagedApiClient();
    final harness = _Harness(api: api, realtime: _FakeRealtimeService());
    addTearDown(harness.dispose);

    await harness.openChat();

    // 补拉上限为「首屏 + maxBackfillPages 页」，超出部分必须保留 hasMore。
    const cappedMessages = (ChatController.maxBackfillPages + 1) * 30;
    const total = cappedMessages + 5;
    api.serverMessages = _serverMessages(1, total);
    await harness.reconnect();
    await _waitUntil(
      () => harness.chatState.messages.length == cappedMessages,
      reason: 'backfill reaches the page cap',
    );
    expect(harness.chatState.hasMore, isTrue);

    await harness
        .container
        .read(chatControllerProvider(_conversationId).notifier)
        .loadOlder();
    await _waitUntil(
      () => harness.chatState.messages.length == total,
      reason: 'loadOlder fills the missing range',
    );

    final state = harness.chatState;
    expect(state.messages.first.id, 1);
    expect(state.messages.last.id, total);
    expect(state.messages.length, total);
    expect(state.hasMore, isFalse);

    // 再上拉一次应直接返回，不产生额外请求。
    final requestsBefore = api.pageRequests;
    await harness
        .container
        .read(chatControllerProvider(_conversationId).notifier)
        .loadOlder();
    expect(api.pageRequests, requestsBefore);
  });

  test('已有历史锚点时只补到本地最新消息，不把 hasMore 误置为 true', () async {
    final api = _PagedApiClient();
    final harness = _Harness(api: api, realtime: _FakeRealtimeService());
    addTearDown(harness.dispose);

    // 本地已加载完整历史（1..30），没有更早消息。
    api.serverMessages = _serverMessages(1, 30);
    await harness.openChat();
    expect(harness.chatState.messages.length, 30);
    expect(harness.chatState.hasMore, isFalse);

    // 断线期间新增 31 条（31..61）。
    api.serverMessages = _serverMessages(1, 61);
    await harness.reconnect();
    await _waitUntil(
      () => harness.chatState.messages.length == 61,
      reason: 'backfill bridges the local anchor',
    );

    final state = harness.chatState;
    expect(state.messages.first.id, 1);
    expect(state.messages.last.id, 61);
    // 本地已持有会话最早一条，最新一页的 hasMore 描述的是本地已有区间，
    // 不能据此让 loadOlder 发出无意义请求。
    expect(state.hasMore, isFalse);
  });

  test('已有历史锚点且更早消息存在时，保留 hasMore=true', () async {
    final api = _PagedApiClient();
    final harness = _Harness(api: api, realtime: _FakeRealtimeService());
    addTearDown(harness.dispose);

    // 会话共 60 条，初始只加载最新 30 条（31..60），更早的 1..30 未加载。
    api.serverMessages = _serverMessages(1, 60);
    await harness.openChat();
    expect(harness.chatState.messages.length, 30);
    expect(harness.chatState.messages.first.id, 31);
    expect(harness.chatState.hasMore, isTrue);

    // 断线期间新增 31 条（61..91）。
    api.serverMessages = _serverMessages(1, 91);
    await harness.reconnect();
    await _waitUntil(
      () => harness.chatState.messages.length == 61,
      reason: 'backfill bridges the local anchor',
    );

    final state = harness.chatState;
    expect(state.messages.first.id, 31);
    expect(state.messages.last.id, 91);
    expect(state.hasMore, isTrue);

    final requestsBefore = api.pageRequests;
    await harness
        .container
        .read(chatControllerProvider(_conversationId).notifier)
        .loadOlder();
    await _waitUntil(
      () => harness.chatState.messages.length == 91,
      reason: 'loadOlder still reaches older history',
    );
    expect(api.pageRequests, greaterThan(requestsBefore));
    expect(harness.chatState.messages.first.id, 1);
    expect(harness.chatState.hasMore, isFalse);
  });
}
