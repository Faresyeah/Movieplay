# MovieFlix Premium — تعديلات هذي الحزمة

## تم إضافته/تحسينه في الكود

1. **دخول نظيف (نتفلكس)** — اسم فقط، بدون سيرفر/كلمة سر في الواجهة، انتقال fade.
2. **نصوص جديدة** (عربي/إنجليزي/فرنسي): شعار، فاجئني، أخطاء التشغيل، الغرف…
3. **زر فاجئني** في شريط الرئيسية.
4. **فهرس خلفي** `warmCatalog()` بعد تحميل الرئيسية (تسريع بحث لاحق).
5. **مشغّل** — رسائل فشل موحّدة عبر `stream_failed`.
6. **WebSocket اختياري للغرف** — `lib/room_ws.dart` + مسار `/ws` في Worker (مع بقاء HTTP poll كاحتياط).
7. **pubspec** — `web_socket_channel`.
8. تبويب Live كان أصلاً مستبعداً من الشريط السفلي (أفلام/مسلسلات/قائمتي).

## ما يزال يحتاج منك خارج الكود (لا يصل 10/10 بدونه)

| بند | ليش |
|-----|-----|
| نشر Cloudflare Worker + KV | الغرف عن بُعد |
| حساب سحابي (Supabase…) | مزامنة أجهزة |
| FCM | إشعارات والتطبيق مغلق |
| توقيع Play | نشر المتجر |
| اختبار أجهزة حقيقية | ثبات البث حسب الشبكة |

## بناء

```bash
flutter pub get
flutter create . --project-name movieflix --org com.alphaflix
# أو اعتمد GitHub Actions في .github/workflows/android.yml
flutter build apk --split-per-abi
```
