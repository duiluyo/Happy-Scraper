import 'package:path/path.dart' as p;

// ═══════════════════════ 番号识别 ═══════════════════════

const videoExts = {
  '.mp4', '.mkv', '.avi', '.wmv', '.mov', '.ts', '.m2ts',
  '.flv', '.rmvb', '.mpg', '.webm',
};

const _bannedPrefix = {
  'AVC', 'HEVC', 'AAC', 'FHD', 'UHD', 'WEB', 'BLURAY', 'HDTV', 'DVD',
  'CD', 'PART', 'DISC', 'HD', 'SD', 'DDP', 'DTS', 'EAC', 'AC', 'MP',
};

final _domainRe = RegExp(
    r'[A-Za-z0-9\-]+\.(?:com|net|org|cc|me|tv|xyz|top|vip|info|io|co|la|ru|app|club|site|fun)',
    caseSensitive: false);

/// 文件名后面跟着 -C / -U / -UC 之类的标记 → 中文字幕 / 无码
List<String> _flagTags(String tail) {
  final m = RegExp(r'^[-_ .]*(UC|C|U|UNCENSORED|LEAK|LEAKED)(?![A-Za-z])',
          caseSensitive: false)
      .firstMatch(tail);
  if (m == null) return [];
  final f = m.group(1)!.toUpperCase();
  return [
    if (f == 'C' || f == 'UC') '中文字幕',
    if (f == 'U' || f == 'UC' || f == 'UNCENSORED' || f.startsWith('LEAK'))
      '无码',
  ];
}

/// 返回 (番号, 标记)。支持：
///  - 普通番号 SSIS-123 / ssis00123 / HEYZO-1234
///  - FC2：FC2-PPV-1234567
///  - 日期型（一本道、加勒比等）：010123_001 / 010123-001
(String, List<String>)? _parseCode(String filename) {
  var base = p.basenameWithoutExtension(filename);
  base = base.replaceAll(_domainRe, ' '); // 去掉 xxx.com@ 之类的网址前缀

  final fc2 = RegExp(r'(?<![A-Za-z0-9])FC2[-_ ]?(?:PPV)?[-_ ]?(\d{5,8})(?!\d)',
          caseSensitive: false)
      .firstMatch(base);
  if (fc2 != null) {
    return ('FC2-PPV-${fc2.group(1)}', _flagTags(base.substring(fc2.end)));
  }

  final dated =
      RegExp(r'(?<!\d)(\d{6})([-_])(\d{2,4})(?!\d)').firstMatch(base);
  if (dated != null) {
    return (
      '${dated.group(1)}${dated.group(2)}${dated.group(3)}',
      _flagTags(base.substring(dated.end)),
    );
  }

  final re = RegExp(r'(?<![A-Za-z0-9])([A-Za-z]{2,6})[-_ ]?(\d{2,5})(?!\d)');
  for (final m in re.allMatches(base)) {
    final letters = m.group(1)!.toUpperCase();
    if (_bannedPrefix.contains(letters)) continue;
    final n = int.parse(m.group(2)!);
    return (
      '$letters-${n.toString().padLeft(3, '0')}',
      _flagTags(base.substring(m.end)),
    );
  }
  return null;
}

/// "[xxx] ssis00123 1080p.mp4" -> "SSIS-123"
String? extractCode(String filename) => _parseCode(filename)?.$1;

List<String> codeTags(String filename) => _parseCode(filename)?.$2 ?? [];

// ═══════════════════════ 数据模型 ═══════════════════════

/// 单个来源抓到的资料
class Partial {
  final String source;
  String url = '';
  String title = '';
  String date = '';
  String studio = '';
  String director = '';
  String series = '';
  int runtime = 0;
  List<String> genres = [];
  List<String> actors = [];
  List<String> covers = [];
  List<String> stills = [];
  Partial(this.source);
  bool get hasMeta => title.isNotEmpty;
}

/// 合并后的最终资料
class Movie {
  final String num;
  String title = '';
  String date = '';
  String studio = '';
  String director = '';
  String series = '';
  int runtime = 0;
  List<String> genres = [];
  List<String> actors = [];
  List<String> covers = [];
  List<String> sources = [];
  List<String> urls = [];
  List<String> stills = [];
  String titleZh = '';
  bool translated = false;
  Movie(this.num);
  String get displayTitle => titleZh.isNotEmpty ? titleZh : title;
}

void _union(List<String> to, List<String> from) {
  for (final x in from) {
    if (x.isNotEmpty && !to.contains(x)) to.add(x);
  }
}

/// 按来源优先级合并：单值字段取第一个非空；列表字段取并集
Movie mergeAll(String num, List<Partial> parts) {
  final m = Movie(num);
  for (final part in parts) {
    if (m.title.isEmpty) m.title = part.title;
    if (m.date.isEmpty) m.date = part.date;
    if (m.studio.isEmpty) m.studio = part.studio;
    if (m.director.isEmpty) m.director = part.director;
    if (m.series.isEmpty) m.series = part.series;
    if (m.runtime == 0) m.runtime = part.runtime;
    _union(m.genres, part.genres);
    _union(m.actors, part.actors);
    _union(m.covers, part.covers);
    if (m.stills.isEmpty && part.stills.isNotEmpty) m.stills = List.of(part.stills);
    if (part.hasMeta) m.sources.add(part.source);
    if (part.url.isNotEmpty) m.urls.add(part.url);
  }
  return m;
}
