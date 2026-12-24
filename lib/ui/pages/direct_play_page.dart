import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';
import '../widgets/player_viewport.dart';

/// 直链播放验证页：复用全局单一 AppPlayerController 与 PlayerViewport（支持倍速/手势/快捷键）。
class DirectPlayPage extends StatefulWidget {
  const DirectPlayPage({
    super.key,
    required this.playerController,
    required this.settingsController,
    this.asStandalonePage = true,
  });

  final AppPlayerController playerController;
  final AppSettingsController settingsController;
  final bool asStandalonePage;

  @override
  State<DirectPlayPage> createState() => _DirectPlayPageState();
}

class _DirectPlayPageState extends State<DirectPlayPage> {
  final TextEditingController _urlController = TextEditingController();
  final GlobalKey<VideoState> _videoKey = GlobalKey<VideoState>();

  Future<void> _playInput() async {
    await widget.playerController.openRemoteStream(
      _urlController.text,
      title: '直链播放',
      allowLan: widget.settingsController.allowLanSources,
      rate: widget.settingsController.playbackSpeed,
    );
  }

  @override
  void dispose() {
    if (widget.asStandalonePage) {
      unawaited(widget.playerController.pause());
    }
    _urlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final content = PlayerKeyboardScope(
      videoKey: _videoKey,
      playerController: widget.playerController,
      settingsController: widget.settingsController,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1040),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!widget.asStandalonePage) ...[
                  Text(
                    '直链播放验证',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
                Text(
                  '本软件不内置任何视频源。所有远程直链均经过协议白名单（仅 http/https）、DNS 内网拦截、禁用 ytdl_hook 与敏感参数脱敏校验。',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _urlController,
                          keyboardType: TextInputType.url,
                          textInputAction: TextInputAction.go,
                          onSubmitted: (_) => _playInput(),
                          decoration: const InputDecoration(
                            labelText: '视频直链（.m3u8 / .mp4）',
                            hintText: '请输入 http(s):// 标准视频直链',
                            prefixIcon: Icon(Icons.link_rounded),
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            FilledButton.icon(
                              onPressed: _playInput,
                              icon: const Icon(Icons.play_arrow_rounded),
                              label: const Text('播放'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () {
                                _urlController.clear();
                              },
                              icon: const Icon(Icons.clear_rounded),
                              label: const Text('清空'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                PlayerViewport(
                  videoKey: _videoKey,
                  playerController: widget.playerController,
                  settingsController: widget.settingsController,
                  emptyHint: '尚未开始播放（支持 Space 暂停 / ←→ 进退 / [ ] 倍速 / F 全屏）',
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (!widget.asStandalonePage) {
      return content;
    }

    return Scaffold(
      appBar: AppBar(title: const Text('直链播放')),
      body: content,
    );
  }
}
