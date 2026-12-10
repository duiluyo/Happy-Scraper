import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../net.dart';
import '../version.dart';

// ═══════════════════════ 连接测试 ═══════════════════════

class DiagCheck {
  final String name;
  final Future<(bool, String)> Function(Net net) run;
  DiagCheck(this.name, this.run);
}

/// 打开一个网页，判断能不能正常访问
Future<(bool, String)> pageCheck(Net net, String url,
    {Map<String, String>? extra}) async {
  if (url.trim().isEmpty) return (false, '没有填写网址');
  final r = await net.get(trimSlash(url), extra: extra);
  final body = decodeBody(r);
  if (looksBlocked(body)) {
    return (false, 'HTTP ${r.statusCode}，被 Cloudflare 拦截（可以试试代理）');
  }
  if (r.statusCode == 200) return (true, '页面正常');
  return (false, 'HTTP ${r.statusCode}');
}

class DiagDialog extends StatefulWidget {
  final List<DiagCheck> checks;
  final String proxy;
  const DiagDialog({super.key, required this.checks, required this.proxy});

  @override
  State<DiagDialog> createState() => _DiagDialogState();
}

class _DiagDialogState extends State<DiagDialog> {
  late final Net net;
  late List<int> state; // 0=测试中 1=正常 2=失败
  late List<String> detail;

  @override
  void initState() {
    super.initState();
    net = Net(widget.proxy, timeout: const Duration(seconds: 12), tries: 1);
    state = List.filled(widget.checks.length, 0);
    detail = List.filled(widget.checks.length, '测试中…');
    _runAll();
  }

  @override
  void dispose() {
    net.close();
    super.dispose();
  }

  Future<void> _runAll() async {
    if (mounted) {
      setState(() {
        state = List.filled(widget.checks.length, 0);
        detail = List.filled(widget.checks.length, '测试中…');
      });
    }
    await Future.wait([
      for (var i = 0; i < widget.checks.length; i++) _runOne(i),
    ]);
  }

  Future<void> _runOne(int i) async {
    final sw = Stopwatch()..start();
    try {
      final r =
          await widget.checks[i].run(net).timeout(const Duration(seconds: 20));
      final ms = sw.elapsedMilliseconds;
      if (!mounted) return;
      setState(() {
        state[i] = r.$1 ? 1 : 2;
        detail[i] = '${r.$2}（$ms 毫秒）';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        state[i] = 2;
        detail[i] = errText(e);
      });
    }
  }

  String _report() {
    final b = StringBuffer('连接测试 v$appVersion\n');
    for (var i = 0; i < widget.checks.length; i++) {
      final mark = state[i] == 1 ? '✓' : (state[i] == 2 ? '✗' : '…');
      b.writeln('$mark ${widget.checks[i].name}：${detail[i]}');
    }
    return b.toString();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('连接测试'),
      content: SizedBox(
        width: double.maxFinite,
        child: ListView(
          shrinkWrap: true,
          children: [
            for (var i = 0; i < widget.checks.length; i++)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: state[i] == 0
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(
                        state[i] == 1 ? Icons.check_circle : Icons.cancel,
                        color: state[i] == 1 ? Colors.green : Colors.red,
                      ),
                title: Text(widget.checks[i].name),
                subtitle: Text(detail[i]),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: _report()));
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('测试结果已复制')),
            );
          },
          child: const Text('复制结果'),
        ),
        TextButton(onPressed: _runAll, child: const Text('重新测试')),
        FilledButton(
            onPressed: () => Navigator.pop(context), child: const Text('关闭')),
      ],
    );
  }
}
