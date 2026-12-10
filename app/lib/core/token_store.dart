import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// 基于 flutter_secure_storage 的 token 存储，带内存缓存。
class TokenStore {
  TokenStore(this._storage);

  static const String _tokenKey = 'mini_chat_token';

  final FlutterSecureStorage _storage;
  String? _cached;

  /// 内存中的最新 token（供 Dio 拦截器同步读取）。
  String? get token => _cached;

  Future<String?> read() async {
    if (_cached != null) return _cached;
    try {
      _cached = await _storage.read(key: _tokenKey);
    } catch (_) {
      _cached = null;
    }
    return _cached;
  }

  Future<void> save(String token) async {
    _cached = token;
    try {
      await _storage.write(key: _tokenKey, value: token);
    } catch (_) {
      // 平台不支持安全存储时至少保留内存态，不影响本次会话。
    }
  }

  Future<void> clear() async {
    _cached = null;
    try {
      await _storage.delete(key: _tokenKey);
    } catch (_) {
      // 忽略清理异常。
    }
  }
}
