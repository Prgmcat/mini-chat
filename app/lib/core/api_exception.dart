import 'package:dio/dio.dart';

/// 后端协议错误，附带可直接展示给用户的中文提示。
class ApiException implements Exception {
  ApiException({
    required this.code,
    this.statusCode,
    this.message = '',
  });

  final String code;
  final int? statusCode;

  /// 服务端原始 message（通常为英文，仅用于排查）。
  final String message;

  factory ApiException.fromDio(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
      case DioExceptionType.badCertificate:
        return ApiException(
          code: 'NETWORK',
          message: '无法连接服务器，请检查网络或 API 地址',
        );
      default:
        break;
    }

    final response = error.response;
    final statusCode = response?.statusCode;
    final data = response?.data;
    if (data is Map) {
      final rawError = data['error'];
      if (rawError is Map) {
        return ApiException(
          code: (rawError['code'] ?? 'INTERNAL').toString(),
          statusCode: statusCode,
          message: (rawError['message'] ?? '').toString(),
        );
      }
    }
    return ApiException(
      code: statusCode == null ? 'NETWORK' : 'HTTP_$statusCode',
      statusCode: statusCode,
      message: error.message ?? '',
    );
  }

  String get displayMessage {
    switch (code) {
      case 'INVALID_CREDENTIALS':
        return '用户名或密码错误';
      case 'USERNAME_TAKEN':
        return '该用户名已被注册';
      case 'UNAUTHORIZED':
        return '登录已失效，请重新登录';
      case 'FORBIDDEN':
        return '没有权限执行该操作';
      case 'NOT_FOUND':
        return '请求的内容不存在';
      case 'RATE_LIMITED':
        return '操作过于频繁，请稍后再试';
      case 'INVALID_REQUEST':
        return '请求参数不合法，请检查后重试';
      case 'INTERNAL':
        return '服务器开小差了，请稍后重试';
      case 'NETWORK':
        return message.isEmpty ? '无法连接服务器，请检查网络或 API 地址' : message;
      default:
        return '请求失败，请稍后重试';
    }
  }

  @override
  String toString() =>
      'ApiException(code: $code, status: $statusCode, message: $message)';
}
