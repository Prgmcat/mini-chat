import 'package:flutter_test/flutter_test.dart';
import 'package:mini_chat/core/validators.dart';

void main() {
  group('validateUsername', () {
    test('合法用户名', () {
      expect(validateUsername('alice'), isNull);
      expect(validateUsername('a_b_123'), isNull);
      expect(validateUsername('  alice  '), isNull);
      expect(validateUsername('a' * 20), isNull);
    });

    test('非法用户名', () {
      expect(validateUsername(''), isNotNull);
      expect(validateUsername('   '), isNotNull);
      expect(validateUsername('ab'), isNotNull);
      expect(validateUsername('a' * 21), isNotNull);
      expect(validateUsername('a b'), isNotNull);
      expect(validateUsername('用户'), isNotNull);
      expect(validateUsername('a-b'), isNotNull);
    });
  });

  group('validatePassword', () {
    test('长度边界', () {
      expect(validatePassword(''), isNotNull);
      expect(validatePassword('12345'), isNotNull);
      expect(validatePassword('123456'), isNull);
      expect(validatePassword('a' * 64), isNull);
      expect(validatePassword('a' * 65), isNotNull);
    });

    test('允许任意字符与空格', () {
      expect(validatePassword(' 12345 '), isNull);
      expect(validatePassword('密码密码密码'), isNull);
    });
  });

  group('validateNickname', () {
    test('trim 后长度校验', () {
      expect(validateNickname(''), isNotNull);
      expect(validateNickname('   '), isNotNull);
      expect(validateNickname(' Alice '), isNull);
      expect(validateNickname('一' * 20), isNull);
      expect(validateNickname('一' * 21), isNotNull);
    });
  });

  group('validateGroupName', () {
    test('1-30 字符', () {
      expect(validateGroupName(''), isNotNull);
      expect(validateGroupName(' 项目讨论 '), isNull);
      expect(validateGroupName('群' * 30), isNull);
      expect(validateGroupName('群' * 31), isNotNull);
    });
  });

  group('validateMessage', () {
    test('1-2000 字符', () {
      expect(validateMessage(''), isNotNull);
      expect(validateMessage('   '), isNotNull);
      expect(validateMessage('你好'), isNull);
      expect(validateMessage('a' * 2000), isNull);
      expect(validateMessage('a' * 2001), isNotNull);
    });
  });

  group('Unicode 长度与服务端一致（按码点计数）', () {
    test('昵称、群名与消息按码点而非 UTF-16 单元计数', () {
      expect(validateNickname('😀' * 20), isNull);
      expect(validateNickname('😀' * 21), isNotNull);
      expect(validateGroupName('😀' * 30), isNull);
      expect(validateGroupName('😀' * 31), isNotNull);
      expect(validateMessage('😀' * 2000), isNull);
      expect(validateMessage('😀' * 2001), isNotNull);
    });

    test('密码按码点计数', () {
      expect(validatePassword('😀' * 6), isNull);
      expect(validatePassword('😀' * 5), isNotNull);
      expect(validatePassword('😀' * 64), isNull);
      expect(validatePassword('😀' * 65), isNotNull);
    });
  });
}
