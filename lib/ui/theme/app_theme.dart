import 'package:flutter/material.dart';

/// 明暗主题共享尺寸和交互反馈。视频画布单独使用深色表面。
abstract final class AppTheme {
  // 显式样式也应继承系统中文字体回退，避免仅继承图标字体。
  static const fonts = [
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'Noto Sans CJK SC',
    'Roboto',
  ];
  static const double controlRadius = 12;
  static const double panelRadius = 16;
  static const double sheetRadius = 22;
  static const quick = Duration(milliseconds: 160);
  static const transition = Duration(milliseconds: 240);
  static const curve = Curves.easeOutCubic;

  // 夜晚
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

  static ThemeData dark() {
    const scheme = ColorScheme(
      brightness: Brightness.dark,
      primary: primeCyan,
      onPrimary: Color(0xFF00131C),
      primaryContainer: Color(0xFF103B50),
      onPrimaryContainer: Color(0xFFBDEEFF),
      secondary: Color(0xFF8BB8D9),
      onSecondary: Color(0xFF081826),
      secondaryContainer: Color(0xFF192B3D),
      onSecondaryContainer: Color(0xFFD6E8F8),
      tertiary: Color(0xFF38D39F),
      onTertiary: Color(0xFF002116),
      error: Color(0xFFFF6B6B),
      onError: Color(0xFF2B0000),
      errorContainer: Color(0xFF4F1418),
      onErrorContainer: Color(0xFFFFDADA),
      surface: darkSurface,
      onSurface: darkTextPrimary,
      onSurfaceVariant: darkTextSecondary,
      outline: Color(0xFF34445E),
      outlineVariant: darkBorder,
      shadow: Colors.black,
      scrim: Colors.black,
      inverseSurface: Color(0xFFE8EEF5),
      onInverseSurface: Color(0xFF0C121C),
      inversePrimary: primeBlueLight,
      surfaceContainerLowest: darkCanvas,
      surfaceContainerLow: Color(0xFF0A111C),
      surfaceContainer: darkSurface,
      surfaceContainerHigh: darkSurfaceHigh,
      surfaceContainerHighest: Color(0xFF222E42),
    );

    return _build(scheme, darkCanvas);
  }

  static ThemeData light() {
    const scheme = ColorScheme(
      brightness: Brightness.light,
      primary: primeBlueLight,
      onPrimary: Colors.white,
      primaryContainer: Color(0xFFD6EEF9),
      onPrimaryContainer: Color(0xFF00273B),
      secondary: Color(0xFF3E5368),
      onSecondary: Colors.white,
      secondaryContainer: Color(0xFFE4ECF4),
      onSecondaryContainer: Color(0xFF162433),
      tertiary: Color(0xFF117A5B),
      onTertiary: Colors.white,
      error: Color(0xFFC62828),
      onError: Colors.white,
      errorContainer: Color(0xFFFFE4E4),
      onErrorContainer: Color(0xFF4A0A0A),
      surface: lightSurface,
      onSurface: lightTextPrimary,
      onSurfaceVariant: lightTextSecondary,
      outline: Color(0xFFC6CBD4),
      outlineVariant: lightBorder,
      shadow: Color(0x33000000),
      scrim: Colors.black,
      inverseSurface: Color(0xFF1D1D1F),
      onInverseSurface: Color(0xFFF5F5F7),
      inversePrimary: primeCyan,
      surfaceContainerLowest: Colors.white,
      surfaceContainerLow: Color(0xFFF9FAFB),
      surfaceContainer: lightSurface,
      surfaceContainerHigh: lightSurfaceHigh,
      surfaceContainerHighest: Color(0xFFE0E4EB),
    );

    return _build(scheme, lightCanvas);
  }

  static ThemeData _build(ColorScheme c, Color canvas) {
    final dark = c.brightness == Brightness.dark;
    final raised = dark ? c.surfaceContainerHigh : c.surface;
    final border = dark ? const Color(0xFF425672) : const Color(0xFFBCCADA);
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
    final baseButton = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(64, 44)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 16),
      ),
      shape: WidgetStatePropertyAll(shape(controlRadius)),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(
          fontFamily: 'Roboto',
          fontFamilyFallback: fonts,
          fontSize: 14,
          fontWeight: FontWeight.w700,
        ),
      ),
      animationDuration: quick,
    );
    final panel = shape(panelRadius, c.outlineVariant);
    OutlineInputBorder input(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderSide: BorderSide(color: color, width: width),
          borderRadius: BorderRadius.circular(controlRadius),
        );
    return ThemeData(
      useMaterial3: true,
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
      appBarTheme: AppBarTheme(
        backgroundColor: dark ? c.surfaceContainerLow : c.surface,
        foregroundColor: c.onSurface,
        titleTextStyle: TextStyle(
          fontFamily: 'Roboto',
          fontFamilyFallback: fonts,
          fontSize: 19,
          fontWeight: FontWeight.w700,
          color: c.onSurface,
        ),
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
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        shadowColor: shadow,
        elevation: 12,
        shape: shape(sheetRadius, border),
        titleTextStyle: TextStyle(
          fontFamily: 'Roboto',
          fontFamilyFallback: fonts,
          color: c.onSurface,
          fontSize: 19,
          fontWeight: FontWeight.w700,
        ),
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
          overlayColor: WidgetStatePropertyAll(c.primary.withValues(alpha: .1)),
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
        textStyle: TextStyle(
          fontFamily: 'Roboto',
          fontFamilyFallback: fonts,
          color: c.onInverseSurface,
          fontSize: 13,
        ),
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
          return TextStyle(
            fontFamily: 'Roboto',
            fontFamilyFallback: fonts,
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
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
        labelStyle: TextStyle(
          fontFamily: 'Roboto',
          fontFamilyFallback: fonts,
          color: c.onSurface,
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
        secondaryLabelStyle: TextStyle(
          fontFamily: 'Roboto',
          fontFamilyFallback: fonts,
          color: c.onPrimaryContainer,
          fontSize: 13,
          fontWeight: FontWeight.w700,
        ),
        shape: shape(controlRadius),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: baseButton.copyWith(
          elevation: WidgetStateProperty.resolveWith(
            (states) => active(states) ? 3 : 0,
          ),
          shadowColor: WidgetStatePropertyAll(c.primary.withValues(alpha: .35)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: baseButton.copyWith(
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.disabled) ? null : c.onSurface,
          ),
          backgroundColor: WidgetStatePropertyAll(
            c.surface.withValues(alpha: .54),
          ),
          side: edge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: shape(controlRadius),
          textStyle: const TextStyle(
            fontFamily: 'Roboto',
            fontFamilyFallback: fonts,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          shape: shape(controlRadius),
          selectedForegroundColor: c.onPrimaryContainer,
          selectedBackgroundColor: c.primaryContainer,
          side: BorderSide(color: border),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: raised,
        hintStyle: TextStyle(
          fontFamily: 'Roboto',
          fontFamilyFallback: fonts,
          color: c.onSurfaceVariant,
          fontSize: 13,
        ),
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
        backgroundColor: dark ? c.surfaceContainerHigh : lightTextPrimary,
        contentTextStyle: const TextStyle(
          fontFamily: 'Roboto',
          fontFamilyFallback: fonts,
          color: darkTextPrimary,
          height: 1.45,
        ),
        actionTextColor: primeCyan,
        elevation: 6,
        behavior: SnackBarBehavior.floating,
        shape: shape(controlRadius, darkBorder),
      ),
    );
  }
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
