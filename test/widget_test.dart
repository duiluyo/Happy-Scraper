// ⚠️ 这个文件不要删。
//
// CI 用 `flutter create --platforms=android .` 补全安卓工程时，如果
// test/widget_test.dart 不存在，会生成 Flutter 模板自带的计数器示例——
// 那个文件里写死了 `MyApp()`，而本项目的根组件叫 `ScraperApp`，
// 结果就是 `flutter analyze` 报 `The name 'MyApp' isn't a class` 并让构建失败。
//
// 只要这个文件存在，`flutter create` 就会跳过它，模板那条脏数据也就不会出现。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_scraper/src/ui/home_page.dart';
import 'package:video_scraper/src/ui/subtitle_dialog.dart';

void main() {
  testWidgets('首页能渲染', (WidgetTester tester) async {
    // 直接渲染 HomePage（而不是 ScraperApp），避免测试环境去加载
    // window_manager 的原生插件；ScraperApp 只是给 HomePage 套了 MaterialApp。
    await tester.pumpWidget(const MaterialApp(home: HomePage()));
    await tester.pump();

    // 能建出 MaterialApp，说明主题、MaterialApp 装配这条链路是通的
    expect(find.byType(MaterialApp), findsOneWidget);
    // 首页真的挂上去了（不是白屏 / 不是异常占位）
    expect(find.byType(HomePage), findsOneWidget);
  });

  testWidgets('单独字幕刮削窗口能渲染，并从已选影片带入番号', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: SubtitleDialog(
        proxy: '',
        bases: const ['https://www.subtitlecat.com'],
        prefer: 'zh-CN',
        videoPaths: const ['/videos/SSIS-123-C.mp4'],
        initialDir: '/videos',
        canPickDir: true,
        onPickDir: () async => null,
        onSave: (bytes, name, dir) async => '$dir/$name',
      ),
    ));
    await tester.pump();

    expect(find.text('字幕刮削（独立）'), findsOneWidget);
    // 番号从文件名里解析出来，自动填进输入框
    expect(find.text('SSIS-123'), findsOneWidget);
    expect(find.text('搜索'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
