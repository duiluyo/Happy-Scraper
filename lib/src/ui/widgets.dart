import 'package:flutter/gestures.dart' show kBackMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../fs.dart';
import '../net.dart';
import 'dart:ui' show PointerDeviceKind;

// ═══════════════════════ 网络共享：选择文件夹 ═══════════════════════

class RemoteDirPicker extends StatefulWidget {
  final Fs fs;
  final String initial;
  const RemoteDirPicker({super.key, required this.fs, this.initial = '/'});

  @override
  State<RemoteDirPicker> createState() => _RemoteDirPickerState();
}

class _RemoteDirPickerState extends State<RemoteDirPicker> {
  String cur = '/';
  List<FsItem> dirs = [];
  bool loading = true;
  String? err;

  @override
  void initState() {
    super.initState();
    _load(widget.initial.isEmpty ? '/' : widget.initial, fallbackRoot: true);
  }

  Future<void> _load(String path, {bool fallbackRoot = false}) async {
    if (mounted) {
      setState(() {
        loading = true;
        err = null;
      });
    }
    try {
      final all = await widget.fs.list(path);
      final d = all.where((e) => e.isDir && !e.name.endsWith('\$')).toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      if (!mounted) return;
      setState(() {
        cur = path;
        dirs = d;
        loading = false;
      });
    } catch (e) {
      if (fallbackRoot && path != '/') {
        await _load('/');
        return;
      }
      if (!mounted) return;
      setState(() {
        err = errText(e);
        loading = false;
      });
    }
  }

  String _parent(String path) {
    final pp = p.dirname(path);
    return (pp == '.' || pp.isEmpty) ? '/' : pp;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(cur == '/' ? '选择共享文件夹' : cur,
          style: const TextStyle(fontSize: 15)),
      content: SizedBox(
        width: double.maxFinite,
        height: 360,
        child: loading
            ? const Center(child: CircularProgressIndicator())
            : err != null
                ? Text('读取失败：$err')
                : ListView(
                    children: [
                      if (cur != '/')
                        ListTile(
                          leading: const Icon(Icons.arrow_upward),
                          title: const Text('上一级'),
                          onTap: () => _load(_parent(cur)),
                        ),
                      for (final d in dirs)
                        ListTile(
                          leading: const Icon(Icons.folder),
                          title: Text(d.name),
                          onTap: () => _load(d.path),
                        ),
                      if (dirs.isEmpty) const ListTile(title: Text('（没有子文件夹）')),
                    ],
                  ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消')),
        FilledButton(
            onPressed: cur == '/' ? null : () => Navigator.pop(context, cur),
            child: const Text('选择此文件夹')),
      ],
    );
  }
}


Future<String?> pickOption(
    BuildContext context, String title, Map<String, int> options) {
  return showDialog<String>(
    context: context,
    builder: (ctx) => _PickDialog(title: title, options: options),
  );
}

class _PickDialog extends StatefulWidget {
  final String title;
  final Map<String, int> options;
  const _PickDialog({required this.title, required this.options});

  @override
  State<_PickDialog> createState() => _PickDialogState();
}

class _PickDialogState extends State<_PickDialog> {
  String q = '';

  @override
  Widget build(BuildContext context) {
    final all = widget.options.entries.toList()
      ..sort((a, b) {
        final c = b.value.compareTo(a.value);
        return c != 0 ? c : a.key.compareTo(b.key);
      });
    final shown = q.isEmpty
        ? all
        : all.where((e) => e.key.toLowerCase().contains(q.toLowerCase())).toList();
    return AlertDialog(
      title: Text('选择${widget.title}'),
      content: SizedBox(
        width: 360,
        height: 420,
        child: Column(
          children: [
            TextField(
              autofocus: true,
              decoration: const InputDecoration(
                hintText: '搜索',
                prefixIcon: Icon(Icons.search),
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => q = v.trim()),
              onSubmitted: (_) {
                if (shown.isNotEmpty) Navigator.pop(context, shown[0].key);
              },
            ),
            const SizedBox(height: 8),
            Expanded(
              child: shown.isEmpty
                  ? const Center(child: Text('没有匹配的项目'))
                  : ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (_, i) => ListTile(
                        dense: true,
                        title: Text(shown[i].key),
                        trailing: Text('${shown[i].value} 部'),
                        onTap: () => Navigator.pop(context, shown[i].key),
                      ),
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
      ],
    );
  }
}

/// 电脑版：让页面响应“返回”操作 ——
/// Esc、Backspace、Alt+←、键盘上的“后退”键、鼠标侧面的“后退”键
class BackKeys extends StatelessWidget {
  final Widget child;
  const BackKeys({super.key, required this.child});

  /// 正在输入文字时，Backspace 是删除字符，不要当成返回
  bool _typing() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (e) {
        if (e.kind == PointerDeviceKind.mouse &&
            (e.buttons & kBackMouseButton) != 0) {
          Navigator.maybePop(context);
        }
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          final k = event.logicalKey;
          final alt = HardwareKeyboard.instance.isAltPressed;
          final back = k == LogicalKeyboardKey.escape ||
              k == LogicalKeyboardKey.browserBack ||
              (k == LogicalKeyboardKey.backspace && !_typing()) ||
              (alt && k == LogicalKeyboardKey.arrowLeft);
          if (back) {
            Navigator.maybePop(context);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: child,
      ),
    );
  }
}
