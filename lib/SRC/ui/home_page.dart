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
    if (mounted) setState(() => _running = false);
    unawaited(libStore.rescan());
  }

  /// 返回 0=成功 1=跳过 2=失败
  Future<int> _processOne(Net net, Fs fs, String vpath,
      {String? forceNum, bool dry = false, bool overwrite = false}) async {
    final name = p.basename(vpath);
    final stem = p.basenameWithoutExtension(vpath);
    var base = p.withoutExtension(vpath);

    if (s.skipExisting && !overwrite && await fs.exists('$base.nfo')) {
      _log('⏭ 已有 NFO，跳过：$name');
      return 1;
    }
    final num = forceNum ?? extractCode(name);
    if (num == null) {
      _failReason = '未识别番号';
      _log('❓ 未识别番号：$name');
      return 2;
    }
    _log('🔎 $num   ($name)');

    final Movie m;
    final cached = _cache[num];
    if (cached != null) {
      _log('   · 本次已查询过这个番号，直接复用资料');
      m = cached;
    } else {
      final got = await _scrapeAll(net, num);
      if (!got.any((e) => e.hasMeta)) {
        _failReason = '所有来源都没查到';
        _log('   ✖ 所有来源都没查到资料');
        return 2;
      }
      m = mergeAll(num, got);
      _cache[num] = m;
    }
    final tags = codeTags(name);

    if (s.translate) await _translateMovie(net, m);

    // 试运行：只预览，不改动任何文件
    final parts = folderPartsFor(m, s.folderTpl, stem);
    if (dry) {
      final dest = _destDir(parts, vpath);
      final where = !s.organize
          ? '不整理'
          : (p.equals(p.dirname(vpath), dest)
              ? '已在正确的文件夹里'
              : '将移动到 ${parts.join('/')}/');
      final will = [
        'NFO',
        if (s.downloadCover) '封面',
        if (s.downloadStills) '剧照(${m.stills.length})',
        if (s.downloadSub) '字幕',
      ].join('+');
      _log('📋 ${m.displayTitle}\n   来源：${m.sources.join(' + ')}\n'
          '   $where；将生成：$will');
      return 0;
    }

    // 整理：新建文件夹，把视频和同名附属文件移进去
    var organized = '';
    if (s.organize) {
      final destDir = _destDir(parts, vpath);
      try {
        final moved = await organizeInto(fs, vpath, destDir,
            moves: _batch?['moves'] as List?,
            newDirs: _batch?['dirs'] as List?);
        base = p.withoutExtension(moved);
        organized = parts.join('/');
      } catch (e) {
        _log('   ⚠️ 整理失败：${errText(e)}（资料仍保存在原位置）');
      }
    }

    var coverOk = false;
    if (s.downloadCover && m.covers.isNotEmpty) {
      var bytes = _coverCache[num];
      if (bytes == null) {
        final res = await fetchCover(net, m.covers, _log);
        if (res != null) {
          bytes = res.$1;
          if (_coverCache.length >= 20) {
            _coverCache.remove(_coverCache.keys.first);
          }
          _coverCache[num] = bytes;
        }
      }
      if (bytes != null) {
        final poster = await compute(makePoster, bytes);
        await fs.writeBytes('$base-poster.jpg', poster ?? bytes);
        await fs.writeBytes('$base-fanart.jpg', bytes);
        _rec('$base-poster.jpg');
        _rec('$base-fanart.jpg');
        coverOk = true;
      }
    }

    var stillsNote = '';
    if (s.downloadStills) {
      if (m.stills.isEmpty) {
        stillsNote = '剧照：无';
      } else {
        try {
          final parent = p.dirname(base);
          final own = organized.isNotEmpty || tailMatches(parent, parts);
          final dir = own
              ? p.join(parent, 'extrafanart')
              : p.join(parent, '$stem-extrafanart');
          final existed = await fs.exists(dir);
          final n = await downloadStills(
              net, fs, m.stills, dir, s.stillsMax, _rec);
          if (!existed && n > 0) {
            (_batch?['dirs'] as List?)?.add(dir);
          }
          stillsNote = '剧照：$n 张';
        } catch (e) {
          _log('   · 剧照失败：${errText(e)}');
          stillsNote = '剧照：✗';
        }
      }
    }

    await fs.writeBytes('$base.nfo', utf8.encode(buildNfo(m, tags)));
    _rec('$base.nfo');

    var subNote = '';
    if (s.downloadSub) {
      if (await hasSubtitle(fs, base)) {
        subNote = '字幕：已有';
      } else {
        try {
          final sub = await fetchSubtitle(net, s.subBases, num, _log, prefer: s.subLang);
          if (sub != null) {
            await fs.writeBytes('$base.${sub.$2}.srt', sub.$1);
            _rec('$base.${sub.$2}.srt');
            subNote = '字幕：✓';
          } else {
            subNote = '字幕：✗';
          }
        } catch (e) {
          _log('   · 字幕：失败 ${errText(e)}');
          subNote = '字幕：✗';
        }
      }
    }

    final tail = [
      '来源：${m.sources.join(' + ')}',
      '封面：${s.downloadCover ? (coverOk ? '✓' : '✗') : '未开启'}',
      if (stillsNote.isNotEmpty) stillsNote,
      if (s.translate) '翻译：${m.titleZh.isNotEmpty ? '✓' : '✗'}',
      if (organized.isNotEmpty) '📁 $organized/',
      if (subNote.isNotEmpty) subNote,
      if (tags.isNotEmpty) '🏷 ${tags.join('/')}',
    ].join('   ');
    final orig = (m.titleZh.isNotEmpty && m.titleZh != m.title)
        ? '\n   原题：${m.title}'
        : '';
    _log('✅ ${m.displayTitle}$orig\n   $tail');
    return 0;
  }

  /// 只下载字幕（不刮削、不移动文件）。返回 0=成功 1=跳过 2=失败
  Future<int> _subOne(Net net, Fs fs, String vpath) async {
    final name = p.basename(vpath);
    final base = p.withoutExtension(vpath);
    if (await hasSubtitle(fs, base)) {
      _log('⏭ 已有字幕，跳过：$name');
      return 1;
    }
    final num = extractCode(name);
    if (num == null) {
      _failReason = '未识别番号';
      _log('❓ 未识别番号：$name');
      return 2;
    }
    _log('🔎 $num   ($name)');
    try {
      final sub = await fetchSubtitle(net, s.subBases, num, _log, prefer: s.subLang);
      if (sub == null) {
        _failReason = '没有找到字幕';
        _log('   ✖ 没有找到字幕');
        return 2;
      }
      final out = '$base.${sub.$2}.srt';
      await fs.writeBytes(out, sub.$1);
      _log('✅ 字幕已保存：${p.basename(out)}');
      return 0;
    } catch (e) {
      _failReason = errText(e);
      _log('   ✖ 字幕失败：$_failReason');
      return 2;
    }
  }

  /// 第一步：选择影片文件夹，并扫描里面的视频
  Future<void> _pickFolder() async {
    if (_running || _scanning) return;
    _syncCfg();
    final kind = s.source;
    final granted = await _ensurePermission();
    if (kind == 'local' && !granted) {
      _log('❌ 没有获得「所有文件访问权限」。请在系统设置里给本应用开启后重试。');
      return;
    }
    await _saveCfg();
    setState(() => _scanning = true);

    Fs? fs;
    String? dir;
    var files = <String>[];
    try {
      if (kind == 'smb') {
        if (s.smbHost.isEmpty) {
          _log('❌ 请先在设置里填写 SMB 服务器地址、用户名和密码');
        } else {
          _log('🔌 正在连接 ${s.smbHost} …');
          final conn = await _openFs('smb');
          fs = conn;
          if (mounted) {
            dir = await showDialog<String>(
              context: context,
              barrierDismissible: false,
              builder: (_) => RemoteDirPicker(fs: conn, initial: s.smbPath),
            );
          }
          if (dir != null) {
            s.smbPath = dir;
            await _saveCfg();
          }
        }
      } else {
        fs = LocalFs();
        dir = await FilePicker.platform
            .getDirectoryPath(dialogTitle: '选择存放影片的文件夹');
      }
      if (dir != null && fs != null) {
        if (mounted) setState(() => _logs.clear());
        _log('📂 正在扫描：$dir');
        files = await scanVideos(fs, dir);
      }
    } catch (e) {
      _log('❌ ${kind == 'smb' ? '连接失败' : '出错'}：${errText(e)}');
      dir = null;
    } finally {
      await fs?.close();
    }
    if (!mounted) return;
    setState(() {
      _scanning = false;
      if (dir != null) {
        _selDir = dir;
        _selKind = kind;
        _files = files;
        _failed.clear();
        _done = 0;
        _total = 0;
      }
    });
    if (dir != null) {
      _log(files.isEmpty
          ? '已选择：$dir\n这个文件夹里没有找到视频文件'
          : '已选择：$dir\n找到 ${files.length} 个视频文件，请在下方选择要执行的操作');
    }
  }

  /// 重新扫描已选文件夹（文件被整理或移动后，列表会随之更新）
  Future<void> _rescan() async {
    final root = _selDir;
    if (root == null || _running || _scanning) return;
    _syncCfg();
    setState(() => _scanning = true);
    Fs? fs;
    try {
      fs = await _openFs(_selKind);
      final fresh = await scanVideos(fs, root);
      if (mounted) setState(() => _files = fresh);
    } catch (e) {
      _log('❌ 重新扫描失败：${errText(e)}');
    } finally {
      await fs?.close();
      if (mounted) setState(() => _scanning = false);
    }
  }

  /// 第二步：对已选择的文件夹执行操作（刮削 / 试运行 / 只下载字幕）
  Future<void> _run({bool subsOnly = false, bool dry = false}) async {
    final root = _selDir;
    if (_running || _scanning || root == null) return;
    _syncCfg();
    final kind = _selKind;
    await _saveCfg();

    setState(() {
      _running = true;
      _cancel = false;
      _done = 0;
      _total = 0;
      _logs.clear();
      _failed.clear();
    });
    _log('影片刮削器 v$appVersion');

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
    _cache.clear();
    _coverCache.clear();
    _batch = (subsOnly || dry)
        ? null
        : _newBatch(
            '${DateTime.now().toString().substring(0, 16)}  ${p.basename(root)}',
            kind);

    _log('📂 $root'
        '${subsOnly ? '（只下载字幕）' : dry ? '（试运行，不会改动任何文件）' : ''}');
    if (Platform.isAndroid && s.keepAwake) unawaited(keepAwake(true));

    final files = List<String>.of(_files);
    if (mounted) setState(() => _total = files.length);
    _log('共 ${files.length} 个视频文件');

    final net = Net(s.proxy);
    var ok = 0, skip = 0, fail = 0;
    try {
      for (final path in files) {
        if (_cancel) {
          _log('⏹ 已停止');
          break;
        }
        var code = 2;
        _failReason = '';
        try {
          code = subsOnly
              ? await _subOne(net, fsys, path)
              : await _processOne(net, fsys, path, dry: dry);
        } catch (e) {
          _failReason = errText(e);
          _log('❌ 出错：$_failReason');
        }
        if (code == 0) ok++;
        if (code == 1) skip++;
        if (code == 2) {
          fail++;
          if (!subsOnly && !dry) {
            _failed.add(_Fail(path, _failReason.isEmpty ? '失败' : _failReason));
          }
        }
        if (_batch != null && code == 0) await _commitBatch();
        if (mounted) setState(() => _done++);
        if (code != 1) await Future.delayed(const Duration(milliseconds: 1500));
      }
    } finally {
      net.close();
      unawaited(keepAwake(false));
    }
    await _commitBatch(force: true);
    _batch = null;

    // 整理后文件位置会变，重新扫描一遍，保证下次操作的列表是最新的
    var fresh = files;
    if (!dry && !subsOnly) {
      try {
        fresh = await scanVideos(fsys, root);
      } catch (_) {}
    }
    await fsys.close();

    if (!Platform.isAndroid &&
        s.autoLibrary &&
        !dry &&
        !subsOnly &&
        kind == 'local' &&
        ok > 0) {
      final added = await libStore.addFolder(root);
      unawaited(libStore.rescan());
      if (added) _log('📚 已把这个文件夹加入影视库');
    }

    _log('${dry ? '📋 试运行结束' : '🎉 完成'}：'
        '成功 $ok，跳过 $skip，失败/未识别 $fail'
        '${_failed.isNotEmpty ? '（可点下方按钮手动输入番号重试）' : ''}');
    if (mounted) {
      setState(() {
        _files = fresh;
        _running = false;
      });
    }
  }

  /// 撤销上一次整理：文件移回原位，删除那次生成的 NFO/封面/剧照/字幕
  Future<void> _undoLast() async {
    if (_running) return;
    final all = await loadJournal();
    if (all.isEmpty) {
      _log('没有可撤销的整理记录');
      if (mounted) setState(() => _undoCount = 0);
      return;
    }
    final b = all.last;
    final kind = (b['fs'] as String?) ?? 'local';
    final moves = (b['moves'] as List)
        .map((e) => (e as List).cast<String>())
        .toList();
    final created = (b['created'] as List).cast<String>();
    final dirs = (b['dirs'] as List).cast<String>();
    if (!mounted) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('撤销上次整理？'),
        content: Text('${b['label']}'
            '${kind == 'smb' ? '（网络共享）' : ''}\n\n'
            '将把 ${moves.length} 个文件移回原来的位置，'
            '并删除这次生成的 ${created.length} 个 NFO / 封面 / 剧照 / 字幕文件。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('撤销')),
        ],
      ),
    );
    if (yes != true) return;

    _syncCfg();
    setState(() => _running = true);
    _log('↩ 开始撤销：${b['label']}');
    Fs? fs;
    try {
      fs = await _openFs(kind);
      final f = fs;

      // ① 先把文件移回原位。
      //    顺序很重要：不能先删生成的 NFO / 封面 / 字幕，否则一旦移回失败，
      //    就会留下「元数据已经没了、视频还在整理后的文件夹里」的半损坏状态。
      final pending = <List<String>>[];
      var back = 0;
      for (final mv in moves.reversed) {
        final from = mv[0], to = mv[1];
        try {
          if (!await f.exists(to) || await f.exists(from)) {
            pending.add(mv);
            continue;
          }
          await f.mkdirs(p.dirname(from));
          await f.move(to, from);
          back++;
        } catch (e) {
          pending.add(mv);
          _log('   ⚠️ ${p.basename(to)} 无法移回：${errText(e)}');
        }
      }

      // ② 只有全部移回成功，才清理这次生成的文件和新建的空文件夹
      if (pending.isEmpty) {
        for (final c in created) {
          try {
            if (await f.exists(c)) await f.delete(c);
          } catch (_) {}
        }
        for (final d in dirs.reversed) {
          try {
            if (await f.exists(d) && (await f.list(d)).isEmpty) {
              await f.delete(d);
            }
          } catch (_) {}
        }
        all.removeLast();
      } else {
        // ③ 有文件没移回：保留这条记录，只把还没移回的部分留下。
        //    created / dirs 原样保留——这次一个生成物都不删，等下一次
        //    （全部移回成功的那次）再统一清理，避免留下对不上号的孤儿文件。
        all[all.length - 1] = <String, dynamic>{
          ...b,
          'label': '${b['label']}（未完成，还有 ${pending.length} 个文件没移回）',
          'moves': pending.reversed.toList(),
          'created': created,
          'dirs': dirs,
        };
      }
      await saveJournal(all);
      if (_selDir != null && _selKind == kind) {
        try {
          final fresh = await scanVideos(f, _selDir!);
          if (mounted) setState(() => _files = fresh);
        } catch (_) {}
      }
      if (pending.isEmpty) {
        _log('↩ 已撤销：移回 $back 个文件');
      } else {
        _log('↩ 部分撤销：移回 $back 个文件，${pending.length} 个没法移回'
            '（已不在原处，或原位置已有同名文件）。\n'
            '   记录已保留，排除问题后再点一次 ↩ 撤销即可继续。');
      }
      if (mounted) setState(() => _undoCount = all.length);
    } catch (e) {
      _log('❌ 撤销失败：${errText(e)}');
    } finally {
      await fs?.close();
      if (mounted) setState(() => _running = false);
    }
  }

  /// 对失败的单个文件，手动指定番号后重试
  Future<void> _retryOne(_Fail f, String input) async {
    if (_running) return;
    final num = extractCode(input) ?? input.trim().toUpperCase();
    if (num.isEmpty) return;
    _syncCfg();
    setState(() {
      _running = true;
      _cancel = false;
    });
    _batch = _newBatch('手动处理 ${p.basename(f.path)}', _failKind);
    Fs? fs;
    final net = Net(s.proxy);
    var code = 2;
    try {
      fs = await _openFs(_failKind);
      code = await _processOne(net, fs, f.path, forceNum: num, overwrite: true);
      if (code == 0 && _selDir != null && _selKind == _failKind) {
        try {
          final fresh = await scanVideos(fs, _selDir!);
          if (mounted) setState(() => _files = fresh);
        } catch (_) {}
      }
    } catch (e) {
      _log('❌ 出错：${errText(e)}');
    } finally {
      net.close();
      await fs?.close();
    }
    await _commitBatch(force: true);
    _batch = null;
    if (mounted) {
      setState(() {
        if (code == 0) _failed.remove(f);
        _running = false;
      });
    }
  }

  Future<String?> _askNum(BuildContext ctx, _Fail f) {
    final c = TextEditingController(text: extractCode(p.basename(f.path)) ?? '');
    return showDialog<String>(
      context: ctx,
      builder: (dctx) => AlertDialog(
        title: const Text('输入番号'),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          onSubmitted: (v) => Navigator.pop(dctx, v),
          decoration: const InputDecoration(
            hintText: '例如 MVSD-696',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dctx),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(dctx, c.text),
              child: const Text('开始刮削')),
        ],
      ),
    );
  }

  void _openFailed() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('点一下文件，手动输入番号后重试')),
            for (final f in _failed)
              ListTile(
                title: Text(p.basename(f.path),
                    maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text(f.reason),
                trailing: const Icon(Icons.edit),
                onTap: () async {
                  final text = await _askNum(ctx, f);
                  if (text == null || text.trim().isEmpty) return;
                  if (ctx.mounted) Navigator.pop(ctx);
                  unawaited(_retryOne(f, text));
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _title(String t) => Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 6),
        child: Text(t, style: const TextStyle(fontWeight: FontWeight.bold)),
      );

  Widget _field(TextEditingController c, String label,
          {bool secret = false,
          ValueChanged<String>? onChanged,
          int maxLines = 1}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: TextField(
          controller: c,
          obscureText: secret,
          onChanged: onChanged,
          maxLines: maxLines,
          minLines: maxLines > 1 ? 3 : 1,
          decoration: InputDecoration(
            labelText: label,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        ),
      );

  /// 单独的字幕刮削：输入番号 → 列出候选 → 选择下载，不改动视频和 NFO
  void _openSubtitleDialog() {
    _syncCfg();
    // 没选文件夹时按本机处理：SMB 还没连上，不应该往服务器路径里写
    final kind = _selDir == null ? 'local' : _selKind;
    final isSmb = kind == 'smb';
    final dir = _selDir ?? p.join(dataDir, '字幕');
    showDialog<void>(
      context: context,
      builder: (_) => SubtitleDialog(
        proxy: s.proxy,
        bases: s.subBases,
        prefer: s.subLang,
        videoPaths: _files,
        initialDir: dir,
        canPickDir: !isSmb,
        onPickDir: () async {
          if (isSmb) return null;
          return FilePicker.platform.getDirectoryPath(dialogTitle: '选择字幕保存目录');
        },
        onSave: (bytes, name, dest) async {
          if (kind == 'local' && !await _ensurePermission()) {
            throw const ScrapeException('没有获得「所有文件访问权限」');
          }
          final fs = await _openFs(kind);
          try {
            await fs.mkdirs(dest);
            final path = p.join(dest, name);
            await fs.writeBytes(path, bytes);
            return path;
          } finally {
            await fs.close();
          }
        },
      ),
    );
  }

  void _openSettings() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setM) => Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 8,
            bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: _openDiag,
                    icon: const Icon(Icons.network_check),
                    label: const Text('测试连接'),
                  ),
                ),
                _title('外观'),
                SegmentedButton<ThemeMode>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                        value: ThemeMode.system, label: Text('跟随系统')),
                    ButtonSegment(value: ThemeMode.light, label: Text('浅色')),
                    ButtonSegment(value: ThemeMode.dark, label: Text('夜间')),
                  ],
                  selected: {themeNotifier.value},
                  onSelectionChanged: (v) {
                    setM(() {
                      themeNotifier.value = v.first;
                      s.themeMode = themeToString(v.first);
                    });
                    _syncCfg();
                    _saveCfg();
                  },
                ),
                _title('刮削源（可多选，结果会合并）'),
                Wrap(
                  spacing: 8,
                  children: [
                    FilterChip(
                      label: const Text('JavBus'),
                      selected: s.useJavbus,
                      onSelected: (v) => setM(() => s.useJavbus = v),
                    ),
                    FilterChip(
                      label: const Text('JavDB'),
                      selected: s.useJavdb,
                      onSelected: (v) => setM(() => s.useJavdb = v),
                    ),
                    FilterChip(
                      label: const Text('Jav321'),
                      selected: s.useJav321,
                      onSelected: (v) => setM(() => s.useJav321 = v),
                    ),
                    FilterChip(
                      label: const Text('DMM 资料+封面'),
                      selected: s.useDmm,
                      onSelected: (v) => setM(() => s.useDmm = v),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _field(_javbusCtl, 'JavBus 主站网址'),
                _field(_javbusBkCtl, 'JavBus 备用网址（每行一个，失效自动切换）',
                    maxLines: 3),
                _field(_javdbCtl, 'JavDB 主站网址'),
                _field(_javdbBkCtl, 'JavDB 备用网址（每行一个，失效自动切换）',
                    maxLines: 3),
                _field(_proxyCtl, 'HTTP 代理（可留空），如 127.0.0.1:7890'),
                if (Platform.isAndroid) ...[
                _title('网络共享（SMB）：NAS / 电脑共享文件夹'),
                const Text(
                  '在主界面选择「网络共享」后，就能直接刮削 NAS 或电脑共享出来的视频。'
                  '支持 SMB1 / SMB2.0 / SMB2.1。',
                  style: TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 8),
                _field(_smbHostCtl, '服务器地址，如 192.168.1.100'),
                _field(_smbUserCtl, '用户名（匿名共享可填 guest）'),
                _field(_smbPassCtl, '密码', secret: true),
                _field(_smbDomainCtl, '域 / 工作组（一般留空）'),
                ],
                _title('整理'),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('刮削成功后整理到文件夹'),
                  subtitle: const Text('新建文件夹，把视频和资料一起移进去'),
                  value: s.organize,
                  onChanged: (v) => setM(() => s.organize = v),
                ),
                if (s.organize) ...[
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final pr in const [
                        ['番号', '{番号}'],
                        ['番号+标题', '{番号} {标题}'],
                        ['原文件名', '{原文件名}'],
                        ['演员/番号', '{演员}/{番号}'],
                        ['演员/番号+标题', '{演员}/{番号} {标题}'],
                      ])
                        ChoiceChip(
                          label: Text(pr[0]),
                          selected: _tplCtl.text.trim() == pr[1],
                          onSelected: (_) => setM(() => _tplCtl.text = pr[1]),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  _field(_tplCtl, '文件夹命名模板', onChanged: (_) => setM(() {})),
                  Text(
                    '可用：{番号} {标题} {原标题} {演员} {年份} {日期} {厂商} {系列} {导演} {原文件名}\n'
                    '用 / 表示多层文件夹，例如 {演员}/{番号}（按演员分类）。'
                    '演员超过 3 位归入「多人作品」。\n'
                    '示例结果：${_tplExample()}',
                    style: const TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('整理在视频所在文件夹'),
                        selected: s.organizeBase != 'root',
                        onSelected: (_) =>
                            setM(() => s.organizeBase = 'here'),
                      ),
                      ChoiceChip(
                        label: const Text('整理到所选根文件夹'),
                        selected: s.organizeBase == 'root',
                        onSelected: (_) =>
                            setM(() => s.organizeBase = 'root'),
                      ),
                    ],
                  ),
                  const Text(
                    '按演员分类时建议选「所选根文件夹」，不同子文件夹里的影片会统一归到一起。',
                    style: TextStyle(fontSize: 12),
                  ),
                ],
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('已有 NFO 的视频跳过'),
                  value: s.skipExisting,
                  onChanged: (v) => setM(() => s.skipExisting = v),
                ),
                if (!Platform.isAndroid)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('刮削后自动加入影视库'),
                  subtitle: const Text('刮削成功后，把这个文件夹加入影视库并刷新'),
                  value: s.autoLibrary,
                  onChanged: (v) => setM(() => s.autoLibrary = v),
                ),
                if (Platform.isAndroid)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('处理时保持屏幕常亮'),
                  subtitle: const Text('批量处理时防止息屏后被系统中断'),
                  value: s.keepAwake,
                  onChanged: (v) => setM(() => s.keepAwake = v),
                ),
                _title('图片'),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('下载封面'),
                  value: s.downloadCover,
                  onChanged: (v) => setM(() => s.downloadCover = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('下载剧照'),
                  subtitle: const Text('保存到 extrafanart 文件夹，Emby / Kodi 可当背景'),
                  value: s.downloadStills,
                  onChanged: (v) => setM(() => s.downloadStills = v),
                ),
                if (s.downloadStills)
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final n in const [5, 10, 20, 0])
                        ChoiceChip(
                          label: Text(n == 0 ? '全部' : '最多 $n 张'),
                          selected: s.stillsMax == n,
                          onSelected: (_) => setM(() => s.stillsMax = n),
                        ),
                    ],
                  ),
                _title('翻译'),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('翻译标题和类别'),
                  subtitle: const Text('原标题保留在 NFO 的 originaltitle 里；需要能访问谷歌翻译，可配合代理'),
                  value: s.translate,
                  onChanged: (v) => setM(() => s.translate = v),
                ),
                if (s.translate)
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final l in const [
                        ['zh-CN', '简体中文'],
                        ['zh-TW', '繁體中文'],
                        ['en', 'English'],
                      ])
                        ChoiceChip(
                          label: Text(l[1]),
                          selected: s.trLang == l[0],
                          onSelected: (_) => setM(() => s.trLang = l[0]),
                        ),
                    ],
                  ),
                _title('字幕'),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('刮削时自动下载字幕'),
                  subtitle: const Text('按下面的语言偏好自动挑一条；也可以单独刮削'),
                  value: s.downloadSub,
                  onChanged: (v) => setM(() => s.downloadSub = v),
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final l in const [
                      ['zh-CN', '简体中文'],
                      ['zh-TW', '繁体中文'],
                      ['en', 'English'],
                      ['any', '不限'],
                    ])
                      ChoiceChip(
                        label: Text(l[1]),
                        selected: s.subLang == l[0],
                        onSelected: (_) => setM(() => s.subLang = l[0]),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                _field(_subCtl, '字幕站主网址'),
                _field(_subBkCtl, '字幕站备用网址（每行一个，失效自动切换）',
                    maxLines: 3),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _openSubtitleDialog,
                    icon: const Icon(Icons.subtitles),
                    label: const Text('单独刮削字幕（输入番号，挑选后下载）'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      _syncCfg();
      _saveCfg();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (Platform.isAndroid) return _buildScrape(context);
    return _withShortcuts(Scaffold(
      body: Row(
        children: [
          NavigationRail(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            labelType: NavigationRailLabelType.all,
            destinations: const [
              NavigationRailDestination(
                icon: Icon(Icons.auto_fix_high),
                label: Text('刮削'),
              ),
              NavigationRailDestination(
                icon: Icon(Icons.video_library),
                label: Text('影视库'),
              ),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: IndexedStack(
              index: _tab,
              children: [
                _buildScrape(context),
                LibraryPage(
                  onRescrape: _rescrapeLibrary,
                  onRescrapeStills: _rescrapeLibraryStills,
                  onJournalChanged: _loadJournalInfo,
                ),
              ],
            ),
          ),
        ],
      ),
    ));
  }

  /// 电脑版快捷键：Ctrl+1 / Ctrl+2 切换页面，Ctrl+F 搜索，F5 / Ctrl+R 重新扫描影视库
  Widget _withShortcuts(Widget child) {
    void rescan() {
      if (_tab == 1) libStore.rescan();
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.digit1, control: true): () =>
            setState(() => _tab = 0),
        const SingleActivator(LogicalKeyboardKey.digit2, control: true): () =>
            setState(() => _tab = 1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft, control: true): () {
          if (_tab == 1) libPageHook?.call(-1);
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight, control: true): () {
          if (_tab == 1) libPageHook?.call(1);
        },
        const SingleActivator(LogicalKeyboardKey.f5): rescan,
        const SingleActivator(LogicalKeyboardKey.keyR, control: true): rescan,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
          setState(() => _tab = 1);
          WidgetsBinding.instance.addPostFrameCallback(
              (_) => libSearchFocus.requestFocus());
        },
      },
      child: Focus(autofocus: true, child: child),
    );
  }

  Widget _buildScrape(BuildContext context) {
    final busy = _running || _scanning;
    final canRun = !busy && _selDir != null && _files.isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: const Text('影片刮削器 v$appVersion'),
        actions: [
          IconButton(
            tooltip: '字幕刮削（单独）',
            icon: const Icon(Icons.subtitles_outlined),
            onPressed: busy ? null : _openSubtitleDialog,
          ),
          IconButton(
            tooltip: '测试连接',
            icon: const Icon(Icons.network_check),
            onPressed: busy ? null : _openDiag,
          ),
          IconButton(
            tooltip: '撤销上次整理',
            icon: const Icon(Icons.undo),
            onPressed: (busy || _undoCount == 0) ? null : _undoLast,
          ),
          IconButton(
            tooltip: '复制日志',
            icon: const Icon(Icons.copy),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: _logs.join('\n')));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('日志已复制')),
              );
            },
          ),
          IconButton(
            tooltip: '设置',
            icon: const Icon(Icons.settings),
            onPressed: busy ? null : _openSettings,
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            if (Platform.isAndroid)
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: 'local',
                    label: Text('本机存储'),
                    icon: Icon(Icons.phone_android),
                  ),
                  ButtonSegment(
                    value: 'smb',
                    label: Text('网络共享'),
                    icon: Icon(Icons.dns),
                  ),
                ],
                selected: {s.source},
                onSelectionChanged: busy
                    ? null
                    : (v) {
                        setState(() {
                          s.source = v.first;
                          // 换了来源，之前选的文件夹就不适用了
                          if (_selDir != null && _selKind != s.source) {
                            _selDir = null;
                            _files = [];
                            _failed.clear();
                          }
                        });
                        _saveCfg();
                      },
              ),
            ),
            const SizedBox(height: 8),
            Card(
              margin: EdgeInsets.zero,
              child: ListTile(
                leading: const Icon(Icons.folder_open),
                title: Text(
                  _selDir ?? '① 选择影片文件夹',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(_scanning
                    ? '正在扫描…'
                    : _selDir == null
                        ? '先选文件夹，再选择下面的操作'
                        : (_files.isEmpty
                            ? '没有找到视频文件，点这里重新选择'
                            : '找到 ${_files.length} 个视频　（点这里更换文件夹）')),
                trailing: _selDir == null
                    ? null
                    : IconButton(
                        tooltip: '重新扫描',
                        icon: const Icon(Icons.refresh),
                        onPressed: busy ? null : _rescan,
                      ),
                onTap: busy ? null : _pickFolder,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: canRun ? () => _run() : null,
                    icon: const Icon(Icons.play_arrow),
                    label: Text(_running ? '处理中…' : '② 开始刮削'),
                  ),
                ),
                if (_running) ...[
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: () => setState(() => _cancel = true),
                    child: const Text('停止'),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: canRun ? () => _run(dry: true) : null,
                    icon: const Icon(Icons.visibility),
                    label: const Text('试运行预览'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: canRun ? () => _run(subsOnly: true) : null,
                    icon: const Icon(Icons.subtitles),
                    label: const Text('只下载字幕'),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: canRun ? _runFixImages : null,
                  icon: const Icon(Icons.crop_portrait),
                  label: const Text('修复图片（横版图改名并裁出海报）'),
                ),
              ),
            ),
            if (_failed.isNotEmpty && !busy)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _openFailed,
                    icon: const Icon(Icons.edit_note),
                    label: Text('手动处理失败的 ${_failed.length} 个'),
                  ),
                ),
              ),
            if (_running || _total > 0) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: _total == 0 ? null : _done / _total,
              ),
              const SizedBox(height: 4),
              Text('$_done / $_total'),
            ],
            const SizedBox(height: 8),
            Expanded(
              child: SelectionArea(
                child: ListView.builder(
                  controller: _scroll,
                  itemCount: _logs.length,
                  itemBuilder: (_, i) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(_logs[i], style: const TextStyle(fontSize: 13)),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 失败的文件（可以手动输入番号重试）
class _Fail {
  final String path;
  final String reason;
  _Fail(this.path, this.reason);
}
