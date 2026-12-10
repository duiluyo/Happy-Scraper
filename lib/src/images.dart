import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'fs.dart';
import 'net.dart';

// ═══════════════════════ 封面 ═══════════════════════

bool _isImage(Uint8List b) {
  if (b.length < 4) return false;
  final jpg = b[0] == 0xFF && b[1] == 0xD8;
  final png = b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47;
  final webp = b.length > 12 &&
      b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 &&
      b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50;
  return jpg || png || webp;
}

String _short(String u) => u.length > 70 ? '${u.substring(0, 70)}…' : u;

/// 依次尝试每个候选地址，返回第一张下载成功的图片
Future<(Uint8List, String)?> fetchCover(
    Net net, List<String> urls, void Function(String) log) async {
  final fails = <String>[];
  for (final raw in urls) {
    final u = raw.replaceFirst(RegExp(r'^http://'), 'https://');
    try {
      final r = await net.get(u);
      final b = r.bodyBytes;
      // 只要 HTTP 200 + 真的是张图就收下。原来还用 >5000 字节做过滤，
      // 会把正常的小尺寸封面误判成失败；_isImage 已经在校验文件头了。
      if (r.statusCode == 200 && b.length > 512 && _isImage(b)) {
        return (b, u);
      }
      fails.add('HTTP ${r.statusCode}（${b.length}字节）${_short(u)}');
    } catch (e) {
      fails.add('${errText(e)} ${_short(u)}');
    }
  }
  for (final f in fails.take(5)) {
    log('   封面失败：$f');
  }
  return null;
}

/// 横版封面裁出右半边做竖版海报（在后台线程执行）
Uint8List? makePoster(Uint8List bytes) {
  final im = img.decodeImage(bytes);
  if (im == null) return null;
  if (im.width > im.height * 1.2) {
    final x = (im.width * 0.4733).round();
    final c = img.copyCrop(im,
        x: x, y: 0, width: im.width - x, height: im.height);
    return Uint8List.fromList(img.encodeJpg(c, quality: 92));
  }
  return null;
}

// ═══════════════════════ 剧照 ═══════════════════════

Future<Uint8List?> _getImage(Net net, String url) async {
  try {
    final r = await net.get(url.replaceFirst(RegExp(r'^http://'), 'https://'));
    final b = r.bodyBytes;
    if (r.statusCode == 200 && b.length > 3000 && _isImage(b)) return b;
  } catch (_) {}
  return null;
}

/// 下载剧照到 dir（fanart1.jpg、fanart2.jpg…），返回成功张数。
/// 3 张一组并行下载，写入时逐张进行（网络共享更稳）
Future<int> downloadStills(Net net, Fs fs, List<String> urls, String dir,
    int max, void Function(String) rec) async {
  final list = (max > 0 && urls.length > max) ? urls.sublist(0, max) : urls;
  if (list.isEmpty) return 0;
  await fs.mkdirs(dir);
  var ok = 0;
  for (var i = 0; i < list.length; i += 3) {
    final end = i + 3 > list.length ? list.length : i + 3;
    final datas = await Future.wait([
      for (var k = i; k < end; k++) _getImage(net, list[k]),
    ]);
    for (var k = i; k < end; k++) {
      final b = datas[k - i];
      if (b == null) continue;
      final path = p.join(dir, 'fanart${k + 1}.jpg');
      await fs.writeBytes(path, b);
      rec(path);
      ok++;
    }
  }
  return ok;
}

// ═══════════════════════ 修复图片（旧版本留下的横版图）═══════════════════════

/// 分析一张封面图：返回 [海报图片字节或 null, 是否横版（true/false，null 表示无法解码）]
List<Object?> analyzePoster(Uint8List bytes) {
  final im = img.decodeImage(bytes);
  if (im == null) return [null, null];
  if (im.width > im.height * 1.2) {
    final x = (im.width * 0.4733).round();
    final c = img.copyCrop(im,
        x: x, y: 0, width: im.width - x, height: im.height);
    return [Uint8List.fromList(img.encodeJpg(c, quality: 92)), true];
  }
  return [null, false];
}

/// 修复一部影片的图片：把横版图（如 SSIS-123.jpg）改名为 SSIS-123-fanart.jpg，
/// 并裁出竖版海报 SSIS-123-poster.jpg。不需要联网。
/// 返回 0=已修复  1=不需要处理  2=没有可用的图片或无法读取
/// moves / created 用来记录操作，供「撤销」使用
Future<int> fixImages(Fs fs, String videoPath,
    {List? moves, List? created}) async {
  final dir = p.dirname(videoPath);
  final stem = p.basenameWithoutExtension(videoPath);
  final all = await fs.list(dir);
  final byLower = <String, String>{
    for (final e in all)
      if (!e.isDir) e.name.toLowerCase(): e.path,
  };
  String? find(List<String> names) {
    for (final n in names) {
      final v = byLower[n.toLowerCase()];
      if (v != null) return v;
    }
    return null;
  }

  const exts = ['.jpg', '.jpeg', '.png', '.webp'];
  // 已经有海报了
  if (find([
        for (final x in exts) '$stem-poster$x',
        'poster.jpg',
        'poster.png',
        'folder.jpg',
      ]) !=
      null) {
    return 1;
  }
  final fanart = find([for (final x in exts) '$stem-fanart$x']);
  final legacy = find([
    for (final x in exts) '$stem$x',
    '$stem-thumb.jpg',
    '$stem-cover.jpg',
  ]);
  final src = fanart ?? legacy;
  if (src == null) return 2;

  final bytes = await fs.readBytes(src);
  final r = await compute(analyzePoster, bytes);
  final cropped = r[0] as Uint8List?;
  final landscape = r[1] as bool?;
  if (landscape == null) return 2; // 图片损坏，读不出来

  if (landscape) {
    // 横版：旧版留下的同名图片改名为 -fanart，再裁出竖版海报
    if (fanart == null) {
      final target = p.join(dir, '$stem-fanart${p.extension(src)}');
      if (!await fs.exists(target)) {
        await fs.move(src, target);
        moves?.add([src, target]);
      }
    }
    final poster = p.join(dir, '$stem-poster.jpg');
    await fs.writeBytes(poster, cropped!);
    created?.add(poster);
    return 0;
  }

  // 竖版：本身就是海报
  final target = p.join(dir, '$stem-poster${p.extension(src)}');
  if (fanart != null && src == fanart) {
    await fs.writeBytes(target, bytes);
    created?.add(target);
  } else {
    await fs.move(src, target);
    moves?.add([src, target]);
  }
  return 0;
}
