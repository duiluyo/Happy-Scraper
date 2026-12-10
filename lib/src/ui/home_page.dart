import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:smb_connect/smb_connect.dart' as smb;

import '../config.dart';
import '../fs.dart';
import '../images.dart';
import '../keepawake.dart';
import '../library.dart';
import '../models.dart';
import '../net.dart';
import '../organize.dart';
import '../scrapers.dart';
import '../subtitles.dart';
import '../translate.dart';
import '../version.dart';
import 'diag.dart';
import 'subtitle_dialog.dart';
import 'widgets.dart';
import 'package:flutter/foundation.dart' show compute;

import '../nfo.dart';
import 'library_page.dart';
import 'theme.dart';

// ═══════════════════════ 界面 ═══════════════════════

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final s = Cfg();
  final _javbusCtl = TextEditingController();
  final _javdbCtl = TextEditingController();
  final _javbusBkCtl = TextEditingController();
  final _javdbBkCtl = TextEditingController();
  final _subBkCtl = TextEditingController();
  final _proxyCtl = TextEditingController();
  final _subCtl = TextEditingController();
  final _smbHostCtl = TextEditingController();
  final _smbUserCtl = TextEditingController();
  final _smbPassCtl = TextEditingController();
  final _smbDomainCtl = TextEditingController();
  final _tplCtl = TextEditingController();
  final _logs = <String>[];
  static const _logMax = 3000; // 只保留最近 3000 行，避免大批量时内存无限涨
  Timer? _logTimer;
  bool _logDirty = false;
  final _scroll = ScrollController();
  bool _running = false;
  bool _cancel = false;
  int _done = 0;
  int _total = 0;
  final _failed = <_Fail>[];
  String _failKind = 'local';
  String _failReason = '';
  Map<String, dynamic>? _batch;
  int _undoCount = 0;
  final _cache = <String, Movie>{};
  final _coverCache = <String, Uint8List>{};
  int _tab = 0; // 电脑版：0=刮削 1=影视库
  String? _rootOverride; // 影视库补刮时，整理的根文件夹
  bool _recOn = true; // 是否记录生成的文件（影视库补刮时不记录）
  String? _selDir; // 已选择的影片文件夹
  String _selKind = 'local';
  List<String> _files = []; // 已选文件夹里的视频
  bool _scanning = false;

  @override
  void initState() {
    super.initState();
    _applyCtl();
    _loadCfg();
    _loadJournalInfo();
  }

  @override
  void dispose() {
    _javbusCtl.dispose();
    _javdbCtl.dispose();
    _javbusBkCtl.dispose();
    _javdbBkCtl.dispose();
    _subBkCtl.dispose();
    _proxyCtl.dispose();
    _subCtl.dispose();
    _smbHostCtl.dispose();
    _smbUserCtl.dispose();
    _smbPassCtl.dispose();
    _smbDomainCtl.dispose();
    _tplCtl.dispose();
    _scroll.dispose();
    _logTimer?.cancel();
    super.dispose();
  }

  void _applyCtl() {
    _javbusCtl.text = s.javbusUrl;
    _javdbCtl.text = s.javdbUrl;
    _javbusBkCtl.text = s.javbusBackups.join('\n');
    _javdbBkCtl.text = s.javdbBackups.join('\n');
    _subBkCtl.text = s.subBackups.join('\n');
    _proxyCtl.text = s.proxy;
    _subCtl.text = s.subUrl;
    _smbHostCtl.text = s.smbHost;
    _smbUserCtl.text = s.smbUser;
    _smbPassCtl.text = s.smbPass;
    _smbDomainCtl.text = s.smbDomain;
    _tplCtl.text = s.folderTpl;
  }

  Future<void> _loadCfg() async {
    try {
      final f = File(cfgPath);
      if (!f.existsSync()) return;
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      if (!mounted) return;
      s.load(j); // 副作用放在 setState 外面
      if (!Platform.isAndroid) s.source = 'local';
      themeNotifier.value = themeFromString(s.themeMode);
      setState(_applyCtl);
    } catch (_) {}
  }

  void _syncCfg() {
    s.javbusUrl = normalizeBase(_javbusCtl.text);
    s.javdbUrl = normalizeBase(_javdbCtl.text);
    s.javbusBackups = parseBaseLines(_javbusBkCtl.text);
    s.javdbBackups = parseBaseLines(_javdbBkCtl.text);
    s.subBackups = parseBaseLines(_subBkCtl.text);
    s.proxy = _proxyCtl.text.trim();
    s.subUrl = normalizeBase(_subCtl.text);
    s.smbHost = _smbHostCtl.text.trim();
    s.smbUser = _smbUserCtl.text.trim();
    s.smbPass = _smbPassCtl.text;
    s.smbDomain = _smbDomainCtl.text.trim();
    s.folderTpl = _tplCtl.text.trim().isEmpty ? '{番号}' : _tplCtl.text.trim();
    if (!Platform.isAndroid) s.source = 'local';
    resetActiveBases();
  }

  Future<void> _saveCfg() async {
    try {
      final f = File(cfgPath);
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode(s.toJson()));
    } catch (_) {}
  }

  /// 写一条日志。
  /// 原来是每条都 setState（刮 500 部就是 5000 次整页重建），
  /// 现在攒 80ms 合并刷新一次，滚动到底部也只在真正刷新后做。
  void _log(String t) {
    if (!mounted) return;
    _logs.add(t);
    if (_logs.length > _logMax) {
      _logs.removeRange(0, _logs.length - _logMax);
    }
    _logDirty = true;
    _logTimer ??= Timer(const Duration(milliseconds: 80), () {
      _logTimer = null;
      if (!mounted || !_logDirty) return;
      _logDirty = false;
      setState(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    });
  }

  Future<bool> _ensurePermission() async {
    if (!Platform.isAndroid) return true;
    if (await Permission.manageExternalStorage.isGranted) return true;
    var st = await Permission.manageExternalStorage.request();
    if (st.isGranted) return true;
    st = await Permission.storage.request();
    return st.isGranted;
  }

  Future<Partial?> _safe(String name, Future<Partial?> Function() f) async {
    try {
      final r = await f();
      if (r == null) _log('   · $name：没有这个番号');
      return r;
    } catch (e) {
      _log('   · $name：失败 ${errText(e)}');
      return null;
    }
  }

  /// 按设置并发刮削所有来源。
  /// 每个来源自带「主站失败自动换备用站」；DMM 页面打不开时仍用官方图床兜底封面。
  Future<List<Partial>> _scrapeAll(Net net, String num) async {
    final tasks = <Future<Partial?>>[];
    if (s.useJavbus) {
      tasks.add(_safe(
          'JavBus',
          () => withFailover('JavBus', s.javbusBases,
              (b) => scrapeJavbus(net, b, num), log: _log)));
    }
    if (s.useJavdb) {
      tasks.add(_safe(
          'JavDB',
          () => withFailover('JavDB', s.javdbBases,
              (b) => scrapeJavdb(net, b, num), log: _log)));
    }
    if (s.useJav321) {
      tasks.add(_safe(
          'Jav321',
          () => withFailover('Jav321', jav321Hosts,
              (b) => scrapeJav321(net, num, base: b), log: _log)));
    }
    // FC2 / 日期型番号不在 DMM 商品库里，跳过可以少发一次请求、少一条噪音日志
    if (s.useDmm && dmmCid(num) != null) {
      // 和其他源并发抓；DMM 在部分地区需要日本 IP，给一个较短的封顶时间，
      // 避免每部影片都在这里多等 25 秒。
      tasks.add(_safe(
          'DMM',
          () =>
              scrapeDmm(net, num).timeout(const Duration(seconds: 12))));
    }
    final got = (await Future.wait(tasks)).whereType<Partial>().toList();

    // 官方页面打不开（地区限制 / 超时）时，仍用按番号拼出的官方图床兜底
    if (s.useDmm &&
        dmmCid(num) != null &&
        !got.any((e) => e.source == 'DMM')) {
      final covers = dmmCovers(num);
      if (covers.isNotEmpty) got.add(Partial('DMM')..covers = covers);
    }
    return got;
  }

  /// kind: local=本机存储  smb=网络共享
  Future<Fs> _openFs(String kind) async {
    if (kind != 'smb') return LocalFs();
    final c = await smb.SmbConnect.connectAuth(
      host: s.smbHost,
      domain: s.smbDomain,
      username: s.smbUser,
      password: s.smbPass,
    ).timeout(const Duration(seconds: 20));
    return SmbFs(c);
  }

  Future<void> _loadJournalInfo() async {
    final all = await loadJournal();
    if (mounted) setState(() => _undoCount = all.length);
  }

  Map<String, dynamic> _newBatch(String label, String kind) => {
        'id': DateTime.now().toIso8601String(),
        'label': label,
        'fs': kind,
        'moves': [],
        'created': [],
        'dirs': [],
      };

  /// 记录本次生成的文件（撤销时会删除）
  void _rec(String path) {
    if (!_recOn) return;
    final c = _batch?['created'];
    if (c is List) c.add(path);
  }

  DateTime _lastJournalWrite = DateTime.fromMillisecondsSinceEpoch(0);

  /// 把当前批次写进撤销记录。
  /// 原来每成功一部就整份重写 journal.json（刮 500 部 = 500 次全量读写），
  /// 现在最多每 5 秒落盘一次，批次结束时用 force 强写一次。
  Future<void> _commitBatch({bool force = false}) async {
    final b = _batch;
    if (b == null) return;
    final has =
        (b['moves'] as List).isNotEmpty || (b['created'] as List).isNotEmpty;
    final all = await loadJournal();
    all.removeWhere((e) => e['id'] == b['id']);
    if (has) all.add(b);
    final now = DateTime.now();
    if (force || now.difference(_lastJournalWrite).inSeconds >= 5) {
      _lastJournalWrite = now;
      await saveJournal(all);
    }
    if (mounted) setState(() => _undoCount = all.length);
  }

  Future<void> _translateMovie(Net net, Movie m) async {
    if (m.translated) return;
    m.translated = true;
    if (m.title.isNotEmpty) {
      final t = await translateText(net, m.title, s.trLang,
          from: 'ja', log: _log);
      if (t != null) m.titleZh = t;
    }
    if (m.genres.isNotEmpty) {
      final g = await translateList(net, m.genres, s.trLang, log: _log);
      if (g != null) m.genres = g;
    }
  }

  /// 计算整理后的目标文件夹
  String _destDir(List<String> parts, String vpath) {
    final cur = p.dirname(vpath);
    final root = _rootOverride ??
        ((_selDir != null && _selKind == _failKind) ? _selDir : null);
    if (s.organizeBase == 'root' && root != null) {
      return p.joinAll([root, ...parts]);
    }
    if (tailMatches(cur, parts)) return cur; // 已经在对应文件夹里，不再套一层
    return p.joinAll([cur, ...parts]);
  }

  /// 设置里显示的模板示例
  String _tplExample() {
    final m = Movie('SSIS-123')
      ..title = '示例标题'
      ..date = '2021-05-01'
      ..studio = '示例厂商'
      ..series = '示例系列'
      ..director = '示例导演'
      ..actors = ['示例演员'];
    final tpl = _tplCtl.text.trim().isEmpty ? '{番号}' : _tplCtl.text.trim();
    return folderPartsFor(m, tpl, 'SSIS-123').join('/');
  }

  List<DiagCheck> _buildChecks() {
    final checks = <DiagCheck>[];
    final px = s.proxy.trim();
    if (px.isNotEmpty) {
      checks.add(DiagCheck('代理 $px', (net) async {
        // 填成 socks:// 时代理服务本身是通的，但本软件只会按 HTTP 代理使用，
        // 端口能连上会给出"正常"的错觉，这里直接点明。
        if (net.proxyHint != null) return (false, net.proxyHint!);
        final hp = px
            .replaceFirst(RegExp(r'^[a-zA-Z]+://'), '')
            .replaceAll(RegExp(r'/+$'), '');
        final i = hp.lastIndexOf(':');
        if (i <= 0) return (false, '格式不对，应该是 地址:端口');
        final port = int.tryParse(hp.substring(i + 1));
        if (port == null) return (false, '端口不是数字');
        final sock = await Socket.connect(hp.substring(0, i), port,
            timeout: const Duration(seconds: 4));
        sock.destroy();
        return (true, '代理端口可以连接');
      }));
    }
    /// 依次试主站和前两个备用站，报告第一个能用的
    Future<(bool, String)> checkBases(
        Net net, List<String> bases, Map<String, String> extra) async {
      final errs = <String>[];
      for (final b in bases.take(2)) {
        try {
          final r = await pageCheck(net, b, extra: extra);
          if (r.$1) {
            return (
              true,
              '可用：$b${bases.length > 1 ? '（已配置 ${bases.length} 个站点）' : ''}'
            );
          }
          errs.add('$b：${r.$2}');
        } catch (e) {
          errs.add('$b：${errText(e)}');
        }
      }
      return (false, '前 2 个站点都不可用：${errs.join('；')}');
    }

    if (s.useJavbus) {
      checks.add(DiagCheck(
          'JavBus / 备用站',
          (net) => checkBases(net, s.javbusBases,
              {'Cookie': 'existmag=all; age=verified; dv=1'})));
    }
    if (s.useJavdb) {
      checks.add(DiagCheck(
          'JavDB / 备用站',
          (net) => checkBases(
              net, s.javdbBases, {'Cookie': 'over18=1; locale=zh'})));
    }
    if (s.useJav321) {
      checks.add(DiagCheck('Jav321', (net) => pageCheck(net, jav321Host)));
    }
    if (s.useDmm || s.downloadCover) {
      checks.add(DiagCheck('DMM 封面图床', (net) async {
        final r = await net.get(
            'https://awsimgsrc.dmm.co.jp/pics_dig/digital/video/ssis00001/ssis00001pl.jpg');
        if (r.statusCode == 200) return (true, '可以访问，图片正常');
        if (r.statusCode == 404) return (true, '服务器可以访问（测试图片不存在，不影响使用）');
        return (false, 'HTTP ${r.statusCode}');
      }));
    }
    if (s.translate) {
      checks.add(DiagCheck('翻译（谷歌）', (net) async {
        final t = await googleTr(net, 'こんにちは', s.trLang, 'ja');
        if (t == null || t.trim().isEmpty) return (false, '没有返回结果');
        return (true, '翻译正常：こんにちは → ${t.trim()}');
      }));
    }
    if (s.downloadSub) {
      checks.add(DiagCheck(
          '字幕站 / 备用站', (net) => checkBases(net, s.subBases, const {})));
    }
    if (Platform.isAndroid && s.smbHost.isNotEmpty) {
      checks.add(DiagCheck('网络共享 ${s.smbHost}', (net) async {
        final fs = await _openFs('smb');
        try {
          final shares = await fs.list('/');
          return (true, '连接成功，找到 ${shares.length} 个共享');
        } finally {
          await fs.close();
        }
      }));
    }
    return checks;
  }

  void _openDiag() {
    _syncCfg();
    final checks = _buildChecks();
    showDialog(
      context: context,
      builder: (_) => DiagDialog(checks: checks, proxy: s.proxy),
    );
  }

  /// 修复图片：把横版图改名为 -fanart，并裁出竖版海报（不联网，可撤销）
  Future<void> _runFixImages() async {
    final root = _selDir;
    if (_running || _scanning || root == null) return;
    _syncCfg();
    final kind = _selKind;
    setState(() {
      _running = true;
      _cancel = false;
      _done = 0;
      _total = 0;
      _logs.clear();
      _failed.clear();
    });
    _log('影片刮削器 v$appVersion');
    _log('🖼 修复图片：$root');

    final Fs fsys;
    try {
      if (kind == 'smb') _log('🔌 正在连接 ${s.smbHost} …');
      fsys = await _openFs(kind);
    } catch (e) {
      _log('❌ 连接失败：${errText(e)}');
      if (mounted) setState(() => _running = false);
      return;
    }
    _failKind = kind;
    final batch = _newBatch(
        '修复图片 ${DateTime.now().toString().substring(0, 16)}  ${p.basename(root)}',
        kind);
    _batch = batch;

    final files = List<String>.of(_files);
    if (mounted) setState(() => _total = files.length);
    _log('共 ${files.length} 个视频文件');

    var ok = 0, skip = 0, fail = 0;
    for (final path in files) {
      if (_cancel) {
        _log('⏹ 已停止');
        break;
      }
      try {
        final r = await fixImages(fsys, path,
            moves: batch['moves'] as List, created: batch['created'] as List);
        if (r == 0) {
          ok++;
          _log('✅ ${p.basename(path)}：已修复');
        } else if (r == 1) {
          skip++;
        } else {
          fail++;
          _log('⚠️ ${p.basename(path)}：没有可用的图片或图片已损坏');
        }
      } catch (e) {
        fail++;
        _log('❌ ${p.basename(path)}：${errText(e)}');
      }
      if (mounted) setState(() => _done++);
      await Future<void>.delayed(Duration.zero);
    }
    await _commitBatch(force: true);
    _batch = null;
    await fsys.close();
    _log('🎉 完成：已修复 $ok，无需处理 $skip，失败/无图 $fail'
        '${ok > 0 ? '（可点右上角 ↩ 撤销）' : ''}');
    if (mounted) setState(() => _running = false);
    if (!Platform.isAndroid) unawaited(libStore.rescan());
  }

  /// 影视库专用：只补刮缺失的剧照，不覆盖 NFO / 封面 / 字幕，也不移动视频。
  Future<void> _rescrapeLibraryStills(List<LibItem> list) async {
    if (_running || _scanning || list.isEmpty) return;
    _syncCfg();
    setState(() {
      _tab = 0;
      _running = true;
      _cancel = false;
      _done = 0;
      _total = list.length;
      _logs.clear();
      _failed.clear();
    });

    _log('影片刮削器 v$appVersion');
    _log('🖼️ 开始为 ${list.length} 部缺少剧照的影片补刮（仅下载剧照）');
    if (!s.useJavbus && !s.useJavdb) {
      _log('❌ 请至少在设置中启用一个刮削源（JavBus / JavDB / Jav321 / DMM）。');
      if (mounted) setState(() => _running = false);
      return;
    }

    final net = Net(s.proxy);
    final fs = LocalFs();
    _cache.clear();
    var ok = 0, fail = 0;
    try {
      for (final it in list) {
        if (_cancel) {
          _log('⏹ 已停止');
          break;
        }
        final num = it.num.isNotEmpty ? it.num : (extractCode(it.path) ?? '');
        if (num.isEmpty) {
          fail++;
          _log('❌ ${it.stem}：无法识别番号');
          if (mounted) setState(() => _done++);
          continue;
        }

        _log('🔎 $num（${p.basename(it.path)}）');
        try {
          final parts = await _scrapeAll(net, num);
          final movie = mergeAll(num, parts);

          if (movie.stills.isEmpty) {
            fail++;
            _log('   ✖ 已启用的刮削源没有提供剧照');
          } else {
            // 保持原有保存规则：影片独立文件夹用 extrafanart；
            // 未独立整理的影片用「视频文件名-extrafanart」。
            final folderParts =
                folderPartsFor(movie, s.folderTpl, it.stem);
            final ownFolder = tailMatches(it.dir, folderParts);
            final stillDir = ownFolder
                ? p.join(it.dir, 'extrafanart')
                : p.join(it.dir, '${it.stem}-extrafanart');

            final count = await downloadStills(
              net,
              fs,
              movie.stills,
              stillDir,
              s.stillsMax,
              (path) => _log('   ✓ 已保存：${p.basename(path)}'),
            );
            if (count > 0) {
              ok++;
              _log('   ✅ 成功下载 $count 张剧照');
            } else {
              fail++;
              _log('   ✖ 没有成功下载剧照（可能是图片源失效或网络问题）');
            }
          }
        } catch (e) {
          fail++;
          _log('   ❌ 补刮失败：${errText(e)}');
        }

        if (mounted) setState(() => _done++);
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    } finally {
      net.close();
      await fs.close();
    }

    await libStore.rescan();
    _log('🎉 剧照补刮结束：成功 $ok 部，失败 $fail 部');
    if (mounted) setState(() => _running = false);
  }

  /// 影视库里的「补刮 / 重新刮削」：对选中的影片重新刮削（覆盖已有 NFO 和封面）
  Future<void> _rescrapeLibrary(List<LibItem> list) async {
    if (_running || _scanning || list.isEmpty) return;
    _syncCfg();
    setState(() {
      _tab = 0; // 切到刮削页面，方便看进度
      _running = true;
      _cancel = false;
      _done = 0;
      _total = list.length;
      _logs.clear();
      _failed.clear();
    });
    _log('影片刮削器 v$appVersion');
    _log('📚 从影视库重新刮削 ${list.length} 部影片（会覆盖已有 NFO 和封面）');

    final fsys = LocalFs();
    _failKind = 'local';
    _cache.clear();
    _coverCache.clear();
    _batch = _newBatch(
        '影视库补刮 ${DateTime.now().toString().substring(0, 16)}', 'local');
    _recOn = false; // 覆盖了原有文件，撤销时不要删除它们
    final net = Net(s.proxy);
    var ok = 0, fail = 0;
    try {
      for (final it in list) {
        if (_cancel) {
          _log('⏹ 已停止');
          break;
        }
        _rootOverride = libStore.folders.firstWhere(
            (f) => p.equals(f, it.dir) || p.isWithin(f, it.path),
            orElse: () => it.dir);
        var code = 2;
        _failReason = '';
        try {
          code = await _processOne(net, fsys, it.path,
              forceNum: it.num.isNotEmpty ? it.num : null, overwrite: true);
        } catch (e) {
          _failReason = errText(e);
          _log('❌ 出错：$_failReason');
        }
        if (code == 0) {
          ok++;
        } else {
          fail++;
          _failed.add(_Fail(it.path, _failReason.isEmpty ? '失败' : _failReason));
        }
        if (_batch != null && code == 0) await _commitBatch();
        if (mounted) setState(() => _done++);
        await Future.delayed(const Duration(milliseconds: 1500));
      }
    } finally {
      net.close();
      _rootOverride = null;
      _recOn = true;
    }
    await _commitBatch(force: true);
    _batch = null;
    _log('🎉 完成：成功 $ok，失败 $fail'
        '${_failed.isNotEmpty ? '（可点下方按钮手动输入番号重试）' : ''}');
    if (mounted) setState(() => _running = f
