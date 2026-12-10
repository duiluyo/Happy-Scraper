import 'dart:convert';
import 'dart:typed_data';

import 'package:html/parser.dart' as html_parser;
import 'package:path/path.dart' as p;

import 'fs.dart';
import 'net.dart';

// ═══════════════════════ 字幕 ═══════════════════════

const subExts = {'.srt', '.ass', '.ssa', '.vtt', '.sub'};

/// 视频旁边是否已经有字幕文件
Future<bool> hasSubtitle(Fs fs, String base) async {
  final stem = p.basename(base);
  try {
    final items = await fs.list(p.dirname(base));
    return items.any((e) =>
        !e.isDir &&
        e.name.startsWith('$stem.') &&
        subExts.contains(p.extension(e.name).toLowerCase()));
  } catch (_) {
    return false;
  }
}

/// 把 '-zh-CN' / 'zh-tw' / 'zh' 之类的语言代码显示成中文
String subLangLabel(String lang) {
  final l = lang.toLowerCase();
  if (l.startsWith('zh-cn') || l == 'zh-hans' || l == 'zh') return '简体中文';
  if (l.startsWith('zh-tw') || l == 'zh-hant') return '繁体中文';
  if (l.startsWith('en')) return 'English';
  if (l.startsWith('ja')) return '日本語';
  if (l.isEmpty) return '未知';
  return lang;
}

/// 语言偏好打分：数字越大越优先
int langScore(String lang, String prefer) {
  final l = lang.toLowerCase();
  var base = 10;
  if (l == 'zh-cn' || l == 'zh-hans') {
    base = 100;
  } else if (l == 'zh-tw' || l == 'zh-hant') {
    base = 90;
  } else if (l == 'zh') {
    base = 80;
  } else if (l.startsWith('en')) {
    base = 60;
  } else if (l.startsWith('ja')) {
    base = 40;
  }
  final want = switch (prefer) {
    'zh-CN' => const ['zh-cn', 'zh-hans', 'zh'],
    'zh-TW' => const ['zh-tw', 'zh-hant', 'zh'],
    'en' => const ['en'],
    _ => const <String>[],
  };
  // 只有带地区的代码（zh-cn / zh-tw）才做前缀匹配；
  // 裸 'zh' 必须精确匹配，否则会把 zh-cn 当成「繁体优先」命中。
  final hit = want
      .indexWhere((w) => l == w || (w.contains('-') && l.startsWith('$w-')));
  return base + (hit >= 0 ? (want.length - hit) * 5 : 0);
}

/// 一条可下载的字幕
class SubtitleResult {
  final String source; // 来源站名字（SubtitleCat…）
  final String pageUrl; // 详情页
  final String url; // 字幕文件地址
  final String lang; // zh-CN / zh-TW / en…
  final String name; // 文件名
  final int score;

  const SubtitleResult({
    required this.source,
    required this.pageUrl,
    required this.url,
    required this.lang,
    required this.name,
    required this.score,
  });

  String get langLabel => subLangLabel(lang);
  String get shortName => name.isEmpty ? url.split('/').last : name;
}

/// 字幕站适配器。想接新的字幕站时，实现这个接口再注册到 `subtitleProviders`。
abstract class SubtitleProvider {
  String get name;

  /// 按番号搜索，返回所有候选。站点故障时抛异常（由上层汇总）。
  Future<List<SubtitleResult>> search(Net net, List<String> bases, String num,
      {void Function(String)? log});

  /// 下载一条字幕，校验失败返回 null
  Future<Uint8List?> download(Net net, SubtitleResult r);
}

// ────────────── SubtitleCat ──────────────

class SubtitleCatProvider implements SubtitleProvider {
  @override
  String get name => 'SubtitleCat';

  static final _langRe = RegExp(
      r'[-_.]([a-zA-Z]{2,3}(?:-[A-Za-z]{2,4})?)\.srt$',
      caseSensitive: false);

  @override
  Future<List<SubtitleResult>> search(Net net, List<String> bases, String num,
      {void Function(String)? log}) async {
    final key = num.toUpperCase();

    final found = await withFailover<List<SubtitleResult>>(
      name,
      bases,
      (base) async {
        final sr = await net
            .get('$base/index.php?search=${Uri.encodeQueryComponent(num)}');
        if (sr.statusCode == 404) return <SubtitleResult>[];
        if (sr.statusCode != 200) {
          throw ScrapeException('字幕站搜索 HTTP ${sr.statusCode}');
        }
        final sbody = decodeBody(sr);
        if (looksBlocked(sbody)) {
          throw const ScrapeException('字幕站被拦截（Cloudflare）');
        }
        final sdoc = html_parser.parse(sbody);

        // 搜索结果里找番号匹配的详情页
        final pages = <String>[];
        for (final a in sdoc.querySelectorAll('a')) {
          final href = a.attributes['href'] ?? '';
          if (!href.contains('subs/')) continue;
          final hay = '${a.text} $href'.toUpperCase().replaceAll('_', '-');
          if (!hay.contains(key)) continue;
          final full = Uri.parse('$base/').resolve(href).toString();
          if (!pages.contains(full)) pages.add(full);
          if (pages.length >= 5) break;
        }
        if (pages.isEmpty) {
          log?.call('   · 字幕站没有这个番号');
          return <SubtitleResult>[];
        }

        final out = <SubtitleResult>[];
        final seen = <String>{};
        for (final page in pages) {
          final dr = await net.get(page);
          if (dr.statusCode != 200) continue;
          final doc = html_parser.parse(decodeBody(dr));
          for (final a in doc.querySelectorAll('a')) {
            final href = a.attributes['href'] ?? '';
            if (!href.toLowerCase().endsWith('.srt')) continue;
            final full = Uri.parse(page).resolve(href).toString();
            if (!seen.add(full)) continue;
            final fileName = Uri.parse(full).pathSegments.last;
            final lang = _langRe.firstMatch(fileName)?.group(1) ?? '';
            out.add(SubtitleResult(
              source: name,
              pageUrl: page,
              url: full,
              lang: lang,
              name: fileName,
              score: langScore(lang, 'zh-CN'),
            ));
          }
        }
        if (out.isEmpty) log?.call('   · 字幕站页面里没有 .srt 文件');
        return out;
      },
      log: log,
      // 一个站点要连续请求搜索页 + 最多 5 个详情页，给的时间比刮削源宽一些
      perSiteTimeout: const Duration(seconds: 35),
      maxSites: 3,
    );
    return found ?? <SubtitleResult>[];
  }

  @override
  Future<Uint8List?> download(Net net, SubtitleResult r) async {
    final resp = await net.get(r.url);
    final b = resp.bodyBytes;
    final text = utf8.decode(b, allowMalformed: true);
    if (resp.statusCode != 200 || b.length < 200 || !text.contains('-->')) {
      return null;
    }
    return b;
  }
}

/// 已启用的字幕来源。新增站点时在这里注册即可。
final List<SubtitleProvider> subtitleProviders = [SubtitleCatProvider()];

SubtitleProvider? providerOf(String name) {
  for (final p in subtitleProviders) {
    if (p.name == name) return p;
  }
  return null;
}

/// 搜索所有字幕来源，合并、去重、按语言偏好排序
Future<List<SubtitleResult>> searchSubtitles(
  Net net,
  List<String> bases,
  String num, {
  String prefer = 'zh-CN',
  void Function(String)? log,
}) async {
  final all = <SubtitleResult>[];
  for (final provider in subtitleProviders) {
    try {
      final rs = await provider.search(net, bases, num, log: log);
      all.addAll(rs);
    } catch (e) {
      log?.call('   · ${provider.name} 失败：${errText(e)}');
    }
  }
  final seen = <String>{};
  final list = all.where((r) => seen.add(r.url)).toList();
  list.sort((a, b) {
    final s = langScore(b.lang, prefer).compareTo(langScore(a.lang, prefer));
    if (s != 0) return s;
    return a.name.compareTo(b.name);
  });
  return list;
}

/// 自动挑选并下载最合适的一条（兼容原有的“刮削时顺带下字幕”流程）。
/// 返回 (字幕内容, 语言代码)，没有可用字幕返回 null。
Future<(Uint8List, String)?> fetchSubtitle(
  Net net,
  List<String> bases,
  String num,
  void Function(String) log, {
  String prefer = 'zh-CN',
}) async {
  final list = await searchSubtitles(net, bases, num, prefer: prefer, log: log);
  if (list.isEmpty) {
    log('   · 字幕站没有可用字幕');
    return null;
  }
  final best = list.first;
  final provider = providerOf(best.source);
  if (provider == null) return null;
  final bytes = await provider.download(net, best);
  if (bytes == null) {
    log('   · 字幕下载失败：${best.shortName}');
    return null;
  }
  log('   · 已选中：${best.shortName}（${best.langLabel}）');
  return (bytes, best.lang.isEmpty ? 'zh' : best.lang);
}
