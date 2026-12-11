# تشغيل سريع — اسم فقط + إشعارات داخلية + غرف

## 1) تشغيل التطبيق
```bash
flutter pub get
flutter create . --project-name movieflix --org com.alphaflix   # إن لزم android/
flutter run
```
- أول مرة: onboarding → **اكتب اسمك فقط** (ما كاش تسجيل حساب).
- المرات التالية: يدخل تلقائياً بنفس الاسم المحفوظ.

## 2) إشعارات داخل التطبيق
عند فتح الرئيسية يجلب أحدث الأعمال ويضيف إلى **صندوق الإشعارات** داخل التطبيق (أيقونة الجرس) إن كان في جديد.
ليست FCM خارجية — تظهر وأنت داخل التطبيق.

## 3) Worker مزامنة الغرف
```bash
cd worker
npm install -g wrangler
wrangler login
wrangler kv namespace create ROOMS
# الصق id في wrangler.toml
wrangler deploy
```
انسخ رابط workers.dev → إعدادات التطبيق → غرفة المشاهدة.

المضيف يرسل الحالة؛ الأعضاء يستطلعون ويتزامنون. يوجد أيضاً مسار `/ws` اختياري.

## إعداد MovieFlix V3

1. أنشئ مجلدات Android إن لم تكن موجودة: `flutter create --platforms=android .`
2. فعّل PiP: `python3 tool/setup_android_pip.py`
3. نزّل الحزم: `flutter pub get`
4. عند بناء APK ضع رابط Cloudflare Worker الحقيقي مرة واحدة في أمر البناء:

```bash
flutter build apk --release --dart-define=MOVIEFLIX_ROOM_WORKER_URL=https://YOUR-WORKER.workers.dev
```

بهذا يُضمّن الرابط في النسخة، فلا يحتاج كل مستخدم إلى إدخاله. من سبق له حفظ رابط مختلف داخل إعدادات التطبيق سيظل رابطه المحلي أولوية إلى أن يمسحه أو يستبدله.

تفاصيل PiP: راجع `ANDROID_PIP_SETUP_AR.md`.
