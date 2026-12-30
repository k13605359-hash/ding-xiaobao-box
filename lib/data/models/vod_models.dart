/// 通用标准分类模型。
class VodCategory {
  const VodCategory({
    required this.id,
    required this.name,
    this.parentId = '0',
  });

  final String id;
  final String name;
  final String parentId;
}

/// 单集播放项。
class PlayEpisode {
  const PlayEpisode({
    required this.title,
    required this.url,
    required this.isDirectStream,
    this.resumeId = '',
    this.httpHeaders = const {},
    this.blockReason,
  });

  final String title;
  final String url;
  final bool isDirectStream;

  /// 用于断点续播稳健匹配剧集的本地稳定标识（剧集重排时不误匹配）。
  final String resumeId;
  final Map<String, String> httpHeaders;
  final String? blockReason;
}

/// 单条播放线路。
class PlaySource {
  const PlaySource({
    required this.name,
    required this.episodes,
  });

  final String name;
  final List<PlayEpisode> episodes;

  List<PlayEpisode> get playableEpisodes =>
      episodes.where((ep) => ep.isDirectStream).toList(growable: false);

  bool get hasPlayableEpisodes => episodes.any((ep) => ep.isDirectStream);

  bool get isNonDirectLine => episodes.isNotEmpty && !hasPlayableEpisodes;
}

/// 影片摘要模型（列表与网格卡片用）。
class VodSummary {
  const VodSummary({
    required this.id,
    required this.name,
    required this.typeId,
    this.typeName = '',
    this.pic = '',
    this.remarks = '',
    this.time = '',
    this.playFrom = '',
    this.vodEn = '',
    this.vodHits = 0,
    this.vodScore = 0.0,
    this.vodYear = '',
    this.vodArea = '',
  });

  final String id;
  final String name;
  final String typeId;
  final String typeName;
  final String pic;
  final String remarks;
  final String time;
  final String playFrom;
  final String vodEn;
  final int vodHits;
  final double vodScore;
  final String vodYear;
  final String vodArea;
}

/// 影片详情与多线路选集模型。
class VodDetail {
  const VodDetail({
    required this.id,
    required this.name,
    required this.typeId,
    this.typeName = '',
    this.pic = '',
    this.remarks = '',
    this.time = '',
    this.playFrom = '',
    this.vodEn = '',
    this.blurb = '',
    this.content = '',
    this.year = '',
    this.area = '',
    this.lang = '',
    this.actor = '',
    this.director = '',
    this.playSources = const [],
  });

  final String id;
  final String name;
  final String typeId;
  final String typeName;
  final String pic;
  final String remarks;
  final String time;
  final String playFrom;
  final String vodEn;
  final String blurb;
  final String content;
  final String year;
  final String area;
  final String lang;
  final String actor;
  final String director;
  final List<PlaySource> playSources;

  bool get hasAnyPlayableSource =>
      playSources.any((line) => line.hasPlayableEpisodes);
}

/// 分页结果模型。
class VodPageResult {
  const VodPageResult({
    required this.page,
    required this.pageCount,
    required this.limit,
    required this.total,
    required this.categories,
    required this.items,
    this.detailsById = const {},
  });

  final int page;
  final int pageCount;
  final int limit;
  final int total;
  final List<VodCategory> categories;
  final List<VodSummary> items;
  final Map<String, VodDetail> detailsById;
}
