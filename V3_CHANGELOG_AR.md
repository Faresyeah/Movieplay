# MovieFlix V3 — سجل التغييرات

## تمت إضافته في المصدر
- ترقية الإصدار إلى `3.0.0+30`.
- إضافة PiP حقيقي لأندرويد عبر `android_pip 2.0.2`، مع زر يدوي، Auto-PiP على Android 12+، وأزرار تحكم النظام Play/Pause/Next/Previous.
- إضافة سكريبت لإكمال إعداد Android Manifest وMainActivity لأن أرشيف V2 لم يكن يحتوي مجلد Android أصلاً.
- توسيع بيانات TMDB المطلوبة لتشمل credits والفيديوهات والأعمال المشابهة والتوصيات وتواريخ التصنيف العمري.
- توسيع صفحة التفاصيل: التقييم وعدد الأصوات، النوع، الشعار، الحالة، عدد المواسم والحلقات، أسماء الممثلين وأدوارهم، وطاقم الإخراج/الكتابة.
- إضافة عنوان Cloudflare Worker كقيمة build-time عبر `MOVIEFLIX_ROOM_WORKER_URL`؛ المستخدم الذي لم يسبق له ضبط رابط محلياً سيستخدم الرابط المدمج في النسخة.

## مهم قبل إصدار APK
- ضع رابط Worker الحقيقي عند البناء باستخدام `--dart-define=MOVIEFLIX_ROOM_WORKER_URL=https://YOUR-WORKER.workers.dev`.
- يجب توليد Android scaffold وتشغيل `python3 tool/setup_android_pip.py` كما في `ANDROID_PIP_SETUP_AR.md`.
- لا يوجد Flutter/Dart SDK في بيئة إعداد هذا الأرشيف، لذلك لم يُنفّذ `flutter analyze` أو بناء APK أو اختبار PiP على جهاز فعلي.
- TMDB API token الحالي بقي كما هو في `lib/store.dart` بناءً على طلب الحفاظ عليه. أي مفتاح مضمّن داخل APK يمكن استخراجه؛ الأفضل لاحقاً تمريره عبر Worker proxy.
- بيانات TMDB تعتمد على نجاح مطابقة عنوان المحتوى مع TMDB، وقد لا تتوفر لكل عنوان أو لغة.
- غرف المشاهدة في Worker الحالي ما زالت HTTP polling + KV، وليست WebSocket/Durable Objects بزمن حقيقي مضمون.
