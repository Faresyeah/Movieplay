import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'home_screen.dart';
import 'strings.dart';

/// بوابة بسيطة: اسم فقط — بدون سيرفر أو كلمة سر أو تسجيل حساب.
class NameGate extends StatefulWidget {
  const NameGate({super.key});
  @override
  State<NameGate> createState() => _NameGateState();
}

class _NameGateState extends State<NameGate> {
  final _ctrl = TextEditingController();
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _tryAuto();
  }

  Future<void> _tryAuto() async {
    final p = await SharedPreferences.getInstance();
    final name = (p.getString('display_name') ??
            p.getString('username') ??
            '')
        .trim();
    if (name.isEmpty) return;
    _ctrl.text = name;
    await _enter(name, silent: true);
  }

  Future<void> _enter(String name, {bool silent = false}) async {
    name = name.trim();
    if (name.isEmpty) {
      if (mounted) setState(() => _error = S.t('fill_all'));
      return;
    }
    if (!silent && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    // اسم محلي + تهيئة عميل WeCima (بدون إيقاف الدخول إن الشبكة فشلت)
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('display_name', name);
      await p.setString('username', name);
      await p.setString('server', 'https://wecima.bar');
      await p.setString('password', '');
      await XtreamAPI.instance.restore();
      XtreamAPI.instance.username = name;
      // محاولة خفيفة؛ الفشل لا يمنع الدخول — الرئيسية تعيد المحاولة
      try {
        await XtreamAPI.instance.login('https://wecima.bar', name, '');
      } catch (_) {}
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'تعذر حفظ الاسم على الجهاز. حاول مجدداً.';
      });
      return;
    }

    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      PageRouteBuilder(
        pageBuilder: (_, __, ___) => const HomeScreen(),
        transitionsBuilder: (_, a, __, c) =>
            FadeTransition(opacity: a, child: c),
        transitionDuration: const Duration(milliseconds: 400),
      ),
    );
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF080808),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'MovieFlix',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Color(0xFFE50914),
                      fontSize: 34,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 2,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    S.t('tagline'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white54),
                  ),
                  const SizedBox(height: 32),
                  TextField(
                    controller: _ctrl,
                    style: const TextStyle(color: Colors.white, fontSize: 16),
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _enter(_ctrl.text),
                    decoration: InputDecoration(
                      labelText: S.t('your_name'),
                      labelStyle: const TextStyle(color: Colors.white54),
                      filled: true,
                      fillColor: const Color(0xFF141414),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Text(_error!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.redAccent)),
                  ],
                  const SizedBox(height: 16),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFE50914),
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(48),
                    ),
                    onPressed: _loading ? null : () => _enter(_ctrl.text),
                    child: _loading
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : Text(S.t('continue')),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    S.t('local_only_hint'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white38, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
