import 'package:flutter/material.dart';

class SourcesPlaceholderPage extends StatelessWidget {
  const SourcesPlaceholderPage({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 880),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '源管理（M2 预留）',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '纯本地协议解析器架构，不内置、不托管、不推荐任何视频源。以下标准协议将于 M2 里程碑正式接入。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              const _ProtocolCard(
                icon: Icons.data_object_rounded,
                title: '通用标准分页影视 JSON 接口',
                badge: 'M2 计划中',
                description:
                    '仅支持标准公开字段解析（ac=list / ac=videolist / ac=detail），'
                    '兼容 \$\$\$/#/\$ 多线路与选集拆解规则；不包含爬虫、解密、Cookie 注入或 JS 插件执行器。',
              ),
              const SizedBox(height: 12),
              const _ProtocolCard(
                icon: Icons.playlist_play_rounded,
                title: '标准 M3U / M3U8 播放列表',
                badge: 'M2 计划中',
                description:
                    '支持粘贴标准列表链接或导入本地 .m3u / .m3u8 文件；'
                    '自动解析 #EXTINF 元数据与 group-title 分类，单个 HLS 流可直接作为影片播放。',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProtocolCard extends StatelessWidget {
  const _ProtocolCard({
    required this.icon,
    required this.title,
    required this.badge,
    required this.description,
  });

  final IconData icon;
  final String title;
  final String badge;
  final String description;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: colorScheme.onSecondaryContainer),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Chip(
                        label: Text(badge),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    description,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      height: 1.55,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
