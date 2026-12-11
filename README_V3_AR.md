# MovieFlix V3

هذه نسخة مصدر مطوّرة مبنية على MovieFlix V2 مع الحفاظ على الملفات والوظائف السابقة.

## الجديد
- PiP أصلي على Android عبر `android_pip`: نافذة فيديو نظامية، زر PiP، انتقال تلقائي عند مغادرة التطبيق على Android 12+، وأزرار تشغيل/إيقاف/التالي/السابق.
- TMDB: وصف، صور خلفية، تقييم وعدد التقييمات، تصنيف عمري عند توفره، الأنواع، الممثلون وصورهم وأدوارهم، المخرجون/الكتّاب، التريلر، المشابهات والتوصيات.
- Cloudflare Worker URL يمكن تضمينه داخل APK عن طريق `--dart-define`، حتى لا يضطر المستخدمون لإدخاله فردياً.
- إصدار التطبيق `3.0.0+30`.

## تجهيز Android وPiP
اقرأ `ANDROID_PIP_SETUP_AR.md` ونفّذ:

```bash
flutter create --platforms=android .
python3 tool/setup_android_pip.py
flutter pub get
```

## رابط Worker المدمج
لا يوجد رابط Worker فعلي داخل ملفات V2 التي وصلتني، لذلك لم أخترع رابطاً. بعد تزويدي بالرابط المنشور، يُمرر مرة واحدة عند بناء النسخة:

```bash
flutter build apk --release --dart-define=MOVIEFLIX_ROOM_WORKER_URL=https://YOUR-WORKER.workers.dev
```

## ملاحظات التحقق
- تم فحص بنية المشروع والتعديلات وسلامة ملفات ZIP.
- لم يتم تشغيل `flutter analyze` أو بناء APK لأن Flutter/Dart SDK غير متوفر في بيئة إعداد الملف.
- PiP يتطلب تهيئة Android المذكورة أعلاه، ثم اختباراً على جهاز Android فعلي.
- TMDB قد لا يعثر على تطابق دقيق لبعض عناوين مزود المحتوى؛ عندها تبقى بيانات المصدر الأصلية وتستمر وظيفة التشغيل.
- TMDB token الموجود في V2 بقي دون تغيير حسب طلبك. أي مفتاح داخل تطبيق APK يمكن استخراجه؛ الأفضل مستقبلاً تمريره عبر Worker proxy.
- نظام الغرف الحالي HTTP polling + KV وليس WebSocket/Durable Objects.
