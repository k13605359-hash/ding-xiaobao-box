import '../../core/security/security_guard.dart';
import '../models/m3u_models.dart';

/// 标准 M3U / M3U8 解析器（自动区分多条目片单与独立单流 HLS）。
abstract final class M3uParser {
  static final RegExp _lineSplitRegex = RegExp(r'\r?\n');
  static final RegExp _attrRegex = RegExp(r'([a-zA-Z0-9_-]+)="([^"]*)"');

  static const List<String> _singleStreamTags = [
    '#EXT-X-TARGETDURATION',
    '#EXT-X-STREAM-INF',
    '#EXT-X-MEDIA-SEQUENCE',
    '#EXT-X-ENDLIST',
    '#EXT-X-PLAYLIST-TYPE',
  ];

  /// 将单流 HLS 分片相对路径按 m3u8 所在目录解析为绝对 URL。
  static String resolveSegmentUri(String baseM3u8Url, String segmentPath) {
    return Uri.parse(baseM3u8Url.trim()).resolve(segmentPath.trim()).toString();
  }

  /// 解析 M3U / M3U8 文本内容。
  static M3uParseResult parse(
    String rawContent, {
    String? sourceUrl,
    String? fallbackTitle,
  }) {
    var content = rawContent;
    if (content.startsWith('\uFEFF')) {
      content = content.substring(1);
    }

    final lines = content.split(_lineSplitRegex);

    // 检测是否为独立 HLS 单视频流（而不是多频道片单）。
    final isSingleStream = lines.any((rawLine) {
      final upper = rawLine.trim().toUpperCase();
      return _singleStreamTags.any(upper.startsWith);
    });

    if (isSingleStream) {
      final cleanSourceUrl = (sourceUrl ?? '').trim();
      final channels = <M3uChannel>[];
      if (cleanSourceUrl.isNotEmpty) {
        final extracted = StreamUrlExtractor.extract(cleanSourceUrl);
        final uri = Uri.tryParse(extracted.url);
        final scheme = uri?.scheme.toLowerCase() ?? '';
        if (scheme == 'http' || scheme == 'https') {
          final isDirect = SecurityGuard.isDirectPlayableStreamUrl(extracted.url);
          final title = (fallbackTitle != null && fallbackTitle.trim().isNotEmpty)
              ? fallbackTitle.trim()
              : _extractFileStem(extracted.url) ?? '未命名影片';
          channels.add(
            M3uChannel(
              id: 'stream_1',
              title: title,
              url: extracted.url,
              groupTitle: '单流影片',
              httpHeaders: extracted.headers,
              isDirectStream: isDirect,
              blockReason: isDirect ? null : '非标准直链，暂不支持播放',
            ),
          );
        }
      }

      return M3uParseResult(
        documentType: M3uDocumentType.singleStream,
        channels: channels,
        groups: channels.isEmpty ? const [] : const ['单流影片'],
      );
    }

    // 多条目片单解析。
    final channels = <M3uChannel>[];
    final groups = <String>[];
    final seenGroups = <String>{};

    _PendingExtInf? pending;
    var index = 0;

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) {
        continue;
      }

      if (line.toUpperCase().startsWith('#EXTINF')) {
        pending = _parseExtInf(line);
        continue;
      }

      // 忽略 #EXTM3U 头与其他 # 注释行。
      if (line.startsWith('#')) {
        continue;
      }

      final extracted = StreamUrlExtractor.extract(line);
      var cleanUrl = extracted.url;
      if (cleanUrl.isEmpty) {
        pending = null;
        continue;
      }

      // 若为相对路径且已知来源 URL，按来源目录补全。
      var parsedUri = Uri.tryParse(cleanUrl);
      if ((parsedUri == null || !parsedUri.hasScheme) &&
          sourceUrl != null &&
          sourceUrl.trim().isNotEmpty) {
        final baseUri = Uri.tryParse(sourceUrl.trim());
        if (baseUri != null && baseUri.hasScheme) {
          cleanUrl = baseUri.resolve(cleanUrl).toString();
          parsedUri = Uri.tryParse(cleanUrl);
        }
      }

      final scheme = parsedUri?.scheme.toLowerCase() ?? '';
      if (scheme != 'http' && scheme != 'https') {
        pending = null;
        continue;
      }

      index += 1;
      final group = (pending?.groupTitle ?? '').trim().isNotEmpty
          ? pending!.groupTitle.trim()
          : '未分组';
      final rawTitle = (pending?.title ?? '').trim();
      final tvgName = (pending?.tvgName ?? '').trim();
      final title = rawTitle.isNotEmpty
          ? rawTitle
          : (tvgName.isNotEmpty
              ? tvgName
              : (_extractFileStem(cleanUrl) ?? '未命名'));

      final isDirect = SecurityGuard.isDirectPlayableStreamUrl(cleanUrl);
      channels.add(
        M3uChannel(
          id: 'm3u_$index',
          title: title,
          url: cleanUrl,
          groupTitle: group,
          logoUrl: _resolveLogoUrl(pending?.logoUrl ?? '', sourceUrl),
          tvgId: pending?.tvgId ?? '',
          tvgName: tvgName,
          httpHeaders: extracted.headers,
          isDirectStream: isDirect,
          blockReason: isDirect ? null : '非标准直链，暂不支持播放',
        ),
      );

      if (seenGroups.add(group)) {
        groups.add(group);
      }

      pending = null;
    }

    return M3uParseResult(
      documentType: M3uDocumentType.playlist,
      channels: channels,
      groups: groups,
    );
  }

  static _PendingExtInf _parseExtInf(String line) {
    final attrs = <String, String>{};
    var lastAttrEnd = 0;
    for (final match in _attrRegex.allMatches(line)) {
      final key = match.group(1)!.toLowerCase();
      final value = match.group(2)!.trim();
      attrs[key] = value;
      if (match.end > lastAttrEnd) {
        lastAttrEnd = match.end;
      }
    }

    // 在属性引号结束位置之后查找第一个逗号，避免被属性值内部的逗号干扰。
    final commaIdx = line.indexOf(',', lastAttrEnd);
    final title = commaIdx != -1 ? line.substring(commaIdx + 1).trim() : '';

    return _PendingExtInf(
      title: title,
      groupTitle: attrs['group-title'] ?? '',
      logoUrl: attrs['tvg-logo'] ?? '',
      tvgId: attrs['tvg-id'] ?? '',
      tvgName: attrs['tvg-name'] ?? '',
    );
  }

  /// 按来源 URL 补全相对 tvg-logo，且仅保留合法的 http/https 台标地址（无可用 http(s) 基准或非 http(s) 协议一律置空）。
  static String _resolveLogoUrl(String rawLogo, String? sourceUrl) {
    final logo = rawLogo.trim();
    if (logo.isEmpty || RegExp(r'[\r\n\0]').hasMatch(logo)) {
      return '';
    }
    final logoUri = Uri.tryParse(logo);
    if (logoUri != null && logoUri.hasScheme) {
      return SecurityGuard.sanitizeHttpImageUrl(logo);
    }
    final cleanBase = SecurityGuard.sanitizeHttpImageUrl(sourceUrl);
    if (cleanBase.isEmpty) {
      return '';
    }
    try {
      final resolved = Uri.parse(cleanBase).resolve(logo).toString();
      return SecurityGuard.sanitizeHttpImageUrl(resolved);
    } catch (_) {
      return '';
    }
  }

  static String? _extractFileStem(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.pathSegments.isEmpty) {
      return null;
    }
    final last = uri.pathSegments.last.trim();
    if (last.isEmpty) {
      return null;
    }
    final dotIdx = last.lastIndexOf('.');
    final stem = dotIdx > 0 ? last.substring(0, dotIdx) : last;
    return stem.isNotEmpty ? stem : null;
  }
}

class _PendingExtInf {
  const _PendingExtInf({
    required this.title,
    required this.groupTitle,
    required this.logoUrl,
    required this.tvgId,
    required this.tvgName,
  });

  final String title;
  final String groupTitle;
  final String logoUrl;
  final String tvgId;
  final String tvgName;
}
