
/// مفاتيح نصية إضافية — تُدمج مع S.t عبر fallback في widgets إن لزم
class SX {
  static const ar = {
    'tagline': 'أساطير الشاشة، بين يديك',
    'your_name': 'اسمك',
    'continue': 'متابعة',
    'local_only_hint': 'البيانات تُحفظ على هذا الجهاز فقط',
    'surprise_me': 'فاجئني',
    'anime': 'أنمي',
    'browse_all': 'تصفح الكل',
    'retry_play': 'إعادة المحاولة',
    'stream_failed': 'تعذّر التشغيل. تحقق من الشبكة ثم أعد المحاولة.',
    'room_need_worker': 'اضبط رابط Cloudflare Worker من الإعدادات',
    'syncing_host': 'مزامنة مع المضيف…',
    'fill_all': 'أدخل اسمك للمتابعة',
    'conn_fail': 'تعذّر الاتصال بالمصدر. أعد المحاولة.',
  };
  static const en = {
    'tagline': 'Cinema legends, in your hands',
    'your_name': 'Your name',
    'continue': 'Continue',
    'local_only_hint': 'Data is saved on this device only',
    'surprise_me': 'Surprise me',
    'anime': 'Anime',
    'browse_all': 'Browse all',
    'retry_play': 'Retry',
    'stream_failed': 'Playback failed. Check network and retry.',
    'room_need_worker': 'Set Cloudflare Worker URL in Settings',
    'syncing_host': 'Syncing with host…',
    'fill_all': 'Enter your name to continue',
    'conn_fail': 'Could not reach catalog. Retry.',
  };

  static String t(String key, {bool en = false}) {
    final Map<String, String> m = en ? SX.en : SX.ar;
    return m[key] ?? key;
  }
}
