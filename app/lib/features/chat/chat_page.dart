import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/avatar_color.dart';
import '../../core/models/conversation.dart';
import '../../widgets/app_avatar.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/error_view.dart';
import '../presence/presence_controller.dart';
import '../session/session_controller.dart';
import 'active_conversation.dart';
import 'chat_controller.dart';
import 'widgets/group_members_sheet.dart';
import 'widgets/message_bubble.dart';
import 'widgets/message_composer.dart';

class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({super.key, required this.conversationId});

  final int conversationId;

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  final ScrollController _scrollController = ScrollController();
  ActiveConversationController? _activeController;
  ChatController? _chatController;
  bool _enterScheduled = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _activeController ??= ref.read(activeConversationProvider.notifier);
    if (!_enterScheduled) {
      _enterScheduled = true;
      final controller = _activeController!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        controller.enter(widget.conversationId);
      });
    }
  }

  @override
  void deactivate() {
    // 页面离开树（pop / 被替换）时立即停止处理实时消息；
    // 只修改普通字段，不触发 provider 通知，因此可安全地在 deactivate 阶段调用。
    _chatController?.detach();
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    // 重新激活时刷新引用，避免 provider 在 deactivate 期间被重建后操作旧实例。
    final controller =
        ref.read(chatControllerProvider(widget.conversationId).notifier);
    _chatController = controller;
    controller.attach();
  }

  @override
  void dispose() {
    _chatController?.detach();
    _scrollController.removeListener(_handleScroll);
    _scrollController.dispose();
    final activeController = _activeController;
    if (activeController != null) {
      // dispose 阶段不能修改 provider（此时 element 已 defunct）；延迟到帧末，
      // leave 只移除自身 id，不会误清后进入的会话。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        activeController.leave(widget.conversationId);
      });
    }
    super.dispose();
  }

  void _handleScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 240) {
      ref
          .read(chatControllerProvider(widget.conversationId).notifier)
          .loadOlder();
    }
  }

  void _scrollToBottom() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  Future<void> _send(String text) async {
    await ref
        .read(chatControllerProvider(widget.conversationId).notifier)
        .send(text);
    if (mounted) _scrollToBottom();
  }

  String _subtitle(
    Conversation? conversation,
    bool otherOnline,
    PresenceState presence,
  ) {
    if (conversation == null) return '';
    if (!conversation.isGroup) return otherOnline ? '在线' : '离线';
    final onlineCount = conversation.members
        .where((member) => presence.isOnline(member))
        .length;
    if (onlineCount > 0) {
      return '${conversation.members.length} 位成员 · $onlineCount 人在线';
    }
    return '${conversation.members.length} 位成员';
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(chatControllerProvider(widget.conversationId));
    _chatController =
        ref.read(chatControllerProvider(widget.conversationId).notifier);
    final session = ref.watch(sessionProvider);
    final presence = ref.watch(presenceProvider);
    final me = session.userId;
    final conversation = state.conversation;
    final other = conversation != null && !conversation.isGroup
        ? conversation.otherMember(me)
        : null;
    final otherOnline = other != null && presence.isOnline(other);
    final displayName = conversation?.displayName(me) ?? '聊天';
    final avatarName =
        other?.nickname ?? (conversation != null ? displayName : '?');
    final avatarColor = conversation == null
        ? '#5B8DEF'
        : conversation.isGroup
            ? avatarHexForName(displayName)
            : (other?.avatarColor ?? '#5B8DEF');

    ref.listen<ChatState>(
      chatControllerProvider(widget.conversationId),
      (previous, next) {
        if (previous == null) return;
        if (next.messages.length <= previous.messages.length) return;
        if (!_scrollController.hasClients) return;
        if (_scrollController.position.pixels > 80) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scrollController.hasClients) {
            _scrollController.animateTo(
              0,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
            );
          }
        });
      },
    );

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            AppAvatar(
              name: avatarName,
              colorHex: avatarColor,
              size: 36,
              online: other == null ? null : otherOnline,
              group: conversation?.isGroup ?? false,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF1B2733),
                    ),
                  ),
                  if (conversation != null)
                    Text(
                      _subtitle(conversation, otherOnline, presence),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: otherOnline
                            ? const Color(0xFF2FA84F)
                            : const Color(0xFF8A97A6),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          if (conversation != null && conversation.isGroup)
            IconButton(
              tooltip: '群成员',
              onPressed: () => showGroupMembersSheet(
                context,
                conversation: conversation,
                presence: presence,
                currentUserId: me,
              ),
              icon: const Icon(Icons.info_outline_rounded),
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          Expanded(child: _buildMessageList(state, me, conversation)),
          if (conversation != null && state.error == null)
            MessageComposer(onSend: _send),
        ],
      ),
    );
  }

  Widget _buildMessageList(
    ChatState state,
    int me,
    Conversation? conversation,
  ) {
    if (state.loading && state.messages.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.error != null && state.messages.isEmpty) {
      return ErrorView(
        message: state.error!,
        onRetry: () => ref
            .read(chatControllerProvider(widget.conversationId).notifier)
            .retryLoad(),
      );
    }
    if (state.messages.isEmpty) {
      return _centeredChatWidth(
        ListView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: 60),
            EmptyState(
              icon: Icons.chat_bubble_outline_rounded,
              title: '还没有消息',
              subtitle: '发送第一条消息，开启这段对话',
            ),
          ],
        ),
      );
    }

    final isGroup = conversation?.isGroup ?? false;
    final showLoadIndicator = state.hasMore || state.loadingOlder;
    final itemCount = state.messages.length + (showLoadIndicator ? 1 : 0);

    return _centeredChatWidth(
      ListView.builder(
        controller: _scrollController,
        reverse: true,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        itemCount: itemCount,
        itemBuilder: (context, index) {
          if (index >= state.messages.length) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            );
          }
          final messageIndex = state.messages.length - 1 - index;
          final message = state.messages[messageIndex];
          final older =
              messageIndex > 0 ? state.messages[messageIndex - 1] : null;
          final isMine = message.senderId == me;
          final startsRun = older == null || older.senderId != message.senderId;
          final groupOther = isGroup && !isMine;
          return MessageBubble(
            message: message,
            isMine: isMine,
            reserveAvatarSpace: groupOther,
            showAvatar: groupOther && startsRun,
            showSenderName: groupOther && startsRun,
            onRetry: () => ref
                .read(chatControllerProvider(widget.conversationId).notifier)
                .retryMessage(message),
          );
        },
      ),
    );
  }

  Widget _centeredChatWidth(Widget child) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: child,
      ),
    );
  }
}
