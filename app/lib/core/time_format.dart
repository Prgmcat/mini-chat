const List<String> _weekdayNames = ['一', '二', '三', '四', '五', '六', '日'];

String _two(int value) => value.toString().padLeft(2, '0');

String _clock(DateTime time) => '${_two(time.hour)}:${_two(time.minute)}';

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

DateTime _dateOnly(DateTime time) => DateTime(time.year, time.month, time.day);

/// 会话列表使用的时间：今天显示时分，昨天显示“昨天”，一周内显示星期，再早显示日期。
String formatConversationTime(DateTime time, {DateTime? now}) {
  final local = time.toLocal();
  final reference = (now ?? DateTime.now()).toLocal();
  if (_sameDay(local, reference)) return _clock(local);
  final today = _dateOnly(reference);
  final daysAgo = today.difference(_dateOnly(local)).inDays;
  if (daysAgo == 1) return '昨天';
  if (daysAgo >= 0 && daysAgo < 7) {
    return '星期${_weekdayNames[local.weekday - 1]}';
  }
  if (local.year == reference.year) return '${local.month}月${local.day}日';
  return '${local.year}/${local.month}/${local.day}';
}

/// 聊天页消息时间：今天显示时分，更早带日期。
String formatMessageTime(DateTime time, {DateTime? now}) {
  final local = time.toLocal();
  final reference = (now ?? DateTime.now()).toLocal();
  if (_sameDay(local, reference)) return _clock(local);
  final today = _dateOnly(reference);
  final daysAgo = today.difference(_dateOnly(local)).inDays;
  if (daysAgo == 1) return '昨天 ${_clock(local)}';
  if (local.year == reference.year) {
    return '${local.month}月${local.day}日 ${_clock(local)}';
  }
  return '${local.year}年${local.month}月${local.day}日 ${_clock(local)}';
}
