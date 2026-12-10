import 'dart:async';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import 'models.dart';
import 'net.dart';

// ═══════════════════════ 刮削源 ═══════════════════════

List<String> textsOf(dom.Element? e, String selector) {
  if (e == null) return [];
  return e
      .querySelectorAll(selector)
      .map((x) => x.text.trim())
      .where((s) => s.isNotEmpty)
      .toList();
}

/// 来源 1：JavBus（同结构的镜像站也可以填进来）
Future<Partial?> scrapeJavbus(Net net, String baseUrl, String num) async {
  final base = trimSlash(baseUrl);
  final url = '$base/$num';
  final r = await net
      .get(url, extra: {'Cookie': 'existmag=all; age=verified; dv=1'});
  if (r.statusCode == 404) return null;
  if (r.statusCode != 200) throw ScrapeException('HTTP ${r.statusCode}');
  final body = decodeBody(r);
  if (looksBlocked(body)) throw const ScrapeException('被网站拦截（Cloudflare）');
  final doc = html_parser.parse(body);
  final h3 = doc.querySelector('div.container h3');
  if (h3 == null) throw const ScrapeException('页面结构不符（可能被拦截，或需要代理）');

  final out = Partial('JavBus')..url = url;
  var title = h3.text.trim();
  if (title.toUpperCase().startsWith(num)) {
    title = title.substring(num.length).trim();
  }
  out.title = title;

  final big = doc.querySelector('a.bigImage');
  final page = Uri.parse(url);
  for (final c in [
    big?.attributes['href'],
    big?.querySelector('img')?.attributes['src'],
  ]) {
    if (c != null && c.isNotEmpty) {
      final full = page.resolve(c).toString();
      if (!out.covers.contains(full)) out.covers.add(full);
    }
  }

  final box = doc.querySelector('div.info');
  if (box != null) {
    final text = box.text;
    out.date = RegExp(r'\d{4}-\d{2}-\d{2}').firstMatch(text)?.group(0) ?? '';
    final rt = RegExp(r'(\d+)\s*(?:分鐘|分钟|min)').firstMatch(text);
    out.runtime = int.tryParse(rt?.group(1) ?? '') ?? 0;
    String first(String key) =>
        box.querySelector('a[href*="/$key/"]')?.text.trim() ?? '';
    out.studio = first('studio');
    out.director = first('director');
    out.series = first('series');
    out.genres = textsOf(box, 'a[href*="/genre/"]');
  }
  out.actors = doc
      .querySelectorAll('div.star-name a')
      .map((e) => (e.attributes['title'] ?? e.text).trim())
      .where((s) => s.isNotEmpty)
      .toList();
  out.stills = doc
      .querySelectorAll('a.sample-box')
      .map((e) => e.attributes['href'] ?? '')
      .where((s) => s.isNotEmpty)
      .map((s) => page.resolve(s).toString())
      .toList();
  return out;
}

/// 来源 2：JavDB（有时会被 Cloudflare 拦截，失败会在日志里写明）
Future<Partial?> scrapeJavdb(Net net, String baseUrl, String num) async {
  final base = trimSlash(baseUrl);
  const ck = {'Cookie': 'over18=1; locale=zh'};

  final sr = await net.get(
      '$base/search?q=${Uri.encodeQueryComponent(num)}&f=all',
      extra: ck);
  if (sr.statusCode != 200) throw ScrapeException('搜索页 HTTP ${sr.statusCode}');
  final sbody = decodeBody(sr);
  if (looksBlocked(sbody)) throw const ScrapeException('被网站拦截（Cloudflare）');
  final sdoc = html_parser.parse(sbody);

  String? href;
  for (final a in sdoc.querySelectorAll('a.box')) {
    final t = a.querySelector('.video-title strong')?.text.trim() ?? '';
    if (t.toUpperCase() == num) {
      href = a.attributes['href'];
      break;
    }
  }
  if (href == null) return null;

  final durl = Uri.parse('$base/').resolve(href).toString();
  final dr = await net.get(durl, extra: ck);
  if (dr.statusCode != 200) throw ScrapeException('详情页 HTTP ${dr.statusCode}');
  final dbody = decodeBody(dr);
  if (looksBlocked(dbody)) throw const ScrapeException('被网站拦截（Cloudflare）');
  final doc = html_parser.parse(dbody);

  final out = Partial('JavDB')..url = durl;
  out.title =
      doc.querySelector('h2.title strong.current-title')?.text.trim() ?? '';
  if (out.title.isEmpty) throw const ScrapeException('详情页结构不符');

  final coverSrc = doc.querySelector('img.video-cover')?.attributes['src'] ??
      doc.querySelector('.column-video-cover img')?.attributes['src'] ??
      '';
  if (coverSrc.isNotEmpty) {
    out.covers.add(Uri.parse(durl).resolve(coverSrc).toString());
  }

  for (final blk in doc.querySelectorAll('.panel-block')) {
    final label = blk.querySelector('strong')?.text ?? '';
    final value = blk.querySelector('.value');
    if (value == null) continue;
    final vt = value.text.trim();
    final links = textsOf(value, 'a');
    if (label.contains('日期')) {
      out.date = RegExp(r'\d{4}-\d{2}-\d{2}').firstMatch(vt)?.group(0) ?? '';
    } else if (label.contains('時長') || label.contains('时长')) {
      out.runtime = int.tryParse(RegExp(r'\d+').firstMatch(vt)?.group(0) ?? '') ?? 0;
    } else if (label.contains('導演') || label.contains('导演')) {
      out.director = links.isNotEmpty ? links.first : vt;
    } else if (label.contains('片商')) {
      out.studio = links.isNotEmpty ? links.first : vt;
    } else if (label.contains('系列')) {
      out.series = links.isNotEmpty ? links.first : vt;
    } else if (label.contains('類別') || label.contains('类别')) {
      out.genres = links;
    } else if (label.contains('演員') || label.contains('演员')) {
      out.actors = links;
    }
  }
  out.stills = doc
      .querySelectorAll('.preview-images a.tile-item')
      .map((e) => e.attributes['href'] ?? '')
      .where((s) =>
          RegExp(r'\.(jpe?g|png|webp)(\?|$)', caseSensitive: false).hasMatch(s))
      .map((s) => Uri.parse(durl).resolve(s).toString())
      .toList();
  return out;
}

// ═══════════════════════ DMM（官方资料 + 图床）═══════════════════════

/// 番号 → DMM 内容 ID（SSIS-123 → ssis00123）
String? dmmCid(String num) {
  final m = RegExp(r'^([A-Za-z]+)-(\d+)$').firstMatch(num.trim());
  if (m == null) return null;
  return '${m.group(1)!.toLowerCase()}${m.group(2)!.padLeft(5, '0')}';
}

/// 按番号猜 DMM 官方封面地址（即使页面打不开也能拿到图）
List<String> dmmCovers(String num) {
  final cid = dmmCid(num);
  if (cid == null) return [];
  return [
    'https://awsimgsrc.dmm.co.jp/pics_dig/digital/video/$cid/${cid}pl.jpg',
    'https://pics.dmm.co.jp/digital/video/$cid/${cid}pl.jpg',
    'https://pics.dmm.co.jp/mono/movie/adult/$cid/${cid}pl.jpg',
  ];
}

/// DMM 商品页：数字版优先，其次 DVD 单体
List<String> dmmPageUrls(String num) {
  final cid = dmmCid(num);
  if (cid == null) return const [];
  return [
    'https://www.dmm.co.jp/digital/videoa/-/detail/=/cid=$cid/',
    'https://www.dmm.co.jp/mono/dvd/-/detail/=/cid=$cid/',
  ];
}

/// 来源 3：DMM 官方商品页。
///
/// DMM 是最权威的官方资料（标题、演员、厂商、系列、发行日、时长、剧照），
/// 但部分国家/地区会被跳转到年龄确认页或地区限制页；失败时由调用方用
/// `dmmCovers` 的猜图地址兜底，所以这里不抛致命错误。
Future<Partial?> scrapeDmm(Net net, String num) async {
  final cid = dmmCid(num);
  if (cid == null) return null; // FC2 / 日期型番号不在 DMM 商品库

  for (final url in dmmPageUrls(num)) {
    http.Response r;
    try {
      r = await net.get(url, extra: {
        'Cookie': 'age_check_done=1; ckcy=1; dv=1',
      });
    } catch (_) {
      continue;
    }
    if (r.statusCode != 200) continue;
    final body = decodeBody(r);
    if (body.contains('お住まいの国') ||
        body.contains('not available in your country')) {
      throw const ScrapeException('DMM 地区限制（需要日本 IP）');
    }
    // 年龄确认页没有商品信息，直接换下一个 URL（不能把「年齢確認」当标题合并进去）
    if (body.contains('年齢確認') || body.contains('年齢認証')) {
      if (!body.contains('出演者')) continue;
    }
    final doc = html_parser.parse(body);

    var title = doc.querySelector('h1#title')?.text.trim() ?? '';
    if (title.isEmpty) title = doc.querySelector('#title')?.text.trim() ?? '';
    if (title.isEmpty) continue;

    final out = Partial('DMM')..url = url;
    out.title = title.replaceAll(RegExp(r'\s*[|｜].*$'), '').trim();
    if (out.title.contains('年齢')) continue;
    out.covers = List.of(dmmCovers(num));

    // 页面里的原图封面通常比猜的地址更清晰
    final pkg = doc.querySelector('a[name="package-image"] img') ??
        doc.querySelector('#package-image img') ??
        doc.querySelector('img[src*="pl.jpg"]');
    final pkgSrc = pkg?.attributes['src'] ?? '';
    if (pkgSrc.isNotEmpty) {
      final full = Uri.parse(url).resolve(pkgSrc).toString();
      if (!out.covers.contains(full)) out.covers.insert(0, full);
    }

    for (final tr in doc.querySelectorAll('table tr')) {
      final cells =
          tr.children.where((e) => e.localName == 'td').toList(growable: false);
      if (cells.length < 2) continue;
      final label = cells[0].text.trim();
      final value = cells[1];
      final vt = value.text.trim();
      final links = value
          .querySelectorAll('a')
          .map((e) => e.text.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (label.contains('出演')) {
        out.actors = links;
      } else if (label.contains('メーカー') || label.contains('配信元')) {
        out.studio = links.isNotEmpty ? links.first : vt;
      } else if (label.contains('レーベル')) {
        if (out.studio.isEmpty) out.studio = links.isNotEmpty ? links.first : vt;
      } else if (label.contains('シリーズ')) {
        out.series = links.isNotEmpty ? links.first : vt;
      } else if (label.contains('ジャンル')) {
        out.genres = links;
      } else if (label.contains('収録時間')) {
        out.runtime =
            int.tryParse(RegExp(r'\d+').firstMatch(vt)?.group(0) ?? '') ?? 0;
      } else if (label.contains('配信開始日') || label.contains('発売日')) {
        out.date = RegExp(r'\d{4}[/-]\d{1,2}[/-]\d{1,2}')
                .firstMatch(vt)
                ?.group(0)
                ?.replaceAll('/', '-') ??
            '';
      } else if (label.contains('監督')) {
        out.director = links.isNotEmpty ? links.first : vt;
      }
    }

    final stills = <String>[];
    for (final im in doc.querySelectorAll(
        '#sample-image-block img, a[href*="/sample/"] img')) {
      final s = im.attributes['src'] ?? '';
      if (s.isEmpty) continue;
      final full = Uri.parse(url).resolve(s).toString();
      if (!stills.contains(full)) stills.add(full);
    }
    out.stills = stills;
    return out;
  }
  return null;
}

// ═══════════════════════ 来源 4：Jav321 ═══════════════════════

const jav321Host = 'https://www.jav321.com';
const jav321Hosts = ['https://www.jav321.com', 'https://jav321.com'];

/// Jav321 的结构很简单（标题 + `<b>标签</b>值`），适合做第三方补充源；
/// 它的中文标题/简介有时比 JavBus 更全。站点不存在或改版时返回 null。
Future<Partial?> scrapeJav321(Net net, String num,
    {String base = jav321Host}) async {
  http.Response? r;
  try {
    r = await net.post('$base/search', form: {'sn': num});
    if (r.statusCode != 200) {
      r = await net.get(
          '$base/search?sn=${Uri.encodeQueryComponent(num)}');
    }
  } catch (e) {
    throw ScrapeException('Jav321 ${errText(e)}');
  }
  if (r.statusCode == 404) return null;
  if (r.statusCode != 200) throw ScrapeException('HTTP ${r.statusCode}');
  final body = decodeBody(r);
  if (looksBlocked(body)) throw const ScrapeException('被网站拦截（Cloudflare）');

  final doc = html_parser.parse(body);
  var title = doc.querySelector('div.panel-heading')?.text.trim() ?? '';
  if (title.isEmpty) title = doc.querySelector('h3')?.text.trim() ?? '';
  if (title.isEmpty) return null;

  final out = Partial('Jav321');
  out.url = doc.querySelector('link[rel="canonical"]')?.attributes['href'] ?? '';
  if (title.toUpperCase().startsWith(num)) {
    title = title.substring(num.length).trim();
  }
  out.title = title.replaceFirst(RegExp(r'^[\s:：-]+'), '').trim();

  /// `<b>出演者</b>：xxx<br>` —— 取到下一个 <b> / <br> 之前的所有文本
  String valueAfter(dom.Element b) {
    final parent = b.parent;
    if (parent == null) return '';
    final nodes = parent.nodes;
    final idx = nodes.indexOf(b);
    if (idx < 0) return '';
    final sb = StringBuffer();
    for (var i = idx + 1; i < nodes.length; i++) {
      final n = nodes[i];
      if (n is dom.Element && (n.localName == 'b' || n.localName == 'br')) {
        break;
      }
      sb.write(n.text ?? '');
    }
    return sb
        .toString()
        .replaceFirst(RegExp(r'^[\s:：]+'), '')
        .trim();
  }

  for (final b in doc.querySelectorAll('b')) {
    final label = b.text.trim();
    final v = valueAfter(b);
    if (v.isEmpty) continue;
    if (label.contains('出演') || label.contains('演员')) {
      out.actors = v
          .split(RegExp(r'[,，、/\s]+'))
          .where((s) => s.isNotEmpty && s != '暂无')
          .toList();
    } else if (label.contains('メーカー') || label.contains('片商') ||
        label.contains('厂商')) {
      out.studio = v;
    } else if (label.contains('レーベル')) {
      if (out.studio.isEmpty) out.studio = v;
    } else if (label.contains('シリーズ') || label.contains('系列')) {
      out.series = v;
    } else if (label.contains('ジャンル') || label.contains(' genre') ||
        label.contains('类别') || label.contains('類別')) {
      out.genres = v
          .split(RegExp(r'[,，、/]+'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    } else if (label.contains('収録時間') || label.contains('时长')) {
      out.runtime = int.tryParse(RegExp(r'\d+').firstMatch(v)?.group(0) ?? '') ?? 0;
    } else if (label.contains('配信開始日') || label.contains('发行') ||
        label.contains('發行')) {
      out.date = RegExp(r'\d{4}[/-]\d{1,2}[/-]\d{1,2}')
              .firstMatch(v)
              ?.group(0)
              ?.replaceAll('/', '-') ??
          '';
    }
  }

  final cover = doc.querySelector('div.panel-body img.img-responsive') ??
      doc.querySelector('div.panel-body img');
  final coverSrc = cover?.attributes['src'] ?? '';
  if (coverSrc.isNotEmpty) {
    out.covers.add(Uri.parse(base).resolve(coverSrc).toString());
  }

  final stills = <String>[];
  for (final im
      in doc.querySelectorAll('div.col-md-3 img, div.thumbnail img')) {
    final s = im.attributes['src'] ?? '';
    if (s.isEmpty) continue;
    final full = Uri.parse(base).resolve(s).toString();
    if (!stills.contains(full)) stills.add(full);
  }
  out.stills = stills;
  return out.hasMeta ? out : null;
}
