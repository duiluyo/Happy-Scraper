import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:smb_connect/smb_connect.dart' as smb;

import 'models.dart';

// ═══════════════════════ 文件系统（本机 / SMB 网络共享）═══════════════════════

class FsItem {
  final String path;
  final bool isDir;
  FsItem(this.path, this.isDir);
  String get name => p.basename(path);
}

abstract class Fs {
  Future<List<FsItem>> list(String dir);
  Future<bool> exists(String path);
  Future<void> mkdirs(String dir);
  Future<void> writeBytes(String path, List<int> data);
  Future<Uint8List> readBytes(String path);
  Future<void> move(String from, String to);
  Future<void> delete(String path);
  Future<void> close();
}

class LocalFs implements Fs {
  @override
  Future<List<FsItem>> list(String dir) async {
    final out = <FsItem>[];
    await for (final e in Directory(dir).list(followLinks: false)) {
      out.add(FsItem(e.path, e is Directory));
    }
    return out;
  }

  @override
  Future<bool> exists(String path) async =>
      await FileSystemEntity.type(path) != FileSystemEntityType.notFound;

  @override
  Future<void> mkdirs(String dir) async {
    await Directory(dir).create(recursive: true);
  }

  @override
  Future<void> writeBytes(String path, List<int> data) async {
    await File(path).writeAsBytes(data);
  }

  @override
  Future<Uint8List> readBytes(String path) => File(path).readAsBytes();

  @override
  Future<void> move(String from, String to) async {
    final f = File(from);
    try {
      await f.rename(to);
    } catch (_) {
      // 跨存储卡时 rename 会失败，改为复制后删除
      await f.copy(to);
      await f.delete();
    }
  }

  @override
  Future<void> delete(String path) async {
    if (await FileSystemEntity.isDirectory(path)) {
      await Directory(path).delete();
    } else {
      await File(path).delete();
    }
  }

  @override
  Future<void> close() async {}
}

/// SMB 网络共享（NAS、Windows 共享文件夹）。
/// 路径格式：/共享名/文件夹/文件
class SmbFs implements Fs {
  final smb.SmbConnect c;
  SmbFs(this.c);

  String _n(String path) {
    var t = path.replaceAll('\\', '/');
    if (!t.startsWith('/')) t = '/$t';
    while (t.length > 1 && t.endsWith('/')) {
      t = t.substring(0, t.length - 1);
    }
    return t;
  }

  @override
  Future<List<FsItem>> list(String dir) async {
    final d = _n(dir);
    if (d == '/') {
      final shares = await c.listShares();
      return shares.map((e) => FsItem(_n(e.path), true)).toList();
    }
    final folder = await c.file('$d/');
    final files = await c.listFiles(folder);
    return files.map((e) => FsItem(_n(e.path), e.isDirectory())).toList();
  }

  @override
  Future<bool> exists(String path) async {
    final n = _n(path);
    try {
      final f = await c.file(n);
      if (f.isExists) return true;
    } catch (_) {}
    try {
      final f = await c.file('$n/');
      return f.isExists;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> mkdirs(String dir) async {
    final parts = _n(dir).split('/').where((e) => e.isNotEmpty).toList();
    var cur = '';
    for (var i = 0; i < parts.length; i++) {
      cur = '$cur/${parts[i]}';
      if (i == 0) continue; // 第一段是共享名，不能创建
      if (!await exists(cur)) {
        await c.createFolder(cur);
      }
    }
  }

  @override
  Future<void> writeBytes(String path, List<int> data) async {
    final n = _n(path);
    if (await exists(n)) {
      final old = await c.file(n);
      await c.delete(old);
    }
    final f = await c.createFile(n);
    final w = await c.openWrite(f);
    w.add(data);
    await w.flush();
    await w.close();
  }

  @override
  Future<Uint8List> readBytes(String path) async {
    throw UnsupportedError('网络共享暂不支持修复图片');
  }

  @override
  Future<void> move(String from, String to) async {
    final f = await c.file(_n(from));
    await c.rename(f, _n(to));
  }

  @override
  Future<void> delete(String path) async {
    final n = _n(path);
    final f = await c.file(n);
    if (f.isExists) {
      await c.delete(f);
    } else {
      final g = await c.file('$n/');
      await c.delete(g);
    }
  }

  @override
  Future<void> close() async {
    try {
      await c.close();
    } catch (_) {}
  }
}

/// 递归扫描目录下所有视频，返回完整路径
Future<List<String>> scanVideos(Fs fs, String root) async {
  final out = <String>[];
  final stack = <String>[root];
  while (stack.isNotEmpty) {
    final d = stack.removeLast();
    try {
      for (final e in await fs.list(d)) {
        final name = e.name;
        if (e.isDir) {
          // 跳过群晖回收站、缩略图等系统目录
          if (name.startsWith('@') ||
              name.startsWith('#') ||
              name.startsWith('.') ||
              name.startsWith('\$') ||
              name == 'System Volume Information') {
            continue;
          }
          stack.add(e.path);
        } else if (videoExts.contains(p.extension(name).toLowerCase())) {
          out.add(e.path);
        }
      }
    } catch (_) {}
  }
  out.sort();
  return out;
}
