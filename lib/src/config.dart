import 'dart:io';

import 'package:path/path.dart' as p;

/// 设置与撤销记录的保存位置：安卓在手机根目录，电脑在 %APPDATA%\影片刮削器
final String dataDir = Platform.isAndroid
    ? '/storage/emulated/0/刮削器'
    : p.join(
        Platform.environment['APPDATA'] ??
            Platform.environment['HOME'] ??
            Directory.systemTemp.path,
        '影片刮削器');

final String cfgPath = p.join(dataDir, 'config.json');

// ═══════════════════════ 备用站点 ═══════════════════════
//
// 这些站点经常换域名 / 被墙。主站连不上时自动按顺序切换，
// 换到能用的那个之后，本次运行内后续请求直接用它，不再重复试主站。

const javbusMirrors = <String>[
  'https://www.javbus.com',
  'https://javbus.com',
  'https://www.busjav.com',
  'https://www.javbus.us',
  'https://www.javbus.co',
];

const javdbMirrors = <String>[
  'https://javdb.com',
  'https://javdb007.com',
  'https://javdb365.com',
  'https://javdb522.com',
  'https://javdb573.com',
  'https://jdforrepam.com',
];

const subMirrors = <String>[
  'https://www.subtitlecat.com',
  'https://subtitlecat.com',
  'https://www.subtitlecat.org',
  'https://subtitlecat.org',
];

/// 把用户填的地址补成 https:// 开头，并去掉结尾的 /
String normalizeBase(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return '';
  if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(s)) {
    s = 'https://$s';
  }
  return s.replaceAll(RegExp(r'/+$'), '');
}

/// 主站 + 备用站，去重、补协议头、忽略空行
List<String> mergeBases(String primary, List<String> backups) {
  final out = <String>[];
  for (final raw in [primary, ...backups]) {
    final b = normalizeBase(raw);
    if (b.isNotEmpty && !out.contains(b)) out.add(b);
  }
  return out;
}

/// 把多行文本拆成地址列表（设置页里每行一个）
List<String> parseBaseLines(String text) => text
    .split(RegExp(r'[\r\n,;]+'))
    .map((e) => normalizeBase(e))
    .where((e) => e.isNotEmpty)
    .toList();

class Cfg {
  String javbusUrl = 'https://www.javbus.com';
  String javdbUrl = 'https://javdb.com';
  List<String> javbusBackups = List.of(javbusMirrors);
  List<String> javdbBackups = List.of(javdbMirrors);
  String proxy = '';
  bool useJavbus = true;
  bool useJavdb = true;
  bool useJav321 = true;
  bool useDmm = true;
  bool skipExisting = true;
  bool downloadCover = true;
  bool organize = true;
  String folderMode = 'num';
  bool downloadSub = false;
  String subUrl = 'https://www.subtitlecat.com';
  List<String> subBackups = List.of(subMirrors);

  /// 字幕语言偏好：zh-CN=简体中文 zh-TW=繁体中文 en=English any=不限
  String subLang = 'zh-CN';
  String themeMode = 'system';
  bool keepAwake = true;
  String source = 'local'; // local=本机 smb=网络共享
  String smbHost = '';
  String smbUser = '';
  String smbPass = '';
  String smbDomain = '';
  String smbPath = '';
  bool downloadStills = false;
  int stillsMax = 10;
  bool translate = false;
  String trLang = 'zh-CN';
  String folderTpl = '{番号}'; // 文件夹命名模板
  String organizeBase = 'here'; // here=视频所在文件夹  root=所选根文件夹
  bool autoLibrary = true; // 电脑版：刮削后自动加入影视库

  List<String> get javbusBases => mergeBases(javbusUrl, javbusBackups);
  List<String> get javdbBases => mergeBases(javdbUrl, javdbBackups);
  List<String> get subBases => mergeBases(subUrl, subBackups);

  Map<String, dynamic> toJson() => {
        'javbusUrl': javbusUrl,
        'javdbUrl': javdbUrl,
        'javbusBackups': javbusBackups,
        'javdbBackups': javdbBackups,
        'proxy': proxy,
        'useJavbus': useJavbus,
        'useJavdb': useJavdb,
        'useJav321': useJav321,
        'useDmm': useDmm,
        'skipExisting': skipExisting,
        'downloadCover': downloadCover,
        'organize': organize,
        'folderMode': folderMode,
        'downloadSub': downloadSub,
        'subUrl': subUrl,
        'subBackups': subBackups,
        'subLang': subLang,
        'themeMode': themeMode,
        'keepAwake': keepAwake,
        'source': source,
        'smbHost': smbHost,
        'smbUser': smbUser,
        'smbPass': smbPass,
        'smbDomain': smbDomain,
        'smbPath': smbPath,
        'downloadStills': downloadStills,
        'stillsMax': stillsMax,
        'translate': translate,
        'trLang': trLang,
        'folderTpl': folderTpl,
        'organizeBase': organizeBase,
        'autoLibrary': autoLibrary,
      };

  /// 读配置时逐字段容错。
  /// 以前是 `(j['x'] ?? d) as String`，只要有一个字段类型不对（用户手改过、
  /// 旧版本写成了 10.0 之类）就会抛异常，而调用方 catch 之后整份配置回退默认，
  /// 用户填的镜像地址、代理、SMB 密码全部丢失且没有任何提示。
  void load(Map<String, dynamic> j) {
    String str(String k, String d) {
      final v = j[k];
      if (v is String) return v;
      if (v == null) return d;
      return v.toString();
    }

    bool flag(String k, bool d) {
      final v = j[k];
      if (v is bool) return v;
      if (v is num) return v != 0;
      if (v is String) return v.toLowerCase() == 'true' || v == '1';
      return d;
    }

    int intVal(String k, int d) {
      final v = j[k];
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v.trim()) ?? d;
      return d;
    }

    /// 新版本存数组，旧版本 / 手改的可能是多行字符串
    List<String> listVal(String k, List<String> d) {
      final v = j[k];
      if (v is List) {
        final out = <String>[];
        for (final e in v) {
          if (e == null) continue;
          final s = normalizeBase(e.toString());
          if (s.isNotEmpty && !out.contains(s)) out.add(s);
        }
        return out;
      }
      if (v is String) {
        // 字段存在但内容是空的：尊重用户「不要备用站」的选择
        return parseBaseLines(v);
      }
      return d;
    }

    javbusUrl = normalizeBase(str('javbusUrl', javbusUrl));
    javdbUrl = normalizeBase(str('javdbUrl', javdbUrl));
    javbusBackups = listVal('javbusBackups', javbusBackups);
    javdbBackups = listVal('javdbBackups', javdbBackups);
    proxy = str('proxy', proxy);
    useJavbus = flag('useJavbus', useJavbus);
    useJavdb = flag('useJavdb', useJavdb);
    useJav321 = flag('useJav321', useJav321);
    useDmm = flag('useDmm', useDmm);
    skipExisting = flag('skipExisting', skipExisting);
    downloadCover = flag('downloadCover', downloadCover);
    organize = flag('organize', organize);
    folderMode = str('folderMode', folderMode);
    downloadSub = flag('downloadSub', downloadSub);
    subUrl = normalizeBase(str('subUrl', subUrl));
    subBackups = listVal('subBackups', subBackups);
    final sl = str('subLang', subLang);
    subLang = const {'zh-CN', 'zh-TW', 'en', 'any'}.contains(sl) ? sl : 'zh-CN';
    themeMode = str('themeMode', themeMode);
    keepAwake = flag('keepAwake', keepAwake);
    source = str('source', source);
    smbHost = str('smbHost', smbHost);
    smbUser = str('smbUser', smbUser);
    smbPass = str('smbPass', smbPass);
    smbDomain = str('smbDomain', smbDomain);
    smbPath = str('smbPath', smbPath);
    downloadStills = flag('downloadStills', downloadStills);
    stillsMax = intVal('stillsMax', stillsMax);
    translate = flag('translate', translate);
    trLang = str('trLang', trLang);
    organizeBase = str('organizeBase', organizeBase);
    if (j['folderTpl'] is String && (j['folderTpl'] as String).isNotEmpty) {
      folderTpl = j['folderTpl'] as String;
    } else {
      // 兼容旧版本的三种固定命名方式
      final fm = j['folderMode'];
      if (fm == 'numTitle') folderTpl = '{番号} {标题}';
      if (fm == 'orig') folderTpl = '{原文件名}';
    }
    autoLibrary = flag('autoLibrary', autoLibrary);
  }
}
