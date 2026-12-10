import 'package:flutter/services.dart';

// ═══════════════════════ 屏幕常亮（原生，由打包脚本注入） ═══════════════════════

const _keepAwakeChannel = MethodChannel('app/keepawake');

Future<void> keepAwake(bool on) async {
  try {
    await _keepAwakeChannel.invokeMethod(on ? 'enable' : 'disable');
  } catch (_) {}
}
