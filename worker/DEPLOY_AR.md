# نشر خدمة الغرف MovieFlix V4 على Cloudflare

## الإعدادات الموجودة
- Worker: `alphaflix-rooms`
- Worker URL: `https://alphaflix-rooms.nabilegoresa59.workers.dev`
- KV binding: `ROOMS`
- KV namespace ID: `e191ff376fc2419b892ba56a357e4cce`
- Durable Object binding: `ROOM_HUB` → class `RoomHub`

## النشر عبر Wrangler
من مجلد `worker` شغّل: 

```bash
npm install --save-dev wrangler
npx wrangler login
npx wrangler deploy
```

ملف `wrangler.toml` يضم migration `v1` لإنشاء Durable Object class عند أول نشر. لا تنشئ KV جديدة؛ المعرّف الحالي مضبوط.

## بعد النشر
1. افتح `https://alphaflix-rooms.nabilegoresa59.workers.dev/` وتأكد من استجابة `alphaflix-rooms`.
2. أنشئ غرفة من هاتف، ثم انضم إليها من هاتف ثانٍ.
3. اختبر Play/Pause/Seek والدردشة والكتم والطرد ونقل المضيف.
4. راقب Logs في Cloudflare إذا فشل `/ws` أو لم يظهر `ROOM_HUB`.

## تنبيه مهم
وجود KV binding وحده لا يشغّل WebSocket؛ يجب نشر Worker V4 الذي يحتوي على Durable Object migration وbinding. نشر الكود من هذا المجلد هو الخطوة التي تنشئ/تفعّل Durable Object على حساب Cloudflare.
