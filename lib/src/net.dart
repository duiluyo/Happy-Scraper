import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

// ═══════════════════════ 网络 ═══════════════════════

const _ua = 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';

class Net {
  late final http.Client _client;
  final Duration timeout;
  final int tries;

  Net(String proxy,
      {this.timeout = const Duration(seconds: 25), this.tries = 2}) {
    final hc = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    final px = proxy
        .trim()
        .replaceFirst(RegExp(r'^[a-zA-Z]+://'), '')
        .replaceAll(RegExp(r'/+$'), '');
    if (px.isNotEmpty) {
      proxyHint = px.toLowerCase().startsWith('socks')
          ? '地址看起来是 SOCKS 代理，本软件只支持 HTTP 代理；'
              '请填 Clash / V2Ray 的 HTTP 端口（一般也是 7890）'
          : null;
      hc.findProxy = (uri) => 'PROXY $px';
    }
    _client = IOClient(hc);
  }

  /// 代理地址格式有问题时给出的说明（「测试连接」会显示）
  String? proxyHint;

  void close() => _client.close();

  Map<String, String> _headers(Uri uri, Map<String, String>? extra) =>
      <String, String>{
        'User-Agent': _ua,
        'Accept-Language': 'zh-CN,zh;q=0.9,ja;q=0.8,en;q=0.7',
        'Referer': '${uri.scheme}://${uri.host}/',
        if (extra != null) ...extra,
      };

  Future<http.Response> get(String url, {Map<String, String>? extra}) {
    final uri = Uri.parse(url);
    return _retry(() => _client.get(uri, headers: _headers(uri, extra)));
  }

  /// 表单 POST（部分站点只接受表单搜索，例如 Jav321）
  Future<http.Response> post(String url,
      {Map<String, String>? form, Map<String, String>? extra}) {
    final uri = Uri.parse(url);
    return _retry(() => _client.post(
          uri,
          headers: _headers(uri, {
            'Content-Type': 'application/x-www-form-urlencoded',
            if (extra != null) ...extra,
          }),
          body: form,
        ));
  }

  Future<http.Response> _retry(Future<http.Response> Function() send) async {
    Object? last;
    StackTrace? lastStack;
    for (var i = 0; i < tries; i++) {
      try {
        return await send().timeout(timeout);
      } catch (e, st) {
        last = e;
        lastStack = st;
        // 两次尝试之间退避一下：立刻重发对限流站点没用，还更容易被封
        if (i + 1 < tries) {
          await Future<void>.delayed(Duration(milliseconds: 400 * (i + 1)));
        }
      }
    }
    // 保留原始堆栈：裸 throw 会把调用栈丢掉，排查时只剩下一个 message
    Error.throwWithStackTrace(last!, lastStack ?? StackTrace.current);
  }
}

String decodeBody(http.Response r) =>
    utf8.decode(r.bodyBytes, allowMalformed: true);

/// 判断返回的页面是不是「被 Cloudflare 之类的防护页拦了」
/// 只用关键词，不追求完备——命中就提示用户换镜像或开代理。
bool looksBlocked(String body) {
  final s = body.length > 20000 ? body.substring(0, 20000) : body;
  const keys = [
    'Just a moment',
    'cf-browser-verification',
    'cf-chl',
    'Attention Required',
    'Enable JavaScript and cookies to continue',
    'Checking your browser before accessing',
    'Ray ID',
    'Access denied',
  ];
  final low = s.toLowerCase();
  for (final k in keys) {
    if (low.contains(k.toLowerCase())) return true;
  }
  return false;
}

String trimSlash(String s) => s.trim().replaceAll(RegExp(r'/+$'), '');

/// 刮削过程里"可预期"的错误：HTTP 状态不对、被 Cloudflare 拦了、页面结构变了……
///
/// 以前这些地方都是 `throw '字符串'`。抛字符串会丢掉调用栈，也没法按类型区分，
/// 上层只能靠 `toString()` 猜。`toString()` 保持返回原文，所以日志输出不变。
class ScrapeException implements Exception {
  final String message;
  const ScrapeException(this.message);

  @override
  String toString() => message;
}

String errText(Object e) {
  if (e is ScrapeException) return e.message;
  if (e is TimeoutException) return '超时（网络慢，或需要代理）';
  if (e is SocketException || e is http.ClientException) {
    return '连接失败（可能需要代理）';
  }
  final s = e.toString();
  return s.length > 80 ? '${s.substring(0, 80)}…' : s;
}

// ═══════════════════════ 备用站点自动切换 ═══════════════════════

/// 本次运行中每个源当前可用的地址。主站挂了换到备用站后，
/// 后面的影片直接走备用站，不再每部都先等主站超时。
final Map<String, String> _activeBases = {};

/// 开始新一次批处理时清空（用户可能刚改了网址）
void resetActiveBases() => _activeBases.clear();

String? activeBaseOf(String name) => _activeBases[name];

/// 依次尝试 主站 → 备用站，返回第一个成功的结果。
///
/// - `run` 返回 `null`：站点本身正常，只是没有这个番号 → 直接结束，
///   不再试备用站（否则每个查不到的番号都要多发几倍请求）。
/// - `run` 抛异常：视为站点不可用（连不上 / 被拦截 / HTTP 错误），换下一个。
///
/// 换站和全部失败的提示都会写进日志，方便用户知道该换哪个镜像。
Future<T?> withFailover<T>(
  String name,
  List<String> bases,
  Future<T?> Function(String base) run, {
  void Function(String msg)? log,
  Duration perSiteTimeout = const Duration(seconds: 15),
  int maxSites = 4,
}) async {
  final list = <String>[];
  final seen = <String>{};
  final active = _activeBases[name];
  if (active != null && active.isNotEmpty && seen.add(active)) {
    list.add(active);
  }
  for (final raw in bases) {
    final b = trimSlash(raw);
    if (b.isNotEmpty && seen.add(b)) list.add(b);
  }
  if (list.isEmpty) {
    throw ScrapeException('$name 没有配置任何网址');
  }

  Object? last;
  for (var i = 0; i < list.length && i < maxSites; i++) {
    final base = list[i];
    try {
      // 每个站点最多等这么久：主站被墙时不会让整批任务卡在一个源上
      final r = await run(base).timeout(perSiteTimeout);
      if (i > 0) log?.call('   · $name 已切换到备用站：$base');
      _activeBases[name] = base;
      return r;
    } catch (e) {
      last = e;
      final next = i + 1 < list.length ? list[i + 1] : null;
      log?.call('   · $name 不可用（${errText(e)}）'
          '${next != null ? '，尝试备用站 $next' : ''}');
    }
  }
  if (last != null) {
    if (last is ScrapeException) throw last;
    throw ScrapeException('$name 全部站点都不可用：${errText(last)}');
  }
  return null;
}
