# MovieFlix V4 — سجل التغييرات

## Watch Party / Cloudflare
- ربط التطبيق افتراضياً بـ `https://alphaflix-rooms.nabilegoresa59.workers.dev`.
- الإبقاء على KV `ROOMS` لتخزين الغرف والجلسات، مع Durable Object باسم `RoomHub` لكل غرفة لبث الأحداث فورياً.
- تفعيل WebSocket مع مصادقة Bearer token؛ التوكن لا يوضع في URL.
- بث أحداث حالة التشغيل، الدردشة، الأعضاء، الطرد، إغلاق الغرفة.
- إضافة مغادرة الغرفة ونقل المضيف تلقائياً عند مغادرته.
- إبقاء HTTP كمسار موثوق للتعديلات مع polling احتياطي أبطأ وإعادة محاولة WebSocket.

## ما يجب تنفيذه في Cloudflare
1. احتفظ بـ KV Namespace الحالي `ROOMS` ومعرّفه `e191ff376fc2419b892ba56a357e4cce`.
2. انشر من مجلد `worker` باستخدام Wrangler. سيُنشأ Durable Object namespace من migration `v1` عند أول نشر مدعوم.
3. إذا كنت تنشر من Dashboard فقط، أنشئ Durable Object binding باسم `ROOM_HUB` والفئة `RoomHub`، وفعّل migration `v1`؛ لا يكفي ربط KV وحدها.
4. اختبر `/` ثم أنشئ غرفة من جهاز وانضم من جهاز ثانٍ، وتحقق من وصول أحداث chat/state/members.

## حدود الاختبار
تم تحديث المصدر والإعدادات. يلزم تشغيل `flutter pub get`, `dart format lib`, `flutter analyze`, `flutter build apk --release` في بيئة Flutter، ثم نشر Worker على حساب Cloudflare. هذه العمليات لا يمكن اعتبارها ناجحة قبل تنفيذها على بيئتك.
