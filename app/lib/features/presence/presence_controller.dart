import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/user.dart';
import '../../core/realtime_service.dart';
import '../session/realtime_providers.dart';

class PresenceState {
  const PresenceState({
    this.online = const <int>{},
    this.hasSnapshot = false,
  });

  final Set<int> online;

  /// 是否已收到服务端在线快照；未收到时退回 REST 返回的 online 字段。
  final bool hasSnapshot;

  bool isOnline(User user) =>
      hasSnapshot ? online.contains(user.id) : user.online;

  int get onlineCount => online.length;
}

class PresenceController extends StateNotifier<PresenceState> {
  PresenceController() : super(const PresenceState());

  void setSnapshot(Set<int> ids) {
    if (!mounted) return;
    state = PresenceState(
      online: Set<int>.unmodifiable(ids),
      hasSnapshot: true,
    );
  }

  void applyUpdate(PresenceUpdate update) {
    if (!mounted) return;
    final next = <int>{...state.online};
    if (update.online) {
      next.add(update.userId);
    } else {
      next.remove(update.userId);
    }
    state = PresenceState(
      online: Set<int>.unmodifiable(next),
      hasSnapshot: true,
    );
  }
}

final presenceProvider =
    StateNotifierProvider<PresenceController, PresenceState>((ref) {
  final service = ref.watch(realtimeServiceProvider);
  final controller = PresenceController();
  final subscriptions = <StreamSubscription<dynamic>>[
    service.onlineSnapshots.listen(controller.setSnapshot),
    service.presenceUpdates.listen(controller.applyUpdate),
  ];
  ref.onDispose(() {
    for (final subscription in subscriptions) {
      subscription.cancel();
    }
  });
  return controller;
});
