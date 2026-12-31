part of 'app_theme.dart';

/// 普通操作保留圆角矩形，画面上的播放与收藏使用胶囊轮廓。
abstract final class AppButtons {
  static const _regular = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(14)),
  );
  static const _pill = StadiumBorder();

  static const sheen = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0x0C8FF3FF), Color(0x006BDFFF), Color(0x204065DA)],
  );

  static ButtonStyle _base(TextStyle label) => ButtonStyle(
    minimumSize: const WidgetStatePropertyAll(Size(64, 44)),
    visualDensity: VisualDensity.standard,
    padding: const WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: 16, vertical: 9),
    ),
    shape: const WidgetStatePropertyAll(_regular),
    textStyle: WidgetStatePropertyAll(
      label.copyWith(fontSize: 14.5, letterSpacing: .45),
    ),
    iconSize: const WidgetStatePropertyAll(19),
    foregroundBuilder: _press,
    animationDuration: AppTheme.quick,
  );

  // 只缩放图标与文字，点击范围、焦点轮廓和相邻控件都保持原位。
  static Widget _press(
    BuildContext context,
    Set<WidgetState> states,
    Widget? child,
  ) {
    final down = states.contains(WidgetState.pressed);
    if (MediaQuery.disableAnimationsOf(context)) {
      return child ?? const SizedBox.shrink();
    }
    return AnimatedScale(
      scale: down ? .96 : 1,
      duration: down ? const Duration(milliseconds: 85) : AppTheme.quick,
      curve: AppTheme.curve,
      child: child,
    );
  }

  // FilledButton 默认不裁剪子树。亮面与按钮共用轮廓，避免圆角外露出方形色块。
  static ButtonLayerBuilder _sheen(OutlinedBorder shape) =>
      (context, states, child) {
        return DecoratedBox(
          decoration: ShapeDecoration(
            shape: shape,
            gradient: states.contains(WidgetState.disabled) ? null : sheen,
          ),
          child: child,
        );
      };

  static ButtonStyle _filled(ButtonStyle base, ColorScheme colors) =>
      base.copyWith(
        backgroundBuilder: _sheen(_regular),
        elevation: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled) ||
              states.contains(WidgetState.pressed)) {
            return 0;
          }
          return states.contains(WidgetState.hovered) ? 4 : 1;
        }),
        side: WidgetStateBorderSide.resolveWith(
          (states) =>
              states.contains(WidgetState.focused) &&
                  !states.contains(WidgetState.disabled)
              ? BorderSide(color: colors.inverseSurface, width: 2)
              : BorderSide.none,
        ),
        shadowColor: WidgetStatePropertyAll(
          colors.primary.withValues(alpha: .32),
        ),
      );

  static ButtonStyle _feature(ThemeData theme) => ButtonStyle(
    minimumSize: const WidgetStatePropertyAll(Size(64, 48)),
    shape: const WidgetStatePropertyAll(_pill),
    padding: const WidgetStatePropertyAll(
      EdgeInsetsDirectional.fromSTEB(14, 9, 18, 9),
    ),
    textStyle: WidgetStatePropertyAll(
      theme.textTheme.labelLarge!.copyWith(
        fontSize: 15,
        letterSpacing: .65,
        fontWeight: FontWeight.w700,
      ),
    ),
  );

  static ButtonStyle watch(ThemeData theme) => _feature(theme).copyWith(
    backgroundBuilder: _sheen(_pill),
    backgroundColor: const WidgetStatePropertyAll(Colors.white),
    foregroundColor: const WidgetStatePropertyAll(Color(0xFF07182C)),
    overlayColor: WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.pressed)
          ? const Color(0x30006898)
          : const Color(0x1862D9FF),
    ),
    shadowColor: const WidgetStatePropertyAll(Color(0x805BC6FF)),
    side: WidgetStateBorderSide.resolveWith(
      (states) => states.contains(WidgetState.focused)
          ? const BorderSide(color: AppTheme.primeBlueLight, width: 2)
          : BorderSide.none,
    ),
  );

  static ButtonStyle favorite(ThemeData theme, {required bool selected}) =>
      _feature(theme).copyWith(
        foregroundColor: WidgetStatePropertyAll(
          selected ? const Color(0xFFB8F2FF) : Colors.white,
        ),
        backgroundColor: WidgetStatePropertyAll(
          selected ? const Color(0xE0104056) : const Color(0xBD1A2839),
        ),
        overlayColor: const WidgetStatePropertyAll(Colors.white12),
        side: WidgetStateBorderSide.resolveWith((states) {
          final focus = states.contains(WidgetState.focused);
          return BorderSide(
            color: focus || states.contains(WidgetState.hovered)
                ? Colors.white
                : selected
                ? AppTheme.primeCyan
                : Colors.white38,
            width: focus ? 2 : 1,
          );
        }),
      );
}
