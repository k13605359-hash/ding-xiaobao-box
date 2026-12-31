import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/network/friendly_error.dart';
import '../../core/security/security_guard.dart';
import '../../data/models/library_models.dart';
import '../../data/models/search_models.dart';
import '../../data/models/video_source.dart';
import '../../data/models/vod_models.dart';
import '../../data/repositories/association_repository.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/source_repository.dart';
import '../../services/aggregate_search_service.dart';
import '../../services/app_player_controller.dart';
import '../../services/follow_update_service.dart';
import '../../services/settings_service.dart';
import '../../services/source_switch_service.dart';
import '../../services/subtitle_service.dart';
import '../../services/vod_service.dart';
import '../widgets/cinema_widgets.dart';
import '../widgets/player_viewport.dart';
import '../widgets/safe_cover_image.dart';

/// 影片详情与影院播放页：
/// - 进入详情后默认自动播放（有续播记录按 `resumeId` 精准续播，否则自动开播首集）；
/// - 退出页面通过 `leavePage(_callbackOwner)` 安全停播并清残影，绝不误杀新推入详情页的流；
/// - 吸收紧凑型 4 列选集网格 + 一键正/倒序切换 + 暗黑影院播放视口（无视频高斯模糊）。
class VodDetailPage extends StatefulWidget {
  const VodDetailPage({
    super.key,
    required this.source,
    required this.summary,
    required this.vodService,
    required this.playerController,
    required this.settingsController,
    required this.historyRepository,
    required this.favoritesRepository,
    this.sourceRepository,
    this.followRepository,
    this.associationRepository,
    this.aggregateSearchService,
    this.subtitleService,
    this.autoResume = false,
    this.autoPlayOnOpen = true,
    this.inheritPosition,
    this.alignEpisodeTitle,
    this.alignEpisodeIndex,
  });

  final VideoSource source;
  final VodSummary summary;
  final VodService vodService;
  final AppPlayerController playerController;
  final AppSettingsController settingsController;
  final WatchHistoryRepository historyRepository;
  final FavoritesRepository favoritesRepository;
  final SourceRepository? sourceRepository;
  final FollowRepository? followRepository;
  final AssociationRepository? associationRepository;
  final AggregateSearchService? aggregateSearchService;
  final SubtitleService? subtitleService;
  final bool autoResume;
  final bool autoPlayOnOpen;
  final Duration? inheritPosition;
  final String? alignEpisodeTitle;
  final int? alignEpisodeIndex;

  @override
  State<VodDetailPage> createState() => _VodDetailPageState();
}

class _VodDetailPageState extends State<VodDetailPage> {
  final GlobalKey<VideoState> _videoKey = GlobalKey<VideoState>();
  final FocusNode _playerFocusNode = FocusNode(debugLabel: 'VodPlayerFocus');
  final Object _callbackOwner = Object();

  // 项 8：片尾下一集可取消倒计时状态
  bool _cancelledAutoNextForEpisode = false;
  int? _endCountdownSeconds;
  String? _endCountdownNextTitle;
  int? _endCountdownNextIndex;
  int? _endCountdownLineIndex;
  Timer? _endCountdownTimer;

  VodDetail? _detail;
  bool _loading = true;
  String? _errorMessage;

  int _detailLoadSeq = 0;
  int _selectSeq = 0;
  int _selectedLineIndex = 0;
  int? _playingLineIndex;
  int? _playingEpisodeIndex;
  final _viewportKey = GlobalKey();
  bool _reverseOrder = false;
  String? _episodeHint;
  WatchHistoryEntry? _savedHistory;
  bool _hasPlayedInSession = false;
  bool _switchingSource = false;
  bool _searchingSwitch = false;

  @override
  void initState() {
    super.initState();
    _savedHistory = widget.historyRepository.findFor(
      widget.source.id,
      widget.summary.id,
    );
    unawaited(_loadDetail());
  }

  @override
  void dispose() {
    // leavePage 会同步回报最后的进度，此时只落盘，不再更新倒计时。
    _playingEpisodeIndex = null;
    _cancelEndCountdownTimer();
    _playerFocusNode.dispose();
    unawaited(widget.playerController.leavePage(_callbackOwner));
    super.dispose();
  }

  void _cancelEndCountdownTimer() {
    _endCountdownTimer?.cancel();
    _endCountdownTimer = null;
  }

  void _resetEndCountdown({bool clearCancelledFlag = false}) {
    _cancelEndCountdownTimer();
    final needsState =
        _endCountdownSeconds != null ||
        _endCountdownNextTitle != null ||
        (clearCancelledFlag && _cancelledAutoNextForEpisode);
    if (!needsState) return;
    if (mounted) {
      setState(() {
        _endCountdownSeconds = null;
        _endCountdownNextTitle = null;
        _endCountdownNextIndex = null;
        _endCountdownLineIndex = null;
        if (clearCancelledFlag) {
          _cancelledAutoNextForEpisode = false;
        }
      });
    } else {
      _endCountdownSeconds = null;
      _endCountdownNextTitle = null;
      _endCountdownNextIndex = null;
      _endCountdownLineIndex = null;
      if (clearCancelledFlag) {
        _cancelledAutoNextForEpisode = false;
      }
    }
  }

  void _restorePlayerFocus() {
    final focusCtx = FocusManager.instance.primaryFocus?.context;
    if (focusCtx != null &&
        (focusCtx.widget is EditableText ||
            focusCtx.findAncestorWidgetOfExactType<EditableText>() != null)) {
      return;
    }
    if (mounted) {
      _playerFocusNode.requestFocus();
    }
  }

  void _updateEndCountdownFromProgress({
    required int lineIndex,
    required int epIndex,
    required Duration position,
    required Duration duration,
  }) {
    if (!mounted) return;
    if (_playingLineIndex != lineIndex || _playingEpisodeIndex != epIndex) {
      return;
    }
    if (!widget.playerController.hasActiveMedia ||
        !widget.settingsController.autoPlayNext ||
        _cancelledAutoNextForEpisode ||
        duration.inSeconds < 120) {
      if (_endCountdownSeconds != null) {
        _resetEndCountdown();
      }
      return;
    }
    final detail = _detail;
    if (detail == null) return;
    final nextIdx = _findAdjacentPlayableEpisode(lineIndex, epIndex, 1);
    if (nextIdx == null) {
      if (_endCountdownSeconds != null) {
        _resetEndCountdown();
      }
      return;
    }
    final remainingSec =
        ((duration.inMilliseconds - position.inMilliseconds) / 1000).ceil();
    if (remainingSec <= 15 && remainingSec > 0) {
      final nextEp = detail.playSources[lineIndex].episodes[nextIdx];
      setState(() {
        _endCountdownSeconds = remainingSec;
        _endCountdownNextTitle = nextEp.title;
        _endCountdownNextIndex = nextIdx;
        _endCountdownLineIndex = lineIndex;
      });
      _endCountdownTimer ??= Timer.periodic(const Duration(seconds: 1), (
        timer,
      ) {
        if (!mounted) {
          _cancelEndCountdownTimer();
          return;
        }
        if (!widget.playerController.hasActiveMedia ||
            _cancelledAutoNextForEpisode ||
            !widget.settingsController.autoPlayNext ||
            _playingLineIndex != lineIndex ||
            _playingEpisodeIndex != epIndex) {
          _resetEndCountdown();
          return;
        }
        if (!widget.playerController.isPlaying) return;
        final cur = _endCountdownSeconds;
        if (cur == null) {
          _cancelEndCountdownTimer();
          return;
        }
        if (cur <= 1) {
          _cancelEndCountdownTimer();
          setState(() => _endCountdownSeconds = 0);
          return;
        }
        setState(() => _endCountdownSeconds = cur - 1);
      });
    } else if (_endCountdownSeconds != null) {
      _resetEndCountdown();
    }
  }

  int _linePriorityScore(PlaySource line) {
    if (!line.hasPlayableEpisodes) return -1;
    var best = -1;
    for (final ep in line.episodes) {
      if (!ep.isDirectStream) continue;
      final score = SecurityGuard.directStreamPriorityScore(
        ep.url,
        lineName: line.name,
      );
      if (score > best) best = score;
      if (best >= 120) break;
    }
    return best;
  }

  int _resolveInitialLineIndex(VodDetail detail, WatchHistoryEntry? history) {
    if (detail.playSources.isEmpty) return 0;
    if (history != null) {
      if (history.lineName.isNotEmpty) {
        final byName = detail.playSources.indexWhere(
          (line) => line.name == history.lineName && line.hasPlayableEpisodes,
        );
        if (byName >= 0) return byName;
      }
      if (history.lineIndex >= 0 &&
          history.lineIndex < detail.playSources.length &&
          detail.playSources[history.lineIndex].hasPlayableEpisodes) {
        return history.lineIndex;
      }
    }
    var bestIdx = -1;
    var bestScore = -1;
    for (var i = 0; i < detail.playSources.length; i++) {
      final score = _linePriorityScore(detail.playSources[i]);
      if (score > bestScore) {
        bestScore = score;
        bestIdx = i;
      }
    }
    return bestIdx >= 0 ? bestIdx : 0;
  }

  /// 切换线路时自动对齐并立刻开播目标线路剧集，彻底免去手动再点第 1 集。
  void _switchPlayLine(VodDetail detail, int targetLineIndex) {
    if (targetLineIndex < 0 || targetLineIndex >= detail.playSources.length) {
      return;
    }
    final targetLine = detail.playSources[targetLineIndex];
    if (targetLine.isNonDirectLine || !targetLine.hasPlayableEpisodes) {
      setState(() {
        _selectedLineIndex = targetLineIndex;
        _episodeHint = '非标准直链，暂不支持播放';
      });
      return;
    }

    // 确定目标集数：若之前正在播/已选中某集，则尽量精准对齐同一集并无缝继承进度；否则直接播第 1 集。
    String? currentTitle;
    var currentIndex = 0;
    if (_playingLineIndex != null &&
        _playingEpisodeIndex != null &&
        _playingLineIndex! >= 0 &&
        _playingLineIndex! < detail.playSources.length) {
      final prevLine = detail.playSources[_playingLineIndex!];
      if (_playingEpisodeIndex! >= 0 &&
          _playingEpisodeIndex! < prevLine.episodes.length) {
        currentTitle = prevLine.episodes[_playingEpisodeIndex!].title;
        currentIndex = _playingEpisodeIndex!;
      }
    }

    int targetEpIdx = -1;
    var exactMatched = false;
    if (currentTitle != null && currentTitle.isNotEmpty) {
      final aligned = SourceSwitchService.alignEpisodeInLine(
        targetLine,
        currentTitle: currentTitle,
        currentIndex: currentIndex,
      );
      if (aligned != null) {
        targetEpIdx = aligned.episodeIndex;
        exactMatched = aligned.exactMatched;
      }
    }
    if (targetEpIdx < 0 ||
        targetEpIdx >= targetLine.episodes.length ||
        !targetLine.episodes[targetEpIdx].isDirectStream) {
      targetEpIdx = targetLine.episodes.indexWhere((ep) => ep.isDirectStream);
      exactMatched = false;
    }

    setState(() {
      _selectedLineIndex = targetLineIndex;
      _episodeHint = null;
    });
    if (targetEpIdx < 0) return;

    final player = widget.playerController;
    final inheritPos =
        (exactMatched &&
            !player.hasPlaybackError &&
            player.position > Duration.zero &&
            player.duration > Duration.zero)
        ? player.position
        : null;
    final targetEp = targetLine.episodes[targetEpIdx];
    unawaited(
      _selectEpisode(
        targetLineIndex,
        targetEpIdx,
        targetEp,
        startPosition: inheritPos,
        forceFromStart: inheritPos == null,
        hintOverride: inheritPos != null
            ? '已切换至 ${targetLine.name}，从 ${formatPlaybackDuration(inheritPos)} 续播'
            : '已切换至 ${targetLine.name}：${targetEp.title}',
      ),
    );
  }

  /// 新版历史携带稳定 `episodeId` 时严格按唯一标识匹配（防剧集删改重排后串进度）；
  /// 仅对早期未记录 `episodeId` 的旧版历史保留下标兼容。
  int? _resolveHistoryEpisodeIndex(PlaySource line, WatchHistoryEntry history) {
    if (history.episodeId.isNotEmpty) {
      final matches = <int>[];
      for (var i = 0; i < line.episodes.length; i++) {
        if (line.episodes[i].resumeId == history.episodeId) {
          matches.add(i);
        }
      }
      if (matches.length == 1 && line.episodes[matches.first].isDirectStream) {
        return matches.first;
      }
      return null;
    }
    if (history.episodeIndex >= 0 &&
        history.episodeIndex < line.episodes.length &&
        line.episodes[history.episodeIndex].isDirectStream) {
      return history.episodeIndex;
    }
    return null;
  }

  Future<void> _loadDetail() async {
    final loadSeq = ++_detailLoadSeq;
    setState(() {
      _loading = true;
      _errorMessage = null;
    });

    try {
      final detail = await widget.vodService.fetchDetail(
        widget.source,
        widget.summary,
        allowLan: widget.settingsController.allowLanSources,
        allowLanProvider: () => widget.settingsController.allowLanSources,
      );
      if (!mounted || loadSeq != _detailLoadSeq) return;
      final saved = widget.historyRepository.findFor(
        widget.source.id,
        detail.id,
      );
      final switchingSource =
          widget.alignEpisodeTitle != null || widget.alignEpisodeIndex != null;
      // 换源时忽略目标源旧历史，避免把当前集数/进度覆盖成目标源上次看到的位置。
      if (widget.followRepository?.isFollowed(widget.source.id, detail.id) ==
          true) {
        unawaited(
          widget.followRepository!.syncSeenSnapshot(
            FollowUpdateService.snapshotFromDetail(
              sourceId: widget.source.id,
              sourceName: widget.source.name,
              detail: detail,
            ),
          ),
        );
      }

      final initialLine = _resolveInitialLineIndex(
        detail,
        switchingSource ? null : saved,
      );
      final alignedTarget = (switchingSource && detail.playSources.isNotEmpty)
          ? SourceSwitchService.resolveAlignedTarget(
              detail,
              currentTitle: widget.alignEpisodeTitle ?? '',
              currentIndex: widget.alignEpisodeIndex ?? 0,
            )
          : null;
      final effectiveLine = alignedTarget?.lineIndex ?? initialLine;

      setState(() {
        _detail = detail;
        _savedHistory = saved;
        _selectedLineIndex = effectiveLine;
        _loading = false;
      });

      if (detail.playSources.isEmpty) return;
      final line = detail.playSources[effectiveLine];

      // 1) 换源进入时优先跨线路按标题/集数对齐；仅精确命中才继承旧进度，缺集回退时从头播且不污染历史。
      if (switchingSource && alignedTarget != null) {
        final epIdx = alignedTarget.episodeIndex;
        if (epIdx >= 0 &&
            epIdx < line.episodes.length &&
            line.episodes[epIdx].isDirectStream) {
          final targetEp = line.episodes[epIdx];
          if (!alignedTarget.exactMatched && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('目标源暂缺对应剧集，已从头播放${targetEp.title}。')),
            );
          }
          unawaited(
            _selectEpisode(
              effectiveLine,
              epIdx,
              targetEp,
              startPosition: alignedTarget.exactMatched
                  ? widget.inheritPosition
                  : null,
              forceFromStart: !alignedTarget.exactMatched,
            ),
          );
          return;
        }
      }

      // 2) 从历史续播入口进入或自动起播开启且存在历史记录：精准恢复集数与进度。
      if (!switchingSource &&
          saved != null &&
          (widget.autoResume || widget.autoPlayOnOpen)) {
        final matchedIdx = _resolveHistoryEpisodeIndex(line, saved);
        if (matchedIdx != null) {
          final ep = line.episodes[matchedIdx];
          final resumePos =
              widget.settingsController.resumePlayback && saved.canResume
              ? saved.position
              : null;
          unawaited(
            _selectEpisode(
              initialLine,
              matchedIdx,
              ep,
              startPosition: resumePos,
            ),
          );
          return;
        }
      }

      // 3) 无历史记录时自动播放当前线路第一集可播直链，减少用户二次点击。
      if (widget.autoPlayOnOpen) {
        final firstIdx = line.episodes.indexWhere((ep) => ep.isDirectStream);
        if (firstIdx >= 0) {
          unawaited(
            _selectEpisode(initialLine, firstIdx, line.episodes[firstIdx]),
          );
        }
      }
    } catch (e) {
      if (!mounted || loadSeq != _detailLoadSeq) return;
      setState(() {
        _loading = false;
        _errorMessage = FriendlyErrorFormatter.format(e);
      });
    }
  }

  int? _findAdjacentPlayableEpisode(int lineIndex, int currentEp, int step) {
    final detail = _detail;
    if (detail == null ||
        lineIndex < 0 ||
        lineIndex >= detail.playSources.length) {
      return null;
    }
    final episodes = detail.playSources[lineIndex].episodes;
    var idx = currentEp + step;
    while (idx >= 0 && idx < episodes.length) {
      if (episodes[idx].isDirectStream) {
        return idx;
      }
      idx += step;
    }
    return null;
  }

  void _playAdjacent(int step) {
    final detail = _detail;
    final currentLine = _playingLineIndex;
    final currentEp = _playingEpisodeIndex;
    if (detail == null || currentLine == null || currentEp == null) return;
    final targetIdx = _findAdjacentPlayableEpisode(
      currentLine,
      currentEp,
      step,
    );
    if (targetIdx == null) return;
    final targetEp = detail.playSources[currentLine].episodes[targetIdx];
    unawaited(
      _selectEpisode(currentLine, targetIdx, targetEp, forceFromStart: true),
    );
  }

  void _handleEpisodeCompleted(int lineIndex, int epIndex) {
    if (!mounted) return;
    if (_playingLineIndex != lineIndex || _playingEpisodeIndex != epIndex) {
      return;
    }
    _resetEndCountdown();
    final detail = _detail;
    if (detail == null || lineIndex >= detail.playSources.length) return;
    final line = detail.playSources[lineIndex];
    if (epIndex < 0 || epIndex >= line.episodes.length) return;
    final currentEp = line.episodes[epIndex];
    final nextIdx = _findAdjacentPlayableEpisode(lineIndex, epIndex, 1);

    // 无论是否自动连播，本集自然播完均标记已看；若有下一集则将历史推进指向下一集，保证首页「继续观看」不断档。
    final watched = WatchHistoryEntry.normalizeWatchedEpisodeIds([
      ...?_savedHistory?.watchedEpisodeIds,
      currentEp.resumeId,
    ]);
    if (nextIdx == null) {
      unawaited(
        _persistHistory(
          lineIndex: lineIndex,
          line: line,
          epIndex: epIndex,
          episode: currentEp,
          position: widget.playerController.duration,
          duration: widget.playerController.duration,
          markCompleted: true,
          watchedOverride: watched,
        ),
      );
      setState(() => _episodeHint = '已播完当前线路最后一集。');
      return;
    }

    final nextEp = line.episodes[nextIdx];
    final afterNextIdx = _findAdjacentPlayableEpisode(lineIndex, nextIdx, 1);
    final afterNextEp = afterNextIdx != null
        ? line.episodes[afterNextIdx]
        : null;
    final rawPic = detail.pic.isNotEmpty ? detail.pic : widget.summary.pic;
    final advancedEntry = WatchHistoryEntry(
      sourceId: widget.source.id,
      sourceName: widget.source.name,
      vodId: detail.id,
      vodName: detail.name,
      pic: SecurityGuard.sanitizeHttpImageUrl(rawPic),
      typeId: detail.typeId,
      typeName: detail.typeName,
      lineIndex: lineIndex,
      lineName: line.name,
      episodeIndex: nextIdx,
      episodeTitle: nextEp.title,
      episodeId: nextEp.resumeId,
      positionMs: 0,
      durationMs: 0,
      updatedAt: DateTime.now(),
      watchedEpisodeIds: watched,
      completedCurrentEpisode: true,
      nextEpisodeTitle: afterNextEp?.title ?? nextEp.title,
      nextEpisodeId: afterNextEp?.resumeId ?? nextEp.resumeId,
      nextEpisodeIndex: afterNextIdx ?? nextIdx,
    );
    _savedHistory = advancedEntry;
    unawaited(widget.historyRepository.upsert(advancedEntry));

    if (!widget.settingsController.autoPlayNext ||
        _cancelledAutoNextForEpisode) {
      setState(() => _episodeHint = '本集已播完，下一集：${nextEp.title}');
      return;
    }
    unawaited(
      _selectEpisode(
        lineIndex,
        nextIdx,
        nextEp,
        forceFromStart: true,
        hintOverride: '自动连播下一集：${nextEp.title}',
      ),
    );
  }

  Future<void> _persistHistory({
    required int lineIndex,
    required PlaySource line,
    required int epIndex,
    required PlayEpisode episode,
    required Duration position,
    required Duration duration,
    bool markCompleted = false,
    List<String>? watchedOverride,
  }) {
    final detail = _detail;
    final rawPic = (detail?.pic.isNotEmpty ?? false)
        ? detail!.pic
        : widget.summary.pic;
    final reachedWatchedThreshold =
        markCompleted ||
        (duration.inSeconds >= 60 &&
            duration.inMilliseconds > 0 &&
            position.inMilliseconds / duration.inMilliseconds >= 0.85);
    final watchedIds =
        watchedOverride ??
        WatchHistoryEntry.normalizeWatchedEpisodeIds([
          ...?_savedHistory?.watchedEpisodeIds,
          if (reachedWatchedThreshold) episode.resumeId,
        ]);
    final nextIdx = _findAdjacentPlayableEpisode(lineIndex, epIndex, 1);
    final nextEp =
        (nextIdx != null &&
            detail != null &&
            lineIndex < detail.playSources.length &&
            nextIdx < detail.playSources[lineIndex].episodes.length)
        ? detail.playSources[lineIndex].episodes[nextIdx]
        : null;
    final entry = WatchHistoryEntry(
      sourceId: widget.source.id,
      sourceName: widget.source.name,
      vodId: detail?.id ?? widget.summary.id,
      vodName: detail?.name ?? widget.summary.name,
      pic: SecurityGuard.sanitizeHttpImageUrl(rawPic),
      typeId: detail?.typeId ?? widget.summary.typeId,
      typeName: detail?.typeName ?? widget.summary.typeName,
      lineIndex: lineIndex,
      lineName: line.name,
      episodeIndex: epIndex,
      episodeTitle: episode.title,
      episodeId: episode.resumeId,
      positionMs: position.inMilliseconds,
      durationMs: duration.inMilliseconds,
      updatedAt: DateTime.now(),
      watchedEpisodeIds: watchedIds,
      completedCurrentEpisode: markCompleted,
      nextEpisodeTitle: nextEp?.title ?? '',
      nextEpisodeId: nextEp?.resumeId ?? '',
      nextEpisodeIndex: nextIdx,
    );
    _savedHistory = entry;
    if (mounted) {
      _updateEndCountdownFromProgress(
        lineIndex: lineIndex,
        epIndex: epIndex,
        position: position,
        duration: duration,
      );
    }
    return widget.historyRepository.upsert(entry);
  }

  Future<void> _selectEpisode(
    int lineIndex,
    int epIndex,
    PlayEpisode episode, {
    Duration? startPosition,
    bool forceFromStart = false,
    String? hintOverride,
  }) async {
    if (!episode.isDirectStream) {
      setState(() {
        _episodeHint = episode.blockReason ?? '非标准直链，暂不支持播放';
      });
      return;
    }

    final detail = _detail;
    if (detail == null || detail.playSources.isEmpty) return;
    final safeLine = lineIndex.clamp(0, detail.playSources.length - 1);
    final activeLine = detail.playSources[safeLine];
    final selectSeq = ++_selectSeq;
    _resetEndCountdown(clearCancelledFlag: true);

    var effectiveStart = startPosition;
    if (!forceFromStart &&
        effectiveStart == null &&
        !_hasPlayedInSession &&
        widget.settingsController.resumePlayback) {
      final saved = _savedHistory;
      if (saved != null && saved.canResume) {
        final bool matchedSaved;
        if (saved.episodeId.isNotEmpty) {
          matchedSaved = saved.episodeId == episode.resumeId;
        } else {
          matchedSaved =
              saved.episodeIndex == epIndex &&
              (saved.lineName == activeLine.name ||
                  saved.lineIndex == safeLine);
        }
        if (matchedSaved) {
          effectiveStart = saved.position;
        }
      }
    }

    final resumeHint =
        hintOverride ??
        ((effectiveStart != null && effectiveStart > Duration.zero)
            ? '已从 ${formatPlaybackDuration(effectiveStart)} 续播：${episode.title}'
            : null);

    // 仅屏蔽本次播放完成后的进度回报，避免退出或切集时覆盖已推进的历史。
    var completed = false;
    final ok = await widget.playerController.openRemoteStream(
      episode.url,
      title: '${detail.name} · ${episode.title}',
      httpHeaders: episode.httpHeaders,
      allowLan: widget.settingsController.allowLanSources,
      allowLanProvider: () => widget.settingsController.allowLanSources,
      startPosition: effectiveStart,
      rate: widget.settingsController.playbackSpeed,
      callbackOwner: _callbackOwner,
      onProgress: (pos, dur) {
        if (completed) return Future<void>.value();
        return _persistHistory(
          lineIndex: safeLine,
          line: activeLine,
          epIndex: epIndex,
          episode: episode,
          position: pos,
          duration: dur,
        );
      },
      onCompleted: () {
        completed = true;
        _handleEpisodeCompleted(safeLine, epIndex);
      },
    );

    if (!mounted || selectSeq != _selectSeq) {
      return;
    }

    if (!ok) {
      setState(() {
        _episodeHint = widget.playerController.statusText;
      });
      return;
    }

    setState(() {
      _selectedLineIndex = safeLine;
      _playingLineIndex = safeLine;
      _playingEpisodeIndex = epIndex;
      _hasPlayedInSession = true;
      _episodeHint = resumeHint;
    });

    final prevDuration =
        _savedHistory != null &&
            ((_savedHistory!.episodeId.isNotEmpty &&
                    _savedHistory!.episodeId == episode.resumeId) ||
                (_savedHistory!.episodeId.isEmpty &&
                    _savedHistory!.episodeIndex == epIndex &&
                    _savedHistory!.lineIndex == safeLine))
        ? _savedHistory!.duration
        : Duration.zero;
    await _persistHistory(
      lineIndex: safeLine,
      line: activeLine,
      epIndex: epIndex,
      episode: episode,
      position: effectiveStart ?? Duration.zero,
      duration: prevDuration,
    );
    _restorePlayerFocus();
  }

  Future<void> _toggleFavorite() async {
    final detail = _detail;
    final rawPic = (detail?.pic.isNotEmpty ?? false)
        ? detail!.pic
        : widget.summary.pic;
    final entry = FavoriteEntry(
      sourceId: widget.source.id,
      sourceName: widget.source.name,
      vodId: detail?.id ?? widget.summary.id,
      vodName: detail?.name ?? widget.summary.name,
      pic: SecurityGuard.sanitizeHttpImageUrl(rawPic),
      typeId: detail?.typeId ?? widget.summary.typeId,
      typeName: detail?.typeName ?? widget.summary.typeName,
      remarks: detail?.remarks ?? widget.summary.remarks,
      addedAt: DateTime.now(),
    );
    final added = await widget.favoritesRepository.toggle(entry);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(added ? '已加入收藏夹' : '已取消收藏'),
        duration: const Duration(milliseconds: 1400),
      ),
    );
  }

  Future<void> _toggleFollow() async {
    final repo = widget.followRepository;
    final detail = _detail;
    if (repo == null || detail == null) return;
    final followed = repo.isFollowed(widget.source.id, detail.id);
    if (followed) {
      await repo.remove(LibraryKeys.of(widget.source.id, detail.id));
    } else {
      await repo.upsert(
        FollowUpdateService.snapshotFromDetail(
          sourceId: widget.source.id,
          sourceName: widget.source.name,
          detail: detail,
        ),
      );
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(followed ? '已取消追更' : '已加入追更'),
        duration: const Duration(milliseconds: 1400),
      ),
    );
  }

  Future<void> _openSourceSwitch() async {
    if (_switchingSource) return;
    final sources = widget.sourceRepository?.sources ?? const <VideoSource>[];
    if (sources.length < 2) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请先添加至少两个视频源后再换源。')));
      return;
    }
    setState(() {
      _switchingSource = true;
      _searchingSwitch = true;
    });
    final title = _detail?.name ?? widget.summary.name;
    final switcher = SourceSwitchService(
      aggregateSearch:
          widget.aggregateSearchService ??
          AggregateSearchService(vodService: widget.vodService),
      associations: widget.associationRepository,
    );

    List<SourceSwitchCandidate> candidates = const [];
    try {
      candidates = await switcher.findCandidates(
        sources: sources,
        currentSource: widget.source,
        title: title,
        allowLan: widget.settingsController.allowLanSources,
        allowLanProvider: () => widget.settingsController.allowLanSources,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _switchingSource = false;
          _searchingSwitch = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('换源检索失败：${FriendlyErrorFormatter.format(e)}')),
        );
      } else {
        _switchingSource = false;
        _searchingSwitch = false;
      }
      return;
    }
    if (!mounted) {
      _switchingSource = false;
      _searchingSwitch = false;
      return;
    }
    setState(() => _searchingSwitch = false);

    // 换源等待期间若用户已进入全屏或顶层覆盖了其他路由，绝不直接替换顶层全屏路由（P1-G）。
    bool isDetailTopRoute() {
      if (!mounted) return false;
      if (_videoKey.currentState?.isFullscreen() ?? false) return false;
      final route = ModalRoute.of(context);
      return route == null || route.isCurrent;
    }

    if (!isDetailTopRoute()) {
      setState(() => _switchingSource = false);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('已检测到全屏或页面切换，请返回详情页后重新点击换源。')),
      );
      return;
    }

    final chosen = await showModalBottomSheet<SourceSwitchCandidate>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetCtx) {
        final maxHeight = (MediaQuery.of(sheetCtx).size.height * 0.65).clamp(
          240.0,
          440.0,
        );
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: candidates.isEmpty
                ? const Center(child: Text('未在其他源找到匹配作品'))
                : ListView.separated(
                    shrinkWrap: true,
                    itemCount: candidates.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final item = candidates[index];
                      return ListTile(
                        leading: SizedBox(
                          width: 42,
                          height: 58,
                          child: SafeCoverImage(
                            url: item.summary.pic,
                            allowLan: widget.settingsController.allowLanSources,
                            allowLanProvider: () =>
                                widget.settingsController.allowLanSources,
                            fit: BoxFit.cover,
                            fallback: ColoredBox(
                              color: Theme.of(context)
                                  .colorScheme
                                  .surfaceContainerHigh,
                              child: Icon(
                                Icons.movie_outlined,
                                size: 18,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                        title: Text(item.summary.name),
                        subtitle: Text(
                          '${item.isAssociated ? '已关联 · ' : ''}'
                          '${item.source.name}'
                          '${item.episodeHint.isNotEmpty ? ' · ${item.episodeHint}' : ''}'
                          ' · 匹配度 ${item.score}',
                        ),
                        onTap: () => Navigator.of(context).pop(item),
                      );
                    },
                  ),
          ),
        );
      },
    );
    if (chosen == null || !mounted) {
      if (mounted) {
        setState(() => _switchingSource = false);
      } else {
        _switchingSource = false;
      }
      return;
    }

    await widget.associationRepository?.rememberPair(
      title: title,
      a: SourceAssociationLink(
        sourceId: widget.source.id,
        sourceName: widget.source.name,
        vodId: _detail?.id ?? widget.summary.id,
        vodName: title,
      ),
      b: SourceAssociationLink(
        sourceId: chosen.source.id,
        sourceName: chosen.source.name,
        vodId: chosen.summary.id,
        vodName: chosen.summary.name,
      ),
    );

    final playingTitle =
        (_playingLineIndex != null &&
            _playingEpisodeIndex != null &&
            _detail != null)
        ? _detail!
              .playSources[_playingLineIndex!]
              .episodes[_playingEpisodeIndex!]
              .title
        : (_savedHistory?.episodeTitle ?? '');
    final playingIndex =
        _playingEpisodeIndex ?? _savedHistory?.episodeIndex ?? 0;
    final inherit = widget.playerController.position > Duration.zero
        ? widget.playerController.position
        : _savedHistory?.position;

    if (!mounted || !isDetailTopRoute()) {
      if (mounted) {
        setState(() => _switchingSource = false);
      } else {
        _switchingSource = false;
      }
      return;
    }
    try {
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => VodDetailPage(
            source: chosen.source,
            summary: chosen.summary,
            vodService: widget.vodService,
            playerController: widget.playerController,
            settingsController: widget.settingsController,
            historyRepository: widget.historyRepository,
            favoritesRepository: widget.favoritesRepository,
            sourceRepository: widget.sourceRepository,
            followRepository: widget.followRepository,
            associationRepository: widget.associationRepository,
            aggregateSearchService: widget.aggregateSearchService,
            subtitleService: widget.subtitleService,
            autoPlayOnOpen: true,
            inheritPosition: inherit,
            alignEpisodeTitle: playingTitle,
            alignEpisodeIndex: playingIndex,
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _switchingSource = false);
      } else {
        _switchingSource = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final vodId = _detail?.id ?? widget.summary.id;
    final currentLine = _playingLineIndex;
    final currentEp = _playingEpisodeIndex;

    final hasPrev =
        currentLine != null &&
        currentEp != null &&
        _findAdjacentPlayableEpisode(currentLine, currentEp, -1) != null;
    final hasNext =
        currentLine != null &&
        currentEp != null &&
        _findAdjacentPlayableEpisode(currentLine, currentEp, 1) != null;

    return PlayerKeyboardScope(
      focusNode: _playerFocusNode,
      videoKey: _videoKey,
      playerController: widget.playerController,
      settingsController: widget.settingsController,
      onPreviousEpisode: hasPrev ? () => _playAdjacent(-1) : null,
      onNextEpisode: hasNext ? () => _playAdjacent(1) : null,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            _detail?.name ?? widget.summary.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            IconButton(
              tooltip: _searchingSwitch ? '正在检索备用源…' : '换源',
              onPressed: _switchingSource ? null : _openSourceSwitch,
              icon: _searchingSwitch
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.swap_horiz_rounded),
            ),
            if (widget.followRepository != null)
              ListenableBuilder(
                listenable: widget.followRepository!,
                builder: (context, _) {
                  final followed = widget.followRepository!.isFollowed(
                    widget.source.id,
                    vodId,
                  );
                  return IconButton(
                    tooltip: _detail == null
                        ? '等待详情加载完成'
                        : (followed ? '取消追更' : '加入追更'),
                    onPressed: _detail == null ? null : _toggleFollow,
                    icon: Icon(
                      followed
                          ? Icons.notifications_active_rounded
                          : Icons.notifications_none_rounded,
                    ),
                  );
                },
              ),
            ListenableBuilder(
              listenable: widget.favoritesRepository,
              builder: (context, _) {
                final fav = widget.favoritesRepository.isFavorite(
                  widget.source.id,
                  vodId,
                );
                return IconButton(
                  tooltip: fav ? '取消收藏' : '加入收藏',
                  onPressed: _toggleFavorite,
                  icon: Icon(
                    fav
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    color: fav ? colorScheme.error : null,
                  ),
                );
              },
            ),
            const SizedBox(width: 6),
          ],
        ),
        body: _loading
            ? const SingleChildScrollView(
                padding: EdgeInsets.all(22),
                child: LoadingPreview(),
              )
            : _errorMessage != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _errorMessage!,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: colorScheme.error),
                      ),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: _loadDetail,
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('重试'),
                      ),
                    ],
                  ),
                ),
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  final detail = _detail!;
                  final isWide = constraints.maxWidth >= 960;
                  final showCountdown =
                      _endCountdownSeconds != null &&
                      _endCountdownNextTitle != null &&
                      _endCountdownNextIndex != null &&
                      _endCountdownLineIndex != null &&
                      !_cancelledAutoNextForEpisode;
                  final playerPanel = PlayerViewport(
                    key: _viewportKey,
                    videoKey: _videoKey,
                    playerController: widget.playerController,
                    settingsController: widget.settingsController,
                    subtitleService: widget.subtitleService,
                    statusOverride: _episodeHint,
                    onPreviousEpisode: hasPrev ? () => _playAdjacent(-1) : null,
                    onNextEpisode: hasNext ? () => _playAdjacent(1) : null,
                    onRequestFocus: _restorePlayerFocus,
                    onOpenEpisodes: detail.playSources.isEmpty
                        ? null
                        : _openEpisodes,
                    bottomRightOverlay: showCountdown
                        ? NextEpisodeCountdownCard(
                            nextEpisodeTitle: _endCountdownNextTitle!,
                            remainingSeconds: _endCountdownSeconds!,
                            onPlayNow: () {
                              final targetLine = _endCountdownLineIndex!;
                              final targetIdx = _endCountdownNextIndex!;
                              _resetEndCountdown(clearCancelledFlag: true);
                              if (targetLine < detail.playSources.length &&
                                  targetIdx <
                                      detail
                                          .playSources[targetLine]
                                          .episodes
                                          .length) {
                                final ep = detail
                                    .playSources[targetLine]
                                    .episodes[targetIdx];
                                unawaited(
                                  _selectEpisode(
                                    targetLine,
                                    targetIdx,
                                    ep,
                                    forceFromStart: true,
                                  ),
                                );
                              }
                            },
                            onCancel: () {
                              _cancelEndCountdownTimer();
                              setState(() {
                                _cancelledAutoNextForEpisode = true;
                                _endCountdownSeconds = null;
                                _endCountdownNextTitle = null;
                                _endCountdownNextIndex = null;
                                _endCountdownLineIndex = null;
                                _episodeHint = '已取消本集片尾自动连播下一集';
                              });
                            },
                          )
                        : null,
                  );
                  final resumeBanner = _buildResumeBanner(
                    detail,
                    theme,
                    colorScheme,
                  );
                  final selectorPanel = _buildLineAndEpisodePanel(
                    detail,
                    theme,
                    colorScheme,
                    narrowColumns: constraints.maxWidth < 360 ? 3 : 4,
                  );
                  final metaPanel = _buildMetadataPanel(
                    detail,
                    theme,
                    colorScheme,
                  );

                  if (isWide) {
                    return SingleChildScrollView(
                      padding: const EdgeInsets.all(22),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 3,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                playerPanel,
                                if (resumeBanner != null) ...[
                                  const SizedBox(height: 12),
                                  resumeBanner,
                                ],
                                const SizedBox(height: 16),
                                metaPanel,
                              ],
                            ),
                          ),
                          const SizedBox(width: 18),
                          Expanded(flex: 2, child: selectorPanel),
                        ],
                      ),
                    );
                  }

                  return SingleChildScrollView(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        playerPanel,
                        if (resumeBanner != null) ...[
                          const SizedBox(height: 12),
                          resumeBanner,
                        ],
                        const SizedBox(height: 14),
                        selectorPanel,
                        const SizedBox(height: 14),
                        metaPanel,
                      ],
                    ),
                  );
                },
              ),
      ),
    );
  }

  Widget? _buildResumeBanner(
    VodDetail detail,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    final saved = _savedHistory;
    if (saved == null || _hasPlayedInSession || detail.playSources.isEmpty) {
      return null;
    }
    final safeLineIdx = _resolveInitialLineIndex(detail, saved);
    final line = detail.playSources[safeLineIdx];
    final matchedIdx = _resolveHistoryEpisodeIndex(line, saved);
    if (matchedIdx == null) return null;
    final ep = line.episodes[matchedIdx];

    final progressText = saved.canResume
        ? '上次看到：${ep.title} · ${formatPlaybackDuration(saved.position)}'
        : '上次观看：${ep.title}';

    return Card(
      color: colorScheme.primary.withValues(alpha: 0.1),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.history_rounded,
                  size: 18,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    progressText,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: () {
                    unawaited(
                      _selectEpisode(
                        safeLineIdx,
                        matchedIdx,
                        ep,
                        startPosition:
                            widget.settingsController.resumePlayback &&
                                saved.canResume
                            ? saved.position
                            : null,
                      ),
                    );
                  },
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: Text(saved.canResume ? '继续播放' : '继续看此集'),
                ),
                if (saved.canResume)
                  TextButton(
                    onPressed: () {
                      unawaited(
                        _selectEpisode(
                          safeLineIdx,
                          matchedIdx,
                          ep,
                          forceFromStart: true,
                        ),
                      );
                    },
                    child: const Text('从头播放'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openEpisodes(BuildContext anchor) async {
    final detail = _detail;
    if (detail == null || detail.playSources.isEmpty) return;
    final openedGen = widget.playerController.playbackGeneration;
    var sheetLineIndex = (_playingLineIndex ?? _selectedLineIndex).clamp(
      0,
      detail.playSources.length - 1,
    );
    final orderedLineIndices =
        [for (var i = 0; i < detail.playSources.length; i++) i]..sort((a, b) {
          final sa = _linePriorityScore(detail.playSources[a]);
          final sb = _linePriorityScore(detail.playSources[b]);
          if (sb != sa) return sb.compareTo(sa);
          return a.compareTo(b);
        });
    final canSwitchSource = (widget.sourceRepository?.sources.length ?? 0) >= 2;
    String? sheetHint;

    final result =
        await showModalBottomSheet<({String kind, int? line, int? ep})>(
          context: anchor,
          useRootNavigator: true,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (sheet) => StatefulBuilder(
            builder: (sheetCtx, setSheetState) {
              final line = detail.playSources[sheetLineIndex];
              final theme = Theme.of(sheetCtx);
              final colorScheme = theme.colorScheme;
              return SafeArea(
                child: SizedBox(
                  height: MediaQuery.sizeOf(sheetCtx).height * .72,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '选集 · ${line.name}（${line.episodes.length}）',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (line.episodes.length > 1)
                              TextButton.icon(
                                key: const ValueKey(
                                  'sheet_episode_reverse_toggle',
                                ),
                                onPressed: () {
                                  setState(
                                    () => _reverseOrder = !_reverseOrder,
                                  );
                                  setSheetState(() {});
                                },
                                icon: const Icon(Icons.sort_rounded, size: 17),
                                label: Text(_reverseOrder ? '倒序' : '正序'),
                              ),
                            if (canSwitchSource)
                              TextButton.icon(
                                key: const ValueKey('sheet_switch_source_btn'),
                                onPressed: _switchingSource
                                    ? null
                                    : () => Navigator.pop(sheetCtx, (
                                        kind: 'switch_source',
                                        line: null,
                                        ep: null,
                                      )),
                                icon: const Icon(
                                  Icons.swap_horiz_rounded,
                                  size: 18,
                                ),
                                label: const Text('换源'),
                              ),
                            IconButton(
                              tooltip: '关闭选集',
                              onPressed: () => Navigator.pop(sheetCtx),
                              icon: const Icon(Icons.close_rounded),
                            ),
                          ],
                        ),
                        if (detail.playSources.length > 1) ...[
                          const SizedBox(height: 6),
                          SizedBox(
                            height: 40,
                            child: ListView(
                              primary: false,
                              scrollDirection: Axis.horizontal,
                              children: [
                                for (final i in orderedLineIndices) ...[
                                  ChoiceChip(
                                    key: ValueKey('sheet_line_chip_$i'),
                                    showCheckmark: false,
                                    label: Text(
                                      detail.playSources[i].isNonDirectLine
                                          ? '${detail.playSources[i].name}（非直链）'
                                          : detail.playSources[i].name,
                                    ),
                                    selected: i == sheetLineIndex,
                                    onSelected: (_) => setSheetState(() {
                                      sheetLineIndex = i;
                                      sheetHint =
                                          detail.playSources[i].isNonDirectLine
                                          ? '该线路为网页分享线，暂不支持直链播放。'
                                          : null;
                                    }),
                                  ),
                                  const SizedBox(width: 8),
                                ],
                              ],
                            ),
                          ),
                        ],
                        if (sheetHint != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            sheetHint!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.error,
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        Expanded(
                          child: _episodeGrid(
                            sheetLineIndex,
                            line,
                            columns: MediaQuery.sizeOf(sheetCtx).width < 360
                                ? 3
                                : 4,
                            scrollable: true,
                            onSelected: (i) {
                              final ep = line.episodes[i];
                              if (!ep.isDirectStream) {
                                setSheetState(() {
                                  sheetHint = ep.blockReason ?? '非标准直链，暂不支持播放';
                                });
                                return;
                              }
                              Navigator.pop(sheetCtx, (
                                kind: 'episode',
                                line: sheetLineIndex,
                                ep: i,
                              ));
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
    if (!mounted ||
        result == null ||
        _detail != detail ||
        widget.playerController.playbackGeneration != openedGen) {
      return;
    }
    if (result.kind == 'switch_source') {
      if (_videoKey.currentState?.isFullscreen() ?? false) {
        await _videoKey.currentState!.exitFullscreen();
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
      if (!mounted) return;
      await _openSourceSwitch();
      return;
    }
    final targetLine = result.line;
    final targetEp = result.ep;
    if (targetLine == null ||
        targetEp == null ||
        targetLine < 0 ||
        targetLine >= detail.playSources.length) {
      return;
    }
    final line = detail.playSources[targetLine];
    if (targetEp < 0 || targetEp >= line.episodes.length) return;
    await _selectEpisode(targetLine, targetEp, line.episodes[targetEp]);
  }

  Widget _episodeGrid(
    int lineIndex,
    PlaySource line, {
    required int columns,
    required bool scrollable,
    required ValueChanged<int> onSelected,
  }) {
    return GridView.builder(
      key: ValueKey('episodes_${lineIndex}_$_reverseOrder'),
      primary: false,
      shrinkWrap: !scrollable,
      physics: scrollable ? null : const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        mainAxisExtent: 46,
      ),
      itemCount: line.episodes.length,
      itemBuilder: (context, display) {
        final index = _reverseOrder
            ? line.episodes.length - 1 - display
            : display;
        final episode = line.episodes[index];
        return _EpisodeGridTile(
          episode: episode,
          selected:
              _playingLineIndex == lineIndex && _playingEpisodeIndex == index,
          watched: _savedHistory?.isEpisodeWatched(episode.resumeId) ?? false,
          onTap: () => onSelected(index),
        );
      },
    );
  }

  Widget _buildLineAndEpisodePanel(
    VodDetail detail,
    ThemeData theme,
    ColorScheme colorScheme, {
    required int narrowColumns,
  }) {
    if (detail.playSources.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            '当前影片暂无可播放直链',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    final safeIndex = _selectedLineIndex.clamp(
      0,
      detail.playSources.length - 1,
    );
    final activeLine = detail.playSources[safeIndex];
    final episodeCount = activeLine.episodes.length;

    final grid = _episodeGrid(
      safeIndex,
      activeLine,
      columns: narrowColumns,
      scrollable: episodeCount > 24,
      onSelected: (i) =>
          unawaited(_selectEpisode(safeIndex, i, activeLine.episodes[i])),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '线路与选集',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '共 $episodeCount 集',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (episodeCount > 1)
                      TextButton.icon(
                        key: const ValueKey('episode_reverse_toggle'),
                        style: TextButton.styleFrom(
                          backgroundColor: _reverseOrder
                              ? colorScheme.primaryContainer
                              : colorScheme.surfaceContainerHigh,
                          foregroundColor: _reverseOrder
                              ? colorScheme.onPrimaryContainer
                              : colorScheme.onSurface,
                          shape: const StadiumBorder(),
                          textStyle: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                        ),
                        onPressed: () =>
                            setState(() => _reverseOrder = !_reverseOrder),
                        icon: AnimatedRotation(
                          turns: _reverseOrder ? .5 : 0,
                          duration: const Duration(milliseconds: 220),
                          child: const Icon(Icons.sort_rounded, size: 18),
                        ),
                        label: Text(_reverseOrder ? '倒序' : '正序'),
                      ),
                    const SizedBox(width: 4),
                    ListenableBuilder(
                      listenable: widget.settingsController,
                      builder: (context, _) {
                        final autoNext = widget.settingsController.autoPlayNext;
                        return FilterChip(
                          label: const Text('自动连播'),
                          selected: autoNext,
                          visualDensity: VisualDensity.compact,
                          onSelected: (v) => unawaited(
                            widget.settingsController.setAutoPlayNext(v),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
            if (!detail.hasAnyPlayableSource) ...[
              const SizedBox(height: 8),
              Text(
                '当前影片暂无可播放直链',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.error,
                ),
              ),
            ],
            if (detail.playSources.length > 1) ...[
              const SizedBox(height: 10),
              Builder(
                builder: (context) {
                  // 展示顺序：把可播直链（尤其 m3u8）排在前面，非直链网页分享线靠后展示。
                  final orderedIndices =
                      [for (var i = 0; i < detail.playSources.length; i++) i]
                        ..sort((a, b) {
                          final sa = _linePriorityScore(detail.playSources[a]);
                          final sb = _linePriorityScore(detail.playSources[b]);
                          if (sb != sa) return sb.compareTo(sa);
                          return a.compareTo(b);
                        });
                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final i in orderedIndices)
                        ChoiceChip(
                          showCheckmark: false,
                          avatar: Icon(
                            i == safeIndex
                                ? Icons.graphic_eq_rounded
                                : Icons.route_outlined,
                            size: 16,
                            color: i == safeIndex
                                ? colorScheme.primary
                                : colorScheme.onSurfaceVariant,
                          ),
                          label: Text(
                            detail.playSources[i].isNonDirectLine
                                ? '${detail.playSources[i].name}（非直链）'
                                : detail.playSources[i].name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          selected: i == safeIndex,
                          onSelected: (_) {
                            if (i == safeIndex &&
                                _playingLineIndex == i &&
                                !widget.playerController.hasPlaybackError) {
                              return;
                            }
                            _switchPlayLine(detail, i);
                          },
                        ),
                    ],
                  );
                },
              ),
            ],
            const Divider(height: 22),
            // 长剧只布局可见行，短剧随详情页一起滚动。
            if (episodeCount > 24) SizedBox(height: 360, child: grid) else grid,
          ],
        ),
      ),
    );
  }

  Widget _buildMetadataPanel(
    VodDetail detail,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    final allowLan = widget.settingsController.allowLanSources;
    final synopsis = detail.content.isNotEmpty ? detail.content : detail.blurb;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (detail.pic.trim().isNotEmpty) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: SafeCoverImage(
                      url: detail.pic,
                      allowLan: allowLan,
                      allowLanProvider: () =>
                          widget.settingsController.allowLanSources,
                      width: 88,
                      height: 132,
                      fit: BoxFit.cover,
                      fallback: ColoredBox(
                        color: colorScheme.surfaceContainerHigh,
                        child: Icon(
                          Icons.movie_outlined,
                          color: colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.6,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        detail.name,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          if (detail.typeName.isNotEmpty)
                            Chip(
                              label: Text(detail.typeName),
                              visualDensity: VisualDensity.compact,
                            ),
                          if (detail.year.isNotEmpty)
                            Chip(
                              label: Text(detail.year),
                              visualDensity: VisualDensity.compact,
                            ),
                          if (detail.area.isNotEmpty)
                            Chip(
                              label: Text(detail.area),
                              visualDensity: VisualDensity.compact,
                            ),
                          if (detail.lang.isNotEmpty)
                            Chip(
                              label: Text(detail.lang),
                              visualDensity: VisualDensity.compact,
                            ),
                          if (detail.remarks.isNotEmpty)
                            Chip(
                              label: Text(detail.remarks),
                              visualDensity: VisualDensity.compact,
                            ),
                        ],
                      ),
                      if (detail.director.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          '导演：${detail.director}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                      if (detail.actor.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          '主演：${detail.actor}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            if (synopsis.isNotEmpty) ...[
              const Divider(height: 28),
              const SectionHeading(Icons.notes_rounded, '剧情简介'),
              const SizedBox(height: 8),
              Text(
                synopsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  height: 1.75,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _EpisodeGridTile extends StatelessWidget {
  const _EpisodeGridTile({
    required this.episode,
    required this.selected,
    this.watched = false,
    required this.onTap,
  });

  final PlayEpisode episode;
  final bool selected;
  final bool watched;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final playable = episode.isDirectStream;

    final Color bgColor;
    final Color fgColor;
    final Color borderColor;
    if (!playable) {
      bgColor = colorScheme.surfaceContainerHigh.withValues(alpha: 0.45);
      fgColor = colorScheme.onSurfaceVariant;
      borderColor = colorScheme.outlineVariant;
    } else if (selected) {
      bgColor = colorScheme.primaryContainer;
      fgColor = colorScheme.onPrimaryContainer;
      borderColor = colorScheme.primary;
    } else if (watched) {
      bgColor = colorScheme.surfaceContainerHigh.withValues(alpha: 0.72);
      fgColor = colorScheme.onSurfaceVariant;
      borderColor = colorScheme.primary.withValues(alpha: 0.32);
    } else {
      bgColor = colorScheme.surfaceContainerHigh;
      fgColor = colorScheme.onSurface;
      borderColor = colorScheme.outlineVariant;
    }

    return Semantics(
      selected: selected,
      label: watched ? '已看' : null,
      child: Tooltip(
        message: episode.title,
        child: Material(
          animationDuration: const Duration(milliseconds: 180),
          color: bgColor,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(11),
            side: BorderSide(color: borderColor),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (selected && playable) ...[
                      Icon(
                        Icons.graphic_eq_rounded,
                        size: 14,
                        color: colorScheme.primary,
                      ),
                      const SizedBox(width: 2),
                    ],
                    Flexible(
                      child: Text(
                        episode.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: fgColor,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    if (watched && !selected && playable) ...[
                      const SizedBox(width: 3),
                      Tooltip(
                        message: '已看',
                        child: Icon(
                          Icons.check_circle_rounded,
                          size: 13,
                          color: colorScheme.tertiary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
