import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/status.dart' as ws_status;
import 'package:web_socket_channel/web_socket_channel.dart';

enum WsConnectionStatus { disconnected, connecting, connected }

/// 负责任务：建立 WS 连接、25 秒心跳、指数退避重连、分发原始事件。
class WsClient {
  WsClient({
    required this.uri,
    this.onUnauthorized,
  });

  static const Duration heartbeatInterval = Duration(seconds: 25);
  static const Duration silenceTimeout = Duration(seconds: 75);

  final Uri uri;
  final void Function()? onUnauthorized;

  final StreamController<Map<String, dynamic>> _events =
      StreamController<Map<String, dynamic>>.broadcast();
  final ValueNotifier<WsConnectionStatus> _status =
      ValueNotifier<WsConnectionStatus>(WsConnectionStatus.disconnected);

  final math.Random _random = math.Random();

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;
  DateTime _lastReceivedAt = DateTime.now();
  int _attempt = 0;
  bool _connecting = false;
  bool _disposed = false;
  bool _stopReconnecting = false;

  Stream<Map<String, dynamic>> get events => _events.stream;
  ValueListenable<WsConnectionStatus> get statusListenable => _status;
  WsConnectionStatus get status => _status.value;

  void connect() {
    if (_disposed || _connecting || _channel != null) return;
    _connecting = true;
    _status.value = WsConnectionStatus.connecting;
    try {
      final channel = WebSocketChannel.connect(uri);
      _channel = channel;
      _subscription = channel.stream.listen(
        _handleFrame,
        onError: (Object error, StackTrace stackTrace) => _handleDisconnect(),
        onDone: _handleDisconnect,
        cancelOnError: false,
      );
      channel.ready.then((_) {
        if (_disposed || _channel != channel) return;
        _connecting = false;
        _attempt = 0;
        _lastReceivedAt = DateTime.now();
        _status.value = WsConnectionStatus.connected;
        _startHeartbeat();
      }).catchError((Object error) {
        _handleDisconnect();
      });
    } catch (_) {
      _connecting = false;
      _scheduleReconnect();
    }
  }

  /// 发送一条 JSON 帧，未连接时返回 false。
  bool send(Map<String, dynamic> data) {
    final channel = _channel;
    if (channel == null) return false;
    try {
      channel.sink.add(jsonEncode(data));
      return true;
    } catch (_) {
      return false;
    }
  }

  void _handleFrame(dynamic data) {
    _lastReceivedAt = DateTime.now();
    String? text;
    if (data is String) {
      text = data;
    } else if (data is List<int>) {
      text = utf8.decode(data, allowMalformed: true);
    }
    if (text == null) return;

    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return;
    }
    if (decoded is Map) {
      final event = decoded.map<String, dynamic>(
        (key, value) => MapEntry(key.toString(), value),
      );
      if (event['type'] == 'pong') return;
      _events.add(event);
    }
  }

  void _handleDisconnect() {
    if (_channel == null && !_connecting) return;
    final closeCode = _channel?.closeCode;
    final channel = _channel;
    _channel = null;
    _subscription = null;
    _connecting = false;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;

    // 避免残留连接。
    try {
      channel?.sink.close(ws_status.normalClosure, 'closed');
    } catch (_) {
      // 忽略。
    }

    _status.value = WsConnectionStatus.disconnected;

    if (closeCode == 4001) {
      _stopReconnecting = true;
      onUnauthorized?.call();
      return;
    }
    if (_disposed) return;
    _scheduleReconnect();
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(heartbeatInterval, (_) {
      if (_channel == null) return;
      if (DateTime.now().difference(_lastReceivedAt) > silenceTimeout) {
        _forceReconnect();
        return;
      }
      send(const {'type': 'ping'});
    });
  }

  void _forceReconnect() {
    final channel = _channel;
    _channel = null;
    _subscription = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    try {
      channel?.sink.close(ws_status.goingAway, 'heartbeat timeout');
    } catch (_) {
      // 忽略。
    }
    _status.value = WsConnectionStatus.disconnected;
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_disposed || _stopReconnecting) return;
    _reconnectTimer?.cancel();
    final exponent = math.min(_attempt, 5);
    final baseSeconds = math.min(30, 1 << exponent);
    final jitter = Duration(milliseconds: _random.nextInt(1000));
    final delay = Duration(seconds: baseSeconds) + jitter;
    _attempt++;
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      connect();
    });
  }

  void dispose() {
    _disposed = true;
    _stopReconnecting = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    final channel = _channel;
    _channel = null;
    _subscription?.cancel();
    _subscription = null;
    try {
      channel?.sink.close(ws_status.normalClosure, 'client closed');
    } catch (_) {
      // 忽略。
    }
    _events.close();
    _status.dispose();
  }
}
