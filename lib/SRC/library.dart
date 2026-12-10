import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'config.dart';
import 'models.dart';
import 'net.dart';
import 'nfo.dart';
import 'version.dart';
import 'package:flutter/widgets.dart' show FocusNode;

// ═══════════════════════ 影视库：扫描报告 ═══════════════════════

class ScanReport {
  final roots = <String>[];
  int dirs = 0;
  int videos = 0;
  int links = 0;
  int ms = 0;
  String error = '';
  final dirsByDepth = <int, int>{};
  final videosByDepth = <int, int>{};
  final skippedDirs = <String>[];
  final failedDirs = <String>[];
  final failedItems = <String>[];
  final linkSamples = <String>[];
  final otherExts = <String, int>{};

  String toText() {
    final b = StringBuffer();
    b.writeln('扫描报告（影片刮削器 v$appVersion）');
    b.writeln('影片文件夹：');
    for (final r in roots) {
      b.writeln('  $r');
    }
    b.writeln('共扫描 $dirs 个文件夹，找到 $videos 部影片，用时 ${(ms / 1000).toStringAsFixed(1)} 秒');
    if (error.isNotEmpty) b.writeln('⚠️ 扫描中途出错：$error');
    b.writeln('');
    b.writeln('按层级统计（第 0 层 = 添加的文件夹本身）：');
    final depths = {...dirsByDepth.keys, ...videosByDepth.keys}.toList()
      ..sort();
    for (final d in depths) {
      b.writeln(
          '  第 $d 层：文件夹 ${dirsByDepth[d] ?? 0} 个，影片 ${videosByDepth[d] ?? 0} 部');
    }
    void section(String title, List<String> list, {int max = 30}) {
      if (list.isEmpty) return;
      b.writeln('');
      b.writeln('$title（${list.length}）：');
      for (final x in list.take(max)) {
        b.writeln('  $x');
      }
      if (list.length > max) b.writeln('  …还有 ${list.length - max} 项');
    }

    section('被跳过的文件夹', skippedDirs);
    section('读取失败的文件夹', failedDirs);
    section('读取失败的影片', failedItems);
    if (links > 0) {
      section('链接 / 联接（不会进入）共 $links 个，示例', linkSamples, max: 10);
    }
    if (otherExts.isNotEmpty) {
      final e = otherExts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      b.writeln('');
      b.writeln('被忽略的文件类型（不是视频）：');
      b.writeln('  ${e.take(15).map((x) => '${x.key} ×${x.value}').join('   ')}');
    }
    return b.toString();
  }
}

// ═══════════════════════ 影视库（电脑版）═══════════════════════

const kImgExts = {'.jpg', '.jpeg', '.png', '.webp'};

/// 影视库里的一部影片
class LibItem {
  final String path; // 视频完整路径
  String num = '';
  String title = '';
  String origTitle = '';
  String date = '';
  int runtime = 0;
  String studio = '';
  String director = '';
  String series = '';
  List<String> genres = [];
  List<String> actors = [];
  List<String> tags = [];
  bool hasNfo = false;
  int nfoMtime = 0;
  int nfoSize = 0;
  int added = 0; // 视频文件的修改时间（毫秒），用作「添加时间」
  String poster = '';
  String fanart = '';
  bool hasStills = false;
  String legacy = ''; // 旧版本留下的同名图片（如 SSIS-123.jpg）

  LibItem(this.path);

  String get dir => p.dirname(path);
  String get stem => p.basenameWithoutExtension(path);
  String get year => date.length >= 4 ? date.substring(0, 4) : '';

  /// 收藏、已看的记录用番号做键，整理移动文件后也不会丢；没有番号就用路径
  String get key => num.isNotEmpty ? num : path;

  /// 有 NFO 但找不到任何封面图
  bool get incomplete =>
      hasNfo && poster.isEmpty && fanart.isEmpty && legacy.isEmpty;

  /// 有横版图但没有竖版海报（可以用「修复图片」处理）
  bool get needsImageFix =>
      poster.isEmpty && (legacy.isNotEmpty || fanart.isNotEmpty);

  void copyMetaFrom(LibItem o) {
    num = o.num;
    title = o.title;
    origTitle = o.origTitle;
    date = o.date;
    runtime = o.runtime;
    studio = o.studio;
    director = o.director;
    series = o.series;
    genres = List.of(o.genres);
    actors = List.of(o.actors);
    tags = List.of(o.tags);
  }

  Map<String, dynamic> toJson() => {
        'path': path,
        'num': num,
        'title': title,
        'origTitle': origTitle,
        'date': date,
        'runtime': runtime,
        'studio': studio,
        'director': director,
        'series': series,
        'genres': genres,
        'actors': actors,
        'tags': tags,
        'hasNfo': hasNfo,
        'nfoMtime': nfoMtime,
        'nfoSize': nfoSize,
        'added': added,
        'poster': poster,
        'fanart': fanart,
        'hasStills': hasStills,
        'legacy': legacy,
      };

  factory LibItem.fromJson(Map<String, dynamic> j) {
    final it = LibItem(j['path'] as String);
    it.num = (j['num'] ?? '') as String;
    it.title = (j['title'] ?? '') as String;
    it.origTitle = (j['origTitle'] ?? '') as String;
    it.date = (j['date'] ?? '') as String;
    it.runtime = (j['runtime'] ?? 0) as int;
    it.studio = (j['studio'] ?? '') as String;
    it.director = (j['director'] ?? '') as String;
    it.series = (j['series'] ?? '') as String;
    it.genres = ((j['genres'] ?? []) as List).cast<String>().toList();
    it.actors = ((j['actors'] ?? []) as List).cast<String>().toList();
    it.tags = ((j['tags'] ?? []) as List).cast<String>().toList();
    it.hasNfo = (j['hasNfo'] ?? false) as bool;
    it.nfoMtime = (j['nfoMtime'] ?? 0) as int;
    it.nfoSize = (j['nfoSize'] ?? 0) as int;
    it.added = (j['added'] ?? 0) as int;
    it.poster = (j['poster'] ?? '') as String;
    it.fanart = (j['fanart'] ?? '') as String;
    it.hasStills = (j['hasStills'] ?? false) as bool;
    it.legacy = (j['legacy'] ?? '') as String;
    return it;
  }
}

// ---------- 读取 NFO（简单的标签提取，兼容 CDATA 和其他刮削器的 NFO）----------

String _xmlText(String s) {
  var t = s.trim();
  final cd = RegExp(r'^<!\[CDATA\[(.*)\]\]>$', dotAll: true).firstMatch(t);
  if (cd != null) t = cd.group(1)!;
  return t
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&')
      .trim();
}

String _nfoFirst(String xml, String tag) {
  final m =
      RegExp('<$tag(?:\\s[^>]*)?>(.*?)</$tag>', dotAll: true).firstMatch(xml);
  return m == null ? '' : _xmlText(m.group(1)!);
}

List<String> _nfoAll(String xml, String tag) {
  final out = <String>[];
  for (final m
      in RegExp('<$tag(?:\\s[^>]*)?>(.*?)</$tag>', dotAll: true)
          .allMatches(xml)) {
    final v = _xmlText(m.group(1)!);
    if (v.isNotEmpty && !out.contains(v)) out.add(v);
  }
  return out;
}

void applyNfo(LibItem it, String xml) {
  var num = _nfoFirst(xml, 'num');
  if (num.isEmpty) {
    final u = RegExp(r'<uniqueid[^>]*type="num"[^>]*>(.*?)</uniqueid>',
            dotAll: true)
        .firstMatch(xml);
    if (u != null) num = _xmlText(u.group(1)!);
  }
  if (num.isEmpty) num = extractCode(it.stem) ?? '';
  it.num = num;

  var title = _nfoFirst(xml, 'title');
  if (num.isNotEmpty && title.toUpperCase().startsWith(num.toUpperCase())) {
    title = title.substring(num.length).trim();
  }
  it.title = title.isEmpty ? it.stem : title;
  it.origTitle = _nfoFirst(xml, 'originaltitle');

  var date = _nfoFirst(xml, 'premiered');
  if (date.isEmpty) date = _nfoFirst(xml, 'releasedate');
  if (date.isEmpty) date = _nfoFirst(xml, 'year');
  it.date = date;
  it.runtime = int.tryParse(_nfoFirst(xml, 'runtime')) ?? 0;
  it.studio = _nfoFirst(xml, 'studio');
  it.director = _nfoFirst(xml, 'director');

  final setRaw =
      RegExp(r'<set(?:\s[^>]*)?>(.*?)</set>', dotAll: true).firstMatch(xml)
              ?.group(1) ??
          '';
  final setName = _nfoFirst(setRaw, 'name');
  it.series = setName.isNotEmpty
      ? setName
      : (setRaw.contains('<') ? '' : _xmlText(setRaw));

  it.genres = _nfoAll(xml, 'genre');
  it.tags = _nfoAll(xml, 'tag').where((t) => !it.genres.contains(t)).toList();

  final actors = <String>[];
  for (final m in RegExp(r'<actor(?:\s[^>]*)?>(.*?)</actor>', dotAll: true)
      .allMatches(xml)) {
    final n = _nfoFirst(m.group(1)!, 'name');
    if (n.isNotEmpty && !actors.contains(n)) actors.add(n);
  }
  it.actors = actors;
}

/// 影视库的数据：影片文件夹、影片列表、收藏和已看记录
class LibraryStore extends ChangeNotifier {
  final folders = <String>[];
  List<LibItem> items = [];
  final favs = <String>{};
  final seen = <String>{};
  bool scanning = false;
  String scanMsg = '';
  bool loaded = false;
  int pageSize = 50; // 影视库每页显示数量，0 = 全部

  String get _indexFile => p.join(dataDir, 'library.json');
  String get _stateFile => p.join(dataDir, 'library_state.json');

  Future<void> load() async {
    if (loaded) return;
    loaded = true;
    try {
      final f = File(_indexFile);
      if (f.existsSync()) {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        folders
          ..clear()
          ..addAll((j['folders'] as List).cast<String>());
        items = (j['items'] as List)
            .map((e) => LibItem.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
    } catch (_) {}
    try {
      final f = File(_stateFile);
      if (f.existsSync()) {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        final ps = j['pageSize'];
        if (ps is int && ps >= 0) pageSize = ps;
        favs
          ..clear()
          ..addAll((j['fav'] as List).cast<String>());
        seen
          ..clear()
          ..addAll((j['seen'] as List).cast<String>());
      }
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _saveIndex() async {
    try {
      final f = File(_indexFile);
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode({
        'folders': folders,
        'items': items.map((e) => e.toJson()).toList(),
      }));
    } catch (_) {}
  }

  Future<void> _saveState() async {
    try {
      final f = File(_stateFile);
      await f.parent.create(recursive: true);
      await f.writeAsString(
          jsonEncode({
        'fav': favs.toList(),
        'seen': seen.toList(),
        'pageSize': pageSize,
      }));
    } catch (_) {}
  }

  void setPageSize(int n) {
    pageSize = n < 0 ? 0 : n;
    _saveState();
    notifyListeners();
  }

  bool isFav(LibItem it) => favs.contains(it.key);
  bool isSeen(LibItem it) => seen.contains(it.key);

  void toggleFav(LibItem it) {
    if (!favs.remove(it.key)) favs.add(it.key);
    _saveState();
    notifyListeners();
  }

  void setSeen(LibItem it, bool v) {
    if (v) {
      seen.add(it.key);
    } else {
      seen.remove(it.key);
    }
    _saveState();
    notifyListeners();
  }

  /// 添加影片文件夹。已被包含的返回 false；新文件夹包含了旧的，会合并
  Future<bool> addFolder(String dir) async {
    final n = p.normalize(dir);
    if (folders.any((f) => p.equals(f, n) || p.isWithin(f, n))) return false;
    folders.removeWhere((f) => p.isWithin(n, f));
    folders.add(n);
    await _saveIndex();
    notifyListeners();
    return true;
  }

  Future<void> removeFolder(String dir) async {
    folders.removeWhere((f) => p.equals(f, dir));
    items.removeWhere((it) => p.isWithin(dir, it.path));
    await _saveIndex();
    notifyListeners();
  }

  ScanReport? report;

  /// 重新扫描所有影片文件夹。NFO 没有变化的影片直接沿用上次的结果，所以很快
  Future<void> rescan() async {
    if (scanning) return;
    scanning = true;
    scanMsg = '正在扫描…';
    notifyListeners();
    final rep = ScanReport()..roots.addAll(folders);
    final sw = Stopwatch()..start();
    try {
      final old = {for (final it in items) it.path: it};
      final out = <LibItem>[];
      for (final root in List<String>.of(folders)) {
        await _scanRoot(root, old, out, rep);
      }
      items = out;
      rep.videos = out.length;
      await _saveIndex();
    } catch (e) {
      rep.error = errText(e);
    } finally {
      sw.stop();
      rep.ms = sw.elapsedMilliseconds;
      report = rep;
      scanning = false;
      scanMsg = '';
      notifyListeners();
    }
  }

  Future<void> _scanRoot(String root, Map<String, LibItem> old,
      List<LibItem> out, ScanReport rep) async {
    final stack = <(String, int)>[(root, 0)];
    var n = 0;
    while (stack.isNotEmpty) {
      final cur = stack.removeLast();
      final dir = cur.$1;
      final depth = cur.$2;
      final entries = <FileSystemEntity>[];
      try {
        await for (final e in Directory(dir)
            .list(followLinks: false)
            .handleError((Object err) {
          rep.failedDirs.add('$dir：${errText(err)}');
        })) {
          entries.add(e);
        }
      } catch (e) {
        rep.failedDirs.add('$dir：${errText(e)}');
        continue;
      }
      rep.dirs++;
      rep.dirsByDepth[depth] = (rep.dirsByDepth[depth] ?? 0) + 1;

      final names = <String, String>{}; // 小写文件名 → 实际文件名
      final files = <File>[];
      for (final e in entries) {
        final name = p.basename(e.path);
        names[name.toLowerCase()] = name;
        if (e is Directory) {
          String? why;
          if (name.startsWith('@') ||
              name.startsWith('#') ||
              name.startsWith('.') ||
              name.startsWith('\$')) {
            why = '名字以 ${name[0]} 开头';
          } else if (name == 'System Volume Information') {
            why = '系统文件夹';
          }
          if (why != null) {
            rep.skippedDirs.add('${e.path}（$why）');
            continue;
          }
          if (name == 'extrafanart' || name.endsWith('-extrafanart')) {
            continue; // 剧照文件夹，里面没有影片
          }
          stack.add((e.path, depth + 1));
        } else if (e is Link) {
          rep.links++;
          if (rep.linkSamples.length < 10) rep.linkSamples.add(e.path);
        } else if (e is File) {
          final ext = p.extension(name).toLowerCase();
          if (videoExts.contains(ext)) {
            files.add(e);
          } else {
            final k = ext.isEmpty ? '（无后缀）' : ext;
            rep.otherExts[k] = (rep.otherExts[k] ?? 0) + 1;
          }
        }
      }
      rep.videosByDepth[depth] = (rep.videosByDepth[depth] ?? 0) + files.length;

      for (final f in files) {
        try {
          out.add(await _buildItem(f, names, old[f.path]));
        } catch (e) {
          rep.failedItems.add('${f.path}：${errText(e)}');
        }
        n++;
        if (n % 20 == 0) {
          scanMsg = '已扫描 $n 部…';
          notifyListeners();
          await Future<void>.delayed(Duration.zero);
        }
      }
    }
  }

  Future<LibItem> _buildItem(
      File f, Map<String, String> names, LibItem? cached) async {
    final path = f.path;
    final dir = p.dirname(path);
    final stem = p.basenameWithoutExtension(path);
    final it = LibItem(path);
    try {
      it.added = (await f.lastModified()).millisecondsSinceEpoch;
    } catch (_) {}

    final nfoName = names['$stem.nfo'.toLowerCase()];
    var ok = false;
    if (nfoName != null) {
      try {
        final nfo = File(p.join(dir, nfoName));
        final st = await nfo.stat();
        final mt = st.modified.millisecondsSinceEpoch;
        if (cached != null &&
            cached.hasNfo &&
            cached.nfoMtime == mt &&
            cached.nfoSize == st.size) {
          it.copyMetaFrom(cached); // NFO 没变，沿用旧结果
        } else {
          applyNfo(
              it, utf8.decode(await nfo.readAsBytes(), allowMalformed: true));
        }
        it.hasNfo = true;
        it.nfoMtime = mt;
        it.nfoSize = st.size;
        ok = true;
      } catch (_) {}
    }
    if (!ok) {
      it.num = extractCode(stem) ?? '';
      it.title = stem;
    }

    String pick(List<String> cands) {
      for (final c in cands) {
        final real = names[c.toLowerCase()];
        if (real != null) return p.join(dir, real);
      }
      return '';
    }

    const imgExts = ['.jpg', '.jpeg', '.png', '.webp'];
    it.poster = pick([
      for (final x in imgExts) '$stem-poster$x',
      'poster.jpg',
      'poster.png',
      'folder.jpg',
      'cover.jpg',
    ]);
    it.fanart = pick([
      for (final x in imgExts) '$stem-fanart$x',
      'fanart.jpg',
      'backdrop.jpg',
    ]);
    // 旧版本留下的同名图片，没有 -fanart / -poster 后缀
    it.legacy = pick([
      for (final x in imgExts) '$stem$x',
      '$stem-thumb.jpg',
      '$stem-cover.jpg',
    ]);
    Future<bool> folderHasImages(String folder) async {
      try {
        await for (final entity in Directory(folder).list(followLinks: false)) {
          if (entity is File &&
              kImgExts.contains(p.extension(entity.path).toLowerCase())) {
            return true;
          }
        }
      } catch (_) {}
      return false;
    }

    // 空的 extrafanart 文件夹不算有剧照；必须至少存在一张图片。
    it.hasStills = await folderHasImages(p.join(dir, 'extrafanart')) ||
        await folderHasImages(p.join(dir, '$stem-extrafanart'));
    return it;
  }

  /// 修改标题（写回 NFO）。成功返回 null，失败返回原因
  Future<String?> editTitle(LibItem it, String newTitle) async {
    if (!it.hasNfo) return '这部影片还没有 NFO，请先刮削';
    try {
      final nfo = File(p.join(it.dir, '${it.stem}.nfo'));
      final xml = utf8.decode(await nfo.readAsBytes(), allowMalformed: true);
      final raw = _nfoFirst(xml, 'title');
      final hadNum = it.num.isNotEmpty &&
          raw.toUpperCase().startsWith(it.num.toUpperCase());
      final newRaw = hadNum ? '${it.num} $newTitle' : newTitle;
      final re = RegExp(r'<title(?:\s[^>]*)?>.*?</title>', dotAll: true);
      if (!re.hasMatch(xml)) return 'NFO 里没有找到标题标签';
      final out = xml.replaceFirstMapped(re, (_) => '<title>${xmlEscape(newRaw)}</title>');
      await nfo.writeAsString(out);
      final st = await nfo.stat();
      it.title = newTitle;
      it.nfoMtime = st.modified.millisecondsSinceEpoch;
      it.nfoSize = st.size;
      await _saveIndex();
      notifyListeners();
      return null;
    } catch (e) {
      return errText(e);
    }
  }
}

final libStore = LibraryStore();

/// 影视库搜索框的焦点（Ctrl+F 用）
final libSearchFocus = FocusNode();
