import 'package:ding_xiaobao_box/app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('首次启动展示合规免责声明，点击同意后进入主界面', (tester) async {
    await tester.pumpWidget(
      const DingXiaoBaoApp(
        initialDisclaimerAccepted: false,
        enableNativePlayer: false,
      ),
    );

    expect(find.text('开源合规免责声明'), findsOneWidget);
    expect(find.text('我已阅读并同意'), findsOneWidget);

    await tester.tap(find.text('我已阅读并同意'));
    await tester.pumpAndSettle();

    expect(find.text('还没有配置视频源'), findsOneWidget);
  });

  testWidgets('宽屏与窄屏切换 5 个页面，且跨 720px 断点缩放不丢失页面状态', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      const DingXiaoBaoApp(
        initialDisclaimerAccepted: true,
        enableNativePlayer: false,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(NavigationBar), findsOneWidget);

    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    expect(find.text('请先添加视频源后再搜索'), findsOneWidget);

    await tester.tap(find.text('源管理'));
    await tester.pumpAndSettle();
    expect(find.text('尚未添加任何视频源'), findsOneWidget);

    await tester.tap(find.text('关于'));
    await tester.pumpAndSettle();
    expect(find.text('6 道客户端真安全防线'), findsOneWidget);

    await tester.tap(find.text('直链'));
    await tester.pumpAndSettle();
    expect(find.text('直链播放验证'), findsOneWidget);

    // 输入测试地址后跨 720px 断点来回缩放，验证 IndexedStack 状态不重置。
    const typedUrl = 'https://example.com/live/demo.m3u8';
    await tester.enterText(find.byType(TextField).first, typedUrl);
    await tester.pump();

    await tester.binding.setSurfaceSize(const Size(1280, 800));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.text(typedUrl), findsOneWidget);

    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text(typedUrl), findsOneWidget);

    // 验证危险协议与回环地址在 UI 层被拦截且脱敏。
    await tester.enterText(find.byType(TextField).first, 'file:///etc/passwd');
    await tester.tap(find.text('播放'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已拦截危险或不支持的协议'), findsOneWidget);

    await tester.enterText(
      find.byType(TextField).first,
      'http://127.0.0.1:8080/a.m3u8',
    );
    await tester.tap(find.text('播放'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已拦截本机回环地址'), findsOneWidget);
  });

  testWidgets('M2 全闭环：导入内联 M3U → 首页浏览分组 → 搜索 → 详情播放验证', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    const sampleM3u = '''
#EXTM3U
#EXTINF:-1 group-title="央视频道",示例一台
https://example.com/live/demo1.m3u8
#EXTINF:-1 group-title="卫视频道",示例二台
https://example.com/live/demo2.m3u8|User-Agent=DemoUA&Referer=https://example.com/
''';

    await tester.pumpWidget(
      const DingXiaoBaoApp(
        initialDisclaimerAccepted: true,
        enableNativePlayer: false,
      ),
    );
    await tester.pumpAndSettle();

    // 进入源管理并导入粘贴文本 M3U 源。
    await tester.tap(find.text('源管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入 M3U / M3U8 源'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, '源名称'),
      '测试片单',
    );
    await tester.tap(find.text('粘贴内容'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, '粘贴 M3U / M3U8 文本内容'),
      sampleM3u,
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('测试片单'), findsOneWidget);

    // 切回首页，确认分类分组与频道卡片渲染正常。
    await tester.tap(find.text('首页'));
    await tester.pumpAndSettle();
    expect(find.text('央视频道'), findsWidgets);
    expect(find.text('卫视频道'), findsWidgets);
    expect(find.text('示例一台'), findsOneWidget);
    expect(find.text('示例二台'), findsOneWidget);

    // 切到搜索页，检索“示例二台”并进入详情播放页。
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, '搜索关键词'),
      '示例二台',
    );
    await tester.tap(find.text('搜索').last);
    await tester.pumpAndSettle();
    final cardFinder = find.descendant(
      of: find.byType(Card),
      matching: find.text('示例二台'),
    );
    expect(cardFinder, findsOneWidget);

    await tester.tap(cardFinder);
    await tester.pumpAndSettle();
    expect(find.text('线路与选集'), findsOneWidget);

    // 点击剧集触发校验并通过（测试模式不加载原生 libmpv）。
    await tester.tap(find.widgetWithText(OutlinedButton, '示例二台'));
    await tester.pumpAndSettle();
    expect(find.textContaining('当前为测试模式，已校验并接收直链'), findsOneWidget);
  });
}
