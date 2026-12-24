import 'package:flutter/material.dart';

import '../../core/security/security_guard.dart';
import '../../data/models/vod_models.dart';

/// 影片/频道海报卡片（封面网络请求严格经过 SecurityGuard 校验，防恶意 vod_pic 触发 SSRF）。
class VodPosterCard extends StatelessWidget {
  const VodPosterCard({
    super.key,
    required this.item,
    required this.allowLan,
    required this.onTap,
  });

  final VodSummary item;
  final bool allowLan;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final canLoadCover = item.pic.trim().isNotEmpty &&
        SecurityGuard.checkUrl(item.pic.trim(), allowLan: allowLan).allowed;

    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (canLoadCover)
                    Image.network(
                      item.pic.trim(),
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => _CoverFallback(
                        colorScheme: colorScheme,
                      ),
                    )
                  else
                    _CoverFallback(colorScheme: colorScheme),
                  if (item.remarks.isNotEmpty)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          item.remarks,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 10),
              child: Text(
                item.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CoverFallback extends StatelessWidget {
  const _CoverFallback({required this.colorScheme});

  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
      child: Center(
        child: Icon(
          Icons.movie_outlined,
          size: 36,
          color: colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
        ),
      ),
    );
  }
}
