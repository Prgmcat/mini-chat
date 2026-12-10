import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api_exception.dart';
import '../../core/models/user.dart';
import '../../core/theme.dart';
import '../../core/validators.dart';
import '../../widgets/app_avatar.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/error_view.dart';
import '../auth/auth_widgets.dart';
import '../chat/conversations_controller.dart';
import '../contacts/contacts_controller.dart';
import '../presence/presence_controller.dart';

class CreateGroupPage extends ConsumerStatefulWidget {
  const CreateGroupPage({super.key});

  @override
  ConsumerState<CreateGroupPage> createState() => _CreateGroupPageState();
}

class _CreateGroupPageState extends ConsumerState<CreateGroupPage> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _nameController = TextEditingController();
  final Set<int> _selectedIds = <int>{};

  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _toggle(User user) {
    setState(() {
      if (!_selectedIds.add(user.id)) {
        _selectedIds.remove(user.id);
      }
      _error = null;
    });
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_selectedIds.isEmpty) {
      setState(() => _error = '请至少选择 1 位成员');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final conversation =
          await ref.read(conversationsProvider.notifier).createGroup(
                name: _nameController.text.trim(),
                memberIds: _selectedIds.toList(),
              );
      if (!mounted) return;
      context.pushReplacement('/chat/${conversation.id}');
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.displayMessage);
    } catch (_) {
      if (mounted) setState(() => _error = '创建群聊失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final contacts = ref.watch(contactsProvider);
    final presence = ref.watch(presenceProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('新建群聊')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Form(
              key: _formKey,
              autovalidateMode: AutovalidateMode.onUserInteraction,
              child: TextFormField(
                controller: _nameController,
                validator: validateGroupName,
                maxLength: 30,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(
                  labelText: '群名称',
                  hintText: '给群聊取个名字（1-30 个字符）',
                  prefixIcon: Icon(Icons.groups_rounded),
                ),
                buildCounter: (
                  BuildContext context, {
                  required int currentLength,
                  required bool isFocused,
                  required int? maxLength,
                }) =>
                    null,
              ),
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: AuthErrorBanner(message: _error!),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Row(
              children: [
                const Text(
                  '选择成员',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF33404F),
                  ),
                ),
                const Spacer(),
                Text(
                  '已选 ${_selectedIds.length} 人',
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: Color(0xFF8A97A6),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: _buildContacts(contacts, presence),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: FilledButton(
                onPressed: _submitting ? null : _submit,
                child: _submitting
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: Colors.white,
                        ),
                      )
                    : Text(
                        _selectedIds.isEmpty
                            ? '创建群聊'
                            : '创建群聊（${_selectedIds.length}）',
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContacts(ContactsState contacts, PresenceState presence) {
    if (contacts.loading && contacts.users.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (contacts.error != null && contacts.users.isEmpty) {
      return ErrorView(
        message: contacts.error!,
        onRetry: () => ref.read(contactsProvider.notifier).refresh(),
      );
    }
    if (contacts.users.isEmpty) {
      return ListView(
        children: const [
          SizedBox(height: 20),
          EmptyState(
            icon: Icons.people_outline_rounded,
            title: '还没有其他用户',
            subtitle: '邀请朋友注册后，就可以拉他们进群',
          ),
        ],
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 8),
      itemCount: contacts.users.length,
      separatorBuilder: (context, index) => const Divider(
        height: 1,
        indent: 72,
        endIndent: 16,
      ),
      itemBuilder: (context, index) {
        final user = contacts.users[index];
        final selected = _selectedIds.contains(user.id);
        return InkWell(
          onTap: () => _toggle(user),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
            child: Row(
              children: [
                AppAvatar(
                  name: user.nickname,
                  colorHex: user.avatarColor,
                  size: 44,
                  online: presence.isOnline(user),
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
                          fontWeight: FontWeight.w500,
                          color: Color(0xFF1B2733),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '@${user.username}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF9AA6B2),
                        ),
                      ),
                    ],
                  ),
                ),
                Checkbox(
                  value: selected,
                  activeColor: kBrandBlue,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(4),
                  ),
                  onChanged: (_) => _toggle(user),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
