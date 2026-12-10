/// 应用全局配置。
class AppConfig {
  const AppConfig._();

  /// REST API 基地址，可通过 `--dart-define=API_BASE=...` 覆盖。
  static const String apiBase = String.fromEnvironment(
    'API_BASE',
    defaultValue: 'http://127.0.0.1:8787',
  );

  /// 由 API 地址推导 WebSocket 地址（http -> ws，https -> wss）。
  static Uri wsUri({String? token}) => buildWsUri(apiBase, token: token);
}

Uri buildWsUri(String apiBase, {String? token}) {
  final base = Uri.parse(apiBase);
  final scheme = base.scheme == 'https' ? 'wss' : 'ws';
  var uri = base.replace(
    scheme: scheme,
    path: '/ws',
    query: null,
    fragment: null,
  );
  if (token != null && token.isNotEmpty) {
    uri = uri.replace(queryParameters: {'token': token});
  }
  return uri;
}
