import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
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
import 'package:mini_chat/features/chat/active_conversation.dart';
import 'package:mini_chat/features/chat/chat_controller.dart';
import 'package:mini_chat/features/chat/chat_page.dart';
import 'package:mini_chat/features/session/realtime_providers.dart';
import 'package:mini_chat/features/session/session_controller.dart';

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
  _MemoryTokenStore([this._value]) : super(const FlutterSecureStorage());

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

Conversation _conversation(int id) {
  return Conversation(
    id: id,
    type: 'dm',
    name: null,
    members: const [_alice, _bob],
    lastMessage: null,
    unreadCount: 0,
    updatedAt: DateTime.utc(2026, 12, 10, 8),
    createdAt: DateTime.utc(2026, 12, 10, 7),
  );
}

class _FakeApiClient extends ApiClient {
  _FakeApiClient() : super(tokenStore: _MemoryTokenStore());

  @override
  Future<User> me() async => _alice;

  @override
  Future<List<Conversation>> conversations() async {
    return const <Conversation>[];
  }

  @override
  Future<Conversation> conversation(int conversationId) async {
    return _conversation(conversationId);
  }

  @override
  Future<MessagePage> messages(
    int conversationId, {
    int? beforeId,
    int limit = 30,
  }) async {
    return const MessagePage(messages: <ChatMessage>[], hasMore: false);
  }

  @override
  Future<void> markRead(int conversationId, int messageId) async {}
}

class _FakeRealtimeService extends RealtimeService {
  final StreamController<ChatMessage> _messageController =
      StreamController<ChatMessage>.broadcast();
  final StreamController<WsConnectionStatus> _connectionController =
      StreamController<WsConnectionStatus>.broadcast();
  final StreamController<RealtimeError> _errorController =
      StreamController<RealtimeError>.broadcast();

  @override
  Stream<ChatMessage> get messages => _messageController.stream;

  @override
  Stream<WsConnectionStatus> get connection => _connectionController.stream;

  @override
  Stream<RealtimeError> get errors => _errorController.stream;

  @override
  bool sendMessage({
    required int conversationId,
    required String clientId,
    required String content,
  }) {
    return true;
  }

  void emitMessage(ChatMessage message) => _messageController.add(message);

  @override
  void dispose() {
    _messageController.close();
    _connectionController.close();
    _errorController.close();
    super.dispose();
  }
}

class _Harness {
  _Harness() {
    container = ProviderContainer(
      overrides: [
        tokenStoreProvider.overrideWithValue(_MemoryTokenStore('test-token')),
        apiClientProvider.overrideWithValue(_FakeApiClient()),
        realtimeServiceProvider.overrideWith((ref) {
          ref.onDispose(realtime.dispose);
          return realtime;
        }),
      ],
    );
  }

  final _FakeRealtimeService realtime = _FakeRealtimeService();
  late final ProviderContainer container;

  Widget app(Widget home, {GlobalKey<NavigatorState>? navigatorKey}) {
    return UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        navigatorKey: navigatorKey,
        home: home,
      ),
    );
  }

  void dispose() => container.dispose();
}

ChatMessage _incomingMessage(int conversationId) {
  return ChatMessage(
    id: 99,
    conversationId: conversationId,
    senderId: _bob.id,
    senderNickname: _bob.nickname,
    senderAvatarColor: _bob.avatarColor,
    content: 'hello',
    createdAt: DateTime.utc(2026, 12, 10, 9),
  );
}

void main() {
  group('ActiveConversationController', () {
    test('延迟 leave 不会误清后进入的会话', () {
      final controller = ActiveConversationController();
      addTearDown(controller.dispose);

      controller.enter(7);
      controller.enter(8);
      expect(controller.state, 8);

      controller.leave(7); // A 的延迟清理晚于 B 的 enter
      expect(controller.state, 8);
      expect(controller.contains(7), isFalse);
    });

    test('返回上一个会话后恢复为栈顶', () {
      final controller = ActiveConversationController();
      addTearDown(controller.dispose);

      controller.enter(7);
      controller.enter(8);
      controller.leave(8);

      expect(controller.state, 7);
      controller.leave(7);
      expect(controller.state, isNull);
    });

    test('重复 enter 不产生重复项', () {
      final controller = ActiveConversationController();
      addTearDown(controller.dispose);

      controller.enter(7);
      controller.enter(7);

      expect(controller.stackSize, 1);
      expect(controller.state, 7);
    });
  });

  group('ChatPage 生命周期', () {
    testWidgets('dispose 阶段不修改 active provider，延迟到帧末清理', (tester) async {
      final harness = _Harness();
      addTearDown(harness.dispose);

      final phases = <SchedulerPhase>[];
      final subscription = harness.container.listen<int?>(
        activeConversationProvider,
        (previous, next) =>
            phases.add(SchedulerBinding.instance.schedulerPhase),
      );
      addTearDown(subscription.close);

      await tester.pumpWidget(harness.app(const ChatPage(conversationId: 7)));
      await tester.pumpAndSettle();

      expect(harness.container.read(activeConversationProvider), 7);
      expect(phases, isNotEmpty);
      expect(
        phases.every((phase) => phase == SchedulerPhase.postFrameCallbacks),
        isTrue,
      );

      final notificationsBeforeDispose = phases.length;
      await tester.pumpWidget(harness.app(const SizedBox.shrink()));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(phases.length, notificationsBeforeDispose + 1);
      expect(phases.last, SchedulerPhase.postFrameCallbacks);
      expect(harness.container.read(activeConversationProvider), isNull);
    });

    testWidgets('A→B→A 返回后 active 恢复为 A', (tester) async {
      final harness = _Harness();
      addTearDown(harness.dispose);
      final navigatorKey = GlobalKey<NavigatorState>();

      await tester.pumpWidget(
        harness.app(
          const ChatPage(conversationId: 7),
          navigatorKey: navigatorKey,
        ),
      );
      await tester.pumpAndSettle();
      expect(harness.container.read(activeConversationProvider), 7);

      navigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (context) => const ChatPage(conversationId: 8),
        ),
      );
      await tester.pumpAndSettle();
      expect(harness.container.read(activeConversationProvider), 8);

      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(harness.container.read(activeConversationProvider), 7);
      expect(
        harness.container.read(chatControllerProvider(7).notifier).isAttached,
        isTrue,
      );
    });

    testWidgets('卸载后到达的实时消息被忽略，不更新状态也不重建已销毁 element', (tester) async {
      final harness = _Harness();
      addTearDown(harness.dispose);

      await tester.pumpWidget(harness.app(const ChatPage(conversationId: 7)));
      await tester.pumpAndSettle();

      final states = <ChatState>[];
      final subscription = harness.container.listen<ChatState>(
        chatControllerProvider(7),
        (previous, next) => states.add(next),
      );
      addTearDown(subscription.close);

      expect(
          harness.container.read(chatControllerProvider(7)).loading, isFalse);

      await tester.pumpWidget(harness.app(const SizedBox.shrink()));
      await tester.pump();

      final controller =
          harness.container.read(chatControllerProvider(7).notifier);
      expect(controller.isAttached, isFalse);
      expect(harness.container.read(activeConversationProvider), isNull);

      final stateChangesBefore = states.length;
      final messagesBefore =
          harness.container.read(chatControllerProvider(7)).messages.length;

      harness.realtime.emitMessage(_incomingMessage(7));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(states.length, stateChangesBefore);
      expect(
        harness.container.read(chatControllerProvider(7)).messages.length,
        messagesBefore,
      );
    });
  });
}
