import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// غرفة مشاهدة متزامنة عبر Cloudflare Worker.
/// تحفظ هوية العضو ورمز الجلسة لكل غرفة محلياً، ولا ترسل الرمز في عنوان URL.
class RoomService {
  RoomService._();
  static final RoomService I = RoomService._();

  // Set once at build time with --dart-define=MOVIEFLIX_ROOM_WORKER_URL=...
  static const String defaultRelayUrl = String.fromEnvironment(
    'MOVIEFLIX_ROOM_WORKER_URL',
    defaultValue: 'https://alphaflix-rooms.nabilegoresa59.workers.dev',
  );
  String baseUrl = '';
  String memberId = '';
  String displayName = 'ضيف';

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = (prefs.getString('room_relay_url') ?? '').trim();
    baseUrl = (saved.isNotEmpty ? saved : defaultRelayUrl)
        .trim()
        .replaceAll(RegExp(r'/+$'), '');
    displayName =
        prefs.getString('username') ?? prefs.getString('room_name') ?? 'ضيف';
  }

  Future<void> setRelayUrl(String url) async {
    baseUrl = url.trim().replaceAll(RegExp(r'/+$'), '');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('room_relay_url', baseUrl);
  }

  bool get configured {
    final uri = Uri.tryParse(baseUrl);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
  }

  String _normalizeCode(String code) => code.trim().toUpperCase();

  Future<Map<String, String>?> sessionFor(String code) async {
    final prefs = await SharedPreferences.getInstance();
    final normalized = _normalizeCode(code);
    final id = prefs.getString('room_member_$normalized') ?? '';
    final token = prefs.getString('room_token_$normalized') ?? '';
    if (id.isEmpty || token.isEmpty) return null;
    return {'memberId': id, 'token': token};
  }

  Future<void> _saveSession(
    String code,
    Map<String, dynamic> response, {
    String? existingToken,
  }) async {
    final normalized = _normalizeCode(code);
    final id = '${response['memberId'] ?? ''}'.trim();
    final token = '${response['memberToken'] ?? existingToken ?? ''}'.trim();
    if (id.isEmpty || token.isEmpty) {
      throw Exception('استجابة Worker لا تحتوي بيانات جلسة الغرفة');
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('room_member_$normalized', id);
    await prefs.setString('room_token_$normalized', token);
    memberId = id;
  }

  Map<String, String> _headers({String? token}) => {
        'Content-Type': 'application/json',
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  Future<Map<String, dynamic>> createRoom({
    required String title,
    required String contentId,
    required String streamUrl,
    String? poster,
  }) async {
    await init();
    if (!configured) throw Exception('اضبط رابط Cloudflare Worker في الإعدادات');
    final response = await http
        .post(
          Uri.parse('$baseUrl/room/create'),
          headers: _headers(),
          body: jsonEncode({
            'hostName': displayName,
            'title': title,
            'contentId': contentId,
            'streamUrl': streamUrl,
            'poster': poster ?? '',
          }),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode >= 300) {
      throw Exception('تعذر إنشاء الغرفة (${response.statusCode})');
    }
    final data = Map<String, dynamic>.from(jsonDecode(response.body) as Map);
    final code = _normalizeCode('${data['code'] ?? ''}');
    await _saveSession(code, data);
    return {
      'joinUrl': '$baseUrl/?code=$code',
      ...data,
      'code': code,
      'isHost': true,
    };
  }

  Future<Map<String, dynamic>> joinRoom(String code) async {
    await init();
    if (!configured) throw Exception('اضبط رابط Cloudflare Worker في الإعدادات');
    final normalized = _normalizeCode(code);
    final existing = await sessionFor(normalized);
    final response = await http
        .post(
          Uri.parse('$baseUrl/room/join'),
          headers: _headers(token: existing?['token']),
          body: jsonEncode({
            'code': normalized,
            'name': displayName,
            if (existing != null) 'memberId': existing['memberId'],
          }),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode >= 300) {
      throw Exception('تعذر الانضمام إلى الغرفة (${response.statusCode})');
    }
    final data = Map<String, dynamic>.from(jsonDecode(response.body) as Map);
    await _saveSession(
      normalized,
      data,
      existingToken: existing?['token'],
    );
    return data;
  }

  Future<void> leaveRoom(String code) async {
    if (!configured) return;
    final session = await sessionFor(code);
    if (session == null) return;
    try {
      await http.post(
        Uri.parse('$baseUrl/room/leave'),
        headers: _headers(token: session['token']),
        body: jsonEncode({'code': _normalizeCode(code), 'memberId': session['memberId']}),
      ).timeout(const Duration(seconds: 8));
    } catch (_) {}
  }

  Future<void> hostState({
    required String code,
    required double positionSec,
    required bool playing,
    required double speed,
  }) async {
    if (!configured) return;
    final session = await sessionFor(code);
    if (session == null) throw Exception('انتهت جلسة الغرفة؛ أعد الانضمام');
    final response = await http
        .post(
          Uri.parse('$baseUrl/room/state'),
          headers: _headers(token: session['token']),
          body: jsonEncode({
            'code': _normalizeCode(code),
            'memberId': session['memberId'],
            'position': positionSec,
            'playing': playing,
            'speed': speed,
            'ts': DateTime.now().millisecondsSinceEpoch,
          }),
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode >= 300) {
      throw Exception('تعذر مزامنة التشغيل (${response.statusCode})');
    }
  }

  Future<Map<String, dynamic>?> poll(String code) async {
    if (!configured) return null;
    final session = await sessionFor(code);
    if (session == null) return null;
    final uri = Uri.parse('$baseUrl/room/poll').replace(queryParameters: {
      'code': _normalizeCode(code),
      'memberId': session['memberId']!,
    });
    final response = await http
        .get(uri, headers: {'Authorization': 'Bearer ${session['token']}'})
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) return null;
    return Map<String, dynamic>.from(jsonDecode(response.body) as Map);
  }

  Future<void> sendChat(String code, String text) async {
    final message = text.trim();
    if (!configured || message.isEmpty) return;
    final session = await sessionFor(code);
    if (session == null) throw Exception('انتهت جلسة الغرفة؛ أعد الانضمام');
    final response = await http.post(
      Uri.parse('$baseUrl/room/chat'),
      headers: _headers(token: session['token']),
      body: jsonEncode({
        'code': _normalizeCode(code),
        'memberId': session['memberId'],
        'text': message.length <= 300 ? message : message.substring(0, 300),
      }),
    );
    if (response.statusCode >= 300) {
      throw Exception('تعذر إرسال الرسالة (${response.statusCode})');
    }
  }

  Future<void> hostAction(String code, String action, {String? targetId}) async {
    if (!configured) return;
    final session = await sessionFor(code);
    if (session == null) throw Exception('انتهت جلسة الغرفة؛ أعد الانضمام');
    final response = await http.post(
      Uri.parse('$baseUrl/room/action'),
      headers: _headers(token: session['token']),
      body: jsonEncode({
        'code': _normalizeCode(code),
        'memberId': session['memberId'],
        'action': action,
        'targetId': targetId,
      }),
    );
    if (response.statusCode >= 300) {
      throw Exception('تعذر تنفيذ إجراء المضيف (${response.statusCode})');
    }
  }
}
