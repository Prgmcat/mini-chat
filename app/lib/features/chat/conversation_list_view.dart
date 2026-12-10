import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/avatar_color.dart';
import '../../core/models/conversation.dart';
import '../../core/models/message.dart';
import '../../core/theme.dart';
import '../../core/time_format.dart';
import '../../widgets/app_avatar.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/error_view.dart';
import '../presence/presence_controller.dart';
import '../session/session_controller.dart';
import 'conversations_controller.dart';

class ConversationListView extends ConsumerWidget {
  const ConversationListView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(conversationsProvider);
    final session = ref.watch(sessionProvider);
    final presence = ref.watch(presenceProvider);
    final me = session.userId;

    if (state.loading && state.conversations.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.error != null && state.conversations.isEmpty) {
      return ErrorView(
        message: state.error!,
        onRetry: () => ref.read(conversationsProvider.notifier).refresh(),
      );
    }

    return RefreshIndicator(
      onRefresh: () => ref.read(conversationsProvider.notifier).refresh(),
      child: state.conversations.isEmpty
          ? ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: const [
                SizedBox(height: 60),
                EmptyState(
                  icon: Icons.forum_outlined,
                  title: '还没有会话',
                  subtitle: '去联系人里选择一位朋友，开始第一次聊天吧',
                ),
              ],
            )
          : ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: state.conversations.length,
              separatorBuilder: (context, index) => const Divider(
                height: 1,
                indent: 78,
                endIndent: 16,
              ),
              itemBuilder: (context, index) {
                final conversation = state.conversations[index];
                return _ConversationTile(
                  conversation: conversation,
                  currentUserId: me,
                  presence: presence,
                );
              },
            ),
    );
  }
}

class _ConversationTile extends StatelessWidget {
  const _ConversationTile({
    required this.conversation,
    required this.currentUserId,
    required this.presence,
  });

  final Conversation conversation;
  final int currentUserId;
  final PresenceState presence;

  @override
  Widget build(BuildContext context) {
    final other =
        conversation.isGroup ? null : conversation.otherMember(currentUserId);
    final displayName = conversation.displayName(currentUserId);
    final avatarName = other?.nickname ?? displayName;
    final avatarColor = other?.avatarColor ?? avatarHexForName(displayName);
    final online = other == null ? null : presence.isOnline(other);

    return InkWell(
      onTap: () => context.push('/chat/${conversation.id}'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        child: Row(
          children: [
            AppAvatar(
              name: avatarName,
              colorHex: avatarColor,
              size: 50,
              online: online,
              group: conversation.isGroup,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF1B2733),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        formatConversationTime(conversation.updatedAt),
                        style: TextStyle(
                          fontSize: 11.5,
                          color: conversation.unreadCount > 0
                              ? kBrandBlue
                              : const Color(0xFF9AA6B2),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _preview(conversation, currentUserId),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: conversation.unreadCount > 0
                                ? const Color(0xFF4A5866)
                                : const Color(0xFF8A97A6),
                            fontWeight: conversation.unreadCount > 0
                                ? FontWeight.w500
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (conversation.unreadCount > 0) ...[
                        const SizedBox(width: 8),
                        _UnreadBadge(count: conversation.unreadCount),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _preview(Conversation conversation, int currentUserId) {
    final ChatMessage? last = conversation.lastMessage;
    if (last == null) return '暂无消息';
    final flattened = last.content.replaceAll('\n', ' ');
    if (last.senderId == currentUserId) return '我：$flattened';
    if (conversation.isGroup) return '${last.senderNickname}：$flattened';
    return flattened;
  }
}

class _UnreadBadge extends StatelessWidget {
  const _UnreadBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 20),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: kBrandBlue,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        count > 99 ? '99+' : '$count',
        textAlign: TextAlign.center,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          height: 1.3,
        ),
      ),
    );
  }
}
