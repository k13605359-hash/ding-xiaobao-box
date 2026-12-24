import 'dart:convert';
import 'dart:io';

import '../core/network/safe_http_client.dart';
import '../core/security/log_sanitizer.dart';
import '../core/security/security_guard.dart';
import '../data/models/m3u_models.dart';
import '../data/models/video_source.dart';
import '../data/models/vod_models.dart';
import '../data/parsers/m3u_parser.dart';
import '../data/parsers/standard_vod_parser.dart';

/// 统一数据加载服务：屏蔽标准 JSON 与 M3U/M3U8 两种源协议差异。
class VodService {
  VodService({SafeHttpClient? httpClient})
      : _httpClient = httpClient ?? SafeHttpClient();

  static const int _m3uPageSize = 40;

  final SafeHttpClient _httpClient;
  final Map<String, List<VodCategory>> _categoryCache = {};
  final Map<String, M3uParseResult> _m3uCache = {};
  final Map<String, Map<String, VodDetail>> _detailCache = {};

  void clearCache([String? sourceId]) {
    if (sourceId == null) {
      _categoryCache.clear();
      _m3uCache.clear();
      _detailCache.clear();
      return;
    }
    _categoryCache.remove(sourceId);
    _m3uCache.remove(sourceId);
    _detailCache.remove(sourceId);
  }

  /// 获取分类与分页列表。
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool forceRefresh = false,
  }) async {
    if (forceRefresh) {
      clearCache(source.id);
    }

    if (source.type == VideoSourceType.m3uPlaylist) {
      return _fetchM3uPage(
        source,
        groupFilter: typeId,
        page: page,
        allowLan: allowLan,
        forceRefresh: forceRefresh,
      );
    }

    return _fetchJsonPage(
      source,
      typeId: typeId,
      page: page,
      allowLan: allowLan,
    );
  }

  /// 关键词搜索。
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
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

    if (source.type == VideoSourceType.m3uPlaylist) {
      final parsed = await _loadM3u(
        source,
        allowLan: allowLan,
        forceRefresh: false,
      );
      final lower = trimmed.toLowerCase();
      final matched = parsed.channels.where((ch) {
        return ch.title.toLowerCase().contains(lower) ||
            ch.groupTitle.toLowerCase().contains(lower);
      }).toList(growable: false);
      return _paginateM3uChannels(
        matched,
        groups: parsed.groups,
        page: page,
      );
    }

    // 优先尝试 ac=videolist（带封面），失败时降级 ac=list。
    VodPageResult result;
    try {
      result = await _requestJson(
        source.url,
        {'ac': 'videolist', 'wd': trimmed, 'pg': page.toString()},
        allowLan: allowLan,
      );
    } on SafeHttpException {
      rethrow;
    } catch (_) {
      result = await _requestJson(
        source.url,
        {'ac': 'list', 'wd': trimmed, 'pg': page.toString()},
        allowLan: allowLan,
      );
    }
    _storeDetails(source.id, result.detailsById);
    return result;
  }

  /// 获取影片详情与多线路选集。
  Future<VodDetail> fetchDetail(
    VideoSource source,
    VodSummary summary, {
    required bool allowLan,
  }) async {
    if (source.type == VideoSourceType.m3uPlaylist) {
      final parsed = await _loadM3u(
        source,
        allowLan: allowLan,
        forceRefresh: false,
      );
      final channel = parsed.channels.firstWhere(
        (c) => c.id == summary.id,
        orElse: () => M3uChannel(
          id: summary.id,
          title: summary.name,
          url: '',
          groupTitle: summary.typeName.isNotEmpty ? summary.typeName : '未分组',
          logoUrl: summary.pic,
          isDirectStream: false,
          blockReason: '未找到对应频道地址，请刷新源后重试。',
        ),
      );
      return VodDetail(
        id: channel.id,
        name: channel.title,
        typeId: channel.groupTitle,
        typeName: channel.groupTitle,
        pic: channel.logoUrl,
        remarks: parsed.documentType == M3uDocumentType.singleStream
            ? 'HLS 单流'
            : channel.groupTitle,
        playSources: channel.url.isEmpty
            ? const []
            : [
                PlaySource(
                  name: channel.groupTitle,
                  episodes: [
                    PlayEpisode(
                      title: channel.title,
                      url: channel.url,
                      isDirectStream: channel.isDirectStream,
                      httpHeaders: channel.httpHeaders,
                      blockReason: channel.blockReason,
                    ),
                  ],
                ),
              ],
      );
    }

    final result = await _requestJson(
      source.url,
      {'ac': 'detail', 'ids': summary.id},
      allowLan: allowLan,
    );
    _storeDetails(source.id, result.detailsById);

    final fetched = result.detailsById[summary.id] ??
        (result.detailsById.isNotEmpty ? result.detailsById.values.first : null);
    if (fetched != null) {
      return fetched;
    }

    final cached = _detailCache[source.id]?[summary.id];
    if (cached != null) {
      return cached;
    }

    return VodDetail(
      id: summary.id,
      name: summary.name,
      typeId: summary.typeId,
      typeName: summary.typeName,
      pic: summary.pic,
      remarks: summary.remarks,
      time: summary.time,
      playFrom: summary.playFrom,
      vodEn: summary.vodEn,
    );
  }

  /// 测试源连通性与解析结果，返回简洁白话摘要。
  Future<String> testSource(
    VideoSource source, {
    required bool allowLan,
  }) async {
    if (source.type == VideoSourceType.m3uPlaylist) {
      final parsed = await _loadM3u(
        source,
        allowLan: allowLan,
        forceRefresh: true,
      );
      if (parsed.channels.isEmpty) {
        throw const VodParseException('未解析到有效的 http/https 播放条目。');
      }
      if (parsed.documentType == M3uDocumentType.singleStream) {
        return '解析成功：识别为独立 HLS 单流影片';
      }
      return '解析成功：发现 ${parsed.channels.length} 个条目、${parsed.groups.length} 个分组';
    }

    final pageResult = await fetchPage(
      source,
      page: 1,
      allowLan: allowLan,
      forceRefresh: true,
    );
    return '连接成功：发现 ${pageResult.categories.length} 个分类、${pageResult.items.length} 条影片（共 ${pageResult.total} 条）';
  }

  Future<VodPageResult> _fetchJsonPage(
    VideoSource source, {
    String? typeId,
    required int page,
    required bool allowLan,
  }) async {
    final params = <String, String>{
      'ac': 'videolist',
      'pg': page.toString(),
      if (typeId != null && typeId.isNotEmpty) 't': typeId,
    };

    VodPageResult result;
    try {
      result = await _requestJson(source.url, params, allowLan: allowLan);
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
      );
    }

    _storeDetails(source.id, result.detailsById);

    var categories = result.categories;
    if (categories.isNotEmpty) {
      _categoryCache[source.id] = categories;
    } else if (_categoryCache.containsKey(source.id)) {
      categories = _categoryCache[source.id]!;
    } else {
      // videolist 未返回分类时，补调一次 ac=list&pg=1 缓存分类表。
      try {
        final listRes = await _requestJson(
          source.url,
          const {'ac': 'list', 'pg': '1'},
          allowLan: allowLan,
        );
        if (listRes.categories.isNotEmpty) {
          categories = listRes.categories;
          _categoryCache[source.id] = categories;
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

  Future<VodPageResult> _requestJson(
    String baseUrl,
    Map<String, String> params, {
    required bool allowLan,
  }) async {
    final uri = StandardVodParser.buildRequestUri(baseUrl, params);
    final response = await _httpClient.getText(
      uri.toString(),
      allowLan: allowLan,
    );
    return StandardVodParser.parseResponse(response.body);
  }

  Future<VodPageResult> _fetchM3uPage(
    VideoSource source, {
    String? groupFilter,
    required int page,
    required bool allowLan,
    required bool forceRefresh,
  }) async {
    final parsed = await _loadM3u(
      source,
      allowLan: allowLan,
      forceRefresh: forceRefresh,
    );
    final filtered = (groupFilter != null && groupFilter.isNotEmpty)
        ? parsed.channels
            .where((ch) => ch.groupTitle == groupFilter)
            .toList(growable: false)
        : parsed.channels;
    return _paginateM3uChannels(
      filtered,
      groups: parsed.groups,
      page: page,
    );
  }

  Future<M3uParseResult> _loadM3u(
    VideoSource source, {
    required bool allowLan,
    required bool forceRefresh,
  }) async {
    if (!forceRefresh && _m3uCache.containsKey(source.id)) {
      return _m3uCache[source.id]!;
    }

    String rawContent;
    String? sourceUrl;

    switch (source.m3uInputMode) {
      case M3uInputMode.url:
        sourceUrl = source.url.trim();
        final response = await _httpClient.getText(
          sourceUrl,
          allowLan: allowLan,
        );
        rawContent = response.body;
        sourceUrl = response.finalUri.toString();
      case M3uInputMode.inlineText:
        rawContent = source.inlineContent ?? '';
        sourceUrl = source.url.trim().isNotEmpty ? source.url.trim() : null;
      case M3uInputMode.localFile:
        final path = (source.localFilePath ?? '').trim();
        if (path.isEmpty) {
          throw const VodParseException('本地 M3U / M3U8 文件路径为空。');
        }
        if (SecurityGuard.isUncOrDevicePath(path)) {
          throw const VodParseException(
            '出于安全考虑，已拦截网络共享（UNC）或设备路径，请使用本机磁盘上的 .m3u / .m3u8 文件。',
          );
        }
        final lower = path.toLowerCase();
        if (!lower.endsWith('.m3u') && !lower.endsWith('.m3u8')) {
          throw const VodParseException('仅支持导入 .m3u 或 .m3u8 本地列表文件。');
        }
        final file = File(path);
        if (!await file.exists()) {
          throw VodParseException(
            '找不到本地文件：${LogSanitizer.sanitize(path)}',
          );
        }
        final stat = await file.stat();
        if (stat.size > SafeHttpClient.maxResponseBytes) {
          throw const VodParseException('本地列表文件超过 5 MB 安全上限。');
        }
        final bytes = await file.readAsBytes();
        rawContent = utf8.decode(bytes, allowMalformed: true);
    }

    final parsed = M3uParser.parse(
      rawContent,
      sourceUrl: sourceUrl,
      fallbackTitle: source.name,
    );
    _m3uCache[source.id] = parsed;
    return parsed;
  }

  VodPageResult _paginateM3uChannels(
    List<M3uChannel> channels, {
    required List<String> groups,
    required int page,
  }) {
    final total = channels.length;
    final pageCount = total == 0 ? 1 : (total / _m3uPageSize).ceil();
    final safePage = page.clamp(1, pageCount);
    final start = (safePage - 1) * _m3uPageSize;
    final end = (start + _m3uPageSize) > total ? total : (start + _m3uPageSize);
    final slice = total == 0 ? const <M3uChannel>[] : channels.sublist(start, end);

    final categories = groups
        .map((g) => VodCategory(id: g, name: g))
        .toList(growable: false);
    final items = slice
        .map(
          (ch) => VodSummary(
            id: ch.id,
            name: ch.title,
            typeId: ch.groupTitle,
            typeName: ch.groupTitle,
            pic: ch.logoUrl,
            remarks: ch.isDirectStream ? ch.groupTitle : '非直链',
          ),
        )
        .toList(growable: false);

    return VodPageResult(
      page: safePage,
      pageCount: pageCount,
      limit: _m3uPageSize,
      total: total,
      categories: categories,
      items: items,
    );
  }

  void _storeDetails(String sourceId, Map<String, VodDetail> details) {
    if (details.isEmpty) {
      return;
    }
    final bucket = _detailCache.putIfAbsent(sourceId, () => {});
    bucket.addAll(details);
  }
}
