/// M3U / M3U8 文档识别模式。
enum M3uDocumentType {
  playlist,
  singleStream,
}

/// M3U 频道或单流影片条目。
class M3uChannel {
  const M3uChannel({
    required this.id,
    required this.title,
    required this.url,
    required this.groupTitle,
    this.logoUrl = '',
    this.tvgId = '',
    this.tvgName = '',
    this.httpHeaders = const {},
    required this.isDirectStream,
    this.blockReason,
  });

  final String id;
  final String title;
  final String url;
  final String groupTitle;
  final String logoUrl;
  final String tvgId;
  final String tvgName;
  final Map<String, String> httpHeaders;
  final bool isDirectStream;
  final String? blockReason;
}

/// M3U / M3U8 解析结果。
class M3uParseResult {
  const M3uParseResult({
    required this.documentType,
    required this.channels,
    required this.groups,
  });

  final M3uDocumentType documentType;
  final List<M3uChannel> channels;
  final List<String> groups;
}
