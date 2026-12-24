import 'package:flutter/material.dart';

import '../../data/models/video_source.dart';
import '../../data/models/vod_models.dart';
import '../../data/repositories/source_repository.dart';
import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';
import '../../services/vod_service.dart';
import '../widgets/vod_poster_card.dart';
import 'vod_detail_page.dart';

/// 搜索页：支持 JSON 接口关键词检索与 M3U 本地片单关键词过滤。
class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.sourceRepository,
    required this.settingsController,
    required this.vodService,
    required this.playerController,
  });

  final SourceRepository sourceRepository;
  final AppSettingsController settingsController;
  final VodService vodService;
  final AppPlayerController playerController;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _queryController = TextEditingController();

  List<VodSummary> _results = const [];
  int _page = 1;
  int _pageCount = 1;
  bool _searched = false;
  bool _loading = false;
  bool _loadingMore = false;
  String? _errorMessage;

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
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

    setState(() {
      _searched = true;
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
      if (!mounted) return;
      setState(() {
        _results = append ? [..._results, ...result.items] : result.items;
        _page = result.page;
        _pageCount = result.pageCount;
        _loading = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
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
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ListenableBuilder(
      listenable:
          Listenable.merge([widget.sourceRepository, widget.settingsController]),
      builder: (context, _) {
        final active = _activeSource;

        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '搜索',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                active != null
                    ? '当前检索源：${active.name}'
                    : '尚未配置视频源，请先在“源管理”中添加。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _queryController,
                      enabled: active != null,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _runSearch(page: 1, append: false),
                      decoration: const InputDecoration(
                        labelText: '搜索关键词',
                        hintText: '输入片名、频道名或分组关键词',
                        prefixIcon: Icon(Icons.search_rounded),
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    onPressed: active == null || _loading
                        ? null
                        : () => _runSearch(page: 1, append: false),
                    icon: const Icon(Icons.search_rounded),
                    label: const Text('搜索'),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Expanded(
                child: active == null
                    ? const Center(child: Text('请先添加视频源后再搜索'))
                    : _loading
                        ? const Center(child: CircularProgressIndicator())
                        : _errorMessage != null
                            ? Center(
                                child: Text(
                                  _errorMessage!,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: colorScheme.error),
                                ),
                              )
                            : !_searched
                                ? const Center(child: Text('输入关键词开始搜索'))
                                : _results.isEmpty
                                    ? const Center(child: Text('未找到匹配结果'))
                                    : CustomScrollView(
                                        slivers: [
                                          SliverGrid(
                                            gridDelegate:
                                                const SliverGridDelegateWithMaxCrossAxisExtent(
                                              maxCrossAxisExtent: 190,
                                              childAspectRatio: 0.68,
                                              crossAxisSpacing: 12,
                                              mainAxisSpacing: 12,
                                            ),
                                            delegate:
                                                SliverChildBuilderDelegate(
                                              (context, index) {
                                                final item = _results[index];
                                                return VodPosterCard(
                                                  item: item,
                                                  allowLan: widget
                                                      .settingsController
                                                      .allowLanSources,
                                                  onTap: () =>
                                                      _openDetail(active, item),
                                                );
                                              },
                                              childCount: _results.length,
                                            ),
                                          ),
                                          if (_page < _pageCount)
                                            SliverToBoxAdapter(
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  vertical: 16,
                                                ),
                                                child: Center(
                                                  child: OutlinedButton(
                                                    onPressed: _loadingMore
                                                        ? null
                                                        : () => _runSearch(
                                                              page: _page + 1,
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
        );
      },
    );
  }
}
