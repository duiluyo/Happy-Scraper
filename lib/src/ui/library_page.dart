import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../fs.dart';
import '../images.dart';
import '../library.dart';
import '../net.dart';
import 'widgets.dart';
import 'dart:ui' show PointerDeviceKind;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

import '../organize.dart';

// ═══════════════════════ 影视库：界面 ═══════════════════════

class StatsPage extends StatelessWidget {
  final Map<String, int> actors;
  final Map<String, int> studios;
  final Map<String, int> genres;
  const StatsPage({
    super.key,
    required this.actors,
    required this.studios,
    required this.genres,
  });

  Widget _rank(BuildContext context, String kind, Map<String, int> m) {
    final e = m.entries.toList()
      ..sort((a, b) {
        final c = b.value.compareTo(a.value);
        return c != 0 ? c : a.key.compareTo(b.key);
      });
    if (e.isEmpty) return const Center(child: Text('暂无数据'));
    return ListView.builder(
      itemCount: e.length,
      itemBuilder: (_, i) => ListTile(
        dense: true,
        leading: Text('${i + 1}'),
        title: Text(e[i].key),
        trailing: Text('${e[i].value} 部'),
        onTap: () => Navigator.pop(context, (kind, e[i].key)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      BackKeys(child: _buildBody(context));

  Widget _buildBody(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('统计（点击可筛选）'),
          bottom: const TabBar(
            tabs: [Tab(text: '演员'), Tab(text: '厂商'), Tab(text: '类别')],
          ),
        ),
        body: TabBarView(
          children: [
            _rank(context, 'actor', actors),
            _rank(context, 'studio', studios),
            _rank(context, 'genre', genres),
          ],
        ),
      ),
    );
  }
}

Future<void> _openFile(String path) async {
  if (Platform.isWindows) {
    await Process.run('rundll32', ['url.dll,FileProtocolHandler', path]);
  } else if (Platform.isMacOS) {
    await Process.run('open', [path]);
  } else {
    await Process.run('xdg-open', [path]);
  }
}

Future<void> _showInFolder(String path) async {
  if (Platform.isWindows) {
    await Process.run('explorer.exe', ['/select,', path]);
  } else if (Platform.isMacOS) {
    await Process.run('open', ['-R', path]);
  } else {
    await Process.run('xdg-open', [p.dirname(path)]);
  }
}

Widget _posterImage(String path, {BoxFit fit = BoxFit.cover, int? cacheWidth}) {
  return Image.file(
    File(path),
    fit: fit,
    cacheWidth: cacheWidth,
    // 换筛选 / 重新排序时，同一张图不要先闪成空白再出现
    gaplessPlayback: true,
    errorBuilder: (_, __, ___) => Container(
      color: Colors.black12,
      child: const Center(child: Icon(Icons.broken_image)),
    ),
  );
}

class LibraryPage extends StatefulWidget {
  /// 对一批影片重新刮削（由刮削页面执行）
  final Future<void> Function(List<LibItem> items) onRescrape;
  /// 只补刮剧照，不改动影片资料文件。
  final Future<void> Function(List<LibItem> items) onRescrapeStills;
  /// 修复图片后，通知主界面刷新「撤销」按钮
  final VoidCallback onJournalChanged;
  const LibraryPage({
    super.key,
    required this.onRescrape,
    required this.onRescrapeStills,
    required this.onJournalChanged,
  });

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final _searchCtl = TextEditingController();
  String _q = '';
  String _sort = 'added';
  bool _grid = true;
  String _quick = 'all'; // all fav unseen unscraped incomplete dup
  String? _actor, _genre, _studio, _series, _year;
  int _page = 1; // 当前页（从 1 开始）
  int _lastPages = 1;
  String _lastSig = ''; // 筛选条件变了就回到第 1 页
  final _scrollCtl = ScrollController();

  @override
  void initState() {
    super.initState();
    libStore.addListener(_onStore);
    libPageHook = _step;
    libStore.load().then((_) {
      if (libStore.folders.isNotEmpty) libStore.rescan();
    });
  }

  @override
  void dispose() {
    libStore.removeListener(_onStore);
    if (libPageHook == _step) libPageHook = null;
    _scrollCtl.dispose();
    _searchCtl.dispose();
    super.dispose();
  }

  void _onStore() {
    if (mounted) setState(() {});
  }

  bool get _hasFilter =>
      _actor != null ||
      _genre != null ||
      _studio != null ||
      _series != null ||
      _year != null ||
      _quick != 'all';

  void _clearFilters() {
    _actor = _genre = _studio = _series = _year = null;
    _quick = 'all';
    _q = '';
    _searchCtl.clear();
  }

  Map<String, int> _count(List<String> Function(LibItem) f) {
    final m = <String, int>{};
    for (final it in libStore.items) {
      for (final k in f(it)) {
        if (k.isEmpty) continue;
        m[k] = (m[k] ?? 0) + 1;
      }
    }
    return m;
  }

  List<LibItem> _filtered() {
    final q = _q.trim().toLowerCase();
    final dupKeys = <String>{};
    if (_quick == 'dup') {
      final cnt = <String, int>{};
      for (final it in libStore.items) {
        if (it.num.isNotEmpty) cnt[it.num] = (cnt[it.num] ?? 0) + 1;
      }
      cnt.forEach((k, v) {
        if (v > 1) dupKeys.add(k);
      });
    }
    final list = libStore.items.where((it) {
      if (_actor != null && !it.actors.contains(_actor)) return false;
      if (_genre != null && !it.genres.contains(_genre)) return false;
      if (_studio != null && it.studio != _studio) return false;
      if (_series != null && it.series != _series) return false;
      if (_year != null && it.year != _year) return false;
      switch (_quick) {
        case 'fav':
          if (!libStore.isFav(it)) return false;
          break;
        case 'unseen':
          if (libStore.isSeen(it)) return false;
          break;
        case 'unscraped':
          if (it.hasNfo) return false;
          break;
        case 'incomplete':
          if (!it.incomplete) return false;
          break;
        case 'imgfix':
          if (!it.needsImageFix) return false;
          break;
        case 'nostills':
          if (it.hasStills) return false;
          break;
        case 'dup':
          if (!dupKeys.contains(it.num)) return false;
          break;
      }
      if (q.isNotEmpty) {
        final hay =
            '${it.num} ${it.title} ${it.origTitle} ${it.actors.join(' ')} ${it.studio} ${it.series}'
                .toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();
    switch (_sort) {
      case 'date':
        list.sort((a, b) => b.date.compareTo(a.date));
        break;
      case 'num':
        list.sort((a, b) => a.num.compareTo(b.num));
        break;
      case 'title':
        list.sort((a, b) => a.title.compareTo(b.title));
        break;
      default:
        list.sort((a, b) => b.added.compareTo(a.added));
    }
    return list;
  }

  Future<void> _open(LibItem it) async {
    final r = await Navigator.push<(String, String)>(
      context,
      MaterialPageRoute(builder: (_) => LibraryDetailPage(item: it)),
    );
    if (r == null || !mounted) return;
    if (r.$1 == 'rescrape') {
      await widget.onRescrape([it]);
      return;
    }
    _applyPick(r.$1, r.$2);
  }

  void _applyPick(String kind, String value) {
    setState(() {
      _clearFilters();
      switch (kind) {
        case 'actor':
          _actor = value;
          break;
        case 'genre':
          _genre = value;
          break;
        case 'studio':
          _studio = value;
          break;
        case 'series':
          _series = value;
          break;
      }
    });
  }

  Future<void> _openStats() async {
    final r = await Navigator.push<(String, String)>(
      context,
      MaterialPageRoute(
        builder: (_) => StatsPage(
          actors: _count((e) => e.actors),
          studios: _count((e) => [e.studio]),
          genres: _count((e) => e.genres),
        ),
      ),
    );
    if (r != null && mounted) _applyPick(r.$1, r.$2);
  }

  Future<void> _openFilter() async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setM) {
          Widget row(String label, String? value, Map<String, int> options,
              void Function(String?) set) {
            return ListTile(
              title: Text(label),
              subtitle: Text(value ?? '不限'),
              trailing: value == null
                  ? const Icon(Icons.chevron_right)
                  : IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        set(null);
                        setM(() {});
                        setState(() {});
                      },
                    ),
              onTap: () async {
                final v = await pickOption(ctx, label, options);
                if (v != null) {
                  set(v);
                  setM(() {});
                  setState(() {});
                }
              },
            );
          }

          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                row('演员', _actor, _count((e) => e.actors), (v) => _actor = v),
                row('类别', _genre, _count((e) => e.genres), (v) => _genre = v),
                row('厂商', _studio, _count((e) => [e.studio]),
                    (v) => _studio = v),
                row('系列', _series, _count((e) => [e.series]),
                    (v) => _series = v),
                row('年份', _year, _count((e) => [e.year]), (v) => _year = v),
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: TextButton(
                    onPressed: () {
                      setState(_clearFilters);
                      Navigator.pop(ctx);
                    },
                    child: const Text('清除全部筛选'),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _manageFolders() async {
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setM) => AlertDialog(
          title: const Text('影片文件夹'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (libStore.folders.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(8),
                      child: Text('还没有添加文件夹'),
                    ),
                  for (final f in libStore.folders)
                    ListTile(
                      dense: true,
                      title: Text(f),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline),
                        tooltip: '从影视库移除（不会删除任何文件）',
                        onPressed: () async {
                          await libStore.removeFolder(f);
                          setM(() {});
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final d = await FilePicker.platform
                    .getDirectoryPath(dialogTitle: '选择影片文件夹');
                if (d != null) {
                  final added = await libStore.addFolder(d);
                  setM(() {});
                  if (added) unawaited(libStore.rescan());
                }
              },
              child: const Text('添加文件夹'),
            ),
            FilledButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('完成')),
          ],
        ),
      ),
    );
  }

  Future<void> _fix(List<LibItem> list) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('补刮？'),
        content: Text('将对 ${list.length} 部未刮削或缺封面的影片重新刮削，'
            '会覆盖已有的 NFO 和封面，需要一些时间。\n\n'
            '过程和结果会显示在「刮削」页面里。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('开始补刮')),
        ],
      ),
    );
    if (yes == true) await widget.onRescrape(list);
  }

  Future<void> _showReport() async {
    final r = libStore.report;
    if (r == null) return;
    final text = r.toText();
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('扫描报告'),
        content: SizedBox(
          width: 560,
          height: 420,
          child: SingleChildScrollView(
            child: SelectableText(text, style: const TextStyle(fontSize: 13)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
              ScaffoldMessenger.of(ctx).showSnackBar(
                const SnackBar(content: Text('报告已复制')),
              );
            },
            child: const Text('复制报告'),
          ),
          FilledButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
        ],
      ),
    );
  }

  /// 批量修复图片：横版图改名为 -fanart，并裁出竖版海报（不联网，可撤销）
  Future<void> _fixImages(List<LibItem> list) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('修复图片？'),
        content: Text('将对 ${list.length} 部影片：\n'
            '• 把横版图（如 番号.jpg）改名为 番号-fanart.jpg\n'
            '• 从横版图裁出竖版海报 番号-poster.jpg\n\n'
            '不需要联网，处理后可以在「刮削」页面右上角用 ↩ 撤销。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('开始修复')),
        ],
      ),
    );
    if (yes != true || !mounted) return;

    final progress = ValueNotifier<String>('准备中…');
    unawaited(showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('正在修复图片'),
        content: ValueListenableBuilder<String>(
          valueListenable: progress,
          builder: (_, v, __) => Text(v),
        ),
      ),
    ));

    final fs = LocalFs();
    final batch = <String, dynamic>{
      'id': DateTime.now().toIso8601String(),
      'label':
          '修复图片 ${DateTime.now().toString().substring(0, 16)}（${list.length} 部）',
      'fs': 'local',
      'moves': [],
      'created': [],
      'dirs': [],
    };
    var ok = 0, skip = 0, fail = 0;
    final errs = <String>[];
    for (var i = 0; i < list.length; i++) {
      final it = list[i];
      progress.value =
          '${i + 1} / ${list.length}\n${it.num.isEmpty ? it.stem : it.num}';
      try {
        final r = await fixImages(fs, it.path,
            moves: batch['moves'] as List, created: batch['created'] as List);
        if (r == 0) {
          ok++;
        } else if (r == 1) {
          skip++;
        } else {
          fail++;
          errs.add('${it.stem}：没有可用的图片或图片已损坏');
        }
      } catch (e) {
        fail++;
        errs.add('${it.stem}：${errText(e)}');
      }
      await Future<void>.delayed(Duration.zero);
    }
    if ((batch['moves'] as List).isNotEmpty ||
        (batch['created'] as List).isNotEmpty) {
      final all = await loadJournal();
      all.add(batch);
      await saveJournal(all);
      widget.onJournalChanged();
    }
    if (mounted) Navigator.pop(context); // 关闭进度窗口
    await libStore.rescan();
    if (!mounted) return;
    final detail = errs.isEmpty ? '' : '\n\n失败的：\n${errs.take(20).join('\n')}';
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('修复完成'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Text('已修复 $ok 部，无需处理 $skip 部，失败 $fail 部$detail'),
          ),
        ),
        actions: [
          FilledButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('好')),
        ],
      ),
    );
  }

  Widget _badges(LibItem it) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (libStore.isFav(it))
          const Icon(Icons.favorite, color: Colors.redAccent, size: 20),
        if (libStore.isSeen(it))
          const Icon(Icons.check_circle, color: Colors.green, size: 20),
      ],
    );
  }

  Widget _card(LibItem it) {
    final img = it.poster.isNotEmpty
        ? it.poster
        : (it.fanart.isNotEmpty ? it.fanart : it.legacy);
    return InkWell(
      onTap: () => _open(it),
      child: Card(
        clipBehavior: Clip.antiAlias,
        margin: const EdgeInsets.all(4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  img.isEmpty
                      ? Container(
                          color: Colors.black12,
                          child: const Icon(Icons.movie, size: 48),
                        )
                      : _posterImage(img, cacheWidth: 380),
                  Positioned(top: 4, right: 4, child: _badges(it)),
                  if (!it.hasNfo)
                    Positioned(
                      left: 4,
                      top: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        color: Colors.orange,
                        child: const Text('未刮削',
                            style:
                                TextStyle(color: Colors.white, fontSize: 11)),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(it.num.isEmpty ? '（无番号）' : it.num,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                  Text(it.title,
                      style: const TextStyle(fontSize: 12),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(LibItem it) {
    final img = it.poster.isNotEmpty
        ? it.poster
        : (it.fanart.isNotEmpty ? it.fanart : it.legacy);
    return ListTile(
      leading: SizedBox(
        width: 44,
        height: 64,
        child: img.isEmpty
            ? const Icon(Icons.movie)
            : _posterImage(img, cacheWidth: 120),
      ),
      title: Text('${it.num.isEmpty ? '' : '${it.num}  '}${it.title}',
          maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [
          if (it.actors.isNotEmpty) it.actors.take(3).join('、'),
          if (it.studio.isNotEmpty) it.studio,
          if (it.date.isNotEmpty) it.date,
          if (!it.hasNfo) '未刮削',
        ].join('  ·  '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: _badges(it),
      onTap: () => _open(it),
    );
  }

  void _scrollTop() {
    if (_scrollCtl.hasClients) _scrollCtl.jumpTo(0);
  }

  void _go(int page) {
    setState(() => _page = page);
    _scrollTop();
  }

  /// 键盘翻页：delta = -1 上一页，1 下一页
  void _step(int delta) {
    if (!mounted) return;
    final np = (_page + delta).clamp(1, _lastPages).toInt();
    if (np != _page) _go(np);
  }

  Future<void> _jumpDialog(int pages) async {
    final c = TextEditingController(text: '$_page');
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('跳转到第几页（共 $pages 页）'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(border: OutlineInputBorder()),
          onSubmitted: (t) => Navigator.pop(ctx, int.tryParse(t)),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, int.tryParse(c.text)),
              child: const Text('跳转')),
        ],
      ),
    );
    if (v != null && mounted) _go(v.clamp(1, pages).toInt());
  }

  /// 底部的分页栏：每页数量、首页 / 上一页 / 页码 / 下一页 / 末页
  Widget _pagerBar(int total, ({int pages, int page, int start, int end}) pg) {
    final size = libStore.pageSize;
    final sizes = <int>{30, 50, 100, 200, 0, size}.toList()
      ..sort((a, b) => (a == 0 ? 1 << 30 : a).compareTo(b == 0 ? 1 << 30 : b));
    final multi = pg.pages > 1;
    return Material(
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            Text('共 $total 部，本页 ${pg.start + 1}–${pg.end}　每页'),
            DropdownButton<int>(
              value: size,
              underline: const SizedBox(),
              items: [
                for (final n in sizes)
                  DropdownMenuItem(value: n, child: Text(n == 0 ? '全部' : '$n')),
              ],
              onChanged: (v) {
                if (v == null) return;
                libStore.setPageSize(v);
                _go(1);
              },
            ),
            if (multi) ...[
              IconButton(
                tooltip: '首页',
                icon: const Icon(Icons.first_page),
                onPressed: pg.page > 1 ? () => _go(1) : null,
              ),
              IconButton(
                tooltip: '上一页（Ctrl+←）',
                icon: const Icon(Icons.chevron_left),
                onPressed: pg.page > 1 ? () => _go(pg.page - 1) : null,
              ),
              TextButton(
                onPressed: () => _jumpDialog(pg.pages),
                child: Text('第 ${pg.page} / ${pg.pages} 页'),
              ),
              IconButton(
                tooltip: '下一页（Ctrl+→）',
                icon: const Icon(Icons.chevron_right),
                onPressed: pg.page < pg.pages ? () => _go(pg.page + 1) : null,
              ),
              IconButton(
                tooltip: '末页',
                icon: const Icon(Icons.last_page),
                onPressed: pg.page < pg.pages ? () => _go(pg.pages) : null,
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = _filtered();
    // 搜索 / 筛选 / 排序条件变了，回到第 1 页
    final sig = '$_q|$_sort|$_quick|$_actor|$_genre|$_studio|$_series|$_year';
    if (sig != _lastSig) {
      _lastSig = sig;
      _page = 1;
    }
    final pg = paginate(list.length, _page, libStore.pageSize);
    _page = pg.page;
    _lastPages = pg.pages;
    final pageItems = list.sublist(pg.start, pg.end);
    final fixable = list.where((e) => !e.hasNfo || e.incomplete).toList();
    final imgfix = list.where((e) => e.needsImageFix).toList();
    final missingStills = list.where((e) => !e.hasStills).toList();
    const quicks = [
      ['all', '全部'],
      ['fav', '收藏'],
      ['unseen', '未看'],
      ['unscraped', '未刮削'],
      ['incomplete', '缺封面'],
      ['imgfix', '图片待修复'],
      ['nostills', '缺剧照'],
      ['dup', '重复番号'],
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text('影视库　${list.length} / ${libStore.items.length}'),
        actions: [
          IconButton(
            tooltip: _grid ? '切换为列表' : '切换为封面墙',
            icon: Icon(_grid ? Icons.view_list : Icons.grid_view),
            onPressed: () => setState(() => _grid = !_grid),
          ),
          IconButton(
            tooltip: '筛选',
            icon: Icon(Icons.filter_alt,
                color: _hasFilter ? Colors.orange : null),
            onPressed: _openFilter,
          ),
          IconButton(
            tooltip: '统计',
            icon: const Icon(Icons.bar_chart),
            onPressed: libStore.items.isEmpty ? null : _openStats,
          ),
          IconButton(
            tooltip: '扫描报告',
            icon: const Icon(Icons.assignment),
            onPressed: libStore.report == null ? null : _showReport,
          ),
          IconButton(
            tooltip: '重新扫描',
            icon: const Icon(Icons.refresh),
            onPressed: libStore.scanning ? null : () => libStore.rescan(),
          ),
          IconButton(
            tooltip: '管理影片文件夹',
            icon: const Icon(Icons.folder_special),
            onPressed: _manageFolders,
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Row(
              children: [
                Expanded(
                  child: Focus(
                    onKeyEvent: (node, event) {
                      if (event is KeyDownEvent &&
                          event.logicalKey == LogicalKeyboardKey.escape) {
                        _searchCtl.clear();
                        setState(() => _q = '');
                        libSearchFocus.unfocus();
                        return KeyEventResult.handled;
                      }
                      return KeyEventResult.ignored;
                    },
                    child: TextField(
                      controller: _searchCtl,
                      focusNode: libSearchFocus,
                      decoration: const InputDecoration(
                        hintText: '搜索番号、标题、演员、厂商、系列（Ctrl+F）',
                        prefixIcon: Icon(Icons.search),
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (v) => setState(() => _q = v),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                DropdownButton<String>(
                  value: _sort,
                  underline: const SizedBox(),
                  items: const [
                    DropdownMenuItem(value: 'added', child: Text('按添加时间')),
                    DropdownMenuItem(value: 'date', child: Text('按发行日期')),
                    DropdownMenuItem(value: 'num', child: Text('按番号')),
                    DropdownMenuItem(value: 'title', child: Text('按标题')),
                  ],
                  onChanged: (v) => setState(() => _sort = v ?? 'added'),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                for (final q in quicks)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(q[1]),
                      selected: _quick == q[0],
                      onSelected: (_) => setState(() => _quick = q[0]),
                    ),
                  ),
              ],
            ),
          ),
          if (_actor != null ||
              _genre != null ||
              _studio != null ||
              _series != null ||
              _year != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 8,
                  children: [
                    if (_actor != null)
                      InputChip(
                          label: Text('演员：$_actor'),
                          onDeleted: () => setState(() => _actor = null)),
                    if (_genre != null)
                      InputChip(
                          label: Text('类别：$_genre'),
                          onDeleted: () => setState(() => _genre = null)),
                    if (_studio != null)
                      InputChip(
                          label: Text('厂商：$_studio'),
                          onDeleted: () => setState(() => _studio = null)),
                    if (_series != null)
                      InputChip(
                          label: Text('系列：$_series'),
                          onDeleted: () => setState(() => _series = null)),
                    if (_year != null)
                      InputChip(
                          label: Text('年份：$_year'),
                          onDeleted: () => setState(() => _year = null)),
                  ],
                ),
              ),
            ),
          if (libStore.report != null && !libStore.scanning)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '上次扫描：${libStore.report!.dirs} 个文件夹，找到 ${libStore.report!.videos} 部（点右上角 📄 查看扫描报告）',
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ),
            ),
          if (libStore.scanning)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const LinearProgressIndicator(),
                  Text(libStore.scanMsg, style: const TextStyle(fontSize: 12)),
                ],
              ),
            ),
          if (imgfix.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: TextButton.icon(
                  onPressed: () => _fixImages(imgfix),
                  icon: const Icon(Icons.crop_portrait),
                  label: Text('修复图片 ${imgfix.length} 部（横版图改名并裁出竖版海报）'),
                ),
              ),
            ),
          if (fixable.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: TextButton.icon(
                  onPressed: () => _fix(fixable),
                  icon: const Icon(Icons.auto_fix_high),
                  label: Text('补刮当前列表中的 ${fixable.length} 部（未刮削 / 缺封面）'),
                ),
              ),
            ),
          if (missingStills.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: TextButton.icon(
                  onPressed: libStore.scanning
                      ? null
                      : () => widget.onRescrapeStills(missingStills),
                  icon: const Icon(Icons.photo_library_outlined),
                  label: Text('一键补刮剧照 ${missingStills.length} 部'),
                ),
              ),
            ),
          Expanded(
            child: libStore.folders.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('影视库还是空的，先添加存放影片的文件夹'),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: _manageFolders,
                          icon: const Icon(Icons.create_new_folder),
                          label: const Text('添加影片文件夹'),
                        ),
                      ],
                    ),
                  )
                : list.isEmpty
                    ? Center(
                        child: Text(libStore.scanning ? '正在扫描…' : '没有符合条件的影片'))
                    : (_grid
                        ? GridView.builder(
                            controller: _scrollCtl,
                            padding: const EdgeInsets.all(8),
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 190,
                              mainAxisExtent: 330,
                            ),
                            itemCount: pageItems.length,
                            itemBuilder: (_, i) => _card(pageItems[i]),
                          )
                        : ListView.builder(
                            controller: _scrollCtl,
                            itemCount: pageItems.length,
                            itemBuilder: (_, i) => _tile(pageItems[i]),
                          )),
          ),
          if (libStore.folders.isNotEmpty && list.isNotEmpty)
            _pagerBar(list.length, pg),
        ],
      ),
    );
  }
}

/// 分页计算。page 从 1 开始；size <= 0 表示不分页（全部显示）。
/// 页码越界会被修正；没有数据时也返回第 1 页，范围为空。
({int pages, int page, int start, int end}) paginate(
    int total, int page, int size) {
  if (size <= 0 || total <= 0) {
    return (pages: 1, page: 1, start: 0, end: total < 0 ? 0 : total);
  }
  final pages = (total + size - 1) ~/ size;
  final pg = page < 1 ? 1 : (page > pages ? pages : page);
  final start = (pg - 1) * size;
  final end = start + size > total ? total : start + size;
  return (pages: pages, page: pg, start: start, end: end);
}

/// 影视库翻页的键盘快捷键钩子（Ctrl+← / Ctrl+→），由影视库页面设置
void Function(int delta)? libPageHook;

/// 把字节数显示成 B / KB / MB / GB
String fmtSize(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = bytes.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return i == 0 ? '$bytes B' : '${v.toStringAsFixed(2)} ${units[i]}';
}

/// 剧照大图浏览：上一张 / 下一张（也可以用键盘 ← →），滚轮缩放
class _StillViewer extends StatefulWidget {
  final List<String> paths;
  final int initial;
  const _StillViewer({required this.paths, required this.initial});

  @override
  State<_StillViewer> createState() => _StillViewerState();
}

class _StillViewerState extends State<_StillViewer> {
  late int _i;

  @override
  void initState() {
    super.initState();
    _i = widget.initial;
  }

  void _go(int d) {
    final n = widget.paths.length;
    if (n == 0) return;
    setState(() => _i = (_i + d + n) % n);
  }

  Widget _arrow(IconData icon, String tip, VoidCallback onTap) {
    return Material(
      color: Colors.black54,
      shape: const CircleBorder(),
      child: IconButton(
        tooltip: tip,
        iconSize: 32,
        color: Colors.white,
        icon: Icon(icon),
        onPressed: onTap,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final n = widget.paths.length;
    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent) {
          if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
            _go(-1);
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
            _go(1);
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
      child: Dialog(
        insetPadding: const EdgeInsets.all(16),
        backgroundColor: Colors.black,
        child: SizedBox(
          width: size.width * 0.88,
          height: size.height * 0.86,
          child: Stack(
            children: [
              Positioned.fill(
                child: InteractiveViewer(
                  key: ValueKey(_i),
                  maxScale: 6,
                  child: Center(
                    child: _posterImage(widget.paths[_i], fit: BoxFit.contain),
                  ),
                ),
              ),
              if (n > 1)
                Positioned(
                  left: 8,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: _arrow(Icons.chevron_left, '上一张（←）', () => _go(-1)),
                  ),
                ),
              if (n > 1)
                Positioned(
                  right: 8,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: _arrow(Icons.chevron_right, '下一张（→）', () => _go(1)),
                  ),
                ),
              Positioned(
                top: 8,
                right: 8,
                child: _arrow(Icons.close, '关闭', () => Navigator.pop(context)),
              ),
              Positioned(
                bottom: 10,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text('${_i + 1} / $n',
                        style: const TextStyle(color: Colors.white)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class LibraryDetailPage extends StatefulWidget {
  final LibItem item;
  const LibraryDetailPage({super.key, required this.item});

  @override
  State<LibraryDetailPage> createState() => _LibraryDetailPageState();
}

class _LibraryDetailPageState extends State<LibraryDetailPage> {
  List<String> _stills = [];
  int? _size; // 视频文件大小（字节）
  final _stillCtl = ScrollController();

  @override
  void initState() {
    super.initState();
    libStore.addListener(_onStore);
    _loadStills();
    _loadSize();
  }

  @override
  void dispose() {
    libStore.removeListener(_onStore);
    _stillCtl.dispose();
    super.dispose();
  }

  void _onStore() {
    if (mounted) setState(() {});
  }

  Future<void> _loadStills() async {
    final it = widget.item;
    final out = <String>[];
    for (final d in [
      p.join(it.dir, 'extrafanart'),
      p.join(it.dir, '${it.stem}-extrafanart'),
    ]) {
      try {
        final dir = Directory(d);
        if (!await dir.exists()) continue;
        final files = <String>[];
        await for (final e in dir.list()) {
          if (e is File && kImgExts.contains(p.extension(e.path).toLowerCase())) {
            files.add(e.path);
          }
        }
        files.sort();
        out.addAll(files);
      } catch (_) {}
    }
    if (mounted) setState(() => _stills = out);
  }

  Future<void> _loadSize() async {
    try {
      final n = await File(widget.item.path).length();
      if (mounted) setState(() => _size = n);
    } catch (_) {}
  }

  void _openStill(int i) {
    showDialog(
      context: context,
      builder: (_) => _StillViewer(paths: _stills, initial: i),
    );
  }

  void _snack(String t) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _play() async {
    final it = widget.item;
    try {
      await _openFile(it.path);
      libStore.setSeen(it, true);
    } catch (e) {
      _snack('无法打开：${errText(e)}');
    }
  }

  Future<void> _showFolder() async {
    try {
      await _showInFolder(widget.item.path);
    } catch (e) {
      _snack('无法打开：${errText(e)}');
    }
  }

  Future<void> _editTitle() async {
    final it = widget.item;
    final c = TextEditingController(text: it.title);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('修改标题'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: c,
            autofocus: true,
            maxLines: 1,
            onSubmitted: (v) => Navigator.pop(ctx, v),
            decoration: const InputDecoration(border: OutlineInputBorder()),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, c.text),
              child: const Text('保存')),
        ],
      ),
    );
    if (v == null || v.trim().isEmpty || v.trim() == it.title) return;
    final err = await libStore.editTitle(it, v.trim());
    _snack(err ?? '标题已修改，并写回了 NFO');
  }

  Widget _info(String label, String value) {
    if (value.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
              width: 72,
              child: Text(label, style: const TextStyle(color: Colors.grey))),
          Expanded(child: SelectableText(value)),
        ],
      ),
    );
  }

  Widget _chips(String label, List<String> values, String kind) {
    if (values.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(color: Colors.grey)),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final v in values)
                ActionChip(
                  label: Text(v),
                  onPressed: () => Navigator.pop(context, (kind, v)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      BackKeys(child: _buildPage(context));

  Widget _buildPage(BuildContext context) {
    final it = widget.item;
    final big = it.fanart.isNotEmpty
        ? it.fanart
        : (it.legacy.isNotEmpty ? it.legacy : it.poster);
    return Scaffold(
      appBar: AppBar(
        title: Text(it.num.isEmpty ? it.title : it.num),
        actions: [
          IconButton(
            tooltip: libStore.isFav(it) ? '取消收藏' : '收藏',
            icon: Icon(
              libStore.isFav(it) ? Icons.favorite : Icons.favorite_border,
              color: libStore.isFav(it) ? Colors.redAccent : null,
            ),
            onPressed: () => libStore.toggleFav(it),
          ),
          IconButton(
            tooltip: libStore.isSeen(it) ? '标为未看' : '标为已看',
            icon: Icon(
              libStore.isSeen(it)
                  ? Icons.check_circle
                  : Icons.check_circle_outline,
              color: libStore.isSeen(it) ? Colors.green : null,
            ),
            onPressed: () => libStore.setSeen(it, !libStore.isSeen(it)),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (big.isNotEmpty)
            SizedBox(
              height: 340,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: _posterImage(big, fit: BoxFit.contain),
              ),
            ),
          const SizedBox(height: 12),
          SelectableText(it.title,
              style: Theme.of(context).textTheme.titleLarge),
          if (it.origTitle.isNotEmpty && it.origTitle != it.title)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: SelectableText(it.origTitle,
                  style: const TextStyle(color: Colors.grey)),
            ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _play,
                icon: const Icon(Icons.play_arrow),
                label: const Text('播放'),
              ),
              OutlinedButton.icon(
                onPressed: _showFolder,
                icon: const Icon(Icons.folder_open),
                label: const Text('打开所在文件夹'),
              ),
              OutlinedButton.icon(
                onPressed: () => Navigator.pop(context, ('rescrape', '')),
                icon: const Icon(Icons.refresh),
                label: const Text('重新刮削'),
              ),
              OutlinedButton.icon(
                onPressed: _editTitle,
                icon: const Icon(Icons.edit),
                label: const Text('修改标题'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _info('番号', it.num),
          _info('发行日期', it.date),
          _info('时长', it.runtime > 0 ? '${it.runtime} 分钟' : ''),
          _info('文件大小', _size == null ? '' : fmtSize(_size!)),
          _info('导演', it.director),
          _chips('演员', it.actors, 'actor'),
          _chips('类别', it.genres, 'genre'),
          _chips('厂商', it.studio.isEmpty ? [] : [it.studio], 'studio'),
          _chips('系列', it.series.isEmpty ? [] : [it.series], 'series'),
          if (it.tags.isNotEmpty) _info('标签', it.tags.join('、')),
          const SizedBox(height: 10),
          _info('文件', it.path),
          if (_stills.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text('剧照（${_stills.length}）',
                style: const TextStyle(color: Colors.grey)),
            const SizedBox(height: 6),
            SizedBox(
              height: 168,
              child: ScrollConfiguration(
                behavior: ScrollConfiguration.of(context).copyWith(
                  dragDevices: {
                    PointerDeviceKind.touch,
                    PointerDeviceKind.mouse,
                    PointerDeviceKind.trackpad,
                  },
                ),
                child: Scrollbar(
                  controller: _stillCtl,
                  thumbVisibility: true,
                  child: ListView.builder(
                    controller: _stillCtl,
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.only(bottom: 16),
                    itemCount: _stills.length,
                    itemBuilder: (_, i) => Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: GestureDetector(
                        onTap: () => _openStill(i),
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: _posterImage(_stills[i], cacheWidth: 400),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
