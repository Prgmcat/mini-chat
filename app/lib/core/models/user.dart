import 'json_utils.dart';

/// 协议 2.1 定义的用户对象。
class User {
  const User({
    required this.id,
    required this.username,
    required this.nickname,
    required this.avatarColor,
    required this.online,
  });

  final int id;
  final String username;
  final String nickname;
  final String avatarColor;
  final bool online;

  factory User.fromJson(Map<String, dynamic> json) {
    return User(
      id: jsonInt(json['id']),
      username: (json['username'] ?? '').toString(),
      nickname: (json['nickname'] ?? '').toString(),
      avatarColor: (json['avatarColor'] ?? '#5B8DEF').toString(),
      online: json['online'] == true,
    );
  }

  User copyWith({bool? online}) {
    return User(
      id: id,
      username: username,
      nickname: nickname,
      avatarColor: avatarColor,
      online: online ?? this.online,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is User &&
      other.id == id &&
      other.username == username &&
      other.nickname == nickname &&
      other.avatarColor == avatarColor &&
      other.online == online;

  @override
  int get hashCode => Object.hash(id, username, nickname, avatarColor, online);
}
