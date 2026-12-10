import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'features/auth/login_page.dart';
import 'features/auth/register_page.dart';
import 'features/chat/chat_page.dart';
import 'features/group/create_group_page.dart';
import 'features/home/home_page.dart';
import 'features/session/session_controller.dart';
import 'widgets/boot_page.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final refreshListenable = _SessionRefreshNotifier(ref);
  ref.onDispose(refreshListenable.dispose);

  return GoRouter(
    initialLocation: '/',
    refreshListenable: refreshListenable,
    redirect: (context, state) {
      final session = ref.read(sessionProvider);
      final location = state.matchedLocation;
      final isAuthRoute = location == '/login' || location == '/register';

      switch (session.status) {
        case SessionStatus.unknown:
          return location == '/boot' ? null : '/boot';
        case SessionStatus.unauthenticated:
          return isAuthRoute ? null : '/login';
        case SessionStatus.authenticated:
          if (isAuthRoute || location == '/boot') return '/';
          return null;
      }
    },
    routes: [
      GoRoute(
        path: '/boot',
        builder: (context, state) => const BootPage(),
      ),
      GoRoute(
        path: '/login',
        builder: (context, state) => const LoginPage(),
      ),
      GoRoute(
        path: '/register',
        builder: (context, state) => const RegisterPage(),
      ),
      GoRoute(
        path: '/',
        builder: (context, state) => const HomePage(),
      ),
      GoRoute(
        path: '/group/new',
        builder: (context, state) => const CreateGroupPage(),
      ),
      GoRoute(
        path: '/chat/:id',
        builder: (context, state) {
          final id = int.tryParse(state.pathParameters['id'] ?? '');
          if (id == null || id <= 0) {
            return const _InvalidRoutePage(message: '会话不存在');
          }
          return ChatPage(conversationId: id);
        },
      ),
    ],
    errorBuilder: (context, state) => _InvalidRoutePage(
      message: '页面不存在：${state.uri}',
    ),
  );
});

class _SessionRefreshNotifier extends ChangeNotifier {
  _SessionRefreshNotifier(Ref ref) {
    _subscription = ref.listen<SessionStatus>(
      sessionProvider.select((state) => state.status),
      (previous, next) => notifyListeners(),
    );
  }

  late final ProviderSubscription<SessionStatus> _subscription;

  @override
  void dispose() {
    _subscription.close();
    super.dispose();
  }
}

class _InvalidRoutePage extends StatelessWidget {
  const _InvalidRoutePage({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('mini-chat')),
      body: Center(
        child: Text(
          message,
          style: const TextStyle(fontSize: 14, color: Color(0xFF5B6B7A)),
        ),
      ),
    );
  }
}
