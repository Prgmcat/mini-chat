import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/api_client.dart';
import '../../core/api_exception.dart';
import '../../core/models/user.dart';
import '../../core/token_store.dart';

enum SessionStatus { unknown, authenticated, unauthenticated }

class SessionState {
  const SessionState({required this.status, this.user, this.token});

  const SessionState.unknown() : this(status: SessionStatus.unknown);

  const SessionState.unauthenticated()
      : this(status: SessionStatus.unauthenticated);

  const SessionState.authenticated({
    required User user,
    required String token,
  }) : this(status: SessionStatus.authenticated, user: user, token: token);

  final SessionStatus status;
  final User? user;
  final String? token;

  bool get isAuthenticated => status == SessionStatus.authenticated;

  int get userId => user?.id ?? 0;

  String get nickname => user?.nickname ?? '';
}

final tokenStoreProvider = Provider<TokenStore>((ref) {
  return TokenStore(const FlutterSecureStorage());
});

final apiClientProvider = Provider<ApiClient>((ref) {
  return ApiClient(tokenStore: ref.watch(tokenStoreProvider));
});

final sessionProvider =
    StateNotifierProvider<SessionController, SessionState>((ref) {
  return SessionController(ref);
});

class SessionController extends StateNotifier<SessionState> {
  SessionController(this._ref) : super(const SessionState.unknown()) {
    _api = _ref.read(apiClientProvider);
    _tokenStore = _ref.read(tokenStoreProvider);
    _api.onUnauthorized = expireSession;
    Future<void>.microtask(_bootstrap);
  }

  final Ref _ref;
  late final ApiClient _api;
  late final TokenStore _tokenStore;
  bool _expiring = false;

  Future<void> _bootstrap() async {
    final token = await _tokenStore.read();
    if (token == null || token.isEmpty) {
      if (mounted) state = const SessionState.unauthenticated();
      return;
    }
    try {
      final user = await _api.me();
      if (!mounted) return;
      state = SessionState.authenticated(user: user, token: token);
    } on ApiException catch (error) {
      // 只有 token 真正失效时才清除；网络 / 服务端暂时不可用时保留 token，
      // 下次启动或恢复连接后仍可自动登录。
      if (error.code == 'UNAUTHORIZED' || error.statusCode == 401) {
        await _tokenStore.clear();
      }
      if (!mounted) return;
      state = const SessionState.unauthenticated();
    } catch (_) {
      if (!mounted) return;
      state = const SessionState.unauthenticated();
    }
  }

  Future<User> login({
    required String username,
    required String password,
  }) async {
    final result =
        await _api.login(username: username.trim(), password: password);
    await _tokenStore.save(result.token);
    if (mounted) {
      state =
          SessionState.authenticated(user: result.user, token: result.token);
    }
    return result.user;
  }

  Future<User> register({
    required String username,
    required String password,
    required String nickname,
  }) async {
    final result = await _api.register(
      username: username.trim(),
      password: password,
      nickname: nickname.trim(),
    );
    await _tokenStore.save(result.token);
    if (mounted) {
      state =
          SessionState.authenticated(user: result.user, token: result.token);
    }
    return result.user;
  }

  Future<void> logout() async {
    await _tokenStore.clear();
    if (mounted) state = const SessionState.unauthenticated();
  }

  Future<void> expireSession() async {
    if (_expiring) return;
    _expiring = true;
    await _tokenStore.clear();
    if (mounted) state = const SessionState.unauthenticated();
    _expiring = false;
  }
}
