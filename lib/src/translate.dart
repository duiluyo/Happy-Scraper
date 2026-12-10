import 'dart:convert';

import 'net.dart';

// ═══════════════════════ 翻译 ═══════════════════════

Future<String?> googleTr(Net net, String text, String to, String from) async {
  final url = 'https://translate.googleapis.com/translate_a/single'
      '?client=gtx&sl=$from&tl=$to&dt=t&q=${Uri.encodeQueryComponent(text)}';
  final r = await net.get(url);
  if (r.statusCode != 200) throw ScrapeException('HTTP ${r.statusCode}');
  final j = jsonDecode(utf8.decode(r.bodyBytes)) as List;
  final segs = j[0] as List;
  return segs.map((e) => ((e as List)[0] ?? '').toString()).join();
}

Future<String?> _myMemoryTr(Net net, String text, String to) async {
  final lp = Uri.encodeQueryComponent('ja|$to');
  final r = await net.get('https://api.mymemory.translated.net/get'
      '?q=${Uri.encodeQueryComponent(text)}&langpair=$lp');
  if (r.statusCode != 200) throw ScrapeException('HTTP ${r.statusCode}');
  final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
  final t = (j['responseData'] as Map?)?['translatedText'];
  return t?.toString();
}

/// 先用谷歌翻译，失败再用 MyMemory（只对日语原文有效）
Future<String?> translateText(Net net, String text, String to,
    {String from = 'auto',
    bool fallback = true,
    void Function(String)? log}) async {
  try {
    final t = await googleTr(net, text, to, from);
    if (t != null && t.trim().isNotEmpty) return t.trim();
  } catch (e) {
    log?.call('   · 谷歌翻译失败：${errText(e)}');
  }
  if (fallback && (from == 'ja' || from == 'auto')) {
    try {
      final t = await _myMemoryTr(net, text, to);
      if (t != null &&
          t.trim().isNotEmpty &&
          !t.contains('MYMEMORY WARNING')) {
        return t.trim();
      }
    } catch (e) {
      log?.call('   · 备用翻译失败：${errText(e)}');
    }
  }
  return null;
}

/// 批量翻译一组短词（类别），返回数量一致才算成功
Future<List<String>?> translateList(Net net, List<String> items, String to,
    {void Function(String)? log}) async {
  final t = await translateText(net, items.join('\n'), to,
      fallback: false, log: log);
  if (t == null) return null;
  final parts =
      t.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  if (parts.length != items.length) return null;
  final out = <String>[];
  for (final x in parts) {
    if (!out.contains(x)) out.add(x);
  }
  return out;
}
