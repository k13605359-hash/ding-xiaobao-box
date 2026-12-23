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

    expect(find.text('直链播放验证'), findsOneWidget);
  });

  testWidgets('宽屏桌面/平板与窄屏手机下均可正常切换三个页面', (tester) async {
    // 手机窄屏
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
    expect(find.text('直链播放验证'), findsOneWidget);

    await tester.tap(find.text('源管理'));
    await tester.pumpAndSettle();
    expect(find.text('源管理（M2 预留）'), findsOneWidget);

    await tester.tap(find.text('关于与声明'));
    await tester.pumpAndSettle();
    expect(find.text('关于与合规声明'), findsOneWidget);

    // 桌面/平板宽屏
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    await tester.pumpAndSettle();

    expect(find.byType(NavigationRail), findsOneWidget);

    await tester.tap(find.text('直链播放'));
    await tester.pumpAndSettle();
    expect(find.text('直链播放验证'), findsOneWidget);
  });
}
