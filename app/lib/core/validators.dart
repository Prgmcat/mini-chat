final RegExp _usernamePattern = RegExp(r'^[A-Za-z0-9_]{3,20}$');

String? validateUsername(String? value) {
  final username = (value ?? '').trim();
  if (username.isEmpty) return '请输入用户名';
  if (!_usernamePattern.hasMatch(username)) {
    return '用户名需为 3-20 位字母、数字或下划线';
  }
  return null;
}

String? validatePassword(String? value) {
  final password = value ?? '';
  if (password.isEmpty) return '请输入密码';
  // 服务端按 Unicode 码点计数，这里保持一致（避免 emoji 等字符两端判断不同）。
  if (password.runes.length < 6 || password.runes.length > 64) {
    return '密码长度需为 6-64 位';
  }
  return null;
}

String? validateNickname(String? value) {
  final nickname = (value ?? '').trim();
  if (nickname.isEmpty) return '请输入昵称';
  if (nickname.runes.length > 20) return '昵称需为 1-20 个字符';
  return null;
}

String? validateGroupName(String? value) {
  final name = (value ?? '').trim();
  if (name.isEmpty) return '请输入群名称';
  if (name.runes.length > 30) return '群名称需为 1-30 个字符';
  return null;
}

String? validateMessage(String? value) {
  final content = (value ?? '').trim();
  if (content.isEmpty) return '消息不能为空';
  if (content.runes.length > 2000) return '消息不能超过 2000 个字符';
  return null;
}
