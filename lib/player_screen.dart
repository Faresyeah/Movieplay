import 'dart:async';
import 'package:android_pip/android_pip.dart';
import 'package:android_pip/actions/pip_action.dart';
import 'package:android_pip/actions/pip_actions_layout.dart';
import 'package:android_pip/pip_widget.dart';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'api.dart';
import 'device.dart';
import 'episodes.dart';
import 'mini_player.dart';
import 'player_controls.dart';
import 'player_overlays.dart';
import 'quality.dart';
import 'room_service.dart';
import 'room_ws.dart';
import 'store.dart';
import 'strings.dart';
import 'user_data.dart';

/// مشغّل MovieFlix.
///
/// 🔸 إصلاح الشاشة السوداء (أندرويد):
/// - ما نحمّلوش `androidAttachSurfaceAfterVideoParameters` (كان يمنع ربط الـ
///   surface وقت ما mpv ما يقراش معاملات الفيديو → صورة سوداء + صوت يخدم).
/// - كنراقبو: إذا الصوت مشغّل والفيديو ما ظهرش خلال ~7 ثواني، كنعاودو
///   التشغيل بوضع **البرمجيات** (software rendering) — أضمن طريقة مع أي كودك.
/// - عند فشل نهائي كنوريو لوحة خطأ فيها أزرار (إعادة + وضع البرمجيات + الجودة)
///   باش المستخدم ما يقعدش على شاشة سوداء صامتة.
class PlayerScreen extends StatefulWidget {
  final String url;
  final String title;
  final String? fallbackUrl;
  final bool isLive;
  final WatchEntry? watch;
  final List<Map<String, dynamic>>? episodes;
  final String? seriesId;
  final String? itemType;
  final Player? existingPlayer;
  final VideoController? existingVideo;
  final String? roomCode;
  final bool roomIsHost;

  const PlayerScreen({
    super.key,
    required this.url,
    required this.title,
    this.fallbackUrl,
    this.isLive = false,
    this.watch,
    this.episodes,
    this.seriesId,
    this.itemType,
    this.existingPlayer,
    this.existingVideo,
    this.roomCode,
    this.roomIsHost = false,
  });

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> with WidgetsBindingObserver {
  late Player _player;
  late VideoController _video;
  final List<StreamSubscription> _subs = [];
  final AndroidPIP _pip = AndroidPIP();
  bool _pipAvailable = false;
  Timer? _saver;
  Timer? _watchdog;
  Timer? _roomSync;
  bool _roomSyncBusy = false;
  int _roomSyncFailures = 0;
  StreamSubscription<Map<String, dynamic>>? _roomEventSub;

  bool _triedFallback = false;
  bool _completed = false;
  bool _resumePending = false;
  /// 🔸 المستخدم سحب بوحدو → نوقفو أي سكتة تلقائية (ما نرجعوشه للمكان القديم)
  bool _userSeeked = false;
  /// 🔸 السكتة الجارية (الهدف) — كي يبقى الـ stream تاع الموضع يبعت
  /// الموضع القديم، ما نخدموش بيه (ماشي باش نحفظو بلاصة غلط).
  Duration? _pendingSeek;
  DateTime? _pendingSeekAt;
  /// 🔸 النقطة اللي حاولنا نرجعو لها — باش ما نمسحوش التقدّم كي
  /// الاستئناف يفشل (المدة مجهولة مثلاً) ونبداو من الصفر.
  int _resumeFrom = 0;
  bool _advancing = false;
  int _pos = 0;
  final ValueNotifier<int> _posNotifier = ValueNotifier<int>(0);
  int _dur = 0;
  int _gen = 0;

  late String _title;
  WatchEntry? _watch;
  List<Map<String, dynamic>>? _episodes;
  int _index = -1;

  SkipRange? _skipIntro;
  int? _skipCredits;
  bool _showNextOverlay = false;
  int _nextCountdown = 15;
  Timer? _countdownTimer;
  String? _seekText;
  Timer? _seekTimer;
  String? _resumeMsg;
  Timer? _resumeTimer;
  bool _showStats = false;
  Timer? _sleepTimer;
  int? _sleepRemaining;
  Timer? _sleepTick;
  bool _handedOff = false;

  // Resolved stream headers and player gesture state.
  String? _resolvedUserAgent;
  bool _gestureLeft = false;
  double _volumeGesture = 100.0;
  double _brightnessGesture = 1.0;
  String? _gestureHint;

  // ====== إصلاح الشاشة السوداء ======
  bool _softwareMode = false; // رندر بالبرمجيات
  bool _videoSeen = false; // لقينا track الفيديو
  int _watchTicks = 0;
  int _retries = 0;
  String? _fatalError;

  static Player _newPlayer() => Player(
        configuration: const PlayerConfiguration(bufferSize: 64 * 1024 * 1024),
      );

  bool get _hasPrev => _episodes != null && _index > 0;
  bool get _hasNext =>
      _episodes != null && _index >= 0 && _index < _episodes!.length - 1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _title = widget.title;
    _watch = widget.watch;
    _episodes = widget.episodes;
    _index = _indexOfCurrent();

    if (Device.isTouchMobile) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }

    _player = widget.existingPlayer ?? _newPlayer();
    if (widget.existingVideo != null) {
      _video = widget.existingVideo!;
    } else {
      _createVideoController();
    }
    _subscribe();
    if (defaultTargetPlatform == TargetPlatform.android) unawaited(_initPictureInPicture());
    _saver = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(_save()),
    );
    if (widget.roomCode != null && widget.roomCode!.isNotEmpty) {
      _roomEventSub = RoomSocket.I.messages.listen((event) {
        if (!widget.roomIsHost && event['type'] == 'state') {
          unawaited(_applyRoomState(event));
        }
        if (event['type'] == 'members' &&
            event['kickedMemberId'] != null) {
          final session = RoomService.I.sessionFor(widget.roomCode!);
          session.then((value) {
            if (value?['memberId'] == event['kickedMemberId'] && mounted) {
              _player.pause();
              debugPrint('Removed from watch party');
            }
          });
        }
      });
      _roomSync = Timer.periodic(
        Duration(seconds: widget.roomIsHost ? 1 : 10),
        (_) => unawaited(_syncRoom()),
      );
      unawaited(_syncRoom());
    }

    _loadSkipMarkers();
    if (widget.existingPlayer == null) _open(widget.url);
    _ensureEpisodes();
    _keepAwake(true);
  }

  @override
  void didUpdateWidget(covariant PlayerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.roomIsHost != widget.roomIsHost &&
        widget.roomCode != null && widget.roomCode!.isNotEmpty) {
      _roomSync?.cancel();
      _roomSync = Timer.periodic(
        Duration(seconds: widget.roomIsHost ? 1 : 10),
        (_) => unawaited(_syncRoom()),
      );
      if (widget.roomIsHost) unawaited(_syncRoom());
    }
  }

  /// 🔸 الـ VideoController: hardware acceleration إلا، بلا
  /// `androidAttachSurfaceAfterVideoParameters` (هذا هو سبب الشاشة السوداء
  /// في أغلب الحالات: الـ surface ما يربطش → صورة سوداء والصوت يخدم).
  void _createVideoController() {
    _video = VideoController(
      _player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: !_softwareMode,
      ),
    );
  }

  void _subscribe() {
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    _subs.add(_player.stream.position.listen((p) {
      if (!mounted) return;
      // 🔸 أثناء السكتة، الـ stream كيبعث الموضع **القديم** لحد ما
      //    mpv يطبّق السكتة. كان `_pos` يتبدّل ونحفظو موضع غلط
      //    (خصوصاً كي نرجعو للور). هنا: نتجاهلو القديم، ونقبلو الجديد
      //    كي يوصل قريب من الهدف.
      final target = _pendingSeek;
      if (target != null) {
        if ((p - target).inSeconds.abs() <= 3) {
          _pendingSeek = null; // وصلنا ✅
          _pendingSeekAt = null;
        } else {
          _expirePendingSeek();
          return; // مازال الموضع القديم → ما نكتبوش
        }
      }
      _setPos(p.inSeconds < 0 ? 0 : p.inSeconds);
    }));
    _subs.add(_player.stream.duration.listen((d) {
      if (!mounted) return;
      final seconds = d.inSeconds < 0 ? 0 : d.inSeconds;
      setState(() {
        _dur = seconds;
        if (_dur > 0 && _pos > _dur) _pos = _dur;
        _posNotifier.value = _pos;
      });
    }));
    _subs.add(_player.stream.playing.listen((playing) {
      if (defaultTargetPlatform == TargetPlatform.android) unawaited(_pip.setIsPlaying(playing));
    }));
    _subs.add(_player.stream.completed.listen(_onCompleted));
    _subs.add(_player.stream.error.listen(_onError));
  }

  Future<void> _initPictureInPicture() async {
    try {
      _pipAvailable = await AndroidPIP.isPipAvailable;
      if (!_pipAvailable) return;
      await _pip.setPipActionsLayout(PipActionsLayout.media);
      await _pip.setIsPlaying(_player.state.playing);
      // Auto-enter is supported on Android 12+; older devices use the PiP button.
      if (await AndroidPIP.isAutoPipAvailable) {
        await _pip.setAutoPipMode(aspectRatio: [16, 9], autoEnter: true, seamlessResize: true);
      }
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('MovieFlix PiP init failed: $e');
    }
  }

  Future<void> _enterPictureInPicture() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      _toast('ميزة PiP متاحة على Android فقط حالياً');
      return;
    }
    try {
      if (!_pipAvailable) _pipAvailable = await AndroidPIP.isPipAvailable;
      if (!_pipAvailable) {
        _toast('جهازك لا يدعم Picture-in-Picture (يلزم Android 8 أو أحدث)');
        return;
      }
      await _pip.setPipActionsLayout(PipActionsLayout.media);
      final entered = await _pip.enterPipMode(
        aspectRatio: [16, 9],
        autoEnter: false,
        seamlessResize: true,
      );
      if (!entered && mounted) _toast('تعذر تفعيل نافذة PiP من النظام');
    } catch (e) {
      if (mounted) _toast('تعذر تفعيل PiP: $e');
    }
  }

  void _handlePipAction(PipAction action) {
    switch (action) {
      case PipAction.play:
        unawaited(_player.play());
        break;
      case PipAction.pause:
        unawaited(_player.pause());
        break;
      case PipAction.next:
        if (_hasNext) unawaited(_goTo(_index + 1));
        break;
      case PipAction.previous:
        if (_hasPrev) unawaited(_goTo(_index - 1));
        break;
      default:
        break;
    }
  }

  // ---------------- مراقبة الشاشة السوداء ----------------

  /// إذا الصوت مشغّل بس الفيديو ما طلعش، كنصلّحو بأنفسنا.
  void _startWatchdog(String url, Duration? start) {
    _watchdog?.cancel();
    _watchTicks = 0;
    _watchdog = Timer.periodic(const Duration(milliseconds: 700), (t) async {
      if (!mounted) {
        t.cancel();
        return;
      }
      final st = _player.state;
      // الفيديو طلع ✅
      if (st.width != null && st.height != null) {
        _videoSeen = true;
        if (mounted && _fatalError != null) setState(() => _fatalError = null);
        t.cancel();
        return;
      }
      if (!st.playing) return; // ماشي مشغّل — نستنّاو
      _watchTicks++;
      if (_watchTicks < 10) return; // ~7 ثواني
      t.cancel();
      await _recoverBlackScreen(url, start);
    });
  }

  Future<void> _recoverBlackScreen(String url, Duration? start) async {
    if (_retries >= 3) {
      if (mounted) setState(() => _fatalError = 'no_video');
      return;
    }
    _retries++;
    if (!_softwareMode) {
      // 1) نجربو الرندر بالبرمجيات — أضمن طريقة مع أي كودك (H.265/AV1…)
      _toast('الشاشة سوداء — نجربو العرض بالبرمجيات…');
      await _recreatePlayer(software: true, url: url, start: start);
    } else {
      // 2) نعاودو نفس الرابط
      _toast('نعاودو تشغيل الفيديو…');
      await _open(url, start: start);
    }
  }

  /// نعاودو نبنو الـ Player والـ VideoController (للتحويل بين HW/SW).
  Future<void> _recreatePlayer({
    required bool software,
    required String url,
    Duration? start,
  }) async {
    _watchdog?.cancel();
    final old = _player;
    _softwareMode = software;
    _videoSeen = false;

    // 🚨 كان هنا الخطأ الكبير: كنا نعملو _createVideoController() و
    // _subscribe() على الـ Player القديم، بعدين نحبسوه (dispose) —
    // وبعدين _open() على Player متخلّص! = الفيديو ما يخدمش + الموضع
    // يرجع لصفر. دلوقتي: Player جديد أول حاجة.
    _player = _newPlayer();
    _createVideoController();
    _subscribe();
    if (mounted) setState(() {});

    try {
      await old.stop();
    } catch (_) {}
    try {
      old.dispose();
    } catch (_) {}
    await Future.delayed(const Duration(milliseconds: 300));
    if (!mounted) return;
    await _open(url, start: start);
  }

  /// 🔸 نعلّمو أن كاين سكتة جارية (كي نستناو الموضع الجديد).
  void _markSeek(Duration target) {
    _pendingSeek = target;
    _pendingSeekAt = DateTime.now();
  }

  /// 🔸 إذا السكتة ما خدمتش (mpv طنّشها) → نفكّو القفل بعد 8 ثواني
  /// باش الحفظ يرجع يخدم.
  void _expirePendingSeek() {
    final at = _pendingSeekAt;
    if (at == null) return;
    if (DateTime.now().difference(at) > const Duration(seconds: 8)) {
      _pendingSeek = null;
      _pendingSeekAt = null;
    }
  }

  /// 🔸 تحديث الموضع في الشاشة الأم (مشترك مع الحفظ والاستئناف).
  void _setPos(int seconds) {
    final v = _dur > 0 ? seconds.clamp(0, _dur).toInt() : seconds;
    _pos = v;
    _posNotifier.value = v;
  }

  /// 🔸 سكتة من الشاشة الأم (النقر المزدوج) — نفس منطق الحركات.
  Future<void> _seekTo(Duration target) async {
    if (_userSeeked == false) _userSeeked = true;
    _resumePending = false;
    _markSeek(target);
    try {
      // سكتة ناعمة مثل نتفلكس: بدون pause كامل (يقلّل التقطيع)
      await _player.seek(target);
    } catch (_) {
      try {
        final wasPlaying = _player.state.playing;
        if (wasPlaying) await _player.pause();
        await _player.seek(target);
        if (wasPlaying) await _player.play();
      } catch (_) {}
    }
    _setPos(target.inSeconds);
  }

  // ---------------- تخطي المقدمة / النهاية ----------------

  Future<void> _loadSkipMarkers() async {
    final sid = widget.seriesId;
    if (sid == null || sid.isEmpty) return;
    try {
      final intro = await UD.skipIntro(sid);
      final credits = await UD.skipCreditsStart(sid);
      if (!mounted) return;
      setState(() {
        _skipIntro = intro != null && intro.start >= 0 && intro.end > intro.start
            ? intro
            : null;
        _skipCredits = credits != null && credits >= 0 ? credits : null;
      });
    } catch (_) {}
  }

  bool get _inIntro {
    final r = _skipIntro;
    if (r == null) return false;
    return _pos >= r.start && _pos <= r.end;
  }

  bool get _inCredits {
    final c = _skipCredits;
    if (c == null) return false;
    return _pos >= c && (_dur <= 0 || _pos < _dur - 60);
  }

  void _skipIntroNow() {
    final r = _skipIntro;
    if (r == null) return;
    _player.seek(Duration(seconds: r.end));
    _flashSeek('+${r.end - r.start}s');
  }

  void _skipCreditsNow() {
    if (_dur <= 0) return;
    _player.seek(Duration(seconds: (_dur - 5).clamp(0, _dur)));
  }

  Future<void> _showSkipMarkersDialog() async {
    final sid = widget.seriesId;
    if (sid == null || sid.isEmpty) {
      _toast('هذا المحتوى ليس مسلسلاً');
      return;
    }
    final current = _pos;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(S.t('set_skip_range')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('الموضع الحالي: ${_fmt(current)}'),
            if (_skipIntro != null)
              Text(
                'المدى الحالي: ${_fmt(_skipIntro!.start)} → ${_fmt(_skipIntro!.end)}',
                style: const TextStyle(fontSize: 11, color: Colors.white54),
              ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.play_arrow, size: 16),
                onPressed: () async {
                  await UD.setSkipIntro(sid, current, current + 60);
                  if (!mounted) return;
                  setState(() => _skipIntro = SkipRange(current, current + 60));
                  Navigator.pop(ctx);
                  _toast(S.t('skip_marker_set'));
                },
                label: Text('${S.t('mark_intro_start')} (${_fmt(current)})'),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.stop, size: 16),
                onPressed: _skipIntro == null
                    ? null
                    : () async {
                        final s = _skipIntro!.start;
                        if (current <= s) {
                          _toast('النهاية يجب أن تكون بعد البداية');
                          return;
                        }
                        await UD.setSkipIntro(sid, s, current);
                        if (!mounted) return;
                        setState(() => _skipIntro = SkipRange(s, current));
                        Navigator.pop(ctx);
                        _toast(S.t('skip_marker_set'));
                      },
                label: Text('${S.t('mark_intro_end')} (${_fmt(current)})'),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.skip_next, size: 16),
                onPressed: () async {
                  await UD.setSkipCreditsStart(sid, current);
                  if (!mounted) return;
                  setState(() => _skipCredits = current);
                  Navigator.pop(ctx);
                  _toast('تم تحديد بداية التتر');
                },
                label: Text('بداية التتر (${_fmt(current)})'),
              ),
            ),
            if (_skipIntro != null || _skipCredits != null) ...[
              const SizedBox(height: 10),
              TextButton.icon(
                icon: const Icon(Icons.delete_outline, size: 16),
                onPressed: () async {
                  await UD.clearSkipIntro(sid);
                  if (!mounted) return;
                  setState(() {
                    _skipIntro = null;
                    _skipCredits = null;
                  });
                  Navigator.pop(ctx);
                },
                label: const Text('حذف كل العلامات'),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(S.t('cancel')),
          ),
        ],
      ),
    );
  }

  // ---------------- الحلقة الجاية ----------------

  void _onCompleted(bool c) {
    if (!c || widget.isLive) return;
    if (_dur > 0 && _pos < _dur - 90) return;
    _completed = true;
    if (_hasNext && !_advancing) {
      _showNextEpisodeOverlay();
    }
  }

  void _showNextEpisodeOverlay() {
    if (!mounted || _showNextOverlay) return;
    setState(() {
      _showNextOverlay = true;
      _nextCountdown = 15;
    });
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_nextCountdown <= 1) {
        t.cancel();
        _playNext();
        return;
      }
      setState(() => _nextCountdown--);
    });
  }

  void _cancelNext() {
    _countdownTimer?.cancel();
    if (mounted) setState(() => _showNextOverlay = false);
  }

  Future<void> _playNext() async {
    _countdownTimer?.cancel();
    if (mounted) setState(() => _showNextOverlay = false);
    await _goTo(_index + 1);
  }

  // ---------------- فتح / تبدّل ----------------

  int _indexOfCurrent() {
    final w = _watch;
    final eps = _episodes;
    if (w == null || eps == null) return -1;
    return eps.indexWhere((e) => e['id'] == w.mediaId);
  }

  Future<void> _ensureEpisodes() async {
    final w = _watch;
    if (_episodes != null || w == null || w.type != 'series') return;
    try {
      final info = await XtreamAPI.instance.getSeriesInfo(w.itemId);
      final flat = flattenEpisodes(info?['episodes']);
      final idx = flat.indexWhere((e) => e['id'] == w.mediaId);
      if (!mounted || idx < 0) return;
      setState(() {
        _episodes = flat;
        _index = idx;
      });
    } catch (_) {}
  }

  Future<void> _open(String url, {Duration? start}) async {
    final gen = ++_gen;
    _triedFallback = false;

    // WeCima: حل الرابط الحقيقي + User-Agent قبل التشغيل
    if (url.startsWith('wecima://stream/')) {
      final realid = url.substring('wecima://stream/'.length);
      try {
        final resolved = await XtreamAPI.instance.resolveStream(realid);
        if (resolved == null || resolved.url.isEmpty) {
          if (mounted && gen == _gen) {
            setState(() => _fatalError = 'open_failed');
            _toast(S.t('stream_failed'));
          }
          return;
        }
        url = resolved.url;
        // media_kit يمرّر http-header عبر Media
        // نستخدم open مع headers عبر خاصية httpHeaders إن توفرت
        _resolvedUserAgent = resolved.userAgent;
      } catch (_) {
        if (mounted && gen == _gen) {
          setState(() => _fatalError = 'open_failed');
          _toast(S.t('stream_failed'));
        }
        return;
      }
    }

    if (start == null && !widget.isLive && _watch != null) {
      final saved = await Store.entry(_watch!.key);
      if (saved != null && !saved.done && saved.pos > 10) {
        start = Duration(seconds: saved.pos);
        if (mounted) {
          setState(
              () => _resumeMsg = '${S.t('resume_at')} ${_fmt(saved.pos)}');
          _resumeTimer?.cancel();
          _resumeTimer = Timer(const Duration(seconds: 3), () {
            if (mounted) setState(() => _resumeMsg = null);
          });
        }
      }
    }
    if (!mounted || gen != _gen) return;

    _resumePending = start != null;
    _userSeeked = false; // جولة جديدة → السكتة التلقائية مسموحة
    _pendingSeek = null;
    _pendingSeekAt = null;
    _resumeFrom = start?.inSeconds ?? 0;
    try {
      // 🔸 كان nestnaa na3mlou play:true → الفيديو كيبدا من الصفر وكيبان
      // للملا ثم يرجع لنقطة الاستمرار. دلوقتي: نفتحو موقوف، نرجعو
      // للنقطة، وبعدين نبداو الplay → المستخدم كي shrunk يفيق على الصورة
      // في بلاصتها الصحيحة.
      final media = (_resolvedUserAgent != null && _resolvedUserAgent!.isNotEmpty)
          ? Media(url, start: start, httpHeaders: {'User-Agent': _resolvedUserAgent!})
          : Media(url, start: start);
      await _player.open(media, play: start == null);
      if (start != null) await _resumeSeek(start, gen);
      if (mounted && gen == _gen) {
        setState(() => _fatalError = null);
      }
    } catch (e) {
      if (mounted && gen == _gen) {
        setState(() => _fatalError = 'open_failed');
        _toast('تعذّر تشغيل المحتوى. تحقق من الرابط ثم أعد المحاولة.');
      }
      return;
    } finally {
      if (gen == _gen) _resumePending = false;
    }

    // 🔸 مراقبة: إذا ما طلعش فيديو، كنصلّحو بأنفسنا
    _startWatchdog(url, start);

    if (_watch != null) {
      try {
        await UD.bumpPlayCount(_watch!.type, _watch!.mediaId, _watch!.title);
      } catch (_) {}
    }
  }

  /// 🔸 الاستئناف (رجوع لآخر نقطة مشاهدة).
  ///
  /// ⚠️ الأخطاء اللي كانت:
  /// 1) `Media(start:)` **ما كيتطبّقش على أندرويد** في media_kit (غير على
  ///    الويب) → لازم نسكيو بأنفسنا.
  /// 2) `stream.duration.firstWhere(...)` ممكن **يعلق 25 ثانية** (الستريم
  ///    broadcast: كي تكون القيمة已經 اتاعت قبل ما نشتركو، ما كيبعثش
  ///    حدث جديد → `firstWhere` ما يرجعش أبداً) → ما كاينش سكتة → الفيديو
  ///    يبدا من الصفر.
  /// 3) كان يسكيو **3 مرات** متتالية (كل سكتة = re-buffer) → الفيديو
  ///    «يمشي شويي ويتقطع» ✂️
  ///
  /// دلوقتي: نستنّى المدة (poll)، نسكيو **مرة وحدة**، نتأكدو، وإذا
  /// ماوصلش نعاودو **مرة وحدة** فقط.
  Future<void> _resumeSeek(Duration target, int gen) async {
    try {
      // 1) نستنّى المدة — 3 ثواني برك (الساشة موقوفة، ما نحبّسوش
      //    المستخدم قدّام شاشة سوداء وقت طويل).
      final until = DateTime.now().add(const Duration(seconds: 3));
      while (mounted && gen == _gen && DateTime.now().isBefore(until)) {
        if (_player.state.duration > Duration.zero) break;
        await Future.delayed(const Duration(milliseconds: 150));
      }
      if (!mounted || gen != _gen) return;

      // 2) 🔸 سكتة **حتى بلا duration معروف**
      //    كان الكود القديم يخرج إذا ما ظهرتش المدة → الفيديو يبدا من
      //    الصفر. دلوقتي نحاولو على أي حال: mpv كيعرف يسكيو بالوقت
      //    (time-pos) حتى بلا مدة معروفة، ki السيرفر يتبع range
      //    requests (أغلب سيرفرات Xtream كيفعلو ✅).
      _markSeek(target);
      try {
        await _player.seek(target);
      } catch (_) {}

      // 3) 🔸 نبداو الplay دغيا — ما نحبّسوش المستخدم قدّام شاشة موقوفة
      try {
        await _player.play();
      } catch (_) {}

      // 4) تأكيد (mpv يطنّش أحياناً الـ seek وقت البفر)
      final confirm = DateTime.now().add(const Duration(seconds: 4));
      while (mounted && gen == _gen && DateTime.now().isBefore(confirm)) {
        if ((_player.state.position - target).inSeconds.abs() <= 5) {
          _setPos(target.inSeconds);
          return;
        }
        if (_userSeeked) return; // المستخدم سحب بوحدو → نوقفو
        await Future.delayed(const Duration(milliseconds: 250));
      }

      // 5) ماوصلش → محاولة ثانية وحدة
      if (!mounted || gen != _gen || _userSeeked) return;
      try {
        await _player.seek(target);
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 900));
      if (!mounted || gen != _gen) return;
      _setPos(_player.state.position.inSeconds);

      // 6) ماوصلناش → نوريو المستخدم (ما يحسبش أنو تقدّمو ضاع)
      if ((_player.state.position - target).inSeconds.abs() > 10) {
        _toast('ما قدرناش نرجعوا لنقطة المشاهدة — الفيديو بدا من الأول');
      }
    } catch (_) {
      // ما نحبسش الplay أبداً
    } finally {
      // 🔸 دايماً نبداو الplay (ما يبقاش الفيديو متوقف في الصمت)
      try {
        if (mounted && gen == _gen) await _player.play();
      } catch (_) {}
    }
  }

  Future<void> _goTo(int i) async {
    final eps = _episodes;
    final w = _watch;
    if (eps == null || w == null || i < 0 || i >= eps.length) return;

    await _save();
    final ep = eps[i];
    final sub = 'S${ep['season']} E${ep['num']}';
    final nw = WatchEntry.forEpisode(
        w.item, '${ep['id'] ?? ''}', '${ep['ext'] ?? 'mp4'}', sub);

    setState(() {
      _index = i;
      _watch = nw;
      _title = nw.fullTitle;
      _completed = false;
      _pos = 0;
      _posNotifier.value = 0;
      _dur = 0;
      _showNextOverlay = false;
      _skipIntro = null;
      _skipCredits = null;
      _videoSeen = false;
    });
    await _loadSkipMarkers();
    await _open(XtreamAPI.instance.buildSeriesUrl(nw.mediaId, nw.ext));
  }

  void _onError(String error) {
    if (!mounted) return;
    if (widget.isLive && widget.fallbackUrl != null && !_triedFallback) {
      _triedFallback = true;
      _player.open(Media(widget.fallbackUrl!), play: true);
    } else {
      setState(() => _fatalError = error);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(S.t('player_fail'))));
    }
  }

  Future<void> _save() async {
    final w = _watch;
    if (widget.isLive || w == null || _resumePending) return;
    _expirePendingSeek();
    // Read the player's live state rather than relying only on the last
    // position-stream event; this avoids saving a stale position on exit.
    // 🔸 أثناء السكتة، `state.position` هو الموضع **القديم** (mpv ما
    //    طبّقش السكتة بعد) → نستعملو `_pos` (الهدف اللي اختاره
    //    المستخدم) باش ما نحفظوش بلاصة غلط — خاصة كي نرجعو للور.
    final livePosition = _player.state.position.inSeconds;
    final savedPos = (_pendingSeek != null || _userSeeked)
        ? _pos
        : (livePosition > _pos ? livePosition : _pos);
    final liveDuration = _player.state.duration.inSeconds;
    final dur = _dur > 0 ? _dur : liveDuration;
    final safePos = dur > 0 ? savedPos.clamp(0, dur).toInt() : savedPos;
    final done = _completed || (dur > 120 && safePos >= dur - 60);
    if (!done && safePos < 10) return;
    // 🔸 ما نمسحوش نقطة أقدم من اللي وصلناها (كي يفشل الاستئناف و
    // نبداو من الصفر، ما نحبسش التقدّم القديم).
    if (!done && !_userSeeked && safePos < _resumeFrom) return;
    try {
      await Store.saveWatch(w.copyWith(
        pos: done && dur > 0 ? dur : safePos,
        dur: dur,
        ts: DateTime.now().millisecondsSinceEpoch,
        done: done,
      ));
    } catch (error) {
      debugPrint('WATCH PROGRESS SAVE FAILED: $error');
    }
  }

  /// المضيف يرسل موضعه مرة في الثانية؛ الضيف يستطلع كل ثانيتين
  /// ويصحح الانحراف الكبير فقط لتجنب seek متكرر أثناء buffering.
  Future<void> _applyRoomState(Map<String, dynamic> state) async {
    if (widget.roomIsHost || !mounted) return;
    final rawPos = state['position'];
    final hostTs = state['hostTs'];
    if (rawPos is! num) return;
    final speed = state['speed'] is num
        ? (state['speed'] as num).toDouble().clamp(0.25, 2.0).toDouble()
        : 1.0;
    final isPlaying = state['playing'] == true;
    final elapsed = hostTs is num
        ? (DateTime.now().millisecondsSinceEpoch - hostTs.toInt()) / 1000.0
        : 0.0;
    final targetSeconds = (rawPos.toDouble() +
            (isPlaying ? elapsed.clamp(0.0, 10.0) * speed : 0.0))
        .clamp(0.0, 24 * 60 * 60.0);
    if (!_videoSeen && _player.state.duration <= Duration.zero) return;
    final current = _player.state.position.inMilliseconds / 1000.0;
    if ((current - targetSeconds).abs() > 2.25) {
      final target = Duration(milliseconds: (targetSeconds * 1000).round());
      _markSeek(target);
      await _player.seek(target);
      _setPos(target.inSeconds);
    }
    if (isPlaying && !_player.state.playing) {
      await _player.play();
    } else if (!isPlaying && _player.state.playing) {
      await _player.pause();
    }
    if ((_player.state.rate - speed).abs() > 0.04) {
      await _player.setRate(speed);
    }
  }

  Future<void> _syncRoom() async {
    final code = widget.roomCode;
    if (code == null || code.isEmpty || _roomSyncBusy || !mounted) return;
    _roomSyncBusy = true;
    try {
      if (widget.roomIsHost) {
        await RoomService.I.hostState(
          code: code,
          positionSec: _player.state.position.inMilliseconds / 1000.0,
          playing: _player.state.playing,
          speed: _player.state.rate,
        );
      } else {
        final state = await RoomService.I.poll(code);
        if (state == null || state['kicked'] == true || !mounted) return;
        await _applyRoomState(state);
      }
      _roomSyncFailures = 0;
    } catch (error) {
      _roomSyncFailures++;
      debugPrint('WATCH PARTY SYNC FAILED ($_roomSyncFailures): $error');
    } finally {
      _roomSyncBusy = false;
    }
  }

  // ---------------- مؤقت النوم ----------------

  Future<void> _pickSleepTimer() async {
    final choice = await showModalBottomSheet<int?>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.bedtime_outlined),
              title: Text(S.t('sleep_timer')),
            ),
            for (final m in [0, 15, 30, 45, 60])
              ListTile(
                title: Text(m == 0 ? S.t('sleep_off') : S.t('sleep_$m')),
                onTap: () => Navigator.pop(ctx, m),
              ),
          ],
        ),
      ),
    );
    if (choice == null) return;
    _sleepTimer?.cancel();
    _sleepTick?.cancel();
    if (choice == 0) {
      if (mounted) setState(() => _sleepRemaining = null);
      return;
    }
    if (mounted) setState(() => _sleepRemaining = choice * 60);
    _sleepTimer = Timer(Duration(minutes: choice), () async {
      try {
        await _player.pause();
      } catch (_) {}
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('${S.t('sleep_timer')} — ${S.t('sleep_off')}')),
        );
        Navigator.of(context).maybePop();
      }
    });
    _sleepTick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        final v = (_sleepRemaining ?? 0) - 1;
        _sleepRemaining = v <= 0 ? null : v;
      });
    });
  }

  // ---------------- الجودة ----------------

  Future<void> _pickQuality() async {
    if (widget.isLive) {
      _toast('اختيار الجودة متاح للأفلام والمسلسلات');
      return;
    }
    final w = _watch;
    if (w == null) return;
    List<QualityOption> opts = const [];
    try {
      final streams = await XtreamAPI.instance.getVodStreams(w.mediaId);
      opts = Quality.fromStreams(streams);
    } catch (_) {}
    if (!mounted) return;
    if (opts.length <= 1) {
      _toast('ما كاينش إلا جودة وحدة متوفرة');
      return;
    }
    final chosen = await showModalBottomSheet<QualityOption>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              leading: const Icon(Icons.high_quality),
              title: Text(S.t('quality')),
            ),
            for (final o in opts)
              ListTile(
                title: Text(o.resolution),
                subtitle: Text('${o.ext.toUpperCase()} · ${o.id}'),
                onTap: () => Navigator.pop(ctx, o),
              ),
          ],
        ),
      ),
    );
    if (chosen == null) return;
    final url = widget.itemType == 'series'
        ? XtreamAPI.instance.buildSeriesUrl(chosen.id, chosen.ext)
        : XtreamAPI.instance.buildMovieUrl(chosen.id, chosen.ext);
    await _save();
    _retries = 0;
    await _open(url);
  }

  // ---------------- المسارات (صوت / ترجمة) ----------------

  Future<void> _pickTrack({required bool audio}) async {
    if (audio) {
      final tracks = _player.state.tracks.audio;
      if (tracks.isEmpty) {
        _toast('ما كاينش مسار صوت إضافي');
        return;
      }
      final chosen = await showModalBottomSheet<int>(
        context: context,
        builder: (ctx) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: const Icon(Icons.record_voice_over),
                title: Text(S.t('audio')),
              ),
              for (var i = 0; i < tracks.length; i++)
                ListTile(
                  title: Text(
                    (tracks[i].title ?? '').isNotEmpty
                        ? tracks[i].title!
                        : 'Audio ${i + 1}',
                  ),
                  subtitle: (tracks[i].language ?? '').isNotEmpty
                      ? Text(tracks[i].language!)
                      : null,
                  onTap: () => Navigator.pop(ctx, i),
                ),
            ],
          ),
        ),
      );
      if (chosen == null) return;
      try {
        await _player.setAudioTrack(tracks[chosen]);
      } catch (_) {}
    } else {
      final tracks = _player.state.tracks.subtitle;
      if (tracks.isEmpty) {
        _toast('ما كاينش ترجمة في هذا الملف');
        return;
      }
      final chosen = await showModalBottomSheet<int>(
        context: context,
        builder: (ctx) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: const Icon(Icons.closed_caption),
                title: Text(S.t('subtitles')),
              ),
              ListTile(
                title: Text(S.t('off')),
                onTap: () => Navigator.pop(ctx, -1),
              ),
              for (var i = 0; i < tracks.length; i++)
                ListTile(
                  title: Text(
                    (tracks[i].title ?? '').isNotEmpty
                        ? tracks[i].title!
                        : 'Subtitle ${i + 1}',
                  ),
                  subtitle: (tracks[i].language ?? '').isNotEmpty
                      ? Text(tracks[i].language!)
                      : null,
                  onTap: () => Navigator.pop(ctx, i),
                ),
            ],
          ),
        ),
      );
      if (chosen == null) return;
      try {
        if (chosen == -1) {
          await _player.setSubtitleTrack(SubtitleTrack.no());
        } else {
          await _player.setSubtitleTrack(tracks[chosen]);
        }
      } catch (_) {}
    }
  }

  // ---------------- مشغّل مصغّر ----------------

  Future<void> _minimize() async {
    final w = _watch;
    _handedOff = true;
    await _save();
    MiniPlayerController.instance.attach(
      _player,
      _video,
      title: _title,
      subtitle: w?.subtitle,
      url: widget.url,
      type: widget.itemType ?? w?.type,
      mediaId: w?.mediaId,
      ext: w?.ext,
      watch: w,
    );
    if (mounted) Navigator.of(context).maybePop();
  }

  void _keepAwake(bool on) {
    try {
      if (on) {
        WakelockPlus.enable();
      } else {
        WakelockPlus.disable();
      }
    } catch (_) {}
  }

  // ---------------- أدوات مساعدة ----------------

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  void _flashSeek(String text) {
    _seekTimer?.cancel();
    setState(() => _seekText = text);
    _seekTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _seekText = null);
    });
  }

  String _fmt(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  Map<String, String> _stats() {
    final st = _player.state;
    final w = st.width;
    final h = st.height;
    final ab = st.audioBitrate;
    final buf = st.buffer;
    return {
      S.t('resolution'): (w != null && h != null) ? '${w}x$h' : '—',
      S.t('bitrate'): ab != null ? '${ab.toStringAsFixed(0)} kbps' : '—',
      S.t('buffer'): buf > Duration.zero ? _fmt(buf.inSeconds) : '—',
      'Position': '${_fmt(_pos)} / ${_fmt(_dur)}',
      'Mode': _softwareMode ? 'Software' : 'Hardware',
      'Video track': _videoSeen ? '✔ ظهر' : '✖ ما ظهرش',
    };
  }

  // ---------------- الاختصارات (ديسكتوب / تلفاز) ----------------

  Map<ShortcutActivator, VoidCallback> _shortcuts() {
    void seekBy(int seconds) {
      var p = _player.state.position + Duration(seconds: seconds);
      if (p < Duration.zero) p = Duration.zero;
      _player.seek(p);
    }

    void volumeBy(double d) {
      _player.setVolume((_player.state.volume + d).clamp(0.0, 100.0).toDouble());
    }

    return {
      const SingleActivator(LogicalKeyboardKey.mediaPlay): () =>
          _player.play(),
      const SingleActivator(LogicalKeyboardKey.mediaPause): () =>
          _player.pause(),
      const SingleActivator(LogicalKeyboardKey.mediaPlayPause): () =>
          _player.playOrPause(),
      const SingleActivator(LogicalKeyboardKey.mediaTrackNext): () {
        if (_hasNext) _goTo(_index + 1);
      },
      const SingleActivator(LogicalKeyboardKey.mediaTrackPrevious): () {
        if (_hasPrev) _goTo(_index - 1);
      },
      const SingleActivator(LogicalKeyboardKey.space): () =>
          _player.playOrPause(),
      const SingleActivator(LogicalKeyboardKey.select): () =>
          _player.playOrPause(),
      const SingleActivator(LogicalKeyboardKey.enter): () =>
          _player.playOrPause(),
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () => seekBy(-10),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () => seekBy(10),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () => volumeBy(5),
      const SingleActivator(LogicalKeyboardKey.arrowDown): () => volumeBy(-5),
    };
  }

  // ---------------- Lifecycle ----------------

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(_save());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _gen++;
    _saver?.cancel();
    _roomSync?.cancel();
    _roomEventSub?.cancel();
    _countdownTimer?.cancel();
    _seekTimer?.cancel();
    _resumeTimer?.cancel();
    _sleepTimer?.cancel();
    _sleepTick?.cancel();
    _watchdog?.cancel();
    if (!_handedOff) {
      unawaited(_save());
      _keepAwake(false);
    }
    for (final s in _subs) {
      s.cancel();
    }
    _posNotifier.dispose();
    if (!_handedOff) {
      _player.dispose();
    }
    if (Device.isTouchMobile) {
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  // ---------------- الواجهة ----------------

  @override
  Widget build(BuildContext context) {
    final topActions = <Widget>[
      if (_sleepRemaining != null)
        Padding(
          padding: const EdgeInsets.only(right: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.bedtime_outlined, color: Colors.white70, size: 18),
              const SizedBox(width: 4),
              Text(
                _fmt(_sleepRemaining!),
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ],
          ),
        ),
      if (_hasPrev)
        IconButton(
          icon: const Icon(Icons.skip_previous, color: Colors.white),
          onPressed: () => _goTo(_index - 1),
        ),
      if (_hasNext)
        IconButton(
          icon: const Icon(Icons.skip_next, color: Colors.white),
          onPressed: () => _goTo(_index + 1),
        ),
      if (defaultTargetPlatform == TargetPlatform.android)
        IconButton(
          tooltip: 'Picture-in-Picture',
          icon: Icon(Icons.picture_in_picture_alt, color: _pipAvailable ? Colors.white : Colors.white70),
          onPressed: _enterPictureInPicture,
        ),
      IconButton(
        tooltip: S.t('quality'),
        icon: const Icon(Icons.high_quality, color: Colors.white),
        onPressed: _pickQuality,
      ),
      IconButton(
        tooltip: S.t('audio'),
        icon: const Icon(Icons.record_voice_over, color: Colors.white),
        onPressed: () => _pickTrack(audio: true),
      ),
      IconButton(
        tooltip: S.t('subtitles'),
        icon: const Icon(Icons.closed_caption, color: Colors.white),
        onPressed: () => _pickTrack(audio: false),
      ),
      IconButton(
        tooltip: S.t('stats_for_nerds'),
        icon: Icon(
          Icons.speed,
          color: _showStats ? const Color(0xFFE50914) : Colors.white,
        ),
        onPressed: () => setState(() => _showStats = !_showStats),
      ),
      PopupMenuButton<double>(
        icon: const Icon(Icons.bolt, color: Colors.white),
        initialValue: _player.state.rate,
        onSelected: (value) {
          _player.setRate(value);
          setState(() {});
        },
        itemBuilder: (context) => const [
          PopupMenuItem(value: 0.5, child: Text('0.5x')),
          PopupMenuItem(value: 0.75, child: Text('0.75x')),
          PopupMenuItem(value: 1.0, child: Text('1x')),
          PopupMenuItem(value: 1.25, child: Text('1.25x')),
          PopupMenuItem(value: 1.5, child: Text('1.5x')),
          PopupMenuItem(value: 2.0, child: Text('2x')),
        ],
      ),
      PopupMenuButton<String>(
        icon: const Icon(Icons.more_vert, color: Colors.white),
        onSelected: (v) {
          if (v == 'watched') _markWatched();
          if (v == 'skip') _showSkipMarkersDialog();
          if (v == 'mini') _minimize();
          if (v == 'sleep') _pickSleepTimer();
          if (v == 'sw') _toggleSoftwareMode();
        },
        itemBuilder: (context) => [
          PopupMenuItem(value: 'watched', child: Text(S.t('mark_watched'))),
          PopupMenuItem(value: 'skip', child: Text(S.t('set_skip_range'))),
          PopupMenuItem(value: 'sleep', child: Text(S.t('sleep_timer'))),
          PopupMenuItem(
            value: 'sw',
            child: Text(_softwareMode
                ? 'العرض بالبرمجيات (مفعّل)'
                : 'تفعيل العرض بالبرمجيات'),
          ),
          const PopupMenuItem(
              value: 'mini', child: Text('تصغير (مشغّل مصغّر)')),
        ],
      ),
    ];

    return CallbackShortcuts(
      bindings: _shortcuts(),
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          // 🔸 StackFit.expand: الفيديو ياخد نفس القياسات بالضبط كيف كان
          //    Scaffold body (هنا مكانك توصل). كنحطو الفيديو كـ child عادي
          //    (مش Positioned) باش يت layout بحجم الشاشة كامل.
          body: Stack(
            fit: StackFit.expand,
            children: [
              // 🔸 الفيديو (بلا ضوابط جاهزة — ضوابطنا في player_controls.dart)
              Builder(builder: (context) {
                final videoSurface = Video(
                  controller: _video,
                  controls: NoVideoControls,
                  fit: BoxFit.contain,
                  fill: const Color(0xFF000000),
                  wakelock: false,
                );
                if (defaultTargetPlatform != TargetPlatform.android) return videoSurface;
                return PipWidget(
                  child: videoSurface,
                  pipChild: videoSurface,
                  pipLayout: PipActionsLayout.media,
                  onPipAction: _handlePipAction,
                );
              }),

              // إيماءات نتفلكس: يسار = سطوع الشاشة، يمين = صوت المشغّل
              Positioned.fill(
                child: LayoutBuilder(
                  builder: (context, box) {
                    return GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onVerticalDragStart: (d) {
                        _gestureLeft = d.localPosition.dx < box.maxWidth / 2;
                        _volumeGesture = _player.state.volume;
                      },
                      onVerticalDragUpdate: (d) {
                        final delta = -d.delta.dy / box.maxHeight;
                        if (_gestureLeft) {
                          _brightnessGesture =
                              (_brightnessGesture + delta).clamp(0.05, 1.0);
                          // تقريب سطوع النظام عبر Opacity overlay (بدون باكدج إضافي)
                          setState(() {
                            _gestureHint =
                                'السطوع ${(_brightnessGesture * 100).round()}%';
                          });
                        } else {
                          _volumeGesture =
                              (_volumeGesture + delta * 100).clamp(0.0, 100.0);
                          _player.setVolume(_volumeGesture);
                          setState(() {
                            _gestureHint =
                                'الصوت ${_volumeGesture.round()}%';
                          });
                        }
                      },
                      onVerticalDragEnd: (_) {
                        Future.delayed(const Duration(milliseconds: 600), () {
                          if (mounted) setState(() => _gestureHint = null);
                        });
                      },
                    );
                  },
                ),
              ),

              if (_gestureHint != null)
                Positioned(
                  top: 80,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.black87,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _gestureHint!,
                        style: const TextStyle(color: Colors.white, fontSize: 14),
                      ),
                    ),
                  ),
                ),

              // طبقة تعتيم تقريبية للسطوع (يسار)
              IgnorePointer(
                child: Opacity(
                  opacity: (1.0 - _brightnessGesture).clamp(0.0, 0.7),
                  child: const ColoredBox(color: Colors.black),
                ),
              ),

              // 🔸 طبقة التحكم (دايماً أزرار واضحة)
              PlayerControls(
                player: _player,
                title: _title,
                topActions: topActions,
                desktop: Device.useDesktopControls,
                onBack: () => Navigator.of(context).maybePop(),
                onDoubleTapDown: (details) {
                  final w = MediaQuery.of(context).size.width;
                  final cur = _player.state.position;
                  if (details.globalPosition.dx > w / 2) {
                    _seekTo(cur + const Duration(seconds: 10));
                    _flashSeek('+10s');
                  } else {
                    final p = cur - const Duration(seconds: 10);
                    _seekTo(p < Duration.zero ? Duration.zero : p);
                    _flashSeek('-10s');
                  }
                },
                onSeek: (position) {
                  // 🔸 المستخدم سحب → نوقفو السكتة التلقائية، ونعلّمو
                  //    الشاشة الأم باش ما تحفظش الموضع القديم.
                  _userSeeked = true;
                  _resumePending = false;
                  _markSeek(position);
                  _setPos(position.inSeconds);
                },
                overlay: _overlays(),
              ),

              // إحصائيات التشغيل
              if (_showStats)
                Positioned(
                  left: 16,
                  top: 70,
                  child: StatsOverlay(
                      title: S.t('stats_for_nerds'), rows: _stats()),
                ),

              // رسالة استئناف المشاهدة
              if (_resumeMsg != null)
                Positioned(
                  top: 70,
                  left: 0,
                  right: 0,
                  child: Center(child: ResumeToast(message: _resumeMsg!)),
                ),

              // مؤشر التقديم/التأخير
              if (_seekText != null)
                Positioned.fill(
                  child: Center(child: SeekIndicator(text: _seekText!)),
                ),

              // 🔸 لوحة الخطأ (بدل شاشة سوداء صامتة)
              if (_fatalError != null)
                Positioned.fill(
                  child: _ErrorPanel(
                    message: _fatalError!,
                    softwareMode: _softwareMode,
                    onRetry: () async {
                      setState(() => _fatalError = null);
                      _retries = 0;
                      await _open(widget.url);
                    },
                    onSoftware: () async {
                      setState(() => _fatalError = null);
                      _retries = 0;
                      await _recreatePlayer(
                          software: !_softwareMode,
                          url: widget.url,
                          start: null);
                    },
                    onQuality: _pickQuality,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// اللوحات فوق الفيديو (تخطي المقدمة/النهاية + الحلقة الجاية).
  Widget _overlays() {
    return Stack(
      fit: StackFit.expand,
      children: [
        // 🔸 ملاحظة: الـ Positioned لازم يكون مباشرة تحت الـ Stack
        ValueListenableBuilder<int>(
          valueListenable: _posNotifier,
          builder: (context, position, child) {
            return Positioned(
              right: 20,
              bottom: 120,
              child: _inIntro
                  ? SkipButton(
                      label: S.t('skip_intro'),
                      icon: Icons.fast_forward,
                      onPressed: _skipIntroNow,
                    )
                  : const SizedBox.shrink(),
            );
          },
        ),
        ValueListenableBuilder<int>(
          valueListenable: _posNotifier,
          builder: (context, position, child) {
            return Positioned(
              right: 20,
              bottom: 120,
              child: _inCredits
                  ? SkipButton(
                      label: S.t('skip_credits'),
                      icon: Icons.fast_forward,
                      onPressed: _skipCreditsNow,
                    )
                  : const SizedBox.shrink(),
            );
          },
        ),
        if (_showNextOverlay && _hasNext)
          Positioned(
            right: 20,
            bottom: 120,
            child: NextEpisodeOverlay(
              episodeTitle: _nextTitle(),
              secondsLeft: _nextCountdown,
              onPlayNow: _playNext,
              onCancel: _cancelNext,
            ),
          ),
      ],
    );
  }

  String _nextTitle() {
    final eps = _episodes;
    if (eps == null || _index < 0 || _index + 1 >= eps.length) return '';
    final ep = eps[_index + 1];
    return 'S${ep['season']} E${ep['num']}';
  }

  void _markWatched() {
    final w = _watch;
    if (w == null) return;
    unawaited(Store.saveWatch(w.copyWith(
      pos: _dur > 0 ? _dur : 0,
      dur: _dur,
      ts: DateTime.now().millisecondsSinceEpoch,
      done: true,
    )));
    _toast(S.t('mark_watched'));
  }

  Future<void> _toggleSoftwareMode() async {
    _toast(_softwareMode
        ? 'نرجعو للعرضHardware'
        : 'نفعّلو العرض بالبرمجيات');
    _retries = 0;
    await _recreatePlayer(
        software: !_softwareMode, url: widget.url, start: null);
  }
}

/// 🔸 لوحة الخطأ: بدل شاشة سوداء صامتة، كنوريو المستخدم شنو occurring
/// ونعطوه أزرار باش يحل بنفسو.
class _ErrorPanel extends StatelessWidget {
  final String message;
  final bool softwareMode;
  final VoidCallback onRetry;
  final VoidCallback onSoftware;
  final VoidCallback onQuality;

  const _ErrorPanel({
    required this.message,
    required this.softwareMode,
    required this.onRetry,
    required this.onSoftware,
    required this.onQuality,
  });

  @override
  Widget build(BuildContext context) {
    final isNoVideo = message == 'no_video';
    return Container(
      color: Colors.black.withOpacity(0.82),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 56, color: Colors.redAccent),
              const SizedBox(height: 14),
              Text(
                isNoVideo
                    ? 'الفيديو ما ظهرش (الصوت يخدم)'
                    : 'ما قدرناش نشغّلوا الفيديو',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              Text(
                isNoVideo
                    ? 'غالباً الكوديك ماشي مدعوم بالتسريع. جرّب العرض بالبرمجيات أو غيّر الجودة.'
                    : 'تحقق من الرابط أو الاتصال ثم أعد المحاولة.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFFE50914),
                      foregroundColor: Colors.white,
                    ),
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh),
                    label: const Text('إعادة المحاولة'),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white38),
                    ),
                    onPressed: onSoftware,
                    icon: const Icon(Icons.memory),
                    label: Text(softwareMode
                        ? 'الرجوع للـ Hardware'
                        : 'العرض بالبرمجيات'),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white38),
                    ),
                    onPressed: onQuality,
                    icon: const Icon(Icons.high_quality),
                    label: const Text('تغيير الجودة'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
