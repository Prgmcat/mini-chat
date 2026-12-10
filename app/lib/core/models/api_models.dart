import 'json_utils.dart';
import 'message.dart';
import 'user.dart';

class AuthResult {
  const AuthResult({required this.token, required this.user});

  final String token;
  final User user;

  factory AuthResult.fromJson(Map<String, dynamic> json) {
    return AuthResult(
      token: (json['token'] ?? '').toString(),
      user: User.fromJson(jsonMap(json['user'])),
    );
  }
}

class MessagePage {
  const MessagePage({required this.messages, required this.hasMore});

  final List<ChatMessage> messages;
  final bool hasMore;

  factory MessagePage.fromJson(Map<String, dynamic> json) {
    return MessagePage(
      messages: jsonMapList(json['messages'])
          .map((item) => ChatMessage.fromJson(item))
          .toList(growable: false),
      hasMore: json['hasMore'] == true,
    );
  }
}
