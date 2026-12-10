import 'package:flutter_test/flutter_test.dart';
import 'package:mini_chat/core/time_format.dart';

void main() {
  final now = DateTime(2026, 12, 10, 20, 0);

  group('formatConversationTime', () {
    test('今天显示时分', () {
      expect(
        formatConversationTime(DateTime(2026, 12, 10, 8, 5), now: now),
        '08:05',
      );
    });

    test('昨天显示“昨天”', () {
      expect(
        formatConversationTime(DateTime(2026, 12, 9, 23, 59), now: now),
        '昨天',
      );
    });

    test('一周内显示星期', () {
      expect(
        formatConversationTime(DateTime(2026, 12, 7, 9, 0), now: now),
        '星期一',
      );
      expect(
        formatConversationTime(DateTime(2026, 12, 4, 9, 0), now: now),
        '星期五',
      );
    });

    test('同年显示月日', () {
      expect(
        formatConversationTime(DateTime(2026, 3, 2, 9, 0), now: now),
        '3月2日',
      );
    });

    test('跨年显示完整日期', () {
      expect(
        formatConversationTime(DateTime(2025, 12, 31, 9, 0), now: now),
        '2025/12/31',
      );
    });
  });

  group('formatMessageTime', () {
    test('今天只显示时分', () {
      expect(
        formatMessageTime(DateTime(2026, 12, 10, 8, 30), now: now),
        '08:30',
      );
    });

    test('昨天带“昨天”前缀', () {
      expect(
        formatMessageTime(DateTime(2026, 12, 9, 8, 30), now: now),
        '昨天 08:30',
      );
    });

    test('同年带月日', () {
      expect(
        formatMessageTime(DateTime(2026, 3, 2, 8, 30), now: now),
        '3月2日 08:30',
      );
    });

    test('跨年带完整日期', () {
      expect(
        formatMessageTime(DateTime(2025, 12, 31, 8, 30), now: now),
        '2025年12月31日 08:30',
      );
    });
  });
}
