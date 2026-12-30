import '../core/network/safe_http_client.dart';
import '../data/models/video_source.dart';
import '../data/models/vod_models.dart';
import '../data/parsers/standard_vod_parser.dart';

/// 单条源测速探测结果（供批量订阅预览使用）。
class SourceProbeResult {
  const SourceProbeResult({
    required this.ok,
    required this.message,
    this.latencyMs,
    this.totalItems,
  });

  final bool ok;
  final String message;
  final int? latencyMs;
  final int? totalItems;
}

typedef _SourceKey = ({String id, String url});

/// 标准 JSON 视频源数据加载服务（按源 ID+URL 隔离缓存、支持详情降级兜底与批量测速）。
class VodService {
  VodService({SafeHttpClient? httpClient})
      : _httpClient = httpClient ?? SafeHttpClient();

  final SafeHttpClient _httpClient;
  final Map<_SourceKey, List<VodCategory>> _categoryCache = {};
  final Map<_SourceKey, Map<String, VodDetail>> _detailCache = {};

  void clearCache([String? sourceId]) {
    if (sourceId == null) {
      _categoryCache.clear();
      _detailCache.clear();
      return;
    }
    _categoryCache.removeWhere((k, _) => k.id == sourceId);
    _detailCache.removeWhere((k, _) => k.id == sourceId);
  }

  /// 获取远程批量订阅清单文本（经 SafeHttpClient 全套安全防线）。
  Future<String> fetchSubscriptionText(
    String rawUrl, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async {
    final response = await _httpClient.getText(
      rawUrl.trim(),
      allowLan: allowLanProvider?.call() ?? allowLan,
      allowLanProvider: allowLanProvider,
    );
    return response.body;
  }

  /// 获取分类与分页列表。
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) async {
    if (forceRefresh) {
      clearCache(source.id);
    }

    final params = <String, String>{
      'ac': 'videolist',
      'pg': page.toString(),
      if (typeId != null && typeId.isNotEmpty) 't': typeId,
    };

    VodPageResult result;
    try {
      result = await _requestJson(
        source.url,
        params,
        allowLan: allowLan,
        allowLanProvider: allowLanProvider,
        timeout: timeout,
      );
    } on SafeHttpException {
      rethrow;
    } catch (_) {
      final fallbackParams = <String, String>{
        'ac': 'list',
        'pg': page.toString(),
        if (typeId != null && typeId.isNotEmpty) 't': typeId,
      };
      result = await _requestJson(
        source.url,
        fallbackParams,
        allowLan: allowLan,
        allowLanProvider: allowLanProvider,
        timeout: timeout,
      );
    }

    final key = (id: source.id, url: source.url);
    _storeDetails(key, result.detailsById);

    var categories = result.categories;
    if (categories.isNotEmpty) {
      _categoryCache[key] = categories;
    } else if (_categoryCache.containsKey(key)) {
      categories = _categoryCache[key]!;
    } else {
      // videolist 未返回分类时，补调一次 ac=list&pg=1 缓存分类表（实时核验权限）。
      try {
        final listRes = await _requestJson(
          source.url,
          const {'ac': 'list', 'pg': '1'},
          allowLan: allowLan,
          allowLanProvider: allowLanProvider,
          timeout: timeout,
        );
        if (listRes.categories.isNotEmpty) {
          categories = listRes.categories;
          _categoryCache[key] = categories;
        }
      } catch (_) {
        // 分类获取失败不阻塞列表浏览。
      }
    }

    return VodPageResult(
      page: result.page,
      pageCount: result.pageCount,
      limit: result.limit,
      total: result.total,
      categories: categories,
      items: result.items,
      detailsById: result.detailsById,
    );
  }

  /// 关键词搜索（优先 `ac=videolist` 带封面，失败时降级 `ac=list`）。
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    Duration? timeout,
  }) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) {
      return const VodPageResult(
        page: 1,
        pageCount: 1,
        limit: 20,
        total: 0,
        categories: [],
        items: [],
      );
    }

    VodPageResult result;
    try {
      result = await _requestJson(
        source.url,
        {'ac': 'videolist', 'wd': trimmed, 'pg': page.toString()},
        allowLan: allowLan,
        allowLanProvider: allowLanProvider,
        timeout: timeout,
      );
    } on SafeHttpException {
      rethrow;
    } catch (_) {
      result = await _requestJson(
        source.url,
        {'ac': 'list', 'wd': trimmed, 'pg': page.toString()},
        allowLan: allowLan,
        allowLanProvider: allowLanProvider,
        timeout: timeout,
      );
    }
    _storeDetails((id: source.id, url: source.url), result.detailsById);
    return result;
  }

  /// 获取单部影片详情与多线路选集：
  /// 1. 优先请求 `ac=detail&ids=`，严格按 `summary.id` 精确匹配（绝不张冠李戴返回他片）；
  /// 2. 失败或未命中可播直链时自动降级 `ac=videolist&ids=`；
  /// 3. 仍未命中时回退当前源（ID+URL）的 `_detailCache`，保证真实老源高可用。
  Future<VodDetail> fetchDetail(
    VideoSource source,
    VodSummary summary, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async {
    final key = (id: source.id, url: source.url);
    VodPageResult? detailResult;
    VodDetail? matchedDetail;
    Object? lastError;

    try {
      detailResult = await _requestJson(
        source.url,
        {'ac': 'detail', 'ids': summary.id},
        allowLan: allowLan,
        allowLanProvider: allowLanProvider,
      );
      matchedDetail = detailResult.detailsById[summary.id];
      if (matchedDetail != null && matchedDetail.hasAnyPlayableSource) {
        _storeDetails(key, {summary.id: matchedDetail});
        return matchedDetail;
      }
    } on SafeHttpException catch (e) {
      lastError = e;
    } catch (e) {
      lastError = e;
    }

    // 若首次请求已因安全策略被拦截（例如局域网权限撤销），不再发降级重试请求。
    if (lastError is SafeHttpException && lastError.blockReason != null) {
      throw lastError;
    }

    // 降级尝试 ac=videolist&ids=...（部分资源站仅支持 videolist 返回可播地址）。
    try {
      final fallbackResult = await _requestJson(
        source.url,
        {'ac': 'videolist', 'ids': summary.id},
        allowLan: allowLan,
        allowLanProvider: allowLanProvider,
      );
      final exact = fallbackResult.detailsById[summary.id];
      if (exact != null && exact.hasAnyPlayableSource) {
        _storeDetails(key, {summary.id: exact});
        return exact;
      }
      matchedDetail ??= exact;
      detailResult ??= fallbackResult;
    } on SafeHttpException catch (e) {
      if (e.blockReason != null) {
        rethrow;
      }
      lastError ??= e;
    } catch (e) {
      lastError ??= e;
    }

    final cached = _detailCache[key]?[summary.id];
    if (cached != null && cached.hasAnyPlayableSource) {
      return cached;
    }

    // 两次请求均无直链时，保留已拉到的简介/元数据展示「暂无可播放直链」。
    matchedDetail ??= cached;
    if (matchedDetail != null) {
      return matchedDetail;
    }

    // 若服务端返回了同 ID 条目但无播放地址，仍返回基础信息展示「暂无可播放直链」。
    final matchedSummary = detailResult?.items
        .where((item) => item.id == summary.id)
        .firstOrNull;
    if (matchedSummary != null) {
      return VodDetail(
        id: matchedSummary.id,
        name: matchedSummary.name,
        typeId: matchedSummary.typeId,
        typeName: matchedSummary.typeName,
        pic: matchedSummary.pic,
        remarks: matchedSummary.remarks,
        time: matchedSummary.time,
        playFrom: matchedSummary.playFrom,
        vodEn: matchedSummary.vodEn,
      );
    }

    if (lastError != null) {
      if (lastError is SafeHttpException) {
        throw lastError;
      }
      if (lastError is VodParseException) {
        throw lastError;
      }
    }
    throw const VodParseException('未找到匹配的影片详情，请刷新当前片源后重试。');
  }

  /// 测试单个标准 JSON 源连通性（使用独立 probe 实例，绝不污染主缓存）。
  Future<String> testSource(
    VideoSource source, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async {
    final probe = VodService(httpClient: _httpClient);
    final pageResult = await probe.fetchPage(
      source,
      page: 1,
      allowLan: allowLanProvider?.call() ?? allowLan,
      allowLanProvider: allowLanProvider,
      forceRefresh: true,
    );
    return '连接成功：发现 ${pageResult.categories.length} 个分类、'
        '${pageResult.items.length} 条影片（共 ${pageResult.total} 条）';
  }

  /// 轻量测速单个候选源（供批量订阅导入预览使用，6 秒超时，绝不污染缓存）。
  Future<SourceProbeResult> probeSourceLatency(
    String url, {
    required bool allowLan,
    bool Function()? allowLanProvider,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final watch = Stopwatch()..start();
    try {
      final uri = StandardVodParser.buildRequestUri(
        url,
        const {'ac': 'list', 'pg': '1'},
      );
      final response = await _httpClient.getText(
        uri.toString(),
        allowLan: allowLanProvider?.call() ?? allowLan,
        allowLanProvider: allowLanProvider,
        timeout: timeout,
      );
      final parsed = StandardVodParser.parseResponse(
        response.body,
        baseUri: response.finalUri,
      );
      watch.stop();
      final ms = watch.elapsedMilliseconds;
      return SourceProbeResult(
        ok: true,
        latencyMs: ms,
        totalItems: parsed.total,
        message: '可用 · ${ms}ms · ${parsed.total} 部',
      );
    } catch (e) {
      watch.stop();
      return SourceProbeResult(
        ok: false,
        latencyMs: watch.elapsedMilliseconds,
        message: e.toString(),
      );
    }
  }

  Future<VodPageResult> _requestJson(
    String baseUrl,
    Map<String, String> params, {
    required bool allowLan,
    bool Function()? allowLanProvider,
    Duration? timeout,
  }) async {
    final uri = StandardVodParser.buildRequestUri(baseUrl, params);
    final effectiveAllowLan = allowLanProvider?.call() ?? allowLan;
    final response = await _httpClient.getText(
      uri.toString(),
      allowLan: effectiveAllowLan,
      allowLanProvider: allowLanProvider,
      timeout: timeout ?? SafeHttpClient.defaultTimeout,
    );
    return StandardVodParser.parseResponse(
      response.body,
      baseUri: response.finalUri,
    );
  }

  void _storeDetails(_SourceKey key, Map<String, VodDetail> details) {
    if (details.isEmpty) {
      return;
    }
    final bucket = _detailCache.putIfAbsent(key, () => {});
    bucket.addAll(details);
  }
}
