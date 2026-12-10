import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'config.dart';
import 'fs.dart';
import 'models.dart';
import 'net.dart';

// ═══════════════════════ 整理文件夹 ═══════════════════════

const _sidecarExts = {
  '.srt', '.ass', '.ssa', '.vtt', '.sub', '.idx',
  '.nfo', '.jpg', '.jpeg', '.png',
};

/// 去掉文件名里不能用的字符，并限制长度
String safeName(String s, {int max = 80}) {
  var t = s
      .replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  // 按码点截断，避免把 emoji 之类的代理对从中间切断（会得到非法 UTF-16）
  if (t.runes.length > max) {
    t = String.fromCharCodes(t.runes.take(max)).trim();
  }
  t = t.replaceAll(RegExp(r'[. ]+$'), '');
  return t;
}

/// 按模板生成文件夹名（可以是多层）。用 / 分层。
/// 可用变量：{番号} {标题} {原标题} {演员} {年份} {日期} {厂商} {系列} {导演} {原文件名}
/// 演员超过 3 位归入「多人作品」，没有演员信息归入「未知演员」
List<String> folderPartsFor(Movie m, String template, String origStem) {
  final tpl = template.trim().isEmpty ? '{番号}' : template.trim();
  final actor = m.actors.isEmpty
      ? '未知演员'
      : (m.actors.length > 3 ? '多人作品' : m.actors.first);
  final year = m.date.length >= 4 ? m.date.substring(0, 4) : '';
  final vars = <String, String>{
    '番号': m.num,
    'num': m.num,
    '标题': m.displayTitle,
    'title': m.displayTitle,
    '原标题': m.title,
    '演员': actor,
    'actor': actor,
    '年份': year,
    'year': year,
    '日期': m.date,
    'date': m.date,
    '厂商': m.studio,
    'studio': m.studio,
    '系列': m.series,
    'series': m.series,
    '导演': m.director,
    '原文件名': origStem,
  };
  final parts = <String>[];
  for (final seg in tpl.split(RegExp(r'[/\\]'))) {
    final filled = seg.replaceAllMapped(
        RegExp(r'\{([^{}]+)\}'), (mt) => vars[mt.group(1)!.trim()] ?? '');
    final clean = safeName(filled);
    if (clean.isNotEmpty) parts.add(clean);
  }
  return parts.isEmpty ? [safeName(m.num)] : parts;
}

/// 目录 dir 的末尾几层是否正好等于 parts（说明已经在对应的文件夹里了）
///
/// 注意：这里必须用 p.equals 而不是 `!=`。Windows 文件系统不区分大小写，
/// 目录已经是 `ssis-123`、模板生成 `SSIS-123` 时，字符串比较会判为"不相等"，
/// 结果每跑一次就在里面再套一层 `SSIS-123/`。
bool tailMatches(String dir, List<String> parts) {
  final segs = p.split(dir);
  if (segs.length < parts.length) return false;
  final tail = segs.sublist(segs.length - parts.length);
  for (var i = 0; i < parts.length; i++) {
    if (!p.equals(tail[i], parts[i])) return false;
  }
  return true;
}

/// 把视频和它的同名附属文件（字幕、旧 NFO、海报等）移进 destDir，
/// 返回视频的新路径。moves / newDirs 用来记录操作，供「撤销」使用
Future<String> organizeInto(Fs fs, String video, String destDir,
    {List? moves, List? newDirs}) async {
  final srcDir = p.dirname(video);
  if (p.equals(srcDir, destDir)) return video;
  if (!await fs.exists(destDir)) {
    final missing = <String>[];
    var cur = destDir;
    while (!await fs.exists(cur)) {
      missing.add(cur);
      final up = p.dirname(cur);
      if (up == cur) break;
      cur = up;
    }
    await fs.mkdirs(destDir);
    for (final d in missing.reversed) {
      newDirs?.add(d);
    }
  }

  final stem = p.basenameWithoutExtension(video);
  final entries = await fs.list(srcDir);

  final newVideo = p.join(destDir, p.basename(video));
  if (await fs.exists(newVideo)) {
    throw ScrapeException('目标已存在同名文件：${p.basename(newVideo)}');
  }
  await fs.move(video, newVideo);
  moves?.add([video, newVideo]);

  for (final e in entries) {
    if (e.isDir || p.equals(e.path, video)) continue;
    final name = e.name;
    final isSide = name.startsWith('$stem.') ||
        name == '$stem-poster.jpg' ||
        name == '$stem-fanart.jpg';
    if (!isSide) continue;
    if (!_sidecarExts.contains(p.extension(name).toLowerCase())) continue;
    final target = p.join(destDir, name);
    if (await fs.exists(target)) continue;
    try {
      await fs.move(e.path, target);
      moves?.add([e.path, target]);
    } catch (_) {}
  }
  return newVideo;
}

// ═══════════════════════ 整理记录（用于撤销）═══════════════════════

final String _journalPath = p.join(dataDir, 'journal.json');

Future<List<Map<String, dynamic>>> loadJournal() async {
  try {
    final f = File(_journalPath);
    if (!f.existsSync()) return [];
    final j = jsonDecode(await f.readAsString()) as List;
    return j.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  } catch (_) {
    return [];
  }
}

Future<void> saveJournal(List<Map<String, dynamic>> batches) async {
  try {
    final f = File(_journalPath);
    await f.parent.create(recursive: true);
    final keep =
        batches.length > 10 ? batches.sublist(batches.length - 10) : batches;
    await f.writeAsString(jsonEncode(keep));
  } catch (_) {}
}
