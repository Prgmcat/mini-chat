import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/realtime_service.dart';
import 'session_controller.dart';

/// 登录后创建；token 变化（登录/登出）时重建并断开旧连接。
final realtimeServiceProvider = Provider<RealtimeService>((ref) {
  final token = ref.watch(sessionProvider.select((state) => state.token));
  final service = RealtimeService();
  if (token != null && token.isNotEmpty) {
    service.onUnauthorized = () {
      ref.read(sessionProvider.notifier).expireSession();
    };
    service.connect(token);
  }
  ref.onDispose(service.dispose);
  return service;
});
