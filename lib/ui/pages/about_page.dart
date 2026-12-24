import 'package:flutter/material.dart';

import '../../core/constants/app_meta.dart';
import '../../services/settings_service.dart';

class AboutPage extends StatelessWidget {
  const AboutPage({
    super.key,
    required this.settingsController,
  });

  final AppSettingsController settingsController;

  Future<void> _showDisclaimerDialog(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('开源合规免责声明'),
        content: const SingleChildScrollView(
          child: Text(
            AppMeta.complianceDisclaimerText,
            style: TextStyle(height: 1.65),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('我已知晓'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ListenableBuilder(
      listenable: settingsController,
      builder: (context, _) {
        final allowLan = settingsController.allowLanSources;

        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 880),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '关于与合规声明',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${AppMeta.appName} v${AppMeta.appVersion}',
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '${AppMeta.appEnglishName} · 开源跨平台通用标准协议视频播放器',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const Divider(height: 28),
                          const _InfoRow(
                            label: '技术栈',
                            value: 'Flutter 3.35.7 + media_kit',
                          ),
                          const SizedBox(height: 8),
                          const _InfoRow(
                            label: '开源协议',
                            value: AppMeta.licenseName,
                          ),
                          const SizedBox(height: 8),
                          const _InfoRow(
                            label: '代码仓库',
                            value: AppMeta.repoUrl,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '6 道客户端真安全防线',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '1. 纯数据解析，无 JS 沙箱或 WebView 脚本执行。\n'
                            '2. 严格 http/https 协议白名单 + 内核协议收紧（禁 file://）；当前局域网源开关：${allowLan ? "已开启" : "已关闭（默认隔离）"}。\n'
                            '3. 请求 10 秒超时、最多 3 次逐跳校验重定向、5 MB 响应上限，简介剥离全部 HTML/script。\n'
                            '4. 最小权限（Android 仅 INTERNET）、零遥测、配置纯本地存储。\n'
                            '5. 干净供应链：零新增第三方依赖，安装包由 GitHub Actions 从零编译。\n'
                            '6. 日志与报错自动脱敏 token / key / auth / pwd 及 URL 账号密码。',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              height: 1.65,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '开源合规免责声明',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            AppMeta.complianceDisclaimerText,
                            style: theme.textTheme.bodyMedium
                                ?.copyWith(height: 1.65),
                          ),
                          const SizedBox(height: 14),
                          OutlinedButton.icon(
                            onPressed: () => _showDisclaimerDialog(context),
                            icon: const Icon(Icons.article_outlined, size: 18),
                            label: const Text('弹窗重阅完整声明'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 80,
          child: Text(
            label,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: SelectableText(
            value,
            style: theme.textTheme.bodyMedium,
          ),
        ),
      ],
    );
  }
}
