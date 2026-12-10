import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api_exception.dart';
import '../../core/models/user.dart';
import '../../core/theme.dart';
import '../../widgets/app_avatar.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/error_view.dart';
import '../chat/conversations_controller.dart';
import '../presence/presence_controller.dart';
import 'contacts_controller.dart';

class ContactsView extends ConsumerStatefulWidget {
  const ContactsView({super.key});

  @override
  ConsumerState<ContactsView> createState() => _ContactsViewState();
}

class _ContactsViewState extends ConsumerState<ContactsView> {
  int? _startingUserId;

  Future<void> _openDm(User user) async {
    if (_startingUserId != null) return;
    setState(() => _startingUserId = user.id);
    try {
      final conversation =
          await ref.read(conversationsProvider.notifier).openDm(user.id);
      if (!mounted) return;
      context.push<void>('/chat/${conversation.id}');
    } on ApiException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.displayMessage)),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('发起聊天失败，请稍后重试')),
      );
    } finally {
      if (mounted) setState(() => _startingUserId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(contactsProvider);
    final presence = ref.watch(presenceProvider);

    if (state.loading && state.users.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.error != null && state.users.isEmpty) {
      return ErrorView(
        message: state.error!,
        onRetry: () => ref.read(contactsProvider.notifier).refresh(),
      );
    }

    return RefreshIndicator(
      onRefresh: () => ref.read(contactsProvider.notifier).refresh(),
      child: state.users.isEmpty
          ? ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: const [
                SizedBox(height: 60),
                EmptyState(
                  icon: Icons.people_outline_rounded,
                  title: '还没有其他用户',
                  subtitle: '邀请朋友注册后，就能在这里找到他们',
                ),
              ],
            )
          : ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: state.users.length,
              separatorBuilder: (context, index) => const Divider(
                height: 1,
                indent: 72,
                endIndent: 16,
              ),
              itemBuilder: (context, index) {
                final user = state.users[index];
                final online = presence.isOnline(user);
                final starting = _startingUserId == user.id;
                return InkWell(
                  onTap: _startingUserId == null ? () => _openDm(user) : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        AppAvatar(
                          name: user.nickname,
                          colorHex: user.avatarColor,
                          size: 44,
                          online: online,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                user.nickname,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF1B2733),
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '@${user.username} · ${online ? '在线' : '离线'}',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: online
                                      ? kOnlineGreen
                                      : const Color(0xFF9AA6B2),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        starting
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(
                                Icons.chat_bubble_outline_rounded,
                                size: 21,
                                color: Color(0xFFB3BDC9),
                              ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}
