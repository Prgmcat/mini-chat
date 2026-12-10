import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme.dart';
import '../core/ws_client.dart';
import '../features/session/realtime_providers.dart';

class ConnectionBadge extends ConsumerWidget {
  const ConnectionBadge({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.watch(realtimeServiceProvider);
    return ValueListenableBuilder<WsConnectionStatus>(
      valueListenable: service.status,
      builder: (context, status, _) {
        late final String label;
        late final Color color;
        switch (status) {
          case WsConnectionStatus.connected:
            label = '已连接';
            color = kOnlineGreen;
            break;
          case WsConnectionStatus.connecting:
            label = '连接中…';
            color = const Color(0xFFFFB020);
            break;
          case WsConnectionStatus.disconnected:
            label = '未连接，正在重连…';
            color = const Color(0xFFE05252);
            break;
        }
        return Tooltip(
          message: label,
          child: Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
          ),
        );
      },
    );
  }
}
