import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'room_service.dart';
import 'room_ws.dart';
import 'player_screen.dart';
import 'api.dart';

/// شاشة إنشاء / دخول غرفة + دردشة + مزامنة من المضيف.
class RoomLobbyScreen extends StatefulWidget {
  const RoomLobbyScreen({super.key});
  @override
  State<RoomLobbyScreen> createState() => _RoomLobbyScreenState();
}

class _RoomLobbyScreenState extends State<RoomLobbyScreen> {
  final _codeCtrl = TextEditingController();
  final _relayCtrl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    RoomService.I.init().then((_) {
      if (mounted) {
        setState(() => _relayCtrl.text = RoomService.I.baseUrl);
      }
    });
  }

  @override
  void dispose() {
    _codeCtrl.dispose();
    _relayCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveRelay() async {
    await RoomService.I.setRelayUrl(_relayCtrl.text.trim());
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حفظ رابط Cloudflare Worker')),
      );
    }
  }

  Future<void> _join() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final data = await RoomService.I.joinRoom(_codeCtrl.text.trim());
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => RoomWatchScreen(
            code: '${data['code'] ?? _codeCtrl.text}'.toUpperCase(),
            isHost: data['isHost'] == true,
            title: '${data['title'] ?? 'غرفة مشاهدة'}',
            streamUrl: '${data['streamUrl'] ?? ''}',
            contentId: '${data['contentId'] ?? ''}',
          ),
        ),
      );
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF080808),
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('غرفة مشاهدة جماعية'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text(
            'مثل Rave: المضيف يتحكّم بالتشغيل والتقديم، والأعضاء يتزامنون + دردشة.',
            style: TextStyle(color: Colors.white70, height: 1.4),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _relayCtrl,
            style: const TextStyle(color: Colors.white),
            decoration: const InputDecoration(
              labelText: 'رابط Cloudflare Worker',
              labelStyle: TextStyle(color: Colors.white54),
              hintText: 'https://xxx.workers.dev',
              hintStyle: TextStyle(color: Colors.white30),
              enabledBorder: OutlineInputBorder(
                borderSide: BorderSide(color: Colors.white24),
              ),
              focusedBorder: OutlineInputBorder(
                borderSide: BorderSide(color: Color(0xFFE50914)),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: _saveRelay,
              child: const Text('حفظ الرابط', style: TextStyle(color: Color(0xFFE50914))),
            ),
          ),
          const Divider(color: Colors.white12, height: 32),
          const Text('دخول بكود', style: TextStyle(color: Colors.white, fontSize: 18)),
          const SizedBox(height: 10),
          TextField(
            controller: _codeCtrl,
            textCapitalization: TextCapitalization.characters,
            style: const TextStyle(color: Colors.white, letterSpacing: 4, fontSize: 22),
            decoration: const InputDecoration(
              hintText: 'ABC123',
              hintStyle: TextStyle(color: Colors.white30),
              enabledBorder: OutlineInputBorder(
                borderSide: BorderSide(color: Colors.white24),
              ),
              focusedBorder: OutlineInputBorder(
                borderSide: BorderSide(color: Color(0xFFE50914)),
              ),
            ),
          ),
          const SizedBox(height: 14),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFE50914),
              minimumSize: const Size.fromHeight(48),
            ),
            onPressed: _busy ? null : _join,
            child: _busy
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Text('دخول الغرفة'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: Colors.redAccent)),
          ],
          const SizedBox(height: 24),
          const Text(
            'لإنشاء غرفة: افتح فيلم/حلقة من التفاصيل واضغط «غرفة مشاهدة».',
            style: TextStyle(color: Colors.white54, height: 1.4),
          ),
        ],
      ),
    );
  }
}

class RoomWatchScreen extends StatefulWidget {
  final String code;
  final bool isHost;
  final String title;
  final String streamUrl;
  final String contentId;

  const RoomWatchScreen({
    super.key,
    required this.code,
    required this.isHost,
    required this.title,
    required this.streamUrl,
    required this.contentId,
  });

  @override
  State<RoomWatchScreen> createState() => _RoomWatchScreenState();
}

class _RoomWatchScreenState extends State<RoomWatchScreen> {
  final _chatCtrl = TextEditingController();
  final List<Map<String, dynamic>> _chat = [];
  List<Map<String, dynamic>> _members = [];
  Timer? _poll;
  StreamSubscription<Map<String, dynamic>>? _roomEvents;
  Timer? _reconnect;
  bool _muted = false;
  bool _isHost = false;
  bool _socketConnecting = false;
  String? _notice;
  double? _hostPos;
  bool? _hostPlaying;
  int _failPolls = 0;

  @override
  void initState() {
    super.initState();
    _isHost = widget.isHost;
    _poll = Timer.periodic(const Duration(seconds: 12), (_) => _tick());
    _connectRealtime();
    _tick();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _reconnect?.cancel();
    _roomEvents?.cancel();
    unawaited(RoomSocket.I.disconnect());
    unawaited(RoomService.I.leaveRoom(widget.code));
    _chatCtrl.dispose();
    super.dispose();
  }

  Future<void> _connectRealtime() async {
    if (_socketConnecting || RoomSocket.I.connected || !mounted) return;
    _socketConnecting = true;
    _roomEvents ??= RoomSocket.I.messages.listen(_onRoomEvent);
    final session = await RoomService.I.sessionFor(widget.code);
    if (session == null) {
      _socketConnecting = false;
      return;
    }
    final connected = await RoomSocket.I.connect(
      code: widget.code,
      memberId: session['memberId']!,
      name: RoomService.I.displayName,
    );
    _socketConnecting = false;
    if (!connected && mounted) {
      _reconnect?.cancel();
      _reconnect = Timer(const Duration(seconds: 5), _connectRealtime);
    }
  }

  void _onRoomEvent(Map<String, dynamic> event) {
    if (!mounted) return;
    final type = event['type'];
    if (type == 'closed') {
      setState(() => _notice = 'تم إغلاق الغرفة');
      return;
    }
    setState(() {
      if (type == 'members' && event['members'] is List) {
        _members = List<Map<String, dynamic>>.from(event['members'] as List);
        final me = _members.where((m) => m['id'] == RoomService.I.memberId);
        _isHost = me.isNotEmpty && me.first['host'] == true;
        if (me.isNotEmpty) _muted = me.first['muted'] == true;
        if (event['kickedMemberId'] == RoomService.I.memberId) {
          _notice = 'تم طردك من الغرفة';
        }
      } else if (type == 'chat' && event['message'] is Map) {
        _chat.add(Map<String, dynamic>.from(event['message'] as Map));
        if (_chat.length > 80) _chat.removeAt(0);
      } else if (type == 'state') {
        final pos = event['position'];
        if (pos is num) _hostPos = pos.toDouble();
        _hostPlaying = event['playing'] == true;
      } else if (type == 'room' && event['room'] is Map) {
        final room = Map<String, dynamic>.from(event['room'] as Map);
        if (room['members'] is List) {
          _members = List<Map<String, dynamic>>.from(room['members'] as List);
          final me = _members.where((m) => m['id'] == RoomService.I.memberId);
          _isHost = me.isNotEmpty && me.first['host'] == true;
          if (me.isNotEmpty) _muted = me.first['muted'] == true;
        }
      }
    });
  }

  Future<void> _tick() async {
    if (!RoomSocket.I.connected && !_socketConnecting) unawaited(_connectRealtime());
    try {
      final data = await RoomService.I.poll(widget.code);
      if (data == null) {
        _failPolls++;
        if (_failPolls >= 3 && mounted) {
          setState(() => _notice = 'انقطع الاتصال… جاري إعادة المحاولة');
        }
        return;
      }
      _failPolls = 0;
      if (!mounted) return;
      setState(() {
        _notice = null;
        _members = List<Map<String, dynamic>>.from((data['members'] as List?) ?? []);
        _isHost = data['isHost'] == true;
        final chats = List<Map<String, dynamic>>.from((data['chat'] as List?) ?? []);
        if (chats.isNotEmpty) {
          _chat
            ..clear()
            ..addAll(chats.take(80));
        }
        _hostPos = (data['position'] is num) ? (data['position'] as num).toDouble() : null;
        _hostPlaying = data['playing'] == true;
        if (data['kicked'] == true) {
          _notice = 'تم طردك من الغرفة';
          _poll?.cancel();
        }
        if (data['muted'] == true) _muted = true;
        if (data['muted'] == false) _muted = false;
      });
    } catch (_) {
      _failPolls++;
      if (_failPolls >= 3 && mounted) {
        setState(() => _notice = 'شبكة ضعيفة — إعادة الاتصال…');
      }
    }
  }

  String _fmt(double sec) {
    final s = sec.floor();
    final m = s ~/ 60;
    final r = s % 60;
    return '$m:${r.toString().padLeft(2, '0')}';
  }

  Future<void> _send() async {
    final t = _chatCtrl.text.trim();
    if (t.isEmpty || _muted) return;
    try {
      await RoomService.I.sendChat(widget.code, t);
      if (!mounted) return;
      _chatCtrl.clear();
    } catch (_) {
      if (mounted) setState(() => _notice = 'تعذر إرسال الرسالة؛ تحقق من الاتصال');
    }
  }

  Future<void> _hostAction(String memberId, String action) async {
    try {
      await RoomService.I.hostAction(widget.code, action, targetId: memberId);
      if (!RoomSocket.I.connected) await _tick();
    } catch (_) {
      if (mounted) setState(() => _notice = 'تعذر تنفيذ الإجراء؛ تحقق من صلاحية المضيف والاتصال');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title, style: const TextStyle(fontSize: 16)),
            Text(
              'كود: ${widget.code}${_isHost ? ' · مضيف' : ''}',
              style: const TextStyle(fontSize: 12, color: Colors.white70),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'نسخ الكود',
            onPressed: () {
              Clipboard.setData(ClipboardData(text: widget.code));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('تم نسخ كود الغرفة')),
              );
            },
            icon: const Icon(Icons.copy),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_notice != null)
            Container(
              width: double.infinity,
              color: Colors.red.shade900,
              padding: const EdgeInsets.all(10),
              child: Text(_notice!, textAlign: TextAlign.center),
            ),
          if (!_isHost && _hostPos != null)
            Container(
              width: double.infinity,
              color: const Color(0xFF1A1A1A),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Text(
                'موقع المضيف: ${_fmt(_hostPos!)} · ${(_hostPlaying == true) ? "يعمل" : "متوقف"} — اضبط المشغّل ليطابق',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
                textAlign: TextAlign.center,
              ),
            ),
          Expanded(
            flex: 3,
            child: widget.streamUrl.isEmpty
                ? const Center(child: Text('لا يوجد بث', style: TextStyle(color: Colors.white54)))
                : PlayerScreen(
                    url: widget.streamUrl.startsWith('http')
                        ? widget.streamUrl
                        : 'wecima://stream/${widget.contentId}',
                    title: widget.title,
                    itemType: 'vod',
                    roomCode: widget.code,
                    roomIsHost: _isHost,
                  ),
          ),
          Expanded(
            flex: 2,
            child: Column(
              children: [
                SizedBox(
                  height: 40,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    children: _members
                        .map(
                          (m) => Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Chip(
                              label: Text('${m['name'] ?? m['id']}${m['host'] == true ? ' ★' : ''}'),
                              backgroundColor: const Color(0xFF1A1A1A),
                              labelStyle: const TextStyle(color: Colors.white),
                              deleteIcon: _isHost && m['host'] != true
                                  ? const Icon(Icons.more_vert, size: 16, color: Colors.white54)
                                  : null,
                              onDeleted: _isHost && m['host'] != true
                                  ? () async {
                                      final memberId = '${m['id']}';
                                      final action = await showModalBottomSheet<String>(
                                        context: context,
                                        backgroundColor: const Color(0xFF171717),
                                        builder: (ctx) => SafeArea(
                                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                                            ListTile(title: const Text('طرد العضو'), onTap: () => Navigator.pop(ctx, 'kick')),
                                            ListTile(title: Text(m['muted'] == true ? 'إلغاء الكتم' : 'كتم العضو'), onTap: () => Navigator.pop(ctx, m['muted'] == true ? 'unmute' : 'mute')),
                                            ListTile(title: const Text('نقل صلاحية المضيف'), onTap: () => Navigator.pop(ctx, 'transfer')),
                                          ]),
                                        ),
                                      );
                                      if (action != null) await _hostAction(memberId, action);
                                    }
                                  : null,
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: _chat.length,
                    itemBuilder: (_, i) {
                      final c = _chat[i];
                      return Text(
                        '${c['name']}: ${c['text']}',
                        style: const TextStyle(color: Colors.white70, height: 1.35),
                      );
                    },
                  ),
                ),
                SafeArea(
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _chatCtrl,
                          enabled: !_muted,
                          style: const TextStyle(color: Colors.white),
                          decoration: InputDecoration(
                            hintText: _muted ? 'تم كتمك' : 'اكتب رسالة…',
                            hintStyle: const TextStyle(color: Colors.white38),
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          onSubmitted: (_) => _send(),
                        ),
                      ),
                      IconButton(
                        onPressed: _send,
                        icon: const Icon(Icons.send, color: Color(0xFFE50914)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// استدعاء من شاشة التفاصيل لإنشاء غرفة على محتوى معيّن
Future<void> createWatchRoom(
  BuildContext context, {
  required String title,
  required String contentId,
  String? poster,
}) async {
  try {
    final resolved = await XtreamAPI.instance.resolveStream(contentId);
    final streamUrl = resolved?.url ?? 'wecima://stream/$contentId';
    final room = await RoomService.I.createRoom(
      title: title,
      contentId: contentId,
      streamUrl: streamUrl,
      poster: poster,
    );
    if (!context.mounted) return;
    final code = '${room['code']}';
    await Clipboard.setData(ClipboardData(text: code));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('كود الغرفة: $code (تم النسخ)')),
    );
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RoomWatchScreen(
          code: code,
          isHost: true,
          title: title,
          streamUrl: streamUrl,
          contentId: contentId,
        ),
      ),
    );
  } catch (e) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('فشل إنشاء الغرفة: $e')),
    );
  }
}
