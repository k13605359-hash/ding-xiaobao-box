import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

class DirectPlayPage extends StatefulWidget {
  const DirectPlayPage({super.key, this.enableNativePlayer = true});

  final bool enableNativePlayer;

  @override
  State<DirectPlayPage> createState() => _DirectPlayPageState();
}

class _DirectPlayPageState extends State<DirectPlayPage> {
  final TextEditingController _urlController = TextEditingController();

  Player? _player;
  VideoController? _videoController;
  String _statusText = '就绪：请输入标准视频直链或本地文件路径后点击播放。';
  bool _isPlaying = false;

  void _ensurePlayerInitialized() {
    if (!widget.enableNativePlayer || _player != null) {
      return;
    }
    final player = Player();
    final controller = VideoController(player);
    player.stream.playing.listen((playing) {
      if (!mounted) {
        return;
      }
      setState(() => _isPlaying = playing);
    });
    player.stream.error.listen((error) {
      if (!mounted || error.isEmpty) {
        return;
      }
      setState(() => _statusText = '播放异常：$error');
    });
    _player = player;
    _videoController = controller;
  }

  Future<void> _playInput() async {
    final target = _urlController.text.trim();
    if (target.isEmpty) {
      setState(() {
        _statusText = '提示：地址栏为空，请先输入 http(s):// 直链（.m3u8 / .mp4）或本地路径。';
      });
      return;
    }

    if (!widget.enableNativePlayer) {
      setState(() {
        _statusText = '当前为测试模式，已接收播放地址（未加载原生 libmpv）：$target';
      });
      return;
    }

    try {
      _ensurePlayerInitialized();
      setState(() {
        _statusText = '正在加载：$target';
      });
      await _player!.open(Media(target));
    } catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _statusText = '启动播放失败：$e';
      });
    }
  }

  Future<void> _togglePlayPause() async {
    final player = _player;
    if (player == null) {
      setState(() {
        _statusText = '提示：当前没有正在播放的媒体，请先点击“播放”。';
      });
      return;
    }
    await player.playOrPause();
  }

  Future<void> _stopPlayback() async {
    final player = _player;
    if (player == null) {
      return;
    }
    await player.stop();
    if (!mounted) {
      return;
    }
    setState(() {
      _isPlaying = false;
      _statusText = '已停止播放。';
    });
  }

  @override
  void dispose() {
    _urlController.dispose();
    _player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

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
                '本软件不内置任何视频源。此页面用于验证跨平台 media_kit 内核对标准直链（.m3u8 / .mp4）与本地文件的原生播放能力。',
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
                          labelText: '视频直链或本地文件路径',
                          hintText: '请输入 http(s):// 视频直链（.m3u8 / .mp4）或本地文件路径',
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
                            onPressed: _togglePlayPause,
                            icon: Icon(
                              _isPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                            ),
                            label: Text(_isPlaying ? '暂停' : '暂停/继续'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _stopPlayback,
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
                          color: colorScheme.surfaceContainerHighest.withValues(
                            alpha: 0.4,
                          ),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          _statusText,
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
                        color: colorScheme.outlineVariant.withValues(alpha: 0.4),
                      ),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: _videoController != null
                        ? Video(controller: _videoController!)
                        : Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.smart_display_outlined,
                                  size: 52,
                                  color: Colors.white.withValues(alpha: 0.45),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  '尚未开始播放',
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: Colors.white.withValues(alpha: 0.6),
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
  }
}
