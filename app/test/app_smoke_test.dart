import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mini_chat/app.dart';
import 'package:mini_chat/core/token_store.dart';
import 'package:mini_chat/features/session/session_controller.dart';

class _MemoryTokenStore extends TokenStore {
  _MemoryTokenStore() : super(const FlutterSecureStorage());

  String? _value;

  @override
  String? get token => _value;

  @override
  Future<String?> read() async => _value;

  @override
  Future<void> save(String token) async => _value = token;

  @override
  Future<void> clear() async => _value = null;
}

void main() {
  testWidgets('无有效 token 时启动进入登录页', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [tokenStoreProvider.overrideWithValue(_MemoryTokenStore())],
        child: const MiniChatApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('登录后与朋友实时聊天'), findsOneWidget);
    expect(find.text('用户名'), findsOneWidget);
    expect(find.text('密码'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '登录'), findsOneWidget);
  });
}
