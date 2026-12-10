import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../net.dart';
import '../subtitles.dart';

/// 单独的字幕刮削窗口：输入番号 → 搜索 → 选择字幕下载。
///
/// 和「只下载字幕」批处理的区别：
/// - 不需要先选文件夹，也不改动视频 / NFO；
/// - 会把所有候选字幕列出来，可以自己挑语言和文件；
/// - 支持从当前已选的影片里直接取番号。
class SubtitleDialog extends StatefulWidget {
  final String proxy;
  final List<String> bases;
  final String prefer;
  final List<String> videoPaths;
  final String initialDir;
  final bool canPickDir;

  /// 选择保存目录，返回 null 表示取消
  final Future<String?> Function() onPickDir;

  /// 把下载到的字节写入 dir/name，返回完整路径
  final Future<String> Function(List<int> bytes, String name, String dir)
      onSave;

  const SubtitleDialog({
    super.key,
    required this.proxy,
    required this.bases,
    required this.prefer,
    required this.videoPaths,
    required this.initialDir,
    required this.canPickDir,
    required this.onPickDir,
    required this.onSave,
  });

  @override
  State<SubtitleDialog> createState() => _SubtitleDialogState();
}

class _SubtitleDialogState extends State<SubtitleDialog> {
  late final Net _net;
  late final TextEditingController _numCtl;
  late String _lang;
  late String _dir;

  bool _searching = false;
  bool _downloading = false;
  List<SubtitleResult> _results = [];
  final _saved = <String>{};
  String _msg = '';

  @override
  void initState() {
    super.initState();
    _net = Net(widget.proxy, timeout: const Duration(seconds: 20), tries: 1);
    _lang = widget.prefer;
    _dir = widget.initialDir;
    final first = widget.videoPaths.isEmpty
        ? ''
        : (extractCode(widget.videoPaths.first.split(RegExp(r'[/\\]')).last) ??
            '');
    _numCtl = TextEditingController(text: first);
  }

  @override
  void dispose() {
    _net.close();
    _numCtl.dispose();
    super.dispose();
  }

  /// 用户可能直接粘贴文件名，这里统一解析成番号
  String get _num {
    final raw = _numCtl.text.trim();
    if (raw.isEmpty) return '';
    return extractCode(raw) ?? raw.toUpperCase();
  }

  Future<void> _search() async {
    final num = _num;
    if (num.isEmpty) {
      setState(() => _msg = '请先输入番号');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _searching = true;
      _msg = '正在搜索 $num …';
      _results = [];
      _saved.clear();
    });
    try {
      final list = await searchSubtitles(_net, widget.bases, num, prefer: _lang,
          log: (s) {
        if (mounted) setState(() => _msg = s.trim());
      });
      if (!mounted) return;
      setState(() {
        _results = list;
        _msg = list.isEmpty
            ? '没有找到 $num 的字幕；也可以检查设置里的字幕站网址是否可用'
            : '找到 ${list.length} 条字幕，已按语言偏好排序';
      });
    } catch (e) {
      if (mounted) setState(() => _msg = '搜索失败：${errText(e)}');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _download(SubtitleResult r) async {
    final num = _num;
    final provider = providerOf(r.source);
    if (provider == null || num.isEmpty) return;
    setState(() {
      _downloading = true;
      _msg = '正在下载 ${r.shortName} …';
    });
    try {
      final bytes = await provider.download(_net, r);
      if (bytes == null) {
        setState(() => _msg = '下载失败：文件无效或站点返回的不是字幕');
        return;
      }
      final lang = r.lang.isEmpty ? 'zh' : r.lang;
      final name = '$num.$lang.srt';
      final path = await widget.onSave(bytes, name, _dir);
      if (!mounted) return;
      setState(() {
        _saved.add(r.url);
        _msg = '已保存：$path';
      });
    } catch (e) {
      if (mounted) setState(() => _msg = '保存失败：${errText(e)}');
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  Future<void> _pickDir() async {
    final d = await widget.onPickDir();
    if (d != null && d.isNotEmpty && mounted) {
      setState(() => _dir = d);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final wide = size.width > 700;
    // 小屏手机（如 640 高）上固定 520 会顶出屏幕，这里按可用高度收一下
    final dialogHeight = size.height < 700 ? size.height * 0.62 : 520.0;
    final codes = <String>[];
    for (final path in widget.videoPaths) {
      final code = extractCode(path.split(RegExp(r'[/\\]')).last) ?? '';
      if (code.isNotEmpty && !codes.contains(code)) codes.add(code);
    }

    return AlertDialog(
      title: const Text('字幕刮削（独立）'),
      content: SizedBox(
        width: wide ? 620 : double.maxFinite,
        height: dialogHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _numCtl,
                    textCapitalization: TextCapitalization.characters,
                    onSubmitted: (_) => _search(),
                    decoration: const InputDecoration(
                      labelText: '番号（也可以直接粘贴文件名）',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    inputFormatters: [
                      FilteringTextInputFormatter.deny(RegExp(r'[\r\n]')),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _searching || _downloading ? null : _search,
                  icon: _searching
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.search),
                  label: const Text('搜索'),
                ),
              ],
            ),
            if (codes.length > 1) ...[
              const SizedBox(height: 8),
              SizedBox(
                height: 32,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(right: 6, top: 6),
                      child: Text('已选影片：', style: TextStyle(fontSize: 12)),
                    ),
                    for (final c in codes.take(20))
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ActionChip(
                          label: Text(c, style: const TextStyle(fontSize: 12)),
                          onPressed: () {
                            _numCtl.text = c;
                            setState(() {});
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('语言：', style: TextStyle(fontSize: 12)),
                for (final l in const [
                  ['zh-CN', '简体中文'],
                  ['zh-TW', '繁体中文'],
                  ['en', 'English'],
                  ['any', '不限'],
                ])
                  ChoiceChip(
                    label: Text(l[1], style: const TextStyle(fontSize: 12)),
                    selected: _lang == l[0],
                    onSelected: (_) => setState(() => _lang = l[0]),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                const Icon(Icons.folder_outlined, size: 16),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _dir,
                    style: const TextStyle(fontSize: 12),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (widget.canPickDir)
                  TextButton(
                    onPressed: _downloading ? null : _pickDir,
                    child: const Text('更改目录'),
                  ),
              ],
            ),
            if (_msg.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 2),
                child: Text(
                  _msg,
                  style: TextStyle(
                      fontSize: 12, color: Theme.of(context).hintColor),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            const Divider(height: 12),
            Expanded(
              child: _results.isEmpty
                  ? Center(
                      child: Text(
                        _searching ? '搜索中…' : '输入番号后点「搜索」',
                        style: TextStyle(color: Theme.of(context).hintColor),
                      ),
                    )
                  : ListView.builder(
                      itemCount: _results.length,
                      itemBuilder: (_, i) {
                        final r = _results[i];
                        final done = _saved.contains(r.url);
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            radius: 14,
                            child: Text(
                              r.langLabel.characters.first,
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                          title: Text(
                            r.shortName,
                            style: const TextStyle(fontSize: 13),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${r.source} · ${r.langLabel}',
                            style: const TextStyle(fontSize: 11),
                          ),
                          trailing: done
                              ? const Icon(Icons.check_circle,
                                  color: Colors.green, size: 20)
                              : IconButton(
                                  tooltip: '下载',
                                  icon: const Icon(Icons.download, size: 20),
                                  onPressed: _downloading || _searching
                                      ? null
                                      : () => _download(r),
                                ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
