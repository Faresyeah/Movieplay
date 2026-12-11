# تفعيل PiP الحقيقي في Android

المصدر V2 لم يكن يحتوي مجلد `android/`، لذلك أضفنا إعداداً آلياً يربط إضافة `android_pip` مع Android Activity والـ Manifest.

من جذر المشروع نفّذ مرة واحدة:

```bash
flutter create --platforms=android .
python3 tool/setup_android_pip.py
flutter pub get
```

السكريبت يضيف `android:supportsPictureInPicture="true"` إلى Activity ويحوّل `MainActivity` إلى `PipCallbackHelperActivityWrapper` حتى تصل callbacks الخاصة بوضع PiP. راجع التغييرات في:

- `android/app/src/main/AndroidManifest.xml`
- `android/app/src/main/kotlin/.../MainActivity.kt` (أو ملف Java المقابل)

بعدها ابنِ APK. PiP يحتاج Android 8.0/API 26 أو أحدث، والتشغيل التلقائي عند الرجوع للشاشة الرئيسية يحتاج Android 12/API 31 أو أحدث. زر PiP اليدوي يبقى متاحاً على الأجهزة المدعومة.

في المشغّل، نافذة PiP تستخدم نفس `media_kit Video` الجاري تشغيله، وأزرار النظام Play/Pause/Next/Previous مرتبطة بالمشغّل. لا يتم إنشاء stream ثانٍ.
