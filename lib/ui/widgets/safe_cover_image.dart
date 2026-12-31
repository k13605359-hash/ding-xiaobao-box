import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/network/cover_image_loader.dart';
import '../../core/security/security_guard.dart';

/// 安全封面组件：经 [CoverImageLoader]（SafeHttpClient 限 3 MB）拉取字节后 Image.memory 渲染。
class SafeCoverImage extends StatefulWidget {
  const SafeCoverImage({
    super.key,
    required this.url,
    required this.allowLan,
    required this.fallback,
    this.allowLanProvider,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.decodeWidth = 360,
    this.loader,
  });

  final String url;
  final bool allowLan;
  final bool Function()? allowLanProvider;
  final Widget fallback;
  final BoxFit fit;
  final double? width;
  final double? height;

  /// 解码目标宽度（限制大图解码内存，防图片炸弹）。
  final int decodeWidth;
  final CoverImageLoader? loader;

  @override
  State<SafeCoverImage> createState() => _SafeCoverImageState();
}

class _SafeCoverImageState extends State<SafeCoverImage> {
  Uint8List? _bytes;
  int _requestId = 0;

  CoverImageLoader get _loader => widget.loader ?? CoverImageLoader.instance;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant SafeCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || oldWidget.allowLan != widget.allowLan) {
      _resolve();
    }
  }

  void _resolve() {
    final requestId = ++_requestId;
    final url = widget.url.trim();
    final liveAllowLan = widget.allowLanProvider?.call() ?? widget.allowLan;
    if (url.isEmpty ||
        !SecurityGuard.checkUrl(url, allowLan: liveAllowLan).allowed) {
      _bytes = null;
      return;
    }
    final cached = _loader.peek(url, allowLan: liveAllowLan);
    if (cached != null) {
      _bytes = cached;
      return;
    }
    _bytes = null;
    _loader
        .load(
          url,
          allowLan: liveAllowLan,
          allowLanProvider: widget.allowLanProvider ?? () => widget.allowLan,
        )
        .then((bytes) {
          if (!mounted || requestId != _requestId || bytes == null) {
            return;
          }
          setState(() => _bytes = bytes);
        });
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (bytes == null) {
      return SizedBox(
        width: widget.width,
        height: widget.height,
        child: widget.fallback,
      );
    }
    return Image.memory(
      bytes,
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      cacheWidth: widget.decodeWidth,
      frameBuilder: (context, child, frame, synchronous) {
        if (synchronous || MediaQuery.disableAnimationsOf(context)) {
          return child;
        }
        return AnimatedOpacity(
          opacity: frame == null ? 0 : 1,
          duration: const Duration(milliseconds: 200),
          child: child,
        );
      },
      errorBuilder: (_, _, _) => SizedBox(
        width: widget.width,
        height: widget.height,
        child: widget.fallback,
      ),
    );
  }
}
