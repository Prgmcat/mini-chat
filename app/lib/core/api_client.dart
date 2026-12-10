import 'package:dio/dio.dart';

import 'api_exception.dart';
import 'config.dart';
import 'models/api_models.dart';
import 'models/conversation.dart';
import 'models/json_utils.dart';
import 'models/user.dart';
import 'token_store.dart';

/// 协议第 3 节的 REST 客户端。
class ApiClient {
  ApiClient({required TokenStore tokenStore}) : _tokenStore = tokenStore {
    _dio = Dio(
      BaseOptions(
        baseUrl: AppConfig.apiBase,
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 15),
        sendTimeout: const Duration(seconds: 15),
        headers: const {'Content-Type': 'application/json; charset=utf-8'},
      ),
    );
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final token = _tokenStore.token;
          if (token != null && token.isNotEmpty) {
            options.headers['Authorization'] = 'Bearer $token';
          }
          handler.next(options);
        },
        onError: (error, handler) {
          final response = error.response;
          if (response?.statusCode == 401) {
            final data = response?.data;
            final code = data is Map && data['error'] is Map
                ? (data['error'] as Map)['code']?.toString()
                : null;
            if (code == 'UNAUTHORIZED') {
              onUnauthorized?.call();
            }
          }
          handler.next(error);
        },
      ),
    );
  }

  final TokenStore _tokenStore;
  late final Dio _dio;

  /// token 失效时回调（由会话控制器注入）。
  void Function()? onUnauthorized;

  Future<T> _request<T>(
    Future<Response<dynamic>> Function() send,
    T Function(dynamic data) parse,
  ) async {
    try {
      final response = await send();
      return parse(response.data);
    } on DioException catch (error) {
      throw ApiException.fromDio(error);
    }
  }

  Future<AuthResult> register({
    required String username,
    required String password,
    required String nickname,
  }) {
    return _request(
      () => _dio.post('/api/auth/register', data: {
        'username': username,
        'password': password,
        'nickname': nickname,
      }),
      (data) => AuthResult.fromJson(jsonMap(data)),
    );
  }

  Future<AuthResult> login({
    required String username,
    required String password,
  }) {
    return _request(
      () => _dio.post('/api/auth/login', data: {
        'username': username,
        'password': password,
      }),
      (data) => AuthResult.fromJson(jsonMap(data)),
    );
  }

  Future<User> me() {
    return _request(
      () => _dio.get('/api/me'),
      (data) => User.fromJson(jsonMap(jsonMap(data)['user'])),
    );
  }

  Future<List<User>> users() {
    return _request(
      () => _dio.get('/api/users'),
      (data) {
        final raw = jsonMap(data)['users'];
        if (raw is List) {
          return raw
              .whereType<Map>()
              .map((item) => User.fromJson(jsonMap(item)))
              .toList(growable: false);
        }
        return const <User>[];
      },
    );
  }

  Future<List<Conversation>> conversations() {
    return _request(
      () => _dio.get('/api/conversations'),
      (data) {
        final raw = jsonMap(data)['conversations'];
        if (raw is List) {
          return raw
              .whereType<Map>()
              .map((item) => Conversation.fromJson(jsonMap(item)))
              .toList(growable: false);
        }
        return const <Conversation>[];
      },
    );
  }

  Future<Conversation> conversation(int conversationId) {
    return _request(
      () => _dio.get('/api/conversations/$conversationId'),
      (data) => Conversation.fromJson(jsonMap(jsonMap(data)['conversation'])),
    );
  }

  Future<Conversation> openDm(int userId) {
    return _request(
      () => _dio.post('/api/conversations/dm', data: {'userId': userId}),
      (data) => Conversation.fromJson(jsonMap(jsonMap(data)['conversation'])),
    );
  }

  Future<Conversation> createGroup({
    required String name,
    required List<int> memberIds,
  }) {
    return _request(
      () => _dio.post('/api/conversations/group', data: {
        'name': name,
        'memberIds': memberIds,
      }),
      (data) => Conversation.fromJson(jsonMap(jsonMap(data)['conversation'])),
    );
  }

  Future<MessagePage> messages(
    int conversationId, {
    int? beforeId,
    int limit = 30,
  }) {
    return _request(
      () => _dio.get(
        '/api/conversations/$conversationId/messages',
        queryParameters: {
          'limit': limit,
          if (beforeId != null) 'beforeId': beforeId,
        },
      ),
      (data) => MessagePage.fromJson(jsonMap(data)),
    );
  }

  Future<void> markRead(int conversationId, int messageId) {
    return _request(
      () => _dio.post(
        '/api/conversations/$conversationId/read',
        data: {'messageId': messageId},
      ),
      (_) {},
    );
  }
}
