import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// 按实际可用宽度分列。标题区单独计高，画面始终为 2:3。
SliverGridDelegate posterGrid(double width, {double caption = 50}) {
  const gap = 14.0;
  final columns = ((width + gap) / (184 + gap)).ceil().clamp(1, 32);
  final tileWidth = (width - gap * (columns - 1)) / columns;
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    mainAxisExtent: tileWidth * 1.5 + caption,
    crossAxisSpacing: gap,
    mainAxisSpacing: 18,
  );
}

/// 用实体色块预留最终内容的位置，禁用动画时保持静态。
class LoadingPreview extends StatelessWidget {
  const LoadingPreview({super.key, this.posters = false});
  final bool posters;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    Widget block(double height, {double? width}) => Container(
      height: height,
      width: width,
      decoration: BoxDecoration(
        color: c.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(height < 20 ? 5 : 14),
      ),
    );

    return Semantics(
      label: '正在加载',
      child: _Breathe(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final count = ((width + 14) / 198).ceil().clamp(1, 32);
            if (posters) {
              final h = (width - 14 * (count - 1)) / count * 1.5;
              return Row(
                children: [
                  for (var i = 0; i < count; i++) ...[
                    if (i != 0) const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          block(h),
                          const SizedBox(height: 12),
                          FractionallySizedBox(
                            widthFactor: .72,
                            child: block(12),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < 3; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Row(
                      children: [
                        block(72, width: 50),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              FractionallySizedBox(
                                widthFactor: .68,
                                child: block(14),
                              ),
                              const SizedBox(height: 10),
                              FractionallySizedBox(
                                widthFactor: .41,
                                child: block(10),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Breathe extends StatefulWidget {
  const _Breathe({required this.child});
  final Widget child;

  @override
  State<_Breathe> createState() => _BreatheState();
}

class _BreatheState extends State<_Breathe>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 950),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _controller
        .drive(CurveTween(curve: Curves.easeInOut))
        .drive(Tween(begin: .48, end: .96)),
    child: widget.child,
  );
}

/// 媒体列表和空态的统一图标底板。
class MediaGlyph extends StatelessWidget {
  const MediaGlyph(this.icon, {super.key, this.large = false, this.color});
  final IconData icon;
  final bool large;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final accent = color ?? Theme.of(context).colorScheme.primary;
    return Container(
      width: large ? 68 : 40,
      height: large ? 68 : 40,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(
          large ? 22 : AppTheme.controlRadius,
        ),
        border: Border.all(color: accent.withValues(alpha: .22)),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accent.withValues(alpha: .2),
            accent.withValues(alpha: .045),
          ],
        ),
        boxShadow: large
            ? [
                BoxShadow(
                  color: accent.withValues(alpha: .08),
                  blurRadius: 26,
                  offset: const Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: Icon(icon, color: accent, size: large ? 32 : 21),
    );
  }
}

class SectionHeading extends StatelessWidget {
  const SectionHeading(this.icon, this.title, {super.key});
  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(icon, size: 20, color: theme.colorScheme.primary),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}
