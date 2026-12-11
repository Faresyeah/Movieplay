# MovieFlix V4

هذه نسخة مطوّرة انطلاقاً من ملفات MovieFlix V3 المرفوعة. تم الحفاظ على الشاشات والواجهات الموجودة، مع تطوير Watch Party وربط Cloudflare افتراضياً.

## أبرز التغييرات
- Cloudflare Worker الافتراضي مضبوط على `https://alphaflix-rooms.nabilegoresa59.workers.dev`.
- KV `ROOMS` الحالي مضبوط بمعرّفه المرسل.
- Durable Object `RoomHub` لكل غرفة لبث الأحداث عبر WebSocket.
- مصادقة WebSocket باستخدام Bearer token في الترويسة، وليس query string.
- مزامنة state/chat/members/kick/room-close لحظياً؛ وتبقى REST هي قناة التعديل والتحقق من الصلاحيات.
- Polling احتياطي أخف: شاشة الغرفة كل 12 ثانية، والضيف داخل المشغل كل 10 ثوانٍ؛ المضيف يرسل الحالة كل ثانية.
- إعادة محاولة اتصال WebSocket من شاشة الغرفة، ومغادرة الغرفة تلقائياً عند الخروج.
- إجراءات المضيف: kick, mute, unmute, transfer.
- رفع إصدار التطبيق إلى `4.0.0+40`.

## البناء
```bash
flutter pub get
dart format lib
flutter analyze
flutter build apk --release \
  --dart-define=MOVIEFLIX_ROOM_WORKER_URL=https://alphaflix-rooms.nabilegoresa59.workers.dev
```

## نشر Worker
راجع `worker/DEPLOY_AR.md`.

## نتائج التحقق في هذه البيئة
- نجح `node --check` لملفي Worker وDurable Object.
- نجح اختبار API محلي محاكي لإنشاء غرفة، انضمام عضو، تحديث الحالة، poll، chat، mute/unmute، ومغادرة الغرفة.
- لم يتم تشغيل Flutter analyzer أو بناء APK لعدم توفر Flutter/Dart في بيئة العمل الحالية.
- لم يتم النشر إلى حساب Cloudflare الخاص بك؛ يلزم نشر Worker V4 من حسابك لتفعيل Durable Object فعلياً.
