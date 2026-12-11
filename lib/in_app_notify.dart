import 'api.dart';
import 'store.dart';
import 'strings.dart';

/// إشعارات داخل التطبيق عند الفتح (صندوق الوارد) — بدون FCM.
class InAppNotify {
  static bool _ran = false;

  /// يُستدعى مرة كل جلسة من الرئيسية.
  static Future<void> onAppOpen() async {
    if (_ran) return;
    _ran = true;
    try {
      final seen = await Store.seenIds();
      final fresh = <String>{};
      final items = <Map<String, dynamic>>[];

      for (final type in ['vod', 'series']) {
        try {
          final list = await XtreamAPI.instance.getStreams(type);
          for (final raw in list.take(12)) {
            if (raw is! Map) continue;
            final m = Map<String, dynamic>.from(raw);
            final id = XtreamAPI.idOf(m, type);
            if (id.isEmpty) continue;
            final key = '${type}_$id';
            fresh.add(key);
            if (!seen.contains(key)) {
              items.add({...m, '_type': type, '_key': key});
            }
          }
        } catch (_) {}
      }

      // أضف حتى 5 إشعارات للأعمال الجديدة
      var n = 0;
      for (final it in items) {
        if (n >= 5) break;
        final title = XtreamAPI.nameOf(it);
        if (title.isEmpty) continue;
        await Store.addInbox(
          S.t('new_added'),
          '$title — ${S.t('now_available')}',
        );
        n++;
      }

      // حدّث seen (القديمة + الجديدة)
      final all = seen.union(fresh);
      await Store.setSeenIds(all);
    } catch (_) {}
  }
}
