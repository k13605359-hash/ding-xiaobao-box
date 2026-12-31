import 'dart:convert';

import 'package:ding_xiaobao_box/app.dart';
import 'package:ding_xiaobao_box/core/constants/app_meta.dart';
import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/models/vod_models.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/vod_service.dart';
import 'package:ding_xiaobao_box/ui/pages/browse_page.dart';
import 'package:ding_xiaobao_box/ui/theme/app_theme.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

double _contrastRatio(Color fg, Color bg) {
  final l1 = fg.computeLuminance();
  final l2 = bg.computeLuminance();
  final lighter = l1 > l2 ? l1 : l2;
  final darker = l1 > l2 ? l2 : l1;
  return (lighter + 0.05) / (darker + 0.05);
}

const _presets = [
  AppThemePreset.inkCinema,
  AppThemePreset.warmPaper,
  AppThemePreset.classic,
];

class _EmptyVodService extends VodService {
  @override
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) async => const VodPageResult(
    page: 1,
    pageCount: 1,
    limit: 16,
    total: 0,
    categories: [],
    items: [],
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('三套精调主题 + OLED 纯黑 · 色板与 WCAG AA 门禁', () {
    test('三套预设六组色板严格匹配规范色值表，圆角与播控色准确', () {
      Color hexColor(String hex) =>
          Color(int.parse(hex.replaceFirst('0x', ''), radix: 16));
      void checkPalette({
        required ThemeData theme,
        required String canvas,
        required String surface,
        required String low,
        required String high,
        required String highest,
        required String outlineVariant,
        required String outline,
        required String onSurface,
        required String onSurfaceVariant,
        required String primary,
        required String onPrimary,
        required String primaryContainer,
        required String onPrimaryContainer,
        required String secondaryContainer,
        required String onSecondaryContainer,
        required double panelRadius,
        required String scrimBase,
        required double topAlpha,
        required double bottomAlpha,
        required String playerAccent,
        required String playerOnAccent,
      }) {
        final c = theme.colorScheme;
        final tokens = theme.extension<AppThemeTokens>()!;
        expect(theme.scaffoldBackgroundColor, hexColor(canvas));
        expect(theme.canvasColor, hexColor(canvas));
        expect(c.surface, hexColor(surface));
        expect(c.surfaceContainerLow, hexColor(low));
        expect(c.surfaceContainerHigh, hexColor(high));
        expect(c.surfaceContainerHighest, hexColor(highest));
        expect(c.outlineVariant, hexColor(outlineVariant));
        expect(c.outline, hexColor(outline));
        expect(c.onSurface, hexColor(onSurface));
        expect(c.onSurfaceVariant, hexColor(onSurfaceVariant));
        expect(c.primary, hexColor(primary));
        expect(c.onPrimary, hexColor(onPrimary));
        expect(c.primaryContainer, hexColor(primaryContainer));
        expect(c.onPrimaryContainer, hexColor(onPrimaryContainer));
        expect(c.secondaryContainer, hexColor(secondaryContainer));
        expect(c.onSecondaryContainer, hexColor(onSecondaryContainer));
        expect(tokens.panelRadius, panelRadius);
        expect(tokens.playerScrimBase, hexColor(scrimBase));
        expect(tokens.playerScrimTopAlpha, topAlpha);
        expect(tokens.playerScrimBottomAlpha, bottomAlpha);
        expect(tokens.playerAccent, hexColor(playerAccent));
        expect(tokens.playerOnAccent, hexColor(playerOnAccent));
        expect(tokens.playerText, const Color(0xFFF5F5F5));
        // cardTheme / menuTheme / popupMenuTheme 圆角使用预设 panelRadius
        final cardShape = theme.cardTheme.shape as RoundedRectangleBorder;
        expect(cardShape.borderRadius, BorderRadius.circular(panelRadius));
        final menuShape =
            (theme.menuTheme.style!.shape!
                        as WidgetStatePropertyAll<OutlinedBorder?>)
                    .value
                as RoundedRectangleBorder;
        expect(menuShape.borderRadius, BorderRadius.circular(panelRadius));
        final popupShape = theme.popupMenuTheme.shape as RoundedRectangleBorder;
        expect(popupShape.borderRadius, BorderRadius.circular(panelRadius));
        // snackBar 反色令牌与对比度
        expect(theme.snackBarTheme.backgroundColor, c.inverseSurface);
        expect(theme.snackBarTheme.actionTextColor, c.inversePrimary);
        expect(
          _contrastRatio(c.onInverseSurface, c.inverseSurface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrastRatio(c.inversePrimary, c.inverseSurface),
          greaterThanOrEqualTo(4.5),
        );
      }

      checkPalette(
        theme: AppTheme.dark(preset: AppThemePreset.classic),
        canvas: '0xFF050911',
        surface: '0xFF101925',
        low: '0xFF0A111C',
        high: '0xFF1B2739',
        highest: '0xFF222E42',
        outlineVariant: '0xFF2A394E',
        outline: '0xFF425672',
        onSurface: '0xFFF3F6FA',
        onSurfaceVariant: '0xFFADBED2',
        primary: '0xFF62D9FF',
        onPrimary: '0xFF00131C',
        primaryContainer: '0xFF103B50',
        onPrimaryContainer: '0xFFBDEEFF',
        secondaryContainer: '0xFF192B3D',
        onSecondaryContainer: '0xFFD6E8F8',
        panelRadius: 16,
        scrimBase: '0xFF0B111B',
        topAlpha: 0.78,
        bottomAlpha: 0.88,
        playerAccent: '0xFF62D9FF',
        playerOnAccent: '0xFF00131C',
      );
      checkPalette(
        theme: AppTheme.light(preset: AppThemePreset.classic),
        canvas: '0xFFF3F5F9',
        surface: '0xFFFFFFFF',
        low: '0xFFF9FAFB',
        high: '0xFFEAECEF',
        highest: '0xFFE0E4EB',
        outlineVariant: '0xFFD9E0E9',
        outline: '0xFFBCCADA',
        onSurface: '0xFF1D1D1F',
        onSurfaceVariant: '0xFF526074',
        primary: '0xFF006898',
        onPrimary: '0xFFFFFFFF',
        primaryContainer: '0xFFD6EEF9',
        onPrimaryContainer: '0xFF00273B',
        secondaryContainer: '0xFFE4ECF4',
        onSecondaryContainer: '0xFF162433',
        panelRadius: 16,
        scrimBase: '0xFF0B111B',
        topAlpha: 0.78,
        bottomAlpha: 0.88,
        playerAccent: '0xFF62D9FF',
        playerOnAccent: '0xFF00131C',
      );
      checkPalette(
        theme: AppTheme.dark(preset: AppThemePreset.inkCinema),
        canvas: '0xFF0D0F14',
        surface: '0xFF161A22',
        low: '0xFF12151C',
        high: '0xFF202530',
        highest: '0xFF29303E',
        outlineVariant: '0xFF303747',
        outline: '0xFF454F63',
        onSurface: '0xFFE8EBF0',
        onSurfaceVariant: '0xFFB0B8C6',
        primary: '0xFFE2C795',
        onPrimary: '0xFF211A0D',
        primaryContainer: '0xFF332A1B',
        onPrimaryContainer: '0xFFF4E2BC',
        secondaryContainer: '0xFF242A36',
        onSecondaryContainer: '0xFFDDE2EC',
        panelRadius: 10,
        scrimBase: '0xFF0D0F14',
        topAlpha: 0.80,
        bottomAlpha: 0.90,
        playerAccent: '0xFFE2C795',
        playerOnAccent: '0xFF211A0D',
      );
      checkPalette(
        theme: AppTheme.light(preset: AppThemePreset.inkCinema),
        canvas: '0xFFF3F4F6',
        surface: '0xFFFCFCFD',
        low: '0xFFF8F9FA',
        high: '0xFFEAEDF2',
        highest: '0xFFDFE3EA',
        outlineVariant: '0xFFD8DCE3',
        outline: '0xFFBCC3CE',
        onSurface: '0xFF22262E',
        onSurfaceVariant: '0xFF4F5866',
        primary: '0xFF73551B',
        onPrimary: '0xFFFFFFFF',
        primaryContainer: '0xFFF3E7CC',
        onPrimaryContainer: '0xFF2E2108',
        secondaryContainer: '0xFFE6E9EF',
        onSecondaryContainer: '0xFF242A34',
        panelRadius: 10,
        scrimBase: '0xFF0D0F14',
        topAlpha: 0.80,
        bottomAlpha: 0.90,
        playerAccent: '0xFFE2C795',
        playerOnAccent: '0xFF211A0D',
      );
      checkPalette(
        theme: AppTheme.dark(preset: AppThemePreset.warmPaper),
        canvas: '0xFF1E1916',
        surface: '0xFF29221E',
        low: '0xFF231D1A',
        high: '0xFF352C27',
        highest: '0xFF40352F',
        outlineVariant: '0xFF4D4038',
        outline: '0xFF66564C',
        onSurface: '0xFFF0E6D8',
        onSurfaceVariant: '0xFFC8B9A9',
        primary: '0xFFEDB18F',
        onPrimary: '0xFF35190D',
        primaryContainer: '0xFF4B2B1E',
        onPrimaryContainer: '0xFFFCE0CE',
        secondaryContainer: '0xFF3B312B',
        onSecondaryContainer: '0xFFEADFD2',
        panelRadius: 16,
        scrimBase: '0xFF1E1916',
        topAlpha: 0.84,
        bottomAlpha: 0.90,
        playerAccent: '0xFFEDB18F',
        playerOnAccent: '0xFF35190D',
      );
      checkPalette(
        theme: AppTheme.light(preset: AppThemePreset.warmPaper),
        canvas: '0xFFF6F0E6',
        surface: '0xFFFFF9F0',
        low: '0xFFFBF5EC',
        high: '0xFFEFE6D8',
        highest: '0xFFE5D9C7',
        outlineVariant: '0xFFDDD0BF',
        outline: '0xFFC7B6A1',
        onSurface: '0xFF382F28',
        onSurfaceVariant: '0xFF625446',
        primary: '0xFF98462F',
        onPrimary: '0xFFFFFFFF',
        primaryContainer: '0xFFF3DDD4',
        onPrimaryContainer: '0xFF3D170C',
        secondaryContainer: '0xFFEDE2D4',
        onSecondaryContainer: '0xFF382E25',
        panelRadius: 16,
        scrimBase: '0xFF1E1916',
        topAlpha: 0.84,
        bottomAlpha: 0.90,
        playerAccent: '0xFFEDB18F',
        playerOnAccent: '0xFF35190D',
      );

      expect(
        AppTheme.dark(
          preset: AppThemePreset.classic,
          oledPureBlack: true,
        ).colorScheme.surface,
        const Color(0xFF101925),
      );
      // 无参签名向后兼容
      expect(AppTheme.light().colorScheme.primary, const Color(0xFF73551B));
      expect(AppTheme.dark().colorScheme.primary, const Color(0xFFE2C795));
      // 静态兼容常量保留
      expect(AppTheme.controlRadius, 12);
      expect(AppTheme.panelRadius, 16);
      expect(AppTheme.sheetRadius, 22);
      expect(AppTheme.primeCyan, const Color(0xFF62D9FF));
      expect(AppTheme.primeBlueLight, const Color(0xFF006898));
    });

    test('9 组 ThemeData（3 预设 × 浅/深/深+OLED）核心文字、按钮与叠加按下态/sheen 对比度均 ≥ 4.5', () {
      expect(AppButtons.sheen.colors, const [
        Color(0x0AFFFFFF),
        Color(0x00FFFFFF),
        Color(0x16000000),
      ]);

      final themes = <String, ThemeData>{
        for (final preset in _presets) ...{
          '${preset.name}-light': AppTheme.light(preset: preset),
          '${preset.name}-dark': AppTheme.dark(preset: preset),
          '${preset.name}-oled': AppTheme.dark(
            preset: preset,
            oledPureBlack: true,
          ),
        },
      };
      expect(themes.length, 9);

      for (final entry in themes.entries) {
        final label = entry.key;
        final theme = entry.value;
        final c = theme.colorScheme;

        // 叠加 Material 按下状态层与按钮亮面 sheen
        final pressed = Color.alphaBlend(
          c.onPrimary.withValues(alpha: .1),
          c.primary,
        );
        final hoverPressed = Color.alphaBlend(
          c.onPrimary.withValues(alpha: .08),
          c.primary,
        );
        final pairs = <(String, Color, Color)>[
          ('onSurface/surface', c.onSurface, c.surface),
          (
            'onSurfaceVariant/surfaceContainerHigh',
            c.onSurfaceVariant,
            c.surfaceContainerHigh,
          ),
          ('onPrimary/primary', c.onPrimary, c.primary),
          (
            'onPrimaryContainer/primaryContainer',
            c.onPrimaryContainer,
            c.primaryContainer,
          ),
          ('primary/surface', c.primary, c.surface),
          (
            'onSecondaryContainer/secondaryContainer',
            c.onSecondaryContainer,
            c.secondaryContainer,
          ),
          (
            'onPrimary/primary+hover',
            c.onPrimary,
            Color.alphaBlend(AppButtons.sheen.colors[0], hoverPressed),
          ),
          for (final tint in AppButtons.sheen.colors) ...[
            (
              'onPrimary/primary+tint',
              c.onPrimary,
              Color.alphaBlend(tint, c.primary),
            ),
            (
              'onPrimary/pressed+tint',
              c.onPrimary,
              Color.alphaBlend(tint, pressed),
            ),
            (
              'onPrimaryContainer/primaryContainer+tint',
              c.onPrimaryContainer,
              Color.alphaBlend(tint, c.primaryContainer),
            ),
          ],
          // 按钮与反色提示对比度
          ('watch/playerAccent', c.onPrimary, c.primary),
          ('snack/onInverse', c.onInverseSurface, c.inverseSurface),
          ('snack/action', c.inversePrimary, c.inverseSurface),
          (
            'chip/unselectedThemeFg',
            c.onSurface,
            theme.chipTheme.backgroundColor!,
          ),
          (
            'chip/selectedThemeFg',
            c.onPrimaryContainer,
            theme.chipTheme.selectedColor!,
          ),
        ];
        for (final (name, fg, bg) in pairs) {
          expect(
            _contrastRatio(fg, bg),
            greaterThanOrEqualTo(4.5),
            reason: '$label [$name] 对比度不足',
          );
        }
        expect(
          _contrastRatio(c.tertiary, c.surface),
          greaterThanOrEqualTo(5.0),
          reason: '$label 订阅测速成功色 tertiary/surface 必须 ≥ 5.0:1',
        );

        // OLED 纯黑规则
        final isOled = label.endsWith('-oled');
        final isDark = theme.brightness == Brightness.dark;
        if (isOled) {
          expect(theme.scaffoldBackgroundColor, Colors.black, reason: label);
          expect(theme.canvasColor, Colors.black, reason: label);
          expect(c.surfaceContainerLowest, Colors.black, reason: label);
          expect(c.surface, isNot(Colors.black), reason: label);
          expect(theme.cardTheme.color, isNot(Colors.black), reason: label);
          expect(c.surfaceContainerHigh, isNot(Colors.black), reason: label);
          expect(c.outlineVariant, isNot(Colors.black), reason: label);
          // OLED 与普通深色层级灰保持一致，绝不全部涂黑
          expect(
            c.surface,
            AppTheme.dark(
              preset: _presets.firstWhere((p) => label.startsWith(p.name)),
            ).colorScheme.surface,
          );
        } else if (isDark) {
          expect(
            theme.scaffoldBackgroundColor,
            isNot(Colors.black),
            reason: label,
          );
          expect(c.surfaceContainerLowest, isNot(Colors.black), reason: label);
        } else {
          expect(
            theme.scaffoldBackgroundColor,
            isNot(Colors.black),
            reason: label,
          );
          expect(theme.scaffoldBackgroundColor, isNot(Colors.transparent));
          expect(c.surfaceContainerLowest, isNot(Colors.black), reason: label);
        }

        // 播放器遮罩基色在浅色模式下也保持深色（luminance < 0.05）
        final tokens = theme.extension<AppThemeTokens>()!;
        expect(
          tokens.playerScrimBase.computeLuminance(),
          lessThan(0.05),
          reason: label,
        );
        expect(
          tokens.playerSurface.computeLuminance(),
          lessThan(0.05),
          reason: label,
        );
        expect(tokens.playerText, const Color(0xFFF5F5F5));
        expect(
          _contrastRatio(tokens.playerText, tokens.playerScrimBase),
          greaterThanOrEqualTo(4.5),
        );
        final brightVideoScrim = Color.alphaBlend(
          tokens.playerScrimBase.withValues(alpha: .72),
          Colors.white,
        );
        expect(
          _contrastRatio(tokens.playerText, brightVideoScrim),
          greaterThanOrEqualTo(4.5),
          reason: '$label 全屏局部衬底叠加全白画面后仍需满足 AA',
        );

        // AppThemeTokens.copyWith 与 lerp 完整性冒烟检查
        final copy = tokens.copyWith(panelRadius: 99, playerAccent: Colors.red);
        expect(copy.panelRadius, 99);
        expect(copy.playerAccent, Colors.red);
        expect(copy.playerText, tokens.playerText);
        final mid = tokens.lerp(copy, 0.5);
        expect(mid.panelRadius, (tokens.panelRadius + 99) / 2);
        expect(
          mid.bannerGradientColors.length,
          tokens.bannerGradientColors.length,
        );
      }
    });

    testWidgets('9 组主题下真实 ChoiceChip / FilterChip 选中与未选中渲染对比度均 ≥ 4.5', (
      tester,
    ) async {
      final cases = <String, ThemeData>{
        for (final preset in _presets) ...{
          '${preset.name}-light': AppTheme.light(preset: preset),
          '${preset.name}-dark': AppTheme.dark(preset: preset),
          '${preset.name}-oled': AppTheme.dark(
            preset: preset,
            oledPureBlack: true,
          ),
        },
      };
      for (final entry in cases.entries) {
        final theme = entry.value;
        expect(theme.chipTheme.labelStyle is WidgetStateTextStyle, isFalse);

        final captured = <String, Color?>{};
        Widget labelProbe(String key) {
          return Builder(
            builder: (ctx) {
              captured[key] = DefaultTextStyle.of(ctx).style.color;
              return Text(key);
            },
          );
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: labelProbe('choice_unselected'),
                    selected: false,
                    onSelected: (_) {},
                  ),
                  ChoiceChip(
                    label: labelProbe('choice_selected'),
                    selected: true,
                    onSelected: (_) {},
                  ),
                  FilterChip(
                    label: labelProbe('filter_unselected'),
                    selected: false,
                    onSelected: (_) {},
                  ),
                  FilterChip(
                    label: labelProbe('filter_selected'),
                    selected: true,
                    onSelected: (_) {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final unselectedBg = theme.chipTheme.backgroundColor!;
        final selectedBg = theme.chipTheme.selectedColor!;
        for (final key in ['choice_unselected', 'filter_unselected']) {
          final fg = captured[key]!;
          expect(
            _contrastRatio(fg, unselectedBg),
            greaterThanOrEqualTo(4.5),
            reason: '${entry.key} $key 未选中对比度不足',
          );
        }
        for (final key in ['choice_selected', 'filter_selected']) {
          final fg = captured[key]!;
          expect(
            _contrastRatio(fg, selectedBg),
            greaterThanOrEqualTo(4.5),
            reason: '${entry.key} $key 选中对比度不足',
          );
        }
      }
    });

    testWidgets('AppThemeTokens.of 在无扩展的默认 MaterialApp 上安全回退且浅色播放器遮罩为深色', (
      tester,
    ) async {
      late AppThemeTokens tokens;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              tokens = AppThemeTokens.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(tokens.playerText, const Color(0xFFF5F5F5));
      expect(tokens.playerScrimBase.computeLuminance(), lessThan(0.05));
      expect(tokens.panelRadius, greaterThan(0));
    });

    test('AppButtons.watch / favorite 使用主题令牌且对比度 ≥ 4.5', () {
      for (final preset in _presets) {
        for (final theme in [
          AppTheme.light(preset: preset),
          AppTheme.dark(preset: preset),
        ]) {
          final tokens = theme.extension<AppThemeTokens>()!;
          final watch = AppButtons.watch(theme);
          final fav = AppButtons.favorite(theme, selected: false);
          final favSel = AppButtons.favorite(theme, selected: true);
          final watchBg = watch.backgroundColor!.resolve({});
          final watchFg = watch.foregroundColor!.resolve({});
          expect(watchBg, isNotNull);
          expect(watchFg, isNotNull);
          expect(_contrastRatio(watchFg!, watchBg!), greaterThanOrEqualTo(4.5));
          for (final s in [fav, favSel]) {
            final bg = s.backgroundColor!.resolve({});
            final fg = s.foregroundColor!.resolve({});
            expect(_contrastRatio(fg!, bg!), greaterThanOrEqualTo(4.5));
          }
          expect(watchBg, tokens.playerAccent);
        }
      }
    });
  });

  group('主题预设与 OLED 持久化、备份兼容', () {
    test('默认值、切换持久化重载与非法存储值安全回退', () async {
      final s0 = AppSettingsController();
      await s0.load();
      expect(s0.themePreset, AppThemePreset.inkCinema);
      expect(s0.oledPureBlack, isFalse);
      expect(AppThemePreset.parse(null), AppThemePreset.inkCinema);
      expect(AppThemePreset.parse('bogus'), AppThemePreset.inkCinema);

      await s0.setThemePreset(AppThemePreset.warmPaper);
      await s0.setOledPureBlack(true);
      s0.dispose();

      final s1 = AppSettingsController();
      await s1.load();
      expect(s1.themePreset, AppThemePreset.warmPaper);
      expect(s1.oledPureBlack, isTrue);
      s1.dispose();

      // 非法字符串回退 inkCinema
      SharedPreferences.setMockInitialValues({
        AppMeta.themePresetPrefsKey: 'not_a_valid_preset',
        AppMeta.oledPureBlackPrefsKey: true,
      });
      final s2 = AppSettingsController();
      await s2.load();
      expect(s2.themePreset, AppThemePreset.inkCinema);
      expect(s2.oledPureBlack, isTrue);
      s2.dispose();

      // 偏好键名严格符合规范
      expect(AppMeta.themePresetPrefsKey, 'ui_theme_preset_v1');
      expect(AppMeta.oledPureBlackPrefsKey, 'ui_oled_pure_black_v1');
    });

    test(
      'toBackupJson / applyBackupJson 往返还原准确，老版本备份缺字段不报错且不影响其他字段恢复',
      () async {
        final source = AppSettingsController();
        await source.load();
        await source.setThemePreset(AppThemePreset.classic);
        await source.setOledPureBlack(true);
        await source.setThemeMode(ThemeMode.dark);
        await source.setAutoPlayNext(false);
        await source.setPlaybackSpeed(1.5);
        final exported =
            jsonDecode(jsonEncode(source.toBackupJson()))
                as Map<String, dynamic>;
        expect(exported['themePreset'], 'classic');
        expect(exported['oledPureBlack'], true);
        expect(exported['hiddenHomeShelves'], isEmpty);
        expect(exported['sidebarCollapsed'], isFalse);
        source.dispose();

        // 独立空存储 + 先写入相反值，确保恢复不是“默认值碰巧相等”。
        SharedPreferences.setMockInitialValues({});
        final restored = AppSettingsController();
        await restored.load();
        await restored.setThemePreset(AppThemePreset.warmPaper);
        await restored.setOledPureBlack(false);
        await restored.setThemeMode(ThemeMode.light);
        await restored.setAutoPlayNext(true);
        await restored.setPlaybackSpeed(0.5);
        await restored.setHiddenHomeShelves(const ['anime']);
        await restored.setSidebarCollapsed(true);
        await restored.applyBackupJson(exported);
        expect(restored.themePreset, AppThemePreset.classic);
        expect(restored.oledPureBlack, isTrue);
        expect(restored.themeMode, ThemeMode.dark);
        expect(restored.autoPlayNext, isFalse);
        expect(restored.playbackSpeed, 1.5);
        expect(restored.hiddenHomeShelves, isEmpty);
        expect(restored.sidebarCollapsed, isFalse);
        restored.dispose();

        // 老版本备份缺少 themePreset 与 oledPureBlack 两字段
        final legacyTarget = AppSettingsController();
        await legacyTarget.load();
        await legacyTarget.setThemePreset(AppThemePreset.warmPaper);
        await legacyTarget.setOledPureBlack(true);
        await legacyTarget.applyBackupJson({
          'themeMode': 'light',
          'autoPlayNext': false,
          'playbackSpeed': 2.0,
        });
        expect(legacyTarget.themeMode, ThemeMode.light);
        expect(legacyTarget.autoPlayNext, isFalse);
        expect(legacyTarget.playbackSpeed, 2.0);
        // 缺少字段时保持原值不被错误覆盖
        expect(legacyTarget.themePreset, AppThemePreset.warmPaper);
        expect(legacyTarget.oledPureBlack, isTrue);

        // 非法字段类型安全忽略、非法字符串安全回退
        await legacyTarget.applyBackupJson({
          'themePreset': 12345,
          'oledPureBlack': 'yes',
        });
        expect(legacyTarget.themePreset, AppThemePreset.warmPaper);
        expect(legacyTarget.oledPureBlack, isTrue);
        await legacyTarget.applyBackupJson({'themePreset': 'invalid'});
        expect(legacyTarget.themePreset, AppThemePreset.inkCinema);
        legacyTarget.dispose();
      },
    );
  });

  group('设置页交互与应用级无中断切换', () {
    Future<void> openSettings(
      WidgetTester tester, {
      Size size = const Size(360, 740),
      double textScale = 1.5,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await tester.pumpWidget(
        DingXiaoBaoApp(
          initialDisclaimerAccepted: true,
          enableNativePlayer: false,
          enableAutoUpdateCheck: false,
          vodService: _EmptyVodService(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile_profile_button')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('播放设置与备份'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('播放设置与备份'));
      await tester.pumpAndSettle();
      expect(find.text('外观主题'), findsOneWidget);
    }

    testWidgets('设置页 360×740 + 1.5x 大字下依次切换三套主题风格与 OLED 开关，零溢出且持久化生效', (
      tester,
    ) async {
      await openSettings(tester, size: const Size(360, 740), textScale: 1.5);
      expect(find.text('主题风格'), findsOneWidget);
      expect(find.text('深浅模式'), findsOneWidget);
      expect(find.text('OLED 纯黑深色背景'), findsOneWidget);
      expect(find.text('跟随系统'), findsWidgets);

      final expectedPresets = {
        '墨夜影院': AppThemePreset.inkCinema,
        '暖纸书房': AppThemePreset.warmPaper,
        '经典': AppThemePreset.classic,
      };

      for (final label in ['墨夜影院', '暖纸书房', '经典']) {
        final finder = find.text(label);
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '滚动至 $label 时零溢出');
        await tester.tap(finder);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '点击 $label 时零溢出');

        // 通过全新控制器重载验证持久化真实落盘
        final reloaded = AppSettingsController();
        await reloaded.load();
        expect(
          reloaded.themePreset,
          expectedPresets[label],
          reason: '$label 持久化生效',
        );
        reloaded.dispose();

        // 应用根主题同步切换
        final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
        expect(
          app.theme!.colorScheme.primary,
          AppTheme.light(preset: expectedPresets[label]!).colorScheme.primary,
        );
      }

      final oledTileFinder = find.byKey(
        const ValueKey('settings_oled_pure_black'),
      );
      await tester.ensureVisible(oledTileFinder);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.widget<SwitchListTile>(oledTileFinder).value, isFalse);

      await tester.tap(
        find.descendant(of: oledTileFinder, matching: find.byType(Switch)),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '打开 OLED 开关零溢出');
      expect(tester.widget<SwitchListTile>(oledTileFinder).value, isTrue);

      var reloaded = AppSettingsController();
      await reloaded.load();
      expect(reloaded.oledPureBlack, isTrue, reason: 'OLED 开启状态已持久化');
      reloaded.dispose();
      expect(
        tester
            .widget<MaterialApp>(find.byType(MaterialApp))
            .darkTheme!
            .scaffoldBackgroundColor,
        Colors.black,
      );

      // 再次关闭开关，持久化同步关闭
      await tester.tap(
        find.descendant(of: oledTileFinder, matching: find.byType(Switch)),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      reloaded = AppSettingsController();
      await reloaded.load();
      expect(reloaded.oledPureBlack, isFalse);
      reloaded.dispose();
    });

    testWidgets('设置页主题卡片支持键盘 Enter 激活选中', (tester) async {
      await openSettings(tester, size: const Size(700, 900), textScale: 1.0);
      final cardFinder = find.byKey(const ValueKey('theme_preset_warmPaper'));
      await tester.ensureVisible(cardFinder);
      await tester.pumpAndSettle();

      expect(cardFinder, findsOneWidget);
      final node = Focus.of(tester.element(find.text('暖纸书房')));
      expect(node, isNotNull);
      node.requestFocus();
      await tester.pumpAndSettle();
      expect(node.hasFocus, isTrue, reason: '主题卡片焦点节点应可获取焦点');

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      final reloaded = AppSettingsController();
      await reloaded.load();
      expect(reloaded.themePreset, AppThemePreset.warmPaper);
      reloaded.dispose();
      expect(tester.takeException(), isNull);
    });

    testWidgets('app.dart 切换主题预设/深浅/OLED 只更新 ThemeData，不重建播放器控制器或中断播放会话', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({
        AppMeta.sourcesPrefsKey: jsonEncode([
          {
            'id': 's1',
            'name': '测试源',
            'type': 'standardJson',
            'url': 'https://example.com/api',
            'createdAt': '2026-01-01T00:00:00Z',
          },
        ]),
      });

      await tester.pumpWidget(
        DingXiaoBaoApp(
          initialDisclaimerAccepted: true,
          enableNativePlayer: false,
          enableAutoUpdateCheck: false,
          vodService: _EmptyVodService(),
        ),
      );
      await tester.pumpAndSettle();

      final browseFinder = find.byType(BrowsePage, skipOffstage: false);
      final beforeBrowse = tester.widget<BrowsePage>(browseFinder);
      final playerBefore = beforeBrowse.playerController;
      final settings = beforeBrowse.settingsController;
      final opened = await playerBefore.openRemoteStream(
        'https://example.com/demo/theme-session.m3u8',
        title: '主题切换活动会话',
        allowLan: false,
      );
      expect(opened, isTrue);
      expect(playerBefore.hasActiveMedia, isTrue);
      final generationBefore = playerBefore.playbackGeneration;

      await settings.setThemePreset(AppThemePreset.warmPaper);
      await tester.pumpAndSettle();
      await settings.setThemeMode(ThemeMode.dark);
      await tester.pumpAndSettle();
      await settings.setOledPureBlack(true);
      await tester.pumpAndSettle();

      var app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.dark);
      expect(app.theme, AppTheme.light(preset: AppThemePreset.warmPaper));
      expect(
        app.darkTheme,
        AppTheme.dark(preset: AppThemePreset.warmPaper, oledPureBlack: true),
      );

      final browseContext = tester.element(browseFinder);
      expect(Theme.of(browseContext).scaffoldBackgroundColor, Colors.black);
      expect(Theme.of(browseContext).colorScheme.surface, isNot(Colors.black));

      await settings.setThemePreset(AppThemePreset.classic);
      await tester.pumpAndSettle();
      app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(
        app.darkTheme,
        AppTheme.dark(preset: AppThemePreset.classic, oledPureBlack: true),
      );

      await settings.setOledPureBlack(false);
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(browseFinder)).scaffoldBackgroundColor,
        isNot(Colors.black),
      );

      final playerAfter = tester
          .widget<BrowsePage>(browseFinder)
          .playerController;
      expect(
        identical(playerBefore, playerAfter),
        isTrue,
        reason: '_playerController 实例不得重建',
      );
      expect(
        playerAfter.playbackGeneration,
        generationBefore,
        reason: '不得重置播放会话代数（不打断播放）',
      );
      expect(
        playerAfter.hasActiveMedia,
        isTrue,
        reason: '主题切换不得调用 stop() 清除活动媒体',
      );
      expect(playerAfter.currentTitle, '主题切换活动会话');
      expect(playerAfter.statusText, contains('测试模式'));
    });

    test('ThemeData 缓存键区分目标平台字体（Windows Segoe UI / Android Roboto）', () {
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final winDark = AppTheme.dark(preset: AppThemePreset.classic);
      final winLight = AppTheme.light(preset: AppThemePreset.classic);
      expect(winDark.textTheme.bodyMedium?.fontFamily, 'Segoe UI');
      expect(winLight.textTheme.bodyMedium?.fontFamily, 'Segoe UI');

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final androidDark = AppTheme.dark(preset: AppThemePreset.classic);
      final androidLight = AppTheme.light(preset: AppThemePreset.classic);
      expect(androidDark.textTheme.bodyMedium?.fontFamily, 'Roboto');
      expect(androidLight.textTheme.bodyMedium?.fontFamily, 'Roboto');
    });

    test('墨夜影院使用 Inter，暖纸书房使用 Nunito Sans，界面字重仅 400/600', () {
      final ink = AppTheme.dark(preset: AppThemePreset.inkCinema);
      final paper = AppTheme.light(preset: AppThemePreset.warmPaper);
      expect(ink.textTheme.bodyMedium?.fontFamily, 'Inter');
      expect(paper.textTheme.bodyMedium?.fontFamily, 'Nunito Sans');
      for (final theme in [ink, paper, AppTheme.light()]) {
        for (final style in [
          theme.textTheme.headlineSmall,
          theme.textTheme.titleLarge,
          theme.textTheme.titleMedium,
          theme.textTheme.bodyMedium,
          theme.textTheme.labelLarge,
          theme.textTheme.labelSmall,
        ]) {
          expect(
            style?.fontWeight,
            anyOf(FontWeight.w400, FontWeight.w600),
          );
        }
      }
      expect(
        AppTheme.tabularStyle().fontFeatures,
        contains(FontFeature.tabularFigures()),
      );
    });

    testWidgets('首页 / 片库 / 详情在 360×740 + 1.5x 大字下三套主题均无溢出', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 740);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      SharedPreferences.setMockInitialValues({
        AppMeta.sourcesPrefsKey: jsonEncode([
          {
            'id': 's1',
            'name': '测试源',
            'type': 'standardJson',
            'url': 'https://example.com/api',
            'createdAt': '2026-01-01T00:00:00Z',
          },
        ]),
      });

      await tester.pumpWidget(
        DingXiaoBaoApp(
          initialDisclaimerAccepted: true,
          enableNativePlayer: false,
          enableAutoUpdateCheck: false,
          vodService: _PreviewCatalogue(),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '首页默认主题零溢出');

      final browse = tester.widget<BrowsePage>(
        find.byType(BrowsePage, skipOffstage: false),
      );
      final settings = browse.settingsController;

      for (final preset in _presets) {
        await settings.setThemePreset(preset);
        await settings.setThemeMode(ThemeMode.light);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$preset 浅色首页零溢出');
        await settings.setThemeMode(ThemeMode.dark);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$preset 深色首页零溢出');
      }

      await tester.tap(find.text('片库'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '片库页零溢出');

      await tester.tap(find.text('首页'));
      await tester.pumpAndSettle();
      final poster = find.text('山海之间');
      if (poster.evaluate().isNotEmpty) {
        await tester.tap(poster.first);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '详情页零溢出');
      }
    });
  });
}

class _PreviewCatalogue extends VodService {
  @override
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) async => const VodPageResult(
    page: 1,
    pageCount: 1,
    limit: 16,
    total: 8,
    categories: [VodCategory(id: '1', name: '国产剧')],
    items: [
      VodSummary(
        id: 'demo',
        name: '山海之间',
        typeId: '1',
        typeName: '华语剧集',
        remarks: '更新至第 18 集',
      ),
      VodSummary(id: 'film2', name: '长风渡', typeId: '1', typeName: '华语剧集'),
      VodSummary(id: 'film3', name: '繁花', typeId: '1', typeName: '华语剧集'),
      VodSummary(id: 'film4', name: '漫长的季节', typeId: '1'),
    ],
  );

  @override
  Future<VodDetail> fetchDetail(
    VideoSource source,
    VodSummary summary, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async => VodDetail(
    id: summary.id,
    name: summary.name,
    typeId: summary.typeId,
    content: '一段穿越山海的旅程，用来检查详情页在窄屏大字下的排版。',
    typeName: '华语剧集',
    year: '2026',
    area: '中国大陆',
    playSources: [
      PlaySource(
        name: '高清线路',
        episodes: [
          for (var i = 1; i <= 12; i++)
            PlayEpisode(
              title: '第$i集',
              url: 'https://example.com/demo/$i.m3u8',
              isDirectStream: true,
              resumeId: 'ep$i',
            ),
        ],
      ),
    ],
  );
}
