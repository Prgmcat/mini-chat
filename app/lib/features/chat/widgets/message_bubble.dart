import 'package:flutter/material.dart';

import '../../../core/avatar_color.dart';
import '../../../core/models/message.dart';
import '../../../core/theme.dart';
import '../../../core/time_format.dart';
import '../../../widgets/app_avatar.dart';

class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    required this.isMine,
    required this.reserveAvatarSpace,
    this.showAvatar = false,
    this.showSenderName = false,
    this.onRetry,
  });

  final ChatMessage message;
  final bool isMine;

  /// 群聊中对方消息需要为头像留出位置，保持气泡对齐。
  final bool reserveAvatarSpace;
  final bool showAvatar;
  final bool showSenderName;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final failed = message.status == MessageStatus.failed;
    final viewportBubbleWidth = MediaQuery.of(context).size.width * 0.72;
    final maxBubbleWidth =
        viewportBubbleWidth > 560 ? 560.0 : viewportBubbleWidth;
    final metaColor = isMine ? Colors.white70 : const Color(0xFF93A0AE);
    final textColor = isMine ? Colors.white : const Color(0xFF1B2733);

    Widget leading = const SizedBox.shrink();
    if (!isMine && reserveAvatarSpace) {
      leading = showAvatar
          ? Padding(
              padding: const EdgeInsets.only(right: 8),
              child: AppAvatar(
                name: message.senderNickname,
                colorHex: message.senderAvatarColor,
                size: 30,
              ),
            )
          : const SizedBox(width: 38);
    }

    final bubble = GestureDetector(
      onTap: failed ? onRetry : null,
      child: Container(
        constraints: BoxConstraints(maxWidth: maxBubbleWidth),
        padding: const EdgeInsets.fromLTRB(12, 8, 11, 8),
        decoration: BoxDecoration(
          color: isMine ? kBrandBlue : Colors.white,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(18),
            topRight: const Radius.circular(18),
            bottomLeft: Radius.circular(isMine ? 18 : 6),
            bottomRight: Radius.circular(isMine ? 6 : 18),
          ),
          border: isMine ? null : Border.all(color: const Color(0xFFE8EDF3)),
          boxShadow: isMine
              ? null
              : const [
                  BoxShadow(
                    color: Color(0x0A1B2733),
                    blurRadius: 6,
                    offset: Offset(0, 2),
                  ),
                ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (showSenderName)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text(
                  message.senderNickname,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: colorFromHex(message.senderAvatarColor),
                  ),
                ),
              ),
            Text(
              message.content,
              style: TextStyle(fontSize: 15, height: 1.35, color: textColor),
            ),
            const SizedBox(height: 3),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  formatMessageTime(message.createdAt),
                  style: TextStyle(fontSize: 10.5, color: metaColor),
                ),
                if (isMine) ...[
                  const SizedBox(width: 4),
                  Icon(
                    switch (message.status) {
                      MessageStatus.pending => Icons.schedule_rounded,
                      MessageStatus.failed => Icons.error_outline_rounded,
                      MessageStatus.sent => Icons.check_rounded,
                    },
                    size: 12.5,
                    color: failed ? const Color(0xFFFFC7C7) : metaColor,
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment:
            isMine ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          leading,
          Flexible(
            child: Column(
              crossAxisAlignment:
                  isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                bubble,
                if (failed)
                  GestureDetector(
                    onTap: onRetry,
                    child: const Padding(
                      padding: EdgeInsets.only(top: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.refresh_rounded,
                            size: 13,
                            color: Color(0xFFD64545),
                          ),
                          SizedBox(width: 2),
                          Text(
                            '发送失败，点击重试',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: Color(0xFFD64545),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
