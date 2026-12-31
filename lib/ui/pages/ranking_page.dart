import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/network/friendly_error.dart';
import '../../data/models/video_source.dart';
import '../../data/parsers/category_channel_grouper.dart';
import '../../data/repositories/association_repository.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/source_repository.dart';
import '../../services/aggregate_search_service.dart';
import '../../services/app_player_controller.dart';
import '../../services/ranking_service.dart';
import '../../services/settings_service.dart';
import '../../services/subtitle_service.dart';
import '../../services/vod_service.dart';
import '../theme/app_theme.dart';
import '../widgets/cinema_widgets.dart';
import '../widgets/safe_cover_image.dart';
import 'vod_detail_page.dart';

/// 热搜榜 / 排行榜页面（100% 基于用户已导入视频源数据实时生成）。
class RankingPage extends StatefulWidget {
  const RankingPage({
    super.key,
    required this.sourceRepository,
    required this.settingsController,
    required this.vodService,
    required this.playerController,
    required this.historyRepository,
    required this.favoritesRepository,
    required this.onOpenSources,
    this.followRepository,
    this.associationRepository,
    this.aggregateSearchService,
    this.subtitleService,
    this.showMobileChannelStrip = false,
    this.onSelectChannel,
  });

  final SourceRepository sourceRepository;
  final AppSettingsController settingsController;
  final VodService vodService;
  final AppPlayerController playerController;
  final WatchHistoryRepository historyRepository;
  final FavoritesRepository favoritesRepository;
  final VoidCallback onOpenSources;
  final FollowRepository? followRepository;
  final AssociationRepository? associationRepository;
  final AggregateSearchService? aggregateSearchService;
  final SubtitleService? subtitleService;
  final bool showMobileChannelStrip;
  final ValueChanged<BrowseChannel>? onSelectChannel;

  @override
  State<RankingPage> createState() => _RankingPageState();
}

class _RankingPageState extends State<RankingPage> {
  late final RankingService _rankingService = RankingService(
    vodService: widget.vodService,
  );

  RankingDimension _dimension = RankingDimension.hot;
  List<RankedVodItem> _items = const [];
  bool _loading = false;
  String? _errorMessage;
  bool _usedFallbackOrder = false;
  int _requestSeq = 0;
  late bool _lastAllowLan;
  String _lastSourceSignature = '';

  @override
  void initState() {
    super.initState();
    _lastAllowLan = widget.settingsController.allowLanSources;
    _lastSourceSignature = _computeSourceSignature();
    widget.sourceRepository.addListener(_onDependenciesChanged);
    widget.settingsController.addListener(_onDependenciesChanged);
    if (widget.sourceRepository.sources.isNotEmpty) {
      unawaited(_loadBoard());
    }
  }

  @override
  void dispose() {
    widget.sourceRepository.removeListener(_onDependenciesChanged);
    widget.settingsController.removeListener(_onDependenciesChanged);
    super.dispose();
  }

  VideoSource? get _activeSource {
    final sources = widget.sourceRepository.sources;
    if (sources.isEmpty) return null;
    return widget.sourceRepository.findById(
          widget.settingsController.activeSourceId,
        ) ??
        sources.first;
  }

  String _computeSourceSignature() {
    final activeId = _activeSource?.id ?? '';
    final ids = widget.sourceRepository.sources
        .map((s) => '${s.id}:${s.url}')
        .join('|');
    return '$activeId::$ids';
  }

  void _onDependenciesChanged() {
    if (!mounted) return;
    final allowLan = widget.settingsController.allowLanSources;
    final lanChanged = allowLan != _lastAllowLan;
    _lastAllowLan = allowLan;

    final sig = _computeSourceSignature();
    final sourcesChanged = sig != _lastSourceSignature;
    _lastSourceSignature = sig;

    if (!lanChanged && !sourcesChanged) return;

    if (widget.sourceRepository.sources.isEmpty) {
      _requestSeq += 1;
      setState(() {
        _items = const [];
        _loading = false;
        _errorMessage = null;
      });
      return;
    }

    unawaited(_loadBoard(forceRefresh: lanChanged, clearItems: true));
  }

  Future<void> _loadBoard({
    bool forceRefresh = false,
    bool clearItems = false,
  }) async {
    final sources = widget.sourceRepository.sources;
    if (sources.isEmpty) {
      setState(() {
        _items = const [];
        _loading = false;
        _errorMessage = null;
      });
      return;
    }

    final seq = ++_requestSeq;
    final dim = _dimension;
    setState(() {
      if (clearItems) {
        _items = const [];
        _usedFallbackOrder = false;
      }
      _loading = true;
      _errorMessage = null;
    });

    try {
      final res = await _rankingService.fetchRanking(
        sources: sources,
        activeSource: _activeSource,
        dimension: dim,
        allowLan: widget.settingsController.allowLanSources,
        allowLanProvider: () => widget.settingsController.allowLanSources,
        forceRefresh: forceRefresh,
      );
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _items = res.items;
        _usedFallbackOrder = res.usedFallbackOrder;
        _loading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _loading = false;
        _errorMessage = FriendlyErrorFormatter.format(e);
      });
    }
  }

  void _selectDimension(RankingDimension dim) {
    if (_dimension == dim) return;
    setState(() => _dimension = dim);
    unawaited(_loadBoard(clearItems: true));
  }

  void _openDetail(RankedVodItem ranked) {
    final source = widget.sourceRepository.findById(ranked.source.id);
    if (source == null ||
        source.url != ranked.source.url ||
        !_items.contains(ranked)) {
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VodDetailPage(
          source: source,
          summary: ranked.item,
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
        ),
      ),
    );
  }

  Widget _buildMobileChannelStrip() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: SizedBox(
        height: 40,
        child: ListView(
          primary: false,
          scrollDirection: Axis.horizontal,
          children: [
            ChoiceChip(
              label: const Text('推荐'),
              selected: false,
              visualDensity: VisualDensity.compact,
              onSelected: (_) =>
                  widget.onSelectChannel?.call(BrowseChannel.home),
            ),
            const SizedBox(width: 8),
            ChoiceChip(
              label: const Text('排行榜'),
              selected: true,
              visualDensity: VisualDensity.compact,
              onSelected: (_) {},
            ),
            const SizedBox(width: 8),
            for (final ch in BrowseChannel.values.where(
              (c) => c != BrowseChannel.home,
            )) ...[
              ChoiceChip(
                label: Text(ch.label),
                selected: false,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => widget.onSelectChannel?.call(ch),
              ),
              const SizedBox(width: 8),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasSources = widget.sourceRepository.sources.isNotEmpty;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 660;
        final hPad = isWide ? 24.0 : 14.0;

        if (!hasSources) {
          return CustomScrollView(
            primary: false,
            slivers: [
              if (widget.showMobileChannelStrip)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 0),
                  sliver: SliverToBoxAdapter(child: _buildMobileChannelStrip()),
                ),
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const MediaGlyph(
                          Icons.local_fire_department_outlined,
                          large: true,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '导入视频源后即可实时生成排行榜',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '所有榜单均基于你导入的视频源接口实时聚合，绝不内置假数据。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: widget.onOpenSources,
                          icon: const Icon(Icons.add_link_rounded),
                          label: const Text('前往配置视频源'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        }

        return CustomScrollView(
          primary: false,
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, 14, hPad, 10),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.showMobileChannelStrip)
                      _buildMobileChannelStrip(),
                    Row(
                      children: [
                        Icon(
                          Icons.local_fire_department_rounded,
                          color: theme.colorScheme.primary,
                          size: 24,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '热搜榜 · 排行榜',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: _loading
                              ? null
                              : () => _loadBoard(forceRefresh: true),
                          icon: const Icon(Icons.refresh_rounded, size: 17),
                          label: const Text('刷新榜单'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _usedFallbackOrder
                          ? '榜单基于当前已导入视频源数据实时生成（按多源热度、华语优先与最新更新综合排序）'
                          : '榜单基于当前已导入视频源数据实时生成',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 46,
                      child: ListView(
                        primary: false,
                        scrollDirection: Axis.horizontal,
                        children: [
                          for (final dim in RankingDimension.values) ...[
                            ChoiceChip(
                              label: Text(dim.label),
                              selected: _dimension == dim,
                              onSelected: (_) => _selectDimension(dim),
                            ),
                            const SizedBox(width: 8),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_loading && _items.isEmpty)
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: hPad),
                sliver: const SliverToBoxAdapter(child: LoadingPreview()),
              )
            else if (_errorMessage != null && _items.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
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
                          onPressed: () => _loadBoard(forceRefresh: true),
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('重试'),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else if (_items.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text(
                    '当前维度暂无匹配影片，试试切换其它榜单或刷新。',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 24),
                sliver: SliverList.separated(
                  itemCount: _items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final ranked = _items[index];
                    return _RankedVodTile(
                      ranked: ranked,
                      allowLan: widget.settingsController.allowLanSources,
                      allowLanProvider: () =>
                          widget.settingsController.allowLanSources,
                      onTap: () => _openDetail(ranked),
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }
}

class _RankedVodTile extends StatelessWidget {
  const _RankedVodTile({
    required this.ranked,
    required this.allowLan,
    required this.allowLanProvider,
    required this.onTap,
  });

  final RankedVodItem ranked;
  final bool allowLan;
  final bool Function() allowLanProvider;
  final VoidCallback onTap;

  Color _badgeBg(ColorScheme scheme) {
    return switch (ranked.rank) {
      1 => const Color(0xFFFAC364),
      2 => const Color(0xFFBECDDF),
      3 => const Color(0xFFECA77D),
      _ => scheme.surfaceContainerHigh,
    };
  }

  Color _badgeFg(ColorScheme scheme) {
    return ranked.rank <= 3 ? const Color(0xFF111827) : scheme.onSurfaceVariant;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final item = ranked.item;
    final medal = ranked.rank <= 3;
    final tone = _badgeBg(colorScheme);
    return Card(
      shape: medal
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: tone.withValues(alpha: .54)),
            )
          : null,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: medal ? null : tone,
                  gradient: medal
                      ? LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Color.lerp(Colors.white, tone, .55)!,
                            tone,
                            Color.lerp(tone, Colors.black, .12)!,
                          ],
                        )
                      : null,
                  borderRadius: BorderRadius.circular(11),
                  boxShadow: medal
                      ? [
                          BoxShadow(
                            color: tone.withValues(alpha: .21),
                            blurRadius: 11,
                            offset: const Offset(0, 4),
                          ),
                        ]
                      : null,
                ),
                child: Text(
                  '${ranked.rank}',
                  style: TextStyle(
                    color: _badgeFg(colorScheme),
                    fontWeight: FontWeight.w600,
                    fontSize: ranked.rank <= 3 ? 15 : 13,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 60,
                  height: 90,
                  child: SafeCoverImage(
                    url: item.pic,
                    allowLan: allowLan,
                    allowLanProvider: allowLanProvider,
                    fit: BoxFit.cover,
                    fallback: ExcludeSemantics(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              AppThemeTokens.of(context).bannerSurface,
                              AppThemeTokens.of(context).playerSurface,
                            ],
                          ),
                        ),
                        child: Center(
                          child: item.name.trim().isNotEmpty
                              ? RichText(
                                  maxLines: 1,
                                  text: TextSpan(
                                    text: item.name.trim().characters.first,
                                    style: TextStyle(
                                      color: AppThemeTokens.of(context)
                                          .playerText,
                                      fontSize: 20,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                )
                              : Icon(
                                  Icons.movie_outlined,
                                  color: colorScheme.primary,
                                  size: 22,
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (item.typeName.isNotEmpty)
                          _MetaTag(text: item.typeName),
                        if (ranked.bestScore > 0)
                          _MetaTag(
                            text: '评分 ${ranked.bestScore.toStringAsFixed(1)}',
                            accent: true,
                          ),
                        if (ranked.sourceCount > 1)
                          _MetaTag(text: '${ranked.sourceCount} 源收录'),
                        if (item.remarks.isNotEmpty)
                          _MetaTag(text: item.remarks),
                      ],
                    ),
                    if (item.time.isNotEmpty || item.vodArea.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        [
                          if (item.vodYear.isNotEmpty) item.vodYear,
                          if (item.vodArea.isNotEmpty) item.vodArea,
                          if (item.time.isNotEmpty) item.time,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.chevron_right_rounded,
                color: colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MetaTag extends StatelessWidget {
  const _MetaTag({required this.text, this.accent = false});

  final String text;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: accent
            ? colorScheme.primary.withValues(alpha: 0.18)
            : colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11,
          fontWeight: accent ? FontWeight.w600 : FontWeight.w400,
          color: accent
              ? colorScheme.primary
              : colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
