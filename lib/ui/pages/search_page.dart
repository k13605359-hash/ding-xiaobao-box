import 'package:flutter/material.dart';

import '../../data/models/video_source.dart';
import '../../data/models/vod_models.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/source_repository.dart';
import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';
import '../../services/vod_service.dart';
import '../widgets/vod_poster_card.dart';
import 'vod_detail_page.dart';

/// 搜索页：当前标准 JSON 源关键词检索（带请求序号防竞态，支持顶栏实时切源）。
class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.sourceRepository,
    required this.settingsController,
    required this.vodService,
    required this.playerController,
    required this.historyRepository,
    required this.favoritesRepository,
    required this.onOpenSources,
  });

  final SourceRepository sourceRepository;
  final AppSettingsController settingsController;
  final VodService vodService;
  final AppPlayerController playerController;
  final WatchHistoryRepository historyRepository;
  final FavoritesRepository favoritesRepository;
  final VoidCallback onOpenSources;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _queryController = TextEditingController();

  List<VodSummary> _results = const [];
  VideoSource? _resultsSource;
  int _requestSeq = 0;
  int _page = 1;
  int _pageCount = 1;
  bool _searched = false;
  bool _loading = false;
  bool _loadingMore = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    widget.sourceRepository.addListener(_onSourceChanged);
    widget.settingsController.addListener(_onSourceChanged);
  }

  @override
  void dispose() {
    widget.sourceRepository.removeListener(_onSourceChanged);
    widget.settingsController.removeListener(_onSourceChanged);
    _queryController.dispose();
    super.dispose();
  }

  void _onSourceChanged() {
    final active = _activeSource;
    if (_resultsSource != null &&
        (_resultsSource?.id != active?.id ||
            _resultsSource?.url != active?.url)) {
      _requestSeq += 1;
      setState(() {
        _results = const [];
        _resultsSource = null;
        _searched = false;
        _loading = false;
        _loadingMore = false;
        _errorMessage = null;
      });
    }
  }

  VideoSource? get _activeSource {
    final sources = widget.sourceRepository.sources;
    if (sources.isEmpty) {
      return null;
    }
    return widget.sourceRepository
            .findById(widget.settingsController.activeSourceId) ??
        sources.first;
  }

  Future<void> _runSearch({required int page, required bool append}) async {
    final source = _activeSource;
    final keyword = _queryController.text.trim();
    if (source == null || keyword.isEmpty) {
      return;
    }

    final requestSeq = ++_requestSeq;
    final requestSourceId = source.id;
    final requestSourceUrl = source.url;

    setState(() {
      _searched = true;
      _resultsSource = source;
      if (append) {
        _loadingMore = true;
      } else {
        _loading = true;
        _errorMessage = null;
      }
    });

    try {
      final result = await widget.vodService.search(
        source,
        keyword,
        page: page,
        allowLan: widget.settingsController.allowLanSources,
      );
      if (!mounted ||
          requestSeq != _requestSeq ||
          _activeSource?.id != requestSourceId ||
          _activeSource?.url != requestSourceUrl) {
        return;
      }
      setState(() {
        _results = append ? [..._results, ...result.items] : result.items;
        _resultsSource = source;
        _page = result.page;
        _pageCount = result.pageCount;
        _loading = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted ||
          requestSeq != _requestSeq ||
          _activeSource?.id != requestSourceId ||
          _activeSource?.url != requestSourceUrl) {
        return;
      }
      setState(() {
        _loading = false;
        _loadingMore = false;
        _errorMessage = e.toString();
      });
    }
  }

  void _openDetail(VideoSource source, VodSummary summary) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VodDetailPage(
          source: source,
          summary: summary,
          vodService: widget.vodService,
          playerController: widget.playerController,
          settingsController: widget.settingsController,
          historyRepository: widget.historyRepository,
          favoritesRepository: widget.favoritesRepository,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.sourceRepository,
        widget.settingsController,
        _queryController,
      ]),
      builder: (context, _) {
        final active = _activeSource;

        return Padding(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1200),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(
                        '搜索影片',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(width: 12),
                      if (active != null)
                        Chip(
                          label: Text('当前源：${active.name}'),
                          visualDensity: VisualDensity.compact,
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _queryController,
                          enabled: active != null,
                          textInputAction: TextInputAction.search,
                          onSubmitted: (_) =>
                              _runSearch(page: 1, append: false),
                          decoration: InputDecoration(
                            labelText: '输入片名关键词',
                            hintText: '在当前激活视频源内检索影片',
                            prefixIcon: const Icon(Icons.search_rounded),
                            suffixIcon: _queryController.text.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: '清空',
                                    onPressed: () {
                                      _queryController.clear();
                                      setState(() {
                                        _results = const [];
                                        _searched = false;
                                        _errorMessage = null;
                                      });
                                    },
                                    icon: const Icon(Icons.close_rounded),
                                  ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton.icon(
                        key: const ValueKey('search_submit_button'),
                        onPressed: active == null || _loading
                            ? null
                            : () => _runSearch(page: 1, append: false),
                        icon: const Icon(Icons.search_rounded),
                        label: const Text('搜索'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: active == null
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '请先添加视频源后再搜索',
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                FilledButton.icon(
                                  onPressed: widget.onOpenSources,
                                  icon: const Icon(Icons.add_link_rounded),
                                  label: const Text('前往视频源'),
                                ),
                              ],
                            ),
                          )
                        : _loading
                            ? const Center(child: CircularProgressIndicator())
                            : _errorMessage != null
                                ? Center(
                                    child: Text(
                                      _errorMessage!,
                                      textAlign: TextAlign.center,
                                      style:
                                          TextStyle(color: colorScheme.error),
                                    ),
                                  )
                                : !_searched
                                    ? Center(
                                        child: Text(
                                          '输入关键词开始搜索（可在右上角随时切换源）',
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(
                                            color: colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                      )
                                    : _results.isEmpty
                                        ? const Center(child: Text('未找到匹配结果'))
                                        : CustomScrollView(
                                            primary: false,
                                            slivers: [
                                              SliverGrid(
                                                gridDelegate:
                                                    const SliverGridDelegateWithMaxCrossAxisExtent(
                                                  maxCrossAxisExtent: 190,
                                                  childAspectRatio: 0.67,
                                                  crossAxisSpacing: 14,
                                                  mainAxisSpacing: 14,
                                                ),
                                                delegate:
                                                    SliverChildBuilderDelegate(
                                                  (context, index) {
                                                    final item =
                                                        _results[index];
                                                    return VodPosterCard(
                                                      item: item,
                                                      allowLan: widget
                                                          .settingsController
                                                          .allowLanSources,
                                                      onTap: () => _openDetail(
                                                        active,
                                                        item,
                                                      ),
                                                    );
                                                  },
                                                  childCount: _results.length,
                                                ),
                                              ),
                                              if (_page < _pageCount)
                                                SliverToBoxAdapter(
                                                  child: Padding(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      vertical: 18,
                                                    ),
                                                    child: Center(
                                                      child: OutlinedButton(
                                                        onPressed: _loadingMore
                                                            ? null
                                                            : () => _runSearch(
                                                                  page:
                                                                      _page + 1,
                                                                  append: true,
                                                                ),
                                                        child: Text(
                                                          _loadingMore
                                                              ? '加载中…'
                                                              : '加载更多（$_page/$_pageCount）',
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                            ],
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
