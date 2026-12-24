import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';

/// 直链播放验证页：复用全局单一 AppPlayerController，并强制经过 6 道安全防线校验。
class DirectPlayPage extends StatefulWidget {
  const DirectPlayPage({
    super.key,
    required this.playerController,
    required this.settingsController,
  });

  final AppPlayerController playerController;
  final AppSettingsController settingsController;

  @override
  State<DirectPlayPage> createState() => _DirectPlayPageState();
}

class _DirectPlayPageState extends State<DirectPlayPage> {
  final TextEditingController _urlController = TextEditingController();

  Future<void> _playInput() async {
    await widget.playerController.openRemoteStream(
      _urlController.text,
      title: '直链播放',
      allowLan: widget.settingsController.allowLanSources,
    );
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ListenableBuilder(
      listenable: Listenable.merge(
        [widget.playerController, widget.settingsController],
      ),
      builder: (context, _) {
        final playerController = widget.playerController;
        final videoController = playerController.videoController;

        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1040),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '直链播放验证',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '本软件不内置任何视频源。所有远程直链均经过协议白名单（仅 http/https）、默认内网拦截与敏感参数脱敏校验。',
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
                              FilledButton.tonalIcon(
                                onPressed: playerController.playOrPause,
                                icon: Icon(
                                  playerController.isPlaying
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                ),
                                label: Text(
                                  playerController.isPlaying ? '暂停' : '暂停/继续',
                                ),
                              ),
                              OutlinedButton.icon(
                                onPressed: playerController.stop,
                                icon: const Icon(Icons.stop_rounded),
                                label: const Text('停止'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: colorScheme.surfaceContainerHighest
                                  .withValues(alpha: 0.4),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              playerController.statusText,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: AspectRatio(
                      aspectRatio: 16 / 9,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black,
                          border: Border.all(
                            color: colorScheme.outlineVariant
                                .withValues(alpha: 0.4),
                          ),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: videoController != null
                            ? Video(controller: videoController)
                            : Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.smart_display_outlined,
                                      size: 52,
                                      color:
                                          Colors.white.withValues(alpha: 0.45),
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      '尚未开始播放',
                                      style:
                                          theme.textTheme.bodyMedium?.copyWith(
                                        color:
                                            Colors.white.withValues(alpha: 0.6),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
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
