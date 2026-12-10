import 'package:flutter_test/flutter_test.dart';
import 'package:mini_chat/core/config.dart';

void main() {
  group('buildWsUri', () {
    test('http 推导为 ws 并指向 /ws', () {
      final uri = buildWsUri('http://127.0.0.1:8787');

      expect(uri.scheme, 'ws');
      expect(uri.host, '127.0.0.1');
      expect(uri.port, 8787);
      expect(uri.path, '/ws');
      expect(uri.queryParameters, isEmpty);
    });

    test('https 推导为 wss 并忽略原路径', () {
      final uri = buildWsUri('https://example.com/api');

      expect(uri.scheme, 'wss');
      expect(uri.host, 'example.com');
      expect(uri.path, '/ws');
      expect(uri.hasPort, isFalse);
    });

    test('附带 token 查询参数', () {
      final uri = buildWsUri('http://127.0.0.1:8787', token: 'abc');

      expect(uri.queryParameters['token'], 'abc');
      expect(uri.toString(), 'ws://127.0.0.1:8787/ws?token=abc');
    });

    test('Android 模拟器地址保留端口', () {
      final uri = buildWsUri('http://10.0.2.2:8787', token: 't');

      expect(uri.host, '10.0.2.2');
      expect(uri.port, 8787);
    });
  });
}
