import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'disk_cache.dart';

/// عميل WeCima — يحافظ على أسماء دوال Xtream القديمة لباقي الشاشات.
class XtreamAPI {
  static final XtreamAPI instance = XtreamAPI._();
  XtreamAPI._();

  String server = 'https://wecima.bar';
  String username = 'local';
  String password = '';

  final ValueNotifier<bool> offline = ValueNotifier<bool>(false);
  String? lastError;

  /// صحيح لو نوع الخطأ على الأغلب مؤقت (DNS متقطع، مهلة، حظر مؤقت 429/503)
  /// وممكن يزول وحده خلال ثواني — يستاهل إعادة محاولة صامتة قبل ما نعرض
  /// شاشة الخطأ للمستخدم. مواقع مثل هاي (نطاقات مرايا مكافحة قرصنة) كثيرًا
  /// ما يكون عندها DNS غير مستقر/متنقل.
  static bool isTransientNetworkError(String? e) {
    if (e == null || e.isEmpty) return false;
    final low = e.toLowerCase();
    return low.contains('failed host lookup') ||
        low.contains('no address associated with hostname') ||
        low.contains('socketexception') ||
        low.contains('timeoutexception') ||
        low.contains('timed out') ||
        low.contains('connection reset') ||
        low.contains('connection closed') ||
        low.contains('http 429') ||
        low.contains('http 503');
  }

  /// تلميح عملي قصير حسب نوع الخطأ (بدون ما نخسر النص الخام للتشخيص).
  String? get friendlyError {
    final e = lastError;
    if (e == null || e.isEmpty) return null;
    final low = e.toLowerCase();
    if (low.contains('failed host lookup') ||
        low.contains('no address associated with hostname') ||
        low.contains('socketexception')) {
      return 'تعذّر الوصول لاسم الخادم (DNS). غالبًا الشبكة الحالية (واي فاي/بيانات) أو مزوّد الإنترنت تحظر هذا النطاق.\n'
          'جرّب: تبديل واي فاي ↔ بيانات، تغيير DNS إلى 1.1.1.1 أو 8.8.8.8، أو استخدام VPN.';
    }
    if (low.contains('timeoutexception') || low.contains('timed out')) {
      return 'انتهت مهلة الاتصال بالخادم. تأكد من سرعة/استقرار الإنترنت وحاول مجددًا.';
    }
    if (low.contains('http 403') || low.contains('http 503') || low.contains('http 429')) {
      return 'الخادم رفض الطلب مؤقتًا (حماية ضد الزيارات الكثيفة). انتظر قليلًا وأعد المحاولة.';
    }
    if (low.contains('handshake') || low.contains('certificate')) {
      return 'فشل الاتصال الآمن (TLS) بالخادم. جرّب شبكة أخرى أو VPN.';
    }
    return null;
  }
  final Map<String, List<dynamic>> _cache = {};

  static const String _api = 'https://wecima.bar/api.php';
  static const Map<String, String> _headers = {
    'User-Agent': 'okhttp/4.12.0',
    'Accept': 'application/json, text/plain, */*',
    'Accept-Language': 'ar,en;q=0.9',
    'X-App-Key': 'sv_x9k2m7p4q8n3r6t1w5y0z',
    'X-App-Sig': '0de08ec6cd0526dcc699041ed8e6dfb3',
    'X-App-Chk': 'cebe2159',
    'X-Device-ID': '3b29c9ef4e872d8a',
    'X-Device-Name': 'Samsung SM-S901B',
  };

  String? lastStreamUserAgent;

  static final HttpClient _httpClient = () {
    final c = HttpClient()
      ..idleTimeout = const Duration(seconds: 60)
      ..connectionTimeout = const Duration(seconds: 25)
      ..userAgent = 'okhttp/4.12.0';
    // بعض الشبكات/البروكسي تسبب فشل شهادة بينما بايثون ينجح
    c.badCertificateCallback = (cert, host, port) => true;
    return c;
  }();
  static final IOClient _client = IOClient(_httpClient);

  bool get isLoggedIn => username.isNotEmpty;

  Future<void> restore() async {
    final prefs = await SharedPreferences.getInstance();
    server = prefs.getString('server') ?? 'https://wecima.bar';
    username = prefs.getString('username') ?? 'local';
    password = prefs.getString('password') ?? '';
  }

  Future<String?> login(String s, String u, String p) async {
    server = 'https://wecima.bar';
    username = u.trim().isEmpty ? 'guest' : u.trim();
    password = '';
    _cache.clear();
    try {
      await _get({'action': 'categories'});
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('server', server);
      await prefs.setString('username', username);
      await prefs.setString('password', '');
      offline.value = false;
      return null;
    } catch (_) {
      return 'conn_fail';
    }
  }

  Future<void> logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('server');
    await prefs.remove('username');
    await prefs.remove('password');
    username = '';
    password = '';
    _cache.clear();
    await DiskCache.clear();
  }

  bool _isEmptyPostsPayload(dynamic data) {
    if (data is Map && data['posts'] is List) {
      return (data['posts'] as List).isEmpty;
    }
    if (data is List) return data.isEmpty;
    return false;
  }

  Future<dynamic> _get(Map<String, String> params, {bool cache = true}) async {
    final ck = DiskCache.keyOf('wecima|$params');
    try {
      final uri = Uri.parse(_api).replace(queryParameters: params);
      final res = await _client
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 40));
      if (res.statusCode != 200) {
        throw Exception('HTTP ${res.statusCode}');
      }
      final body = utf8.decode(res.bodyBytes, allowMalformed: true);
      final data = json.decode(body);
      // لا نكاش ردود posts الفارغة — كانت تسبب «لا يوجد محتوى» بعد فشل سابق
      final emptyPosts =
          params['action'] == 'posts' && _isEmptyPostsPayload(data);
      if (cache && params['action'] != 'stream' && !emptyPosts) {
        DiskCache.put(ck, body);
      }
      offline.value = false;
      lastError = null;
      return data;
    } catch (e) {
      // 🔴 [تعديل] محاولة تجاوز مشكلة الـ DNS بحل النطاق يدوياً وإرسال الطلب لعنوان IP
      final errStr = e.toString();
      if (errStr.contains('Failed host lookup') || errStr.contains('SocketException')) {
        debugPrint('⚠️ DNS Lookup Failed. Trying manual DNS resolution...');
        try {
          // استخدام خوادم DNS العامة لحل النطاق يدوياً
          final addresses = await InternetAddress.lookup(
            'wecima.bar',
            type: InternetAddressType.IPv4,
          );
          if (addresses.isNotEmpty) {
            final ip = addresses.first.address;
            debugPrint('✅ Manual DNS resolved wecima.bar to $ip. Retrying...');
            
            final fallbackUri = Uri.parse(_api).replace(
              host: ip,
              queryParameters: params,
            );
            
            // نرسل الطلب للـ IP مع إبقاء الـ Host header الأصلي
            final fallbackRes = await _client.get(
              fallbackUri,
              headers: {..._headers, 'Host': 'wecima.bar'},
            ).timeout(const Duration(seconds: 40));
            
            if (fallbackRes.statusCode == 200) {
              final body = utf8.decode(fallbackRes.bodyBytes, allowMalformed: true);
              final data = json.decode(body);
              
              final emptyPosts = params['action'] == 'posts' && _isEmptyPostsPayload(data);
              if (cache && params['action'] != 'stream' && !emptyPosts) {
                DiskCache.put(ck, body);
              }
              offline.value = false;
              lastError = null;
              debugPrint('✅ Fallback HTTP request successful!');
              return data;
            } else {
              debugPrint('❌ Fallback HTTP returned status: ${fallbackRes.statusCode}');
            }
          }
        } catch (resolveError) {
          debugPrint('❌ Manual DNS resolution failed: $resolveError');
        }
      }

      // المسار الأصلي في حال فشل كل شيء (أو كان الخطأ غير متعلق بالـ DNS)
      lastError = e.toString();
      if (cache) {
        final body = await DiskCache.get(ck);
        if (body != null) {
          try {
            final data = json.decode(body);
            // كاش فاضي لـ posts = نتجاهله ونرمي الخطأ الحقيقي
            if (params['action'] == 'posts' && _isEmptyPostsPayload(data)) {
              rethrow;
            }
            offline.value = true;
            return data;
          } catch (_) {
            rethrow;
          }
        }
      }
      rethrow;
    }
  }

  static Map<String, dynamic> _normalizePost(Map src, {String forcedType = ''}) {
    final meta = src['meta'] is Map
        ? Map<String, dynamic>.from(src['meta'] as Map)
        : <String, dynamic>{};
    final id = '${src['realid'] ?? src['id'] ?? ''}'.trim();
    final title =
        '${src['title'] ?? src['name'] ?? meta['title'] ?? 'بدون عنوان'}'.trim();
    final thumb =
        '${src['thumbnail'] ?? src['thumb'] ?? src['image'] ?? meta['thumbnail'] ?? meta['poster'] ?? ''}'
            .trim();
    final seriesSlug = '${src['series_slug'] ?? meta['series_slug'] ?? ''}'.trim();
    final seasonSlug = '${src['season_slug'] ?? meta['season_slug'] ?? ''}'.trim();
    final year = '${src['year'] ?? meta['year'] ?? src['release-year'] ?? ''}';
    final isSeries = forcedType == 'series' ||
        seriesSlug.isNotEmpty ||
        src['is_series'] == true ||
        title.contains('مسلسل') ||
        title.toLowerCase().contains('series');
    final type = forcedType.isNotEmpty ? forcedType : (isSeries ? 'series' : 'vod');
    String displayName = title;
    if (isSeries && seriesSlug.isNotEmpty) {
      displayName = seriesSlug.replaceAll(RegExp(r'[-_]+'), ' ').trim();
      if (displayName.isEmpty) displayName = title;
    }
    return {
      'stream_id': id,
      'series_id': seriesSlug.isNotEmpty ? seriesSlug : id,
      'name': displayName,
      'title': title,
      'cover': thumb,
      'stream_icon': thumb,
      'category_id': '${src['category_id'] ?? meta['category_id'] ?? ''}',
      'year': year,
      'rating': '${meta['imdbRating'] ?? src['rating'] ?? ''}',
      'plot': '${src['content'] ?? meta['description'] ?? meta['plot'] ?? ''}',
      'realid': id,
      'series_slug': seriesSlug,
      'season_slug': seasonSlug,
      'is_series': isSeries,
      '_type': type,
      'container_extension': 'm3u8',
      'num': id,
    };
  }

  List<Map<String, dynamic>> _postsFrom(dynamic data) {
    final out = <Map<String, dynamic>>[];
    List raw = const [];
    if (data is Map && data['posts'] is List) {
      raw = data['posts'] as List;
    } else if (data is List) {
      raw = data;
    }
    for (final e in raw) {
      if (e is Map) out.add(_normalizePost(Map<String, dynamic>.from(e)));
    }
    return out;
  }

  Future<List<dynamic>> getCategories(String type) async {
    if (type == 'live') return <dynamic>[];
    try {
      final data = await _get({'action': 'categories'});
      List cats = const [];
      if (data is List) {
        cats = data;
      } else if (data is Map) {
        for (final k in ['categories', 'data', 'items']) {
          if (data[k] is List) {
            cats = data[k] as List;
            break;
          }
        }
      }
      final out = <Map<String, dynamic>>[];
      for (final c in cats) {
        if (c is! Map) continue;
        final name = '${c['name'] ?? c['title'] ?? ''}'.trim();
        final slug = '${c['slug'] ?? c['id'] ?? name}'.trim();
        if (name.isEmpty) continue;
        final lower = name.toLowerCase();
        final isAnime = lower.contains('انمي') ||
            lower.contains('أنمي') ||
            lower.contains('anime');
        final isSeries = lower.contains('مسلسل') || lower.contains('series');
        final isMovie =
            lower.contains('افلام') || lower.contains('أفلام') || lower.contains('movie');
        if (type == 'series' && !(isSeries || isAnime)) continue;
        if (type == 'vod' && isSeries && !isMovie && !isAnime) continue;
        out.add({
          'category_id': slug,
          'category_name': name,
          'name': name,
          'slug': slug,
        });
      }
      if (out.isEmpty) {
        for (final c in cats) {
          if (c is! Map) continue;
          final name = '${c['name'] ?? c['title'] ?? ''}'.trim();
          final slug = '${c['slug'] ?? c['id'] ?? name}'.trim();
          if (name.isEmpty) continue;
          out.add({
            'category_id': slug,
            'category_name': name,
            'name': name,
            'slug': slug,
          });
        }
      }
      return out;
    } catch (_) {
      return <dynamic>[];
    }
  }

  Future<List<dynamic>> getStreams(String type, {String? categoryId}) async {
    final key = '$type:${categoryId ?? 'all'}';
    if (_cache.containsKey(key) && (_cache[key] as List).isNotEmpty) {
      return _cache[key]!;
    }
    if (type == 'live') return <dynamic>[];

    Future<List<Map<String, dynamic>>> once(Map<String, String> params) async {
      final data = await _get(params);
      return _postsFrom(data);
    }

    try {
      final params = <String, String>{
        'action': 'posts',
        'page': '1',
        'per_page': '48',
      };
      if (type == 'vod') params['type'] = 'movies';
      if (type == 'series') params['type'] = 'series';
      if (categoryId != null && categoryId.isNotEmpty && categoryId != 'all') {
        params['category'] = categoryId;
      }

      var list = await once(params);

      // احتياط بدون type (نفس فكرة السكربت الناجح)
      if (list.isEmpty) {
        final fallback = <String, String>{
          'action': 'posts',
          'page': '1',
          'per_page': '48',
        };
        if (categoryId != null && categoryId.isNotEmpty && categoryId != 'all') {
          fallback['category'] = categoryId;
        }
        list = await once(fallback);
        if (type == 'vod') {
          list = list
              .where((e) =>
                  e['is_series'] != true &&
                  !'${e['title']}'.contains('مسلسل') &&
                  !'${e['title']}'.contains('الحلقة'))
              .toList();
        } else if (type == 'series') {
          list = list
              .where((e) =>
                  e['is_series'] == true ||
                  '${e['series_slug']}'.isNotEmpty ||
                  '${e['title']}'.contains('مسلسل') ||
                  '${e['title']}'.contains('الحلقة'))
              .toList();
        }
      }

      if (type == 'vod') {
        final filtered = list.where((e) => e['is_series'] != true).toList();
        if (filtered.isNotEmpty) list = filtered;
      } else if (type == 'series') {
        final grouped = _groupSeries(list);
        if (grouped.isNotEmpty) list = grouped;
      }

      if (list.isNotEmpty) {
        _cache[key] = list;
        lastError = null;
        return list;
      }

      lastError = 'empty_catalog';
      throw Exception('catalog_empty');
    } catch (e) {
      lastError = e.toString();
      _cache.remove(key);
      throw Exception('catalog_load_failed: $e');
    }
  }

  List<Map<String, dynamic>> _groupSeries(List<Map<String, dynamic>> items) {
    final map = <String, Map<String, dynamic>>{};
    for (final it in items) {
      final slug = '${it['series_slug'] ?? ''}'.trim();
      final k = slug.isNotEmpty ? slug : '${it['series_id'] ?? it['stream_id']}';
      if (k.isEmpty) continue;
      if (!map.containsKey(k)) {
        map[k] = Map<String, dynamic>.from(it)
          ..['is_series'] = true
          ..['_type'] = 'series';
      }
    }
    return map.values.toList();
  }

  Future<List<Map<String, dynamic>>> search(String query) async {
    final q = query.trim();
    if (q.length < 2) return [];
    try {
      final data = await _get({
        'action': 'posts',
        'search': q,
        'page': '1',
        'per_page': '60',
      }, cache: false);
      final posts = _postsFrom(data);
      final seriesMap = <String, Map<String, dynamic>>{};
      final movies = <Map<String, dynamic>>[];
      for (final p in posts) {
        final isSeries = p['is_series'] == true ||
            '${p['series_slug']}'.isNotEmpty ||
            '${p['title']}'.contains('مسلسل') ||
            '${p['title']}'.contains('الحلقة');
        if (isSeries) {
          final slug = '${p['series_slug']}'.trim();
          final key = slug.isNotEmpty ? slug : _seriesKeyFromTitle('${p['title']}');
          if (!seriesMap.containsKey(key)) {
            seriesMap[key] = Map<String, dynamic>.from(p)
              ..['is_series'] = true
              ..['_type'] = 'series'
              ..['name'] = _cleanSeriesTitle('${p['title']}', key)
              ..['series_id'] = slug.isNotEmpty ? slug : key
              ..['series_slug'] = slug.isNotEmpty ? slug : key;
          }
        } else {
          movies.add(Map<String, dynamic>.from(p)..['_type'] = 'vod');
        }
      }
      return [...seriesMap.values, ...movies].take(80).toList();
    } catch (_) {
      return [];
    }
  }

  static String _seriesKeyFromTitle(String title) {
    var t = title
        .replaceAll(RegExp(r'الحلقة\s*\d+.*'), '')
        .replaceAll(RegExp(r'الموسم\s*\S+'), '')
        .trim();
    return t.toLowerCase().replaceAll(RegExp(r'\s+'), '-');
  }

  static String _cleanSeriesTitle(String title, String key) {
    final cleaned = title
        .replaceAll(RegExp(r'الحلقة\s*\d+.*'), '')
        .replaceAll(RegExp(r'الموسم\s*\S+\s*'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.length >= 3) return cleaned;
    return key.replaceAll('-', ' ');
  }

  Future<Map<String, dynamic>?> getVodInfo(String id) async {
    try {
      final data = await _get({'action': 'posts', 'id': id});
      final posts = _postsFrom(data);
      if (posts.isEmpty) return null;
      final p = posts.first;
      return {
        'info': {
          'name': p['name'],
          'plot': p['plot'],
          'movie_image': p['cover'],
          'rating': p['rating'],
          'releasedate': p['year'],
        },
        'movie_data': {
          'stream_id': p['stream_id'],
          'container_extension': 'm3u8',
          'name': p['name'],
        },
        '_raw': p,
      };
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> getVodStreams(String id) async {
    final info = await getVodInfo(id);
    final movieData = info?['movie_data'];
    final streams = <Map<String, dynamic>>[];
    if (movieData is Map && movieData['streams'] is List) {
      for (final stream in movieData['streams'] as List) {
        if (stream is Map) streams.add(Map<String, dynamic>.from(stream));
      }
    }
    if (streams.isNotEmpty) return streams;

    final data = movieData is Map ? movieData : const <String, dynamic>{};
    return [
      {
        'stream_id': '${data['stream_id'] ?? id}',
        'id': '${data['stream_id'] ?? id}',
        'name': '${data['name'] ?? ''}',
        'container_extension': '${data['container_extension'] ?? 'm3u8'}',
      },
    ];
  }

  Future<Map<String, dynamic>?> getSeriesInfo(String id) async {
    try {
      final seasonsData = await _get({'action': 'seasons', 'series_slug': id});
      List seasonsRaw = const [];
      if (seasonsData is List) {
        seasonsRaw = seasonsData;
      } else if (seasonsData is Map) {
        seasonsRaw = (seasonsData['seasons'] as List?) ??
            (seasonsData['data'] as List?) ??
            const [];
      }

      final episodes = <String, List<Map<String, dynamic>>>{};
      final seasonsMeta = <Map<String, dynamic>>[];

      for (var i = 0; i < seasonsRaw.length; i++) {
        final s = seasonsRaw[i];
        if (s is! Map) continue;
        final slug = '${s['slug'] ?? s['season_slug'] ?? ''}'.trim();
        final sName = '${s['name'] ?? s['title'] ?? 'الموسم ${i + 1}'}';
        seasonsMeta.add({'name': sName, 'slug': slug, 'id': slug});
        if (slug.isEmpty) continue;
        final epData = await _get({
          'action': 'posts',
          'season_slug': slug,
          'page': '1',
          'per_page': '80',
        });
        final posts = _postsFrom(epData);
        final list = <Map<String, dynamic>>[];
        for (var j = 0; j < posts.length; j++) {
          final p = posts[j];
          list.add({
            'id': p['stream_id'],
            'stream_id': p['stream_id'],
            'realid': p['realid'],
            'title': p['title'] ?? p['name'],
            'container_extension': 'm3u8',
            'episode_num': j + 1,
            'info': {'movie_image': p['cover'], 'plot': p['plot']},
          });
        }
        episodes['${i + 1}'] = list;
      }

      if (episodes.isEmpty) {
        final searchData = await _get({
          'action': 'posts',
          'search': id.replaceAll('-', ' '),
          'page': '1',
          'per_page': '40',
        }, cache: false);
        final posts = _postsFrom(searchData);
        if (posts.isNotEmpty) {
          final list = <Map<String, dynamic>>[];
          for (var j = 0; j < posts.length; j++) {
            final p = posts[j];
            list.add({
              'id': p['stream_id'],
              'stream_id': p['stream_id'],
              'realid': p['realid'],
              'title': p['title'] ?? p['name'],
              'container_extension': 'm3u8',
              'episode_num': j + 1,
            });
          }
          episodes['1'] = list;
          seasonsMeta.add({'name': 'الموسم 1', 'slug': id, 'id': id});
        }
      }

      return {
        'info': {
          'name': id.replaceAll('-', ' '),
          'plot': '',
          'cover': '',
        },
        'episodes': episodes,
        'seasons': seasonsMeta,
      };
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, String>>> getShortEPG(String id, {int limit = 10}) async =>
      [];

  Future<List<Map<String, String>>> getEPG(String id, {int limit = 240}) async =>
      [];

  Future<List<Map<String, dynamic>>> getFavorites() async {
    final prefs = await SharedPreferences.getInstance();
    final out = <Map<String, dynamic>>[];
    for (final raw in prefs.getStringList('favorites') ?? const <String>[]) {
      try {
        final value = jsonDecode(raw);
        if (value is Map) out.add(Map<String, dynamic>.from(value));
      } catch (_) {}
    }
    return out;
  }

  Future<bool> isFavorite(String type, String id) async {
    final favorites = await getFavorites();
    return favorites.any(
      (item) => item['_type'] == type && idOf(item, type) == id,
    );
  }

  Future<bool> toggleFavorite(String type, dynamic item) async {
    final prefs = await SharedPreferences.getInstance();
    final favorites = await getFavorites();
    final id = idOf(item, type);
    final index = favorites.indexWhere(
      (favorite) => favorite['_type'] == type && idOf(favorite, type) == id,
    );
    if (index >= 0) {
      favorites.removeAt(index);
    } else if (item is Map) {
      favorites.add({...Map<String, dynamic>.from(item), '_type': type});
    }
    await prefs.setStringList(
      'favorites',
      favorites.map((favorite) => jsonEncode(favorite)).toList(),
    );
    return index < 0;
  }

  Future<({String url, String userAgent})?> resolveStream(String realid) async {
    try {
      final data = await _get({'action': 'stream', 'realid': realid}, cache: false);
      if (data is! Map) return null;
      final url = '${data['url'] ?? ''}'.trim();
      if (url.isEmpty) return null;
      final ua = '${data['user_agent'] ?? _headers['User-Agent']}'.trim();
      lastStreamUserAgent = ua;
      return (url: url, userAgent: ua);
    } catch (_) {
      return null;
    }
  }

  String buildMovieUrl(String id, String ext) => 'wecima://stream/$id';
  String buildSeriesUrl(String id, String ext) => 'wecima://stream/$id';
  String buildLiveUrl(String id) => '';
  String buildLiveUrlTs(String id) => '';

  String buildTimeshiftUrl(String id, {int? duration, int? start}) {
    throw UnsupportedError('Timeshift is not supported by the active provider.');
  }

  static String idOf(dynamic item, String type) {
    if (item is! Map) return '';
    if (type == 'series') {
      return '${item['series_id'] ?? item['series_slug'] ?? item['stream_id'] ?? ''}';
    }
    return '${item['stream_id'] ?? item['realid'] ?? item['id'] ?? ''}';
  }

  static String nameOf(dynamic item) {
    if (item is! Map) return '';
    return '${item['name'] ?? item['title'] ?? ''}';
  }

  static String coverOf(dynamic item) {
    if (item is! Map) return '';
    return '${item['cover'] ?? item['stream_icon'] ?? item['thumbnail'] ?? ''}';
  }

  Future<List<dynamic>> getTop() async {
    try {
      final data = await _get({'action': 'top', 'per_page': '20'});
      final posts = _postsFrom(data);
      if (posts.isNotEmpty) return posts;
    } catch (_) {}
    try {
      final data = await _get(
          {'action': 'posts', 'page': '1', 'per_page': '20', 'type': 'all'});
      return _postsFrom(data);
    } catch (_) {
      return [];
    }
  }

  void clearMemory() {
    _cache.clear();
  }

  /// مسح كاش القوائم لإعادة المحاولة بعد «تعذر التحميل»
  Future<void> clearCatalogCache() async {
    _cache.clear();
    try {
      await DiskCache.clear();
    } catch (_) {}
  }

  /// فهرس خلفي لتسريع البحث (مثل نوفا) — صفحات إضافية بصمت
  Future<void> warmCatalog({int pages = 3}) async {
    for (var p = 1; p <= pages; p++) {
      try {
        await _get({
          'action': 'posts',
          'page': '$p',
          'per_page': '40',
          'type': 'all',
        });
      } catch (_) {}
    }
  }
}

final api = XtreamAPI.instance;
