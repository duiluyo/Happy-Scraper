import 'package:flutter_test/flutter_test.dart';
import 'package:video_scraper/src/config.dart';
import 'package:video_scraper/src/net.dart';
import 'package:video_scraper/src/subtitles.dart';

void main() {
  group('备用站点', () {
    test('主站失败后自动切换，并在本次运行内记住可用站点', () async {
      resetActiveBases();
      final calls = <String>[];
      Future<String?> run(String b) async {
        calls.add(b);
        if (b.contains('primary')) throw const ScrapeException('连不上');
        return 'ok';
      }

      final r = await withFailover<String>(
        '测试源',
        ['https://primary.test', 'https://backup.test'],
        run,
      );
      expect(r, 'ok');
      expect(calls, ['https://primary.test', 'https://backup.test']);
      expect(activeBaseOf('测试源'), 'https://backup.test');

      // 第二次直接从可用的备用站开始，不再先等主站超时
      calls.clear();
      final r2 = await withFailover<String>(
        '测试源',
        ['https://primary.test', 'https://backup.test'],
        run,
      );
      expect(r2, 'ok');
      expect(calls, ['https://backup.test']);
      resetActiveBases();
    });

    test('站点正常但没有这个番号（null）时不浪费请求试备用站', () async {
      resetActiveBases();
      final calls = <String>[];
      final r = await withFailover<String>(
        '测试源2',
        ['https://a.test', 'https://b.test'],
        (b) async {
          calls.add(b);
          return null;
        },
      );
      expect(r, isNull);
      expect(calls, ['https://a.test']);
      resetActiveBases();
    });

    test('全部站点都失败时抛出可读异常', () async {
      resetActiveBases();
      await expectLater(
        withFailover<String>(
          '测试源3',
          ['https://a.test', 'https://b.test'],
          (b) async => throw const ScrapeException('被拦截'),
        ),
        throwsA(isA<ScrapeException>()),
      );
      resetActiveBases();
    });

    test('地址去重、补 https、忽略空行', () {
      final list = mergeBases('javbus.com', [
        'https://javbus.com/',
        'https://www.javbus.com',
        ' ',
      ]);
      expect(list, ['https://javbus.com', 'https://www.javbus.com']);
      expect(parseBaseLines('a.com\n\nhttps://b.com, c.com'),
          ['https://a.com', 'https://b.com', 'https://c.com']);
    });
  });

  group('字幕语言偏好', () {
    test('简体优先时简体排在繁体前面', () {
      final list = [
        'zh-TW',
        'zh-CN',
        'en',
        ''
      ]..sort((a, b) => langScore(b, 'zh-CN').compareTo(langScore(a, 'zh-CN')));
      expect(list.first, 'zh-CN');
      expect(list[1], 'zh-TW');
    });

    test('繁体优先时繁体排第一', () {
      final list = [
        'zh-CN',
        'zh-TW'
      ]..sort((a, b) => langScore(b, 'zh-TW').compareTo(langScore(a, 'zh-TW')));
      expect(list.first, 'zh-TW');
    });

    test('不限语言时仍优先中文字幕', () {
      expect(langScore('zh-CN', 'any'), greaterThan(langScore('en', 'any')));
    });

    test('语言代码显示成中文', () {
      expect(subLangLabel('zh-CN'), '简体中文');
      expect(subLangLabel('zh-TW'), '繁体中文');
      expect(subLangLabel('en'), 'English');
      expect(subLangLabel(''), '未知');
    });
  });
}
