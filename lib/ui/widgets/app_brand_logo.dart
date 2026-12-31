import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../services/settings_service.dart';

/// 应用品牌图标：优先展示用户自定义的本地光栅图标，未设置时回退默认原创图标。
class AppBrandLogo extends StatelessWidget {
  const AppBrandLogo({
    super.key,
    required this.settingsController,
    this.size = 32,
    this.borderRadius,
  });

  final AppSettingsController settingsController;
  final double size;
  final double? borderRadius;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settingsController,
      builder: (context, _) {
        final radius = borderRadius ?? (size * 0.26).clamp(6.0, 14.0);
        final Uint8List? customBytes = settingsController.customAppIconBytes;

        Widget content;
        if (customBytes != null) {
          content = Image.memory(
            customBytes,
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: (size * 3).round(),
            gaplessPlayback: true,
            errorBuilder: (context, _, _) => _defaultAsset(context, size),
          );
        } else {
          content = _defaultAsset(context, size);
        }

        return ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: SizedBox(width: size, height: size, child: content),
        );
      },
    );
  }

  static Widget _defaultAsset(BuildContext context, double size) {
    final colorScheme = Theme.of(context).colorScheme;
    return Image.asset(
      'assets/icon/app_icon.png',
      width: size,
      height: size,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => Container(
        width: size,
        height: size,
        color: colorScheme.primary,
        alignment: Alignment.center,
        child: Icon(
          Icons.play_arrow_rounded,
          size: size * 0.68,
          color: colorScheme.onPrimary,
        ),
      ),
    );
  }
}
