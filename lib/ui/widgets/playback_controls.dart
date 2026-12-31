part of 'player_viewport.dart';

/// 只刷新时间和进度，不随原生 position 流重建纹理和字幕。
class _PlaybackTime extends StatelessWidget {
  const _PlaybackTime({
    required this.player,
    required this.remaining,
    required this.onTap,
  });
  final AppPlayerController player;
  final bool remaining;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppThemeTokens.of(context);
    final total = player.duration;
    final known = total > Duration.zero;
    return Tooltip(
      message: remaining ? '显示已播时间' : '显示剩余时间',
      child: InkWell(
        key: const ValueKey('player_time_toggle'),
        onTap: known ? onTap : null,
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          height: 44,
          child: Center(
            child: StreamBuilder<Duration>(
              stream: player.videoController?.player.stream.position,
              builder: (context, snapshot) {
                final position = snapshot.data ?? player.position;
                final elapsed = formatPlaybackDuration(position);
                final showLeft = remaining && known;
                final value = showLeft
                    ? '-${formatPlaybackDuration(total - position)}'
                    : elapsed;
                return Semantics(
                  label: showLeft ? '剩余时间' : '已播时间',
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '$value / ${known ? formatPlaybackDuration(total) : "--:--"}',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: showLeft ? tokens.playerAccent : tokens.playerText,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _SeekStrip extends StatefulWidget {
  const _SeekStrip({super.key, required this.player, required this.onDragging});
  final AppPlayerController player;
  final ValueChanged<bool> onDragging;
  @override
  State<_SeekStrip> createState() => _SeekStripState();
}

class _SeekStripState extends State<_SeekStrip> {
  double? _preview;
  int? _generation;
  int _seekSeq = 0;

  @override
  Widget build(BuildContext context) {
    final tokens = AppThemeTokens.of(context);
    final player = widget.player;
    final duration = player.duration.inMilliseconds;
    final enabled = duration > 0 && player.hasActiveMedia;
    return StreamBuilder<Duration>(
      stream: player.videoController?.player.stream.position,
      builder: (context, snapshot) {
        final position = (snapshot.data ?? player.position).inMilliseconds;
        final value =
            _preview ?? (enabled ? (position / duration).clamp(0.0, 1.0) : 0.0);
        return SliderTheme(
          data: SliderTheme.of(context).copyWith(
            showValueIndicator: ShowValueIndicator.onDrag,
            trackHeight: 3,
            activeTrackColor: tokens.playerAccent,
            inactiveTrackColor: tokens.playerText.withValues(alpha: .38),
            thumbColor: tokens.playerText,
            overlayColor: tokens.playerAccent.withValues(alpha: .18),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
          ),
          child: Slider(
            value: value,
            secondaryTrackValue: enabled
                ? ((player
                                  .videoController
                                  ?.player
                                  .state
                                  .buffer
                                  .inMilliseconds ??
                              0) /
                          duration)
                      .clamp(0.0, 1.0)
                : null,
            secondaryActiveColor: Colors.white60,
            semanticFormatterCallback: (v) => formatPlaybackDuration(
              Duration(milliseconds: (duration * v).round()),
            ),
            label: formatPlaybackDuration(
              Duration(milliseconds: (duration * value).round()),
            ),
            onChangeStart: (_) {
              _seekSeq++;
              _generation = player.playbackGeneration;
              widget.onDragging(true);
            },
            onChanged: enabled ? (v) => setState(() => _preview = v) : null,
            onChangeEnd: (v) {
              widget.onDragging(false);
              final gen = _generation;
              final seq = ++_seekSeq;
              if (gen != player.playbackGeneration || !player.hasActiveMedia) {
                setState(() => _preview = null);
                return;
              }
              setState(() => _preview = v);
              final target = Duration(milliseconds: (duration * v).round());
              unawaited(() async {
                try {
                  await player.seekRelative(target - player.position);
                } finally {
                  if (mounted && _seekSeq == seq) {
                    setState(() => _preview = null);
                  }
                }
              }());
            },
          ),
        );
      },
    );
  }
}

class _ScreenMessage extends StatelessWidget {
  const _ScreenMessage(this.message);
  final String? message;
  @override
  Widget build(BuildContext context) {
    final tokens = AppThemeTokens.of(context);
    final text = message;
    return IgnorePointer(
      child: AnimatedSwitcher(
        duration: AppTheme.quick,
        switchInCurve: AppTheme.curve,
        // 拖动时只更新数值，避免每个像素都留下一个退出动画。
        child: text == null
            ? const SizedBox.shrink()
            : DecoratedBox(
                decoration: BoxDecoration(
                  color: tokens.playerSurface.withValues(alpha: .90),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: tokens.playerText.withValues(alpha: .24),
                  ),
                  boxShadow: const [
                    BoxShadow(color: Colors.black26, blurRadius: 10),
                  ],
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  child: Text(
                    text,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: tokens.playerText,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}

class _TrackSheet extends StatelessWidget {
  const _TrackSheet({required this.player, required this.generation});
  final AppPlayerController player;
  final int generation;

  static String label(AudioTrack track) {
    final title = track.title?.trim() ?? '';
    final language = track.language?.trim() ?? '';
    return title.isNotEmpty
        ? title
        : language.isNotEmpty && language != 'und'
        ? language
        : '音轨 ${track.id}';
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .74,
        ),
        child: ListenableBuilder(
          listenable: player,
          builder: (context, _) {
            final stale = generation != player.playbackGeneration;
            final tracks = stale ? <AudioTrack>[] : player.audioTracks;
            // media_kit 刚起播时 state.track.audio 为 'auto'，此时兜底高亮默认轨（或第 1 条）。
            final rawSelectedId = player.selectedAudioTrack?.id;
            final effectiveSelectedId =
                (rawSelectedId != null &&
                    rawSelectedId != 'auto' &&
                    rawSelectedId != 'no' &&
                    tracks.any((t) => t.id == rawSelectedId))
                ? rawSelectedId
                : (tracks.isEmpty
                      ? null
                      : (tracks
                                .where((t) => t.isDefault == true)
                                .firstOrNull ??
                            tracks.first)
                            .id);
            return ListView(
              shrinkWrap: true,
              primary: false,
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 18),
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(6, 0, 6, 12),
                  child: SectionHeading(Icons.multitrack_audio_rounded, '音轨'),
                ),
                if (tracks.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      stale
                          ? '影片已切换，请重新打开音轨。'
                          : player.hasActiveMedia
                          ? '当前媒体没有可切换的内置音轨'
                          : '开始播放后可选择内置音轨',
                      style: TextStyle(color: c.onSurfaceVariant),
                    ),
                  ),
                for (final track in tracks)
                  Builder(
                    builder: (context) {
                      final selected = effectiveSelectedId == track.id;
                      final title = label(track);
                      final details =
                          [
                                if (track.language != title &&
                                    track.language != 'und')
                                  track.language,
                                track.codec?.toUpperCase(),
                                track.channels,
                              ]
                              .whereType<String>()
                              .where((s) => s.trim().isNotEmpty)
                              .join(' · ');
                      return Material(
                        color: selected
                            ? c.primaryContainer
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                        clipBehavior: Clip.antiAlias,
                        child: ListTile(
                          key: ValueKey('audio_track_${track.id}'),
                          leading: Icon(
                            selected
                                ? Icons.graphic_eq_rounded
                                : Icons.audiotrack_outlined,
                            color: selected ? c.primary : c.onSurfaceVariant,
                          ),
                          title: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                          subtitle: details.isEmpty
                              ? null
                              : Text(
                                  details,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                          trailing: selected
                              ? Icon(Icons.done_rounded, color: c.primary)
                              : null,
                          onTap: () => Navigator.of(context).pop(track),
                        ),
                      );
                    },
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
