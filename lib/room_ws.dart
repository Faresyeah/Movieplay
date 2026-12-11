import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';

import 'room_service.dart';

/// Authenticated real-time event channel. HTTP remains the authoritative mutation API.
class RoomSocket {
  RoomSocket._();
  static final RoomSocket I = RoomSocket._();

  IOWebSocketChannel? _channel;
  StreamSubscription? _subscription;
  final _controller = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get messages => _controller.stream;
  bool get connected => _channel != null;
  Timer? _heartbeat;

  Future<bool> connect({required String code, required String memberId, required String name}) async {
    await RoomService.I.init();
    final base = RoomService.I.baseUrl;
    final session = await RoomService.I.sessionFor(code);
    if (base.isEmpty || session == null || session['token'] == null) return false;
    final uri = Uri.parse(base.replaceFirst('https://', 'wss://').replaceFirst('http://', 'ws://'))
        .replace(path: '/ws', queryParameters: {'code': code, 'memberId': memberId});
    await disconnect();
    try {
      final channel = IOWebSocketChannel.connect(
        uri,
        headers: {'Authorization': 'Bearer ${session['token']}'},
        pingInterval: const Duration(seconds: 20),
        connectTimeout: const Duration(seconds: 10),
      );
      _channel = channel;
      await channel.ready.timeout(const Duration(seconds: 12));
      _subscription = channel.stream.listen((raw) {
        try {
          final decoded = jsonDecode(raw is String ? raw : raw.toString());
          if (decoded is Map) _controller.add(Map<String, dynamic>.from(decoded));
        } catch (_) {}
      }, onError: (Object error) {
        debugPrint('RoomSocket stream error: $error');
        _channel = null;
      }, onDone: () {
        _channel = null;
      });
      _heartbeat?.cancel();
      _heartbeat = Timer.periodic(const Duration(seconds: 25), (_) => send({'type': 'ping'}));
      return true;
    } catch (e) {
      debugPrint('RoomSocket connect failed: $e');
      await disconnect();
      return false;
    }
  }

  void send(Map<String, dynamic> message) {
    try { _channel?.sink.add(jsonEncode(message)); } catch (_) {}
  }

  Future<void> disconnect() async {
    _heartbeat?.cancel();
    _heartbeat = null;
    await _subscription?.cancel();
    _subscription = null;
    try { await _channel?.sink.close(); } catch (_) {}
    _channel = null;
  }
}
