import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mini_chat/features/auth/login_page.dart';
import 'package:mini_chat/features/auth/register_page.dart';

Widget wrap(Widget child) {
  return ProviderScope(
    child: MaterialApp(home: child),
  );
}

void main() {
  group('登录表单校验', () {
    testWidgets('空表单提交展示用户名与密码错误', (tester) async {
      await tester.pumpWidget(wrap(const LoginPage()));
      await tester.pumpAndSettle();

      expect(find.text('登录'), findsWidgets);
      expect(find.byType(TextFormField), findsNWidgets(2));

      await tester.tap(find.widgetWithText(FilledButton, '登录'));
      await tester.pump();

      expect(find.text('请输入用户名'), findsOneWidget);
      expect(find.text('请输入密码'), findsOneWidget);
    });

    testWidgets('用户名格式与密码长度校验', (tester) async {
      await tester.pumpWidget(wrap(const LoginPage()));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextFormField).first, 'ab');
      await tester.enterText(find.byType(TextFormField).last, '123');
      await tester.tap(find.widgetWithText(FilledButton, '登录'));
      await tester.pump();

      expect(find.text('用户名需为 3-20 位字母、数字或下划线'), findsOneWidget);
      expect(find.text('密码长度需为 6-64 位'), findsOneWidget);
    });

    testWidgets('合法输入通过前端校验', (tester) async {
      await tester.pumpWidget(wrap(const LoginPage()));
      await tester.pumpAndSettle();

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.first, 'alice');
      await tester.enterText(fields.last, '123456');

      final formState = tester.state<FormState>(find.byType(Form));
      expect(formState.validate(), isTrue);
    });
  });

  group('注册表单校验', () {
    testWidgets('空表单提交展示三个字段错误', (tester) async {
      await tester.pumpWidget(wrap(const RegisterPage()));
      await tester.pumpAndSettle();

      expect(find.byType(TextFormField), findsNWidgets(3));

      await tester.tap(find.widgetWithText(FilledButton, '注册'));
      await tester.pump();

      expect(find.text('请输入用户名'), findsOneWidget);
      expect(find.text('请输入密码'), findsOneWidget);
      expect(find.text('请输入昵称'), findsOneWidget);
    });

    testWidgets('昵称为空白时提示', (tester) async {
      await tester.pumpWidget(wrap(const RegisterPage()));
      await tester.pumpAndSettle();

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'alice');
      await tester.enterText(fields.at(1), '123456');
      await tester.enterText(fields.at(2), '   ');

      await tester.tap(find.widgetWithText(FilledButton, '注册'));
      await tester.pump();

      expect(find.text('请输入昵称'), findsOneWidget);
    });
  });
}
