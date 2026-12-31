import 'package:flutter/foundation.dart' show defaultTargetPlatform, listEquals;
import 'package:flutter/material.dart';

import '../../services/settings_service.dart' show AppThemePreset;

part 'app_buttons.dart';

/// 明暗主题共享尺寸和交互反馈。视频画布单独使用深色表面。
abstract final class AppTheme {
  /// 经典主题沿用系统拉丁字体；中文始终回退到平台黑体。
  static String get family =>
      defaultTargetPlatform == TargetPlatform.windows ? 'Segoe UI' : 'Roboto';
  static const fonts = [
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'Roboto',
  ];
  static const interFamily = 'Inter';
  static const nunitoFamily = 'Nunito Sans';

  static String familyFor(AppThemePreset preset) => switch (preset) {
    AppThemePreset.inkCinema => interFamily,
    AppThemePreset.warmPaper => nunitoFamily,
    AppThemePreset.classic => family,
  };

  static TextTheme _typography(String fontFamily) {
    TextStyle type(
      double size,
      FontWeight weight,
      double height,
      double spacing,
    ) => TextStyle(
      fontFamily: fontFamily,
      fontFamilyFallback: fonts,
      fontSize: size,
      fontWeight: weight,
      height: height,
      letterSpacing: spacing,
    );

    // 中文短标题适当留出字距，连续阅读的正文优先保证行间留白。
    // 全界面只使用 400 / 600 两档字重。
    return TextTheme(
      headlineSmall: type(26, FontWeight.w600, 1.28, .5),
      titleLarge: type(21, FontWeight.w600, 1.32, .4),
      titleMedium: type(17, FontWeight.w600, 1.35, .3),
      titleSmall: type(15, FontWeight.w600, 1.35, .2),
      bodyLarge: type(15, FontWeight.w400, 1.55, .15),
      bodyMedium: type(14, FontWeight.w400, 1.5, .15),
      bodySmall: type(13, FontWeight.w400, 1.5, .1),
      labelLarge: type(14, FontWeight.w600, 1.35, .35),
      labelMedium: type(13, FontWeight.w400, 1.32, .25),
      labelSmall: type(12, FontWeight.w400, 1.3, .2),
    );
  }

  /// 进度、时长、倍速使用 Inter 等宽数字，避免 Nunito Sans 缺 tabular figures。
  static TextStyle tabularStyle({
    double fontSize = 13,
    FontWeight fontWeight = FontWeight.w600,
    Color? color,
  }) => TextStyle(
    fontFamily: interFamily,
    fontFamilyFallback: fonts,
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  static const double controlRadius = 12;
  static const double panelRadius = 16;
  static const double sheetRadius = 22;
  static const quick = Duration(milliseconds: 160);
  static const transition = Duration(milliseconds: 240);
  static const curve = Curves.easeOutCubic;

  // 夜晚（保留原有公开静态色常量以兼容外部引用；组件渲染一律读取 Theme.of(context)）
  static const Color darkCanvas = Color(0xFF050911);
  static const Color darkSurface = Color(0xFF101925);
  static const Color darkSurfaceHigh = Color(0xFF1B2739);
  static const Color darkBorder = Color(0xFF2A394E);
  static const Color darkTextPrimary = Color(0xFFF3F6FA);
  static const Color darkTextSecondary = Color(0xFFADBED2);
  static const Color primeCyan = Color(0xFF62D9FF);

  // 白天模式（灰白画布、白卡和深蓝主按钮）
  static const Color lightCanvas = Color(0xFFF3F5F9);
  static const Color lightSurface = Color(0xFFFFFFFF);
  static const Color lightSurfaceHigh = Color(0xFFEAECEF);
  static const Color lightBorder = Color(0xFFD9E0E9);
  static const Color lightTextPrimary = Color(0xFF1D1D1F);
  static const Color lightTextSecondary = Color(0xFF526074);
  static const Color primeBlueLight = Color(0xFF006898);

  // 按预设参数缓存不可变 ThemeData，避免非主题设置通知触发无意义的 AnimatedTheme 过渡。
  static final Map<String, ThemeData> _themeDataCache = <String, ThemeData>{};

  static ThemeData dark({
    AppThemePreset preset = AppThemePreset.inkCinema,
    bool oledPureBlack = false,
  }) =>
      _themeDataCache.putIfAbsent(
        'dark|${defaultTargetPlatform.name}|${preset.name}|$oledPureBlack',
        () => _buildDark(preset: preset, oledPureBlack: oledPureBlack),
      );

  static ThemeData _buildDark({
    required AppThemePreset preset,
    required bool oledPureBlack,
  }) {
    final p = switch (preset) {
      AppThemePreset.classic => _PresetPalette.classicDark,
      AppThemePreset.inkCinema => _PresetPalette.inkCinemaDark,
      AppThemePreset.warmPaper => _PresetPalette.warmPaperDark,
    };
    final canvas = oledPureBlack ? const Color(0xFF000000) : p.canvas;
    final scheme = ColorScheme(
      brightness: Brightness.dark,
      primary: p.primary,
      onPrimary: p.onPrimary,
      primaryContainer: p.primaryContainer,
      onPrimaryContainer: p.onPrimaryContainer,
      secondary: p.secondary,
      onSecondary: p.onSecondary,
      secondaryContainer: p.secondaryContainer,
      onSecondaryContainer: p.onSecondaryContainer,
      tertiary: const Color(0xFF38D39F),
      onTertiary: const Color(0xFF002116),
      error: const Color(0xFFFF6B6B),
      onError: const Color(0xFF2B0000),
      errorContainer: const Color(0xFF4F1418),
      onErrorContainer: const Color(0xFFFFDADA),
      surface: p.surface,
      onSurface: p.onSurface,
      onSurfaceVariant: p.onSurfaceVariant,
      outline: p.outline,
      outlineVariant: p.outlineVariant,
      shadow: Colors.black,
      scrim: Colors.black,
      inverseSurface: p.inverseSurface,
      onInverseSurface: p.onInverseSurface,
      inversePrimary: p.inversePrimary,
      surfaceContainerLowest: canvas,
      surfaceContainerLow: p.surfaceContainerLow,
      surfaceContainer: p.surface,
      surfaceContainerHigh: p.surfaceContainerHigh,
      surfaceContainerHighest: p.surfaceContainerHighest,
    );

    return _build(scheme, canvas, p.toTokens(), familyFor(preset));
  }

  static ThemeData light({AppThemePreset preset = AppThemePreset.inkCinema}) =>
      _themeDataCache.putIfAbsent(
        'light|${defaultTargetPlatform.name}|${preset.name}',
        () => _buildLight(preset: preset),
      );

  static ThemeData _buildLight({required AppThemePreset preset}) {
    final p = switch (preset) {
      AppThemePreset.classic => _PresetPalette.classicLight,
      AppThemePreset.inkCinema => _PresetPalette.inkCinemaLight,
      AppThemePreset.warmPaper => _PresetPalette.warmPaperLight,
    };
    final scheme = ColorScheme(
      brightness: Brightness.light,
      primary: p.primary,
      onPrimary: p.onPrimary,
      primaryContainer: p.primaryContainer,
      onPrimaryContainer: p.onPrimaryContainer,
      secondary: p.secondary,
      onSecondary: p.onSecondary,
      secondaryContainer: p.secondaryContainer,
      onSecondaryContainer: p.onSecondaryContainer,
      tertiary: const Color(0xFF117A5B),
      onTertiary: Colors.white,
      error: const Color(0xFFC62828),
      onError: Colors.white,
      errorContainer: const Color(0xFFFFE4E4),
      onErrorContainer: const Color(0xFF4A0A0A),
      surface: p.surface,
      onSurface: p.onSurface,
      onSurfaceVariant: p.onSurfaceVariant,
      outline: p.outline,
      outlineVariant: p.outlineVariant,
      shadow: const Color(0x33000000),
      scrim: Colors.black,
      inverseSurface: p.inverseSurface,
      onInverseSurface: p.onInverseSurface,
      inversePrimary: p.inversePrimary,
      surfaceContainerLowest: p.surface,
      surfaceContainerLow: p.surfaceContainerLow,
      surfaceContainer: p.surface,
      surfaceContainerHigh: p.surfaceContainerHigh,
      surfaceContainerHighest: p.surfaceContainerHighest,
    );

    return _build(scheme, p.canvas, p.toTokens(), familyFor(preset));
  }

  static ThemeData _build(
    ColorScheme c,
    Color canvas,
    AppThemeTokens tokens,
    String fontFamily,
  ) {
    final dark = c.brightness == Brightness.dark;
    final raised = dark ? c.surfaceContainerHigh : c.surface;
    final border = c.outline;
    final shadow = Colors.black.withValues(alpha: dark ? .36 : .12);
    RoundedRectangleBorder shape(double radius, [Color? edge]) =>
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: edge == null ? BorderSide.none : BorderSide(color: edge),
        );
    bool active(Set<WidgetState> states) =>
        states.contains(WidgetState.focused) ||
        states.contains(WidgetState.hovered);
    final edge = WidgetStateBorderSide.resolveWith(
      (states) => BorderSide(
        color: states.contains(WidgetState.disabled)
            ? c.outlineVariant
            : active(states) || states.contains(WidgetState.selected)
            ? c.primary
            : border,
      ),
    );
    final type = _typography(fontFamily);
    final title = type.titleLarge!.copyWith(fontSize: 19, color: c.onSurface);
    final button = AppButtons._base(type.labelLarge!);
    final panel = shape(tokens.panelRadius, c.outlineVariant);
    OutlineInputBorder input(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderSide: BorderSide(color: color, width: width),
          borderRadius: BorderRadius.circular(controlRadius),
        );
    return ThemeData(
      useMaterial3: true,
      fontFamily: fontFamily,
      textTheme: type,
      fontFamilyFallback: fonts,
      colorScheme: c,
      scaffoldBackgroundColor: canvas,
      canvasColor: canvas,
      dividerColor: c.outlineVariant,
      dividerTheme: DividerThemeData(color: c.outlineVariant, thickness: 1),
      hoverColor: c.primary.withValues(alpha: .08),
      focusColor: c.primary.withValues(alpha: .15),
      splashColor: c.primary.withValues(alpha: .12),
      splashFactory: InkRipple.splashFactory,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.windows: _CinemaTransition(),
          TargetPlatform.android: _CinemaTransition(),
        },
      ),
      extensions: <ThemeExtension<dynamic>>[tokens],
      appBarTheme: AppBarTheme(
        backgroundColor: dark ? c.surfaceContainerLow : c.surface,
        foregroundColor: c.onSurface,
        titleTextStyle: title,
        elevation: 0,
        scrolledUnderElevation: 1,
        shadowColor: shadow,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: c.surface,
        elevation: 1,
        shadowColor: shadow,
        surfaceTintColor: Colors.transparent,
        shape: panel,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: tokens.dialogSurface,
        surfaceTintColor: Colors.transparent,
        shadowColor: shadow,
        elevation: 12,
        shape: shape(sheetRadius, border),
        titleTextStyle: title,
        actionsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        dragHandleColor: c.onSurfaceVariant.withValues(alpha: .55),
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(sheetRadius),
          ),
          side: BorderSide(color: c.outlineVariant),
        ),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(c.surface),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shadowColor: WidgetStatePropertyAll(shadow),
          elevation: const WidgetStatePropertyAll(10),
          padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
          shape: WidgetStatePropertyAll(panel),
        ),
      ),
      menuButtonTheme: MenuButtonThemeData(
        style: ButtonStyle(
          shape: WidgetStatePropertyAll(shape(10)),
          textStyle: WidgetStatePropertyAll(type.bodyMedium),
          overlayColor: WidgetStateProperty.resolveWith(
            (states) => active(states) || states.contains(WidgetState.pressed)
                ? c.primary.withValues(alpha: .1)
                : null,
          ),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        shape: panel,
        color: c.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 10,
        shadowColor: shadow,
        position: PopupMenuPosition.under,
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 350),
        decoration: BoxDecoration(
          color: c.inverseSurface,
          borderRadius: BorderRadius.circular(8),
        ),
        textStyle: type.bodySmall!.copyWith(color: c.onInverseSurface),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 72,
        backgroundColor: dark ? c.surfaceContainerLow : c.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        indicatorColor: c.primaryContainer,
        indicatorShape: shape(14),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return type.labelSmall!.copyWith(
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? c.primary : c.onSurfaceVariant,
          );
        }),
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            color: states.contains(WidgetState.selected)
                ? c.primary
                : c.onSurfaceVariant,
          ),
        ),
      ),
      listTileTheme: ListTileThemeData(
        selectedTileColor: c.primary.withValues(alpha: .09),
        selectedColor: c.primary,
        iconColor: c.onSurfaceVariant,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: raised,
        selectedColor: c.primaryContainer,
        checkmarkColor: c.onPrimaryContainer,
        side: edge,
        labelStyle: type.labelMedium!.copyWith(color: c.onSurface),
        secondaryLabelStyle: type.labelMedium!.copyWith(
          color: c.onPrimaryContainer,
          fontWeight: FontWeight.w600,
        ),
        shape: const StadiumBorder(),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: AppButtons._filled(button, c),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: button.copyWith(
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) return null;
            return active(states) ? c.primary : c.onSurface;
          }),
          backgroundColor: WidgetStatePropertyAll(
            c.surface.withValues(alpha: .62),
          ),
          side: edge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: ButtonStyle(
          shape: WidgetStatePropertyAll(shape(controlRadius)),
          textStyle: WidgetStatePropertyAll(type.labelLarge),
          foregroundBuilder: AppButtons._press,
          animationDuration: quick,
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          textStyle: type.labelMedium!.copyWith(fontWeight: FontWeight.w600),
          shape: shape(controlRadius),
          selectedForegroundColor: c.onPrimaryContainer,
          selectedBackgroundColor: c.primaryContainer,
          side: BorderSide(color: border),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: raised,
        hintStyle: type.bodySmall!.copyWith(color: c.onSurfaceVariant),
        border: input(border),
        enabledBorder: input(border),
        focusedBorder: input(c.primary, 1.6),
        errorBorder: input(c.error),
        focusedErrorBorder: input(c.error, 1.6),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: c.primary,
        linearTrackColor: c.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(4),
        stopIndicatorColor: Colors.transparent,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: c.inverseSurface,
        contentTextStyle: type.bodyMedium!.copyWith(color: c.onInverseSurface),
        actionTextColor: c.inversePrimary,
        elevation: 6,
        behavior: SnackBarBehavior.floating,
        shape: shape(controlRadius, c.outlineVariant),
      ),
    );
  }
}

/// 主题扩展令牌：承载面板圆角、弹窗表面、播放器影院表面与首页精选 Banner 专属配色。
class AppThemeTokens extends ThemeExtension<AppThemeTokens> {
  const AppThemeTokens({
    required this.panelRadius,
    required this.dialogSurface,
    required this.playerSurface,
    required this.playerBorder,
    required this.playerScrimBase,
    required this.playerScrimTopAlpha,
    required this.playerScrimBottomAlpha,
    required this.playerAccent,
    required this.playerOnAccent,
    required this.playerText,
    required this.bannerSurface,
    required this.bannerBorder,
    required this.bannerGradientColors,
    required this.bannerBottomGradientColors,
    required this.bannerTagBackground,
    required this.bannerTagBorder,
    required this.bannerTagText,
    required this.bannerAccent,
    required this.bannerArrowBackground,
    required this.marqueeGlowInner,
    required this.marqueeGlowMid,
    required this.marqueeGlowOuter,
    required this.marqueeAperture,
  });

  final double panelRadius;
  final Color dialogSurface;
  final Color playerSurface;
  final Color playerBorder;
  final Color playerScrimBase;
  final double playerScrimTopAlpha;
  final double playerScrimBottomAlpha;
  final Color playerAccent;
  final Color playerOnAccent;
  final Color playerText;
  final Color bannerSurface;
  final Color bannerBorder;
  final List<Color> bannerGradientColors;
  final List<Color> bannerBottomGradientColors;
  final Color bannerTagBackground;
  final Color bannerTagBorder;
  final Color bannerTagText;
  final Color bannerAccent;
  final Color bannerArrowBackground;
  final Color marqueeGlowInner;
  final Color marqueeGlowMid;
  final Color marqueeGlowOuter;
  final Color marqueeAperture;

  static AppThemeTokens of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AppThemeTokens>() ??
        AppThemeTokens._fallback(theme.brightness);
  }

  factory AppThemeTokens._fallback(Brightness brightness) {
    final p = brightness == Brightness.dark
        ? _PresetPalette.inkCinemaDark
        : _PresetPalette.inkCinemaLight;
    return p.toTokens();
  }

  static List<Color> _lerpColors(
    List<Color> a,
    List<Color> b,
    double t,
  ) {
    final count = a.length < b.length ? a.length : b.length;
    return [
      for (var i = 0; i < count; i++) Color.lerp(a[i], b[i], t)!,
    ];
  }

  @override
  AppThemeTokens copyWith({
    double? panelRadius,
    Color? dialogSurface,
    Color? playerSurface,
    Color? playerBorder,
    Color? playerScrimBase,
    double? playerScrimTopAlpha,
    double? playerScrimBottomAlpha,
    Color? playerAccent,
    Color? playerOnAccent,
    Color? playerText,
    Color? bannerSurface,
    Color? bannerBorder,
    List<Color>? bannerGradientColors,
    List<Color>? bannerBottomGradientColors,
    Color? bannerTagBackground,
    Color? bannerTagBorder,
    Color? bannerTagText,
    Color? bannerAccent,
    Color? bannerArrowBackground,
    Color? marqueeGlowInner,
    Color? marqueeGlowMid,
    Color? marqueeGlowOuter,
    Color? marqueeAperture,
  }) {
    return AppThemeTokens(
      panelRadius: panelRadius ?? this.panelRadius,
      dialogSurface: dialogSurface ?? this.dialogSurface,
      playerSurface: playerSurface ?? this.playerSurface,
      playerBorder: playerBorder ?? this.playerBorder,
      playerScrimBase: playerScrimBase ?? this.playerScrimBase,
      playerScrimTopAlpha: playerScrimTopAlpha ?? this.playerScrimTopAlpha,
      playerScrimBottomAlpha:
          playerScrimBottomAlpha ?? this.playerScrimBottomAlpha,
      playerAccent: playerAccent ?? this.playerAccent,
      playerOnAccent: playerOnAccent ?? this.playerOnAccent,
      playerText: playerText ?? this.playerText,
      bannerSurface: bannerSurface ?? this.bannerSurface,
      bannerBorder: bannerBorder ?? this.bannerBorder,
      bannerGradientColors: bannerGradientColors ?? this.bannerGradientColors,
      bannerBottomGradientColors:
          bannerBottomGradientColors ?? this.bannerBottomGradientColors,
      bannerTagBackground: bannerTagBackground ?? this.bannerTagBackground,
      bannerTagBorder: bannerTagBorder ?? this.bannerTagBorder,
      bannerTagText: bannerTagText ?? this.bannerTagText,
      bannerAccent: bannerAccent ?? this.bannerAccent,
      bannerArrowBackground:
          bannerArrowBackground ?? this.bannerArrowBackground,
      marqueeGlowInner: marqueeGlowInner ?? this.marqueeGlowInner,
      marqueeGlowMid: marqueeGlowMid ?? this.marqueeGlowMid,
      marqueeGlowOuter: marqueeGlowOuter ?? this.marqueeGlowOuter,
      marqueeAperture: marqueeAperture ?? this.marqueeAperture,
    );
  }

  @override
  AppThemeTokens lerp(ThemeExtension<AppThemeTokens>? other, double t) {
    if (other is! AppThemeTokens) return this;
    double lerpDouble(double a, double b) => a + (b - a) * t;
    return AppThemeTokens(
      panelRadius: lerpDouble(panelRadius, other.panelRadius),
      dialogSurface: Color.lerp(dialogSurface, other.dialogSurface, t)!,
      playerSurface: Color.lerp(playerSurface, other.playerSurface, t)!,
      playerBorder: Color.lerp(playerBorder, other.playerBorder, t)!,
      playerScrimBase: Color.lerp(playerScrimBase, other.playerScrimBase, t)!,
      playerScrimTopAlpha: lerpDouble(
        playerScrimTopAlpha,
        other.playerScrimTopAlpha,
      ),
      playerScrimBottomAlpha: lerpDouble(
        playerScrimBottomAlpha,
        other.playerScrimBottomAlpha,
      ),
      playerAccent: Color.lerp(playerAccent, other.playerAccent, t)!,
      playerOnAccent: Color.lerp(playerOnAccent, other.playerOnAccent, t)!,
      playerText: Color.lerp(playerText, other.playerText, t)!,
      bannerSurface: Color.lerp(bannerSurface, other.bannerSurface, t)!,
      bannerBorder: Color.lerp(bannerBorder, other.bannerBorder, t)!,
      bannerGradientColors: _lerpColors(
        bannerGradientColors,
        other.bannerGradientColors,
        t,
      ),
      bannerBottomGradientColors: _lerpColors(
        bannerBottomGradientColors,
        other.bannerBottomGradientColors,
        t,
      ),
      bannerTagBackground: Color.lerp(
        bannerTagBackground,
        other.bannerTagBackground,
        t,
      )!,
      bannerTagBorder: Color.lerp(bannerTagBorder, other.bannerTagBorder, t)!,
      bannerTagText: Color.lerp(bannerTagText, other.bannerTagText, t)!,
      bannerAccent: Color.lerp(bannerAccent, other.bannerAccent, t)!,
      bannerArrowBackground: Color.lerp(
        bannerArrowBackground,
        other.bannerArrowBackground,
        t,
      )!,
      marqueeGlowInner: Color.lerp(marqueeGlowInner, other.marqueeGlowInner, t)!,
      marqueeGlowMid: Color.lerp(marqueeGlowMid, other.marqueeGlowMid, t)!,
      marqueeGlowOuter: Color.lerp(marqueeGlowOuter, other.marqueeGlowOuter, t)!,
      marqueeAperture: Color.lerp(marqueeAperture, other.marqueeAperture, t)!,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is AppThemeTokens &&
        other.panelRadius == panelRadius &&
        other.dialogSurface == dialogSurface &&
        other.playerSurface == playerSurface &&
        other.playerBorder == playerBorder &&
        other.playerScrimBase == playerScrimBase &&
        other.playerScrimTopAlpha == playerScrimTopAlpha &&
        other.playerScrimBottomAlpha == playerScrimBottomAlpha &&
        other.playerAccent == playerAccent &&
        other.playerOnAccent == playerOnAccent &&
        other.playerText == playerText &&
        other.bannerSurface == bannerSurface &&
        other.bannerBorder == bannerBorder &&
        listEquals(other.bannerGradientColors, bannerGradientColors) &&
        listEquals(
          other.bannerBottomGradientColors,
          bannerBottomGradientColors,
        ) &&
        other.bannerTagBackground == bannerTagBackground &&
        other.bannerTagBorder == bannerTagBorder &&
        other.bannerTagText == bannerTagText &&
        other.bannerAccent == bannerAccent &&
        other.bannerArrowBackground == bannerArrowBackground &&
        other.marqueeGlowInner == marqueeGlowInner &&
        other.marqueeGlowMid == marqueeGlowMid &&
        other.marqueeGlowOuter == marqueeGlowOuter &&
        other.marqueeAperture == marqueeAperture;
  }

  @override
  int get hashCode => Object.hashAll([
        panelRadius,
        dialogSurface,
        playerSurface,
        playerBorder,
        playerScrimBase,
        playerScrimTopAlpha,
        playerScrimBottomAlpha,
        playerAccent,
        playerOnAccent,
        playerText,
        bannerSurface,
        bannerBorder,
        Object.hashAll(bannerGradientColors),
        Object.hashAll(bannerBottomGradientColors),
        bannerTagBackground,
        bannerTagBorder,
        bannerTagText,
        bannerAccent,
        bannerArrowBackground,
        marqueeGlowInner,
        marqueeGlowMid,
        marqueeGlowOuter,
        marqueeAperture,
      ]);
}

class _PresetPalette {
  const _PresetPalette({
    required this.canvas,
    required this.surface,
    required this.surfaceContainerLow,
    required this.surfaceContainerHigh,
    required this.surfaceContainerHighest,
    required this.outlineVariant,
    required this.outline,
    required this.onSurface,
    required this.onSurfaceVariant,
    required this.primary,
    required this.onPrimary,
    required this.primaryContainer,
    required this.onPrimaryContainer,
    required this.secondary,
    required this.onSecondary,
    required this.secondaryContainer,
    required this.onSecondaryContainer,
    required this.inverseSurface,
    required this.onInverseSurface,
    required this.inversePrimary,
    required this.panelRadius,
    required this.dialogSurface,
    required this.playerSurface,
    required this.playerBorder,
    required this.playerScrimBase,
    required this.playerScrimTopAlpha,
    required this.playerScrimBottomAlpha,
    required this.playerAccent,
    required this.playerOnAccent,
    required this.bannerSurface,
    required this.bannerBorder,
    required this.bannerGradientColors,
    required this.bannerBottomGradientColors,
    required this.bannerTagBackground,
    required this.bannerTagBorder,
    required this.bannerTagText,
    required this.bannerAccent,
    required this.bannerArrowBackground,
    required this.marqueeGlowInner,
    required this.marqueeGlowMid,
    required this.marqueeGlowOuter,
    required this.marqueeAperture,
  });

  final Color canvas;
  final Color surface;
  final Color surfaceContainerLow;
  final Color surfaceContainerHigh;
  final Color surfaceContainerHighest;
  final Color outlineVariant;
  final Color outline;
  final Color onSurface;
  final Color onSurfaceVariant;
  final Color primary;
  final Color onPrimary;
  final Color primaryContainer;
  final Color onPrimaryContainer;
  final Color secondary;
  final Color onSecondary;
  final Color secondaryContainer;
  final Color onSecondaryContainer;
  final Color inverseSurface;
  final Color onInverseSurface;
  final Color inversePrimary;
  final double panelRadius;
  final Color dialogSurface;
  final Color playerSurface;
  final Color playerBorder;
  final Color playerScrimBase;
  final double playerScrimTopAlpha;
  final double playerScrimBottomAlpha;
  final Color playerAccent;
  final Color playerOnAccent;
  final Color bannerSurface;
  final Color bannerBorder;
  final List<Color> bannerGradientColors;
  final List<Color> bannerBottomGradientColors;
  final Color bannerTagBackground;
  final Color bannerTagBorder;
  final Color bannerTagText;
  final Color bannerAccent;
  final Color bannerArrowBackground;
  final Color marqueeGlowInner;
  final Color marqueeGlowMid;
  final Color marqueeGlowOuter;
  final Color marqueeAperture;

  AppThemeTokens toTokens() => AppThemeTokens(
        panelRadius: panelRadius,
        dialogSurface: dialogSurface,
        playerSurface: playerSurface,
        playerBorder: playerBorder,
        playerScrimBase: playerScrimBase,
        playerScrimTopAlpha: playerScrimTopAlpha,
        playerScrimBottomAlpha: playerScrimBottomAlpha,
        playerAccent: playerAccent,
        playerOnAccent: playerOnAccent,
        playerText: const Color(0xFFF5F5F5),
        bannerSurface: bannerSurface,
        bannerBorder: bannerBorder,
        bannerGradientColors: bannerGradientColors,
        bannerBottomGradientColors: bannerBottomGradientColors,
        bannerTagBackground: bannerTagBackground,
        bannerTagBorder: bannerTagBorder,
        bannerTagText: bannerTagText,
        bannerAccent: bannerAccent,
        bannerArrowBackground: bannerArrowBackground,
        marqueeGlowInner: marqueeGlowInner,
        marqueeGlowMid: marqueeGlowMid,
        marqueeGlowOuter: marqueeGlowOuter,
        marqueeAperture: marqueeAperture,
      );

  // ---------- 经典 classic ----------
  static const classicDark = _PresetPalette(
    canvas: Color(0xFF050911),
    surface: Color(0xFF101925),
    surfaceContainerLow: Color(0xFF0A111C),
    surfaceContainerHigh: Color(0xFF1B2739),
    surfaceContainerHighest: Color(0xFF222E42),
    outlineVariant: Color(0xFF2A394E),
    outline: Color(0xFF425672),
    onSurface: Color(0xFFF3F6FA),
    onSurfaceVariant: Color(0xFFADBED2),
    primary: Color(0xFF62D9FF),
    onPrimary: Color(0xFF00131C),
    primaryContainer: Color(0xFF103B50),
    onPrimaryContainer: Color(0xFFBDEEFF),
    secondary: Color(0xFF8BB8D9),
    onSecondary: Color(0xFF081826),
    secondaryContainer: Color(0xFF192B3D),
    onSecondaryContainer: Color(0xFFD6E8F8),
    inverseSurface: Color(0xFFE8EEF5),
    onInverseSurface: Color(0xFF0C121C),
    inversePrimary: Color(0xFF006898),
    panelRadius: 16,
    dialogSurface: Color(0xFF101925),
    playerSurface: Color(0xFF0B111B),
    playerBorder: Color(0xFF1F2B3D),
    playerScrimBase: Color(0xFF0B111B),
    playerScrimTopAlpha: 0.78,
    playerScrimBottomAlpha: 0.88,
    playerAccent: Color(0xFF62D9FF),
    playerOnAccent: Color(0xFF00131C),
    bannerSurface: Color(0xFF0A111D),
    bannerBorder: Color(0xFF2A394E),
    bannerGradientColors: [
      Color(0xFF07101D),
      Color(0xEE091425),
      Color(0x82091629),
      Color(0x21091629),
    ],
    bannerBottomGradientColors: [
      Colors.transparent,
      Color(0x08030A15),
      Color(0x94030A15),
    ],
    bannerTagBackground: Color(0xCC103B50),
    bannerTagBorder: Color(0x605DD9FF),
    bannerTagText: Color(0xFFBCEFFF),
    bannerAccent: Color(0xFF62D9FF),
    bannerArrowBackground: Color(0x850B111B),
    marqueeGlowInner: Color(0xFF227496),
    marqueeGlowMid: Color(0xFF14324D),
    marqueeGlowOuter: Color(0xFF08101E),
    marqueeAperture: Color(0xFF9AE9FF),
  );

  static const classicLight = _PresetPalette(
    canvas: Color(0xFFF3F5F9),
    surface: Color(0xFFFFFFFF),
    surfaceContainerLow: Color(0xFFF9FAFB),
    surfaceContainerHigh: Color(0xFFEAECEF),
    surfaceContainerHighest: Color(0xFFE0E4EB),
    outlineVariant: Color(0xFFD9E0E9),
    outline: Color(0xFFBCCADA),
    onSurface: Color(0xFF1D1D1F),
    onSurfaceVariant: Color(0xFF526074),
    primary: Color(0xFF006898),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFD6EEF9),
    onPrimaryContainer: Color(0xFF00273B),
    secondary: Color(0xFF3E5368),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFE4ECF4),
    onSecondaryContainer: Color(0xFF162433),
    inverseSurface: Color(0xFF1D1D1F),
    onInverseSurface: Color(0xFFF5F5F7),
    inversePrimary: Color(0xFF62D9FF),
    panelRadius: 16,
    dialogSurface: Color(0xFFFFFFFF),
    playerSurface: Color(0xFF0B111B),
    playerBorder: Color(0xFF1F2B3D),
    playerScrimBase: Color(0xFF0B111B),
    playerScrimTopAlpha: 0.78,
    playerScrimBottomAlpha: 0.88,
    playerAccent: Color(0xFF62D9FF),
    playerOnAccent: Color(0xFF00131C),
    bannerSurface: Color(0xFF0A111D),
    bannerBorder: Color(0xFF2A394E),
    bannerGradientColors: [
      Color(0xFF07101D),
      Color(0xEE091425),
      Color(0x82091629),
      Color(0x21091629),
    ],
    bannerBottomGradientColors: [
      Colors.transparent,
      Color(0x08030A15),
      Color(0x94030A15),
    ],
    bannerTagBackground: Color(0xCC103B50),
    bannerTagBorder: Color(0x605DD9FF),
    bannerTagText: Color(0xFFBCEFFF),
    bannerAccent: Color(0xFF62D9FF),
    bannerArrowBackground: Color(0x850B111B),
    marqueeGlowInner: Color(0xFF227496),
    marqueeGlowMid: Color(0xFF14324D),
    marqueeGlowOuter: Color(0xFF08101E),
    marqueeAperture: Color(0xFF9AE9FF),
  );

  // ---------- 墨夜影院 inkCinema ----------
  static const inkCinemaDark = _PresetPalette(
    canvas: Color(0xFF0D0F14),
    surface: Color(0xFF161A22),
    surfaceContainerLow: Color(0xFF12151C),
    surfaceContainerHigh: Color(0xFF202530),
    surfaceContainerHighest: Color(0xFF29303E),
    outlineVariant: Color(0xFF303747),
    outline: Color(0xFF454F63),
    onSurface: Color(0xFFE8EBF0),
    onSurfaceVariant: Color(0xFFB0B8C6),
    primary: Color(0xFFE2C795),
    onPrimary: Color(0xFF211A0D),
    primaryContainer: Color(0xFF332A1B),
    onPrimaryContainer: Color(0xFFF4E2BC),
    secondary: Color(0xFFC8B48E),
    onSecondary: Color(0xFF241D10),
    secondaryContainer: Color(0xFF242A36),
    onSecondaryContainer: Color(0xFFDDE2EC),
    inverseSurface: Color(0xFFECEEF2),
    onInverseSurface: Color(0xFF181C24),
    inversePrimary: Color(0xFF73551B),
    panelRadius: 10,
    dialogSurface: Color(0xFF161A22),
    playerSurface: Color(0xFF0D0F14),
    playerBorder: Color(0xFF2E2D33),
    playerScrimBase: Color(0xFF0D0F14),
    playerScrimTopAlpha: 0.80,
    playerScrimBottomAlpha: 0.90,
    playerAccent: Color(0xFFE2C795),
    playerOnAccent: Color(0xFF211A0D),
    bannerSurface: Color(0xFF16161A),
    bannerBorder: Color(0xFF3A3832),
    bannerGradientColors: [
      Color(0xFF141418),
      Color(0xEE18171B),
      Color(0x821A191D),
      Color(0x211A191D),
    ],
    bannerBottomGradientColors: [
      Colors.transparent,
      Color(0x080E0E10),
      Color(0x940E0E10),
    ],
    bannerTagBackground: Color(0xCC332A1B),
    bannerTagBorder: Color(0x66E2C795),
    bannerTagText: Color(0xFFF4E2BC),
    bannerAccent: Color(0xFFE2C795),
    bannerArrowBackground: Color(0x85141418),
    marqueeGlowInner: Color(0xFF5C4B2A),
    marqueeGlowMid: Color(0xFF2A251C),
    marqueeGlowOuter: Color(0xFF141418),
    marqueeAperture: Color(0xFFF6E7C6),
  );

  static const inkCinemaLight = _PresetPalette(
    canvas: Color(0xFFF3F4F6),
    surface: Color(0xFFFCFCFD),
    surfaceContainerLow: Color(0xFFF8F9FA),
    surfaceContainerHigh: Color(0xFFEAEDF2),
    surfaceContainerHighest: Color(0xFFDFE3EA),
    outlineVariant: Color(0xFFD8DCE3),
    outline: Color(0xFFBCC3CE),
    onSurface: Color(0xFF22262E),
    onSurfaceVariant: Color(0xFF4F5866),
    primary: Color(0xFF73551B),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFF3E7CC),
    onPrimaryContainer: Color(0xFF2E2108),
    secondary: Color(0xFF5D4E35),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFE6E9EF),
    onSecondaryContainer: Color(0xFF242A34),
    inverseSurface: Color(0xFF22262E),
    onInverseSurface: Color(0xFFF3F4F6),
    inversePrimary: Color(0xFFE2C795),
    panelRadius: 10,
    dialogSurface: Color(0xFFFFFFFF),
    playerSurface: Color(0xFF0D0F14),
    playerBorder: Color(0xFF2E2D33),
    playerScrimBase: Color(0xFF0D0F14),
    playerScrimTopAlpha: 0.80,
    playerScrimBottomAlpha: 0.90,
    playerAccent: Color(0xFFE2C795),
    playerOnAccent: Color(0xFF211A0D),
    bannerSurface: Color(0xFF16161A),
    bannerBorder: Color(0xFF3A3832),
    bannerGradientColors: [
      Color(0xFF141418),
      Color(0xEE18171B),
      Color(0x821A191D),
      Color(0x211A191D),
    ],
    bannerBottomGradientColors: [
      Colors.transparent,
      Color(0x080E0E10),
      Color(0x940E0E10),
    ],
    bannerTagBackground: Color(0xCC332A1B),
    bannerTagBorder: Color(0x66E2C795),
    bannerTagText: Color(0xFFF4E2BC),
    bannerAccent: Color(0xFFE2C795),
    bannerArrowBackground: Color(0x85141418),
    marqueeGlowInner: Color(0xFF5C4B2A),
    marqueeGlowMid: Color(0xFF2A251C),
    marqueeGlowOuter: Color(0xFF141418),
    marqueeAperture: Color(0xFFF6E7C6),
  );

  // ---------- 暖纸书房 warmPaper ----------
  static const warmPaperDark = _PresetPalette(
    canvas: Color(0xFF1E1916),
    surface: Color(0xFF29221E),
    surfaceContainerLow: Color(0xFF231D1A),
    surfaceContainerHigh: Color(0xFF352C27),
    surfaceContainerHighest: Color(0xFF40352F),
    outlineVariant: Color(0xFF4D4038),
    outline: Color(0xFF66564C),
    onSurface: Color(0xFFF0E6D8),
    onSurfaceVariant: Color(0xFFC8B9A9),
    primary: Color(0xFFEDB18F),
    onPrimary: Color(0xFF35190D),
    primaryContainer: Color(0xFF4B2B1E),
    onPrimaryContainer: Color(0xFFFCE0CE),
    secondary: Color(0xFFD6B49A),
    onSecondary: Color(0xFF2E1A10),
    secondaryContainer: Color(0xFF3B312B),
    onSecondaryContainer: Color(0xFFEADFD2),
    inverseSurface: Color(0xFFF2EAE0),
    onInverseSurface: Color(0xFF2B211B),
    inversePrimary: Color(0xFF98462F),
    panelRadius: 16,
    dialogSurface: Color(0xFF29221E),
    playerSurface: Color(0xFF1E1916),
    playerBorder: Color(0xFF3D332B),
    playerScrimBase: Color(0xFF1E1916),
    playerScrimTopAlpha: 0.84,
    playerScrimBottomAlpha: 0.90,
    playerAccent: Color(0xFFEDB18F),
    playerOnAccent: Color(0xFF35190D),
    bannerSurface: Color(0xFF231D19),
    bannerBorder: Color(0xFF4D4038),
    bannerGradientColors: [
      Color(0xFF1E1916),
      Color(0xEE241D18),
      Color(0x822A221C),
      Color(0x212A221C),
    ],
    bannerBottomGradientColors: [
      Colors.transparent,
      Color(0x08141010),
      Color(0x94141010),
    ],
    bannerTagBackground: Color(0xCC4B2B1E),
    bannerTagBorder: Color(0x66EDB18F),
    bannerTagText: Color(0xFFFCE0CE),
    bannerAccent: Color(0xFFEDB18F),
    bannerArrowBackground: Color(0x851E1916),
    marqueeGlowInner: Color(0xFF6E3B26),
    marqueeGlowMid: Color(0xFF38231A),
    marqueeGlowOuter: Color(0xFF1E1916),
    marqueeAperture: Color(0xFFFAD7C2),
  );

  static const warmPaperLight = _PresetPalette(
    canvas: Color(0xFFF6F0E6),
    surface: Color(0xFFFFF9F0),
    surfaceContainerLow: Color(0xFFFBF5EC),
    surfaceContainerHigh: Color(0xFFEFE6D8),
    surfaceContainerHighest: Color(0xFFE5D9C7),
    outlineVariant: Color(0xFFDDD0BF),
    outline: Color(0xFFC7B6A1),
    onSurface: Color(0xFF382F28),
    onSurfaceVariant: Color(0xFF625446),
    primary: Color(0xFF98462F),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFF3DDD4),
    onPrimaryContainer: Color(0xFF3D170C),
    secondary: Color(0xFF6E4B38),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFEDE2D4),
    onSecondaryContainer: Color(0xFF382E25),
    inverseSurface: Color(0xFF2B241F),
    onInverseSurface: Color(0xFFF6F0E6),
    inversePrimary: Color(0xFFEDB18F),
    panelRadius: 16,
    dialogSurface: Color(0xFFFFFCF7),
    playerSurface: Color(0xFF1E1916),
    playerBorder: Color(0xFF3D332B),
    playerScrimBase: Color(0xFF1E1916),
    playerScrimTopAlpha: 0.84,
    playerScrimBottomAlpha: 0.90,
    playerAccent: Color(0xFFEDB18F),
    playerOnAccent: Color(0xFF35190D),
    bannerSurface: Color(0xFF231D19),
    bannerBorder: Color(0xFF4D4038),
    bannerGradientColors: [
      Color(0xFF1E1916),
      Color(0xEE241D18),
      Color(0x822A221C),
      Color(0x212A221C),
    ],
    bannerBottomGradientColors: [
      Colors.transparent,
      Color(0x08141010),
      Color(0x94141010),
    ],
    bannerTagBackground: Color(0xCC4B2B1E),
    bannerTagBorder: Color(0x66EDB18F),
    bannerTagText: Color(0xFFFCE0CE),
    bannerAccent: Color(0xFFEDB18F),
    bannerArrowBackground: Color(0x851E1916),
    marqueeGlowInner: Color(0xFF6E3B26),
    marqueeGlowMid: Color(0xFF38231A),
    marqueeGlowOuter: Color(0xFF1E1916),
    marqueeAperture: Color(0xFFFAD7C2),
  );
}

class _CinemaTransition extends PageTransitionsBuilder {
  const _CinemaTransition();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (route.isFirst || MediaQuery.disableAnimationsOf(context)) return child;
    final progress = animation.drive(CurveTween(curve: AppTheme.curve));
    return FadeTransition(
      opacity: progress,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, .018),
          end: Offset.zero,
        ).animate(progress),
        child: child,
      ),
    );
  }
}
