import 'dart:ui' show Color;

const Color _defaultAvatarColor = Color(0xFF5B8DEF);

const List<int> _fallbackPalette = [
  0xFF5B8DEF,
  0xFFE8833A,
  0xFF3EBD93,
  0xFFE05252,
  0xFF8E7CF0,
  0xFFE0A63A,
  0xFF3AAFD9,
  0xFFD95BA8,
];

/// 解析协议中的 `#RRGGBB` 颜色，失败时回退到默认蓝。
Color colorFromHex(String? hex) {
  if (hex == null) return _defaultAvatarColor;
  var value = hex.trim();
  if (value.startsWith('#')) value = value.substring(1);
  if (value.length == 6) {
    final parsed = int.tryParse(value, radix: 16);
    if (parsed != null) return Color(0xFF000000 | parsed);
  } else if (value.length == 8) {
    final parsed = int.tryParse(value, radix: 16);
    if (parsed != null) return Color(parsed);
  }
  return _defaultAvatarColor;
}

/// 为没有颜色字段的对象（如群聊）生成稳定颜色。
Color colorForName(String name) {
  if (name.isEmpty) return _defaultAvatarColor;
  var hash = 0;
  for (final code in name.codeUnits) {
    hash = (hash * 31 + code) & 0x7FFFFFFF;
  }
  return Color(_fallbackPalette[hash % _fallbackPalette.length]);
}

/// 把颜色转回 `#RRGGBB`，供需要颜色字符串的组件使用。
String hexForColor(Color color) {
  final value = color.value.toRadixString(16).padLeft(8, '0');
  return '#${value.substring(2).toUpperCase()}';
}

String avatarHexForName(String name) => hexForColor(colorForName(name));

String avatarInitial(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return '?';
  final runes = trimmed.runes;
  return String.fromCharCode(runes.first).toUpperCase();
}
