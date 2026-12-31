import 'package:flutter/material.dart';

import '../../data/models/vod_models.dart';
import '../theme/app_theme.dart';
import 'safe_cover_image.dart';

/// Prime Video 风格影片海报卡片（桌面端悬停高亮描边，封面统一走 SafeCoverImage，无高斯模糊）。
class VodPosterCard extends StatefulWidget {
  const VodPosterCard({
    super.key,
    required this.item,
    required this.allowLan,
    required this.onTap,
    this.allowLanProvider,
    this.showTypeBadge = true,
    this.sourceLabel,
  });

  final VodSummary item;
  final bool allowLan;
  final bool Function()? allowLanProvider;
  final String? sourceLabel;
  final VoidCallback onTap;

  /// 二级分类页传 false，避免每张封面左上角重复贴相同分类标签；首页与跨源搜索保持 true。
  final bool showTypeBadge;

  @override
  State<VodPosterCard> createState() => _VodPosterCardState();
}

class _VodPosterCardState extends State<VodPosterCard> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final highlight = _hovered || _focused;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppTheme.quick;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: duration,
        curve: AppTheme.curve,
        decoration: BoxDecoration(
          color: colorScheme.surface,
          borderRadius: BorderRadius.circular(14),
          boxShadow: highlight
              ? [
                  BoxShadow(
                    color: colorScheme.primary.withValues(alpha: .2),
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                ]
              : null,
          border: Border.all(
            color: highlight ? colorScheme.primary : colorScheme.outlineVariant,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onFocusChange: (focused) => setState(() => _focused = focused),
            onTap: widget.onTap,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ClipRect(
                        child: AnimatedScale(
                          scale: highlight ? 1.045 : 1,
                          curve: AppTheme.curve,
                          duration: duration,
                          child: SafeCoverImage(
                            url: widget.item.pic,
                            allowLan: widget.allowLan,
                            allowLanProvider: widget.allowLanProvider,
                            fit: BoxFit.cover,
                            fallback: _CoverFallback(
                              title: widget.item.name,
                              typeName: widget.item.typeName,
                            ),
                          ),
                        ),
                      ),
                      if (widget.item.remarks.isNotEmpty)
                        Positioned(
                          right: 6,
                          left: 6,
                          bottom: 6,
                          child: _PosterLabel(
                            widget.item.remarks,
                            alignment: Alignment.centerRight,
                          ),
                        ),
                      if (widget.showTypeBadge &&
                          widget.item.typeName.isNotEmpty)
                        Positioned(
                          right: 6,
                          left: 6,
                          top: 6,
                          child: _PosterLabel(
                            widget.item.typeName,
                            alignment: Alignment.centerLeft,
                          ),
                        ),
                      IgnorePointer(
                        child: AnimatedSwitcher(
                          duration: duration,
                          switchInCurve: AppTheme.curve,
                          child: !_hovered
                              ? null
                              : Center(
                                  child: Container(
                                    key: const ValueKey('poster_hover_play'),
                                    width: 48,
                                    height: 48,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: const Color(0xBA07121D),
                                      border: Border.all(color: Colors.white70),
                                      boxShadow: const [
                                        BoxShadow(
                                          color: Colors.black38,
                                          blurRadius: 16,
                                        ),
                                      ],
                                    ),
                                    child: const Icon(
                                      Icons.play_arrow_rounded,
                                      size: 30,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  height: widget.sourceLabel == null ? 48 : 54,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Flexible(
                          child: Text(
                            widget.item.name,
                            maxLines: widget.sourceLabel == null ? 2 : 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              height: 1.28,
                            ),
                          ),
                        ),
                        if (widget.sourceLabel != null)
                          Flexible(
                            child: Text(
                              widget.sourceLabel!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PosterLabel extends StatelessWidget {
  const _PosterLabel(this.text, {required this.alignment});
  final String text;
  final Alignment alignment;
  @override
  Widget build(BuildContext context) => Align(
    alignment: alignment,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xCE050B14),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}

/// 无封面或封面加载失败时的深海渐变片名排版卡。
class _CoverFallback extends StatelessWidget {
  const _CoverFallback({required this.title, this.typeName = ''});

  final String title;
  final String typeName;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colors = switch (title.runes.fold<int>(0, (sum, c) => sum + c) % 3) {
      1 => const [Color(0xFF103339), Color(0xFF175866), Color(0xFF08171F)],
      2 => const [Color(0xFF272743), Color(0xFF4A436C), Color(0xFF111429)],
      _ =>
        isDark
            ? const [Color(0xFF0C1E33), Color(0xFF14314F), Color(0xFF091321)]
            : const [Color(0xFF1C3B5A), Color(0xFF274D73), Color(0xFF132942)],
    };

    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: colors,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: RichText(
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  text: TextSpan(
                    text: title,
                    style: const TextStyle(
                      fontFamily: 'Roboto',
                      fontFamilyFallback: AppTheme.fonts,
                      color: Color(0xFFF3F6FA),
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      height: 1.35,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
              ),
              if (typeName.trim().isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.22),
                      width: 0.8,
                    ),
                  ),
                  child: RichText(
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    text: TextSpan(
                      text: typeName.trim(),
                      style: const TextStyle(
                        fontFamily: 'Roboto',
                        fontFamilyFallback: AppTheme.fonts,
                        color: Color(0xFFD6E9F8),
                        fontSize: 10,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
