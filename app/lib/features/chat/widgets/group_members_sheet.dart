import 'package:flutter/material.dart';

import '../../../core/models/conversation.dart';
import '../../../core/theme.dart';
import '../../../widgets/app_avatar.dart';
import '../../presence/presence_controller.dart';

Future<void> showGroupMembersSheet(
  BuildContext context, {
  required Conversation conversation,
  required PresenceState presence,
  required int currentUserId,
}) {
  final onlineCount =
      conversation.members.where((member) => presence.isOnline(member)).length;

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) {
      return SafeArea(
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(sheetContext).size.height * 0.72,
          ),
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(top: 10, bottom: 12),
                decoration: BoxDecoration(
                  color: const Color(0xFFDCE3EB),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '群成员',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF1B2733),
                        ),
                      ),
                    ),
                    Text(
                      '${conversation.members.length} 人 · $onlineCount 人在线',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: Color(0xFF8A97A6),
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: conversation.members.length,
                  itemBuilder: (context, index) {
                    final member = conversation.members[index];
                    final online = presence.isOnline(member);
                    final isMe = member.id == currentUserId;
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 8,
                      ),
                      child: Row(
                        children: [
                          AppAvatar(
                            name: member.nickname,
                            colorHex: member.avatarColor,
                            size: 40,
                            online: online,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  isMe
                                      ? '${member.nickname}（我）'
                                      : member.nickname,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w500,
                                    color: Color(0xFF1B2733),
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '@${member.username}',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: Color(0xFF9AA6B2),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            online ? '在线' : '离线',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: online
                                  ? kOnlineGreen
                                  : const Color(0xFF9AA6B2),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}
