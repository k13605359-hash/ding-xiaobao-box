import '../models/vod_models.dart';

/// 顶层影视浏览频道（对应左侧常驻导航栏与首页分频道货架）。
enum BrowseChannel {
  home,
  movies,
  series,
  variety,
  anime,
}

extension BrowseChannelMeta on BrowseChannel {
  String get label => switch (this) {
        BrowseChannel.home => '首页',
        BrowseChannel.movies => '电影',
        BrowseChannel.series => '剧集',
        BrowseChannel.variety => '综艺',
        BrowseChannel.anime => '动漫',
      };

  String get shelfTitle => switch (this) {
        BrowseChannel.home => '最新更新',
        BrowseChannel.movies => '电影精选',
        BrowseChannel.series => '热播剧集',
        BrowseChannel.variety => '热门综艺',
        BrowseChannel.anime => '精选动漫',
      };

  String get allChipLabel => switch (this) {
        BrowseChannel.home => '全部',
        BrowseChannel.movies => '全部电影',
        BrowseChannel.series => '全部剧集',
        BrowseChannel.variety => '全部综艺',
        BrowseChannel.anime => '全部动漫',
      };
}

/// 单个一级频道及其归类后的二级子分类列表。
class CategoryChannelGroup {
  const CategoryChannelGroup({
    required this.channel,
    required this.subCategories,
    this.rootCategory,
  });

  final BrowseChannel channel;
  final VodCategory? rootCategory;

  /// 已过滤空父节点与成人杂类的真实可查询二级分类。
  final List<VodCategory> subCategories;

  bool get isEmpty => subCategories.isEmpty;

  /// 用于「全部<频道>」聚合拉取与首页货架的代表子分类（最多取前 [limit] 个，温和控频不猛刷接口）。
  List<VodCategory> representativeCategories({int limit = 3}) {
    if (subCategories.length <= limit) return subCategories;
    return subCategories.sublist(0, limit);
  }
}

/// 智能一级/二级分类归组结果。
class CategoryChannelDirectory {
  const CategoryChannelDirectory({
    required this.groups,
    required this.otherCategories,
  });

  static const CategoryChannelDirectory empty = CategoryChannelDirectory(
    groups: {},
    otherCategories: [],
  );

  final Map<BrowseChannel, CategoryChannelGroup> groups;

  /// 未归入四大主频道但仍合法的其它一般分类（如体育、纪录、短剧单独大类等）。
  final List<VodCategory> otherCategories;

  CategoryChannelGroup? groupFor(BrowseChannel channel) => groups[channel];

  List<CategoryChannelGroup> get availableShelves => [
        for (final ch in const [
          BrowseChannel.movies,
          BrowseChannel.series,
          BrowseChannel.variety,
          BrowseChannel.anime,
        ])
          if (groups[ch] != null && !groups[ch]!.isEmpty) groups[ch]!,
      ];

  bool get hasStructuredChannels => availableShelves.isNotEmpty;
}

/// 将任意标准 MacCMS v10 源返回的扁平或父子层级 `class` 分类列表，
/// 智能归组为「电影 / 剧集 / 综艺 / 动漫」四大频道及各自清爽的二级子分类：
/// - 自动识别并跳过仅作容器的空父分类（如非凡资源 `type_id=1 电影片` 查询恒为空）；
/// - 自动过滤成人/伦理/福利等杂类进入公开主频道与首页货架；
/// - 同时兼容带 `type_pid` 父子关系的源和全扁平 `type_pid=0` 的源。
abstract final class CategoryChannelGrouper {
  static const List<String> _excludedKeywords = [
    '伦理',
    '福利',
    '写真',
    '情色',
    '三级',
    '成人',
    '午夜',
    '里番',
    '美女',
    '色情',
    '理论片',
    'vip福利',
  ];

  static const List<String> _movieKeywords = [
    '电影',
    '动作片',
    '喜剧片',
    '爱情片',
    '科幻片',
    '恐怖片',
    '剧情片',
    '战争片',
    '纪录片',
    '记录片',
    '惊悚片',
    '悬疑片',
    '犯罪片',
    '奇幻片',
    '冒险片',
    '动画片',
    '动画电影',
    '动漫电影',
    '古装片',
    '历史片',
    '灾难片',
    '家庭片',
    '武侠片',
    '枪战片',
    '影院',
  ];

  static const List<String> _seriesKeywords = [
    '连续剧',
    '电视剧',
    '剧集',
    '国产剧',
    '大陆剧',
    '内地剧',
    '香港剧',
    '港剧',
    '台湾剧',
    '台剧',
    '韩国剧',
    '韩剧',
    '欧美剧',
    '美剧',
    '日本剧',
    '日剧',
    '泰国剧',
    '泰剧',
    '海外剧',
    '短剧',
    '网剧',
    '港台剧',
    '日韩剧',
  ];

  static const List<String> _varietyKeywords = [
    '综艺',
    '真人秀',
    '脱口秀',
    '晚会',
    '演唱会',
  ];

  static const List<String> _animeKeywords = [
    '动漫',
    '番剧',
    '动画',
    '漫剧',
    '国漫',
    '日漫',
    '美漫',
  ];

  static bool isExcludedCategoryName(String name) {
    final lower = name.trim().toLowerCase();
    if (lower.isEmpty) return true;
    for (final kw in _excludedKeywords) {
      if (lower.contains(kw)) return true;
    }
    return false;
  }

  static BrowseChannel? inferChannel(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || isExcludedCategoryName(trimmed)) return null;

    // 动漫电影 / 动画电影 归入电影而非动漫（优先级高于「动漫」关键词）。
    if (trimmed.contains('电影')) {
      return BrowseChannel.movies;
    }
    for (final kw in _varietyKeywords) {
      if (trimmed.contains(kw)) return BrowseChannel.variety;
    }
    for (final kw in _animeKeywords) {
      if (trimmed.contains(kw)) return BrowseChannel.anime;
    }
    for (final kw in _seriesKeywords) {
      if (trimmed.contains(kw)) return BrowseChannel.series;
    }
    for (final kw in _movieKeywords) {
      if (trimmed.contains(kw)) return BrowseChannel.movies;
    }
    if (trimmed.endsWith('片')) {
      return BrowseChannel.movies;
    }
    if (trimmed.endsWith('剧')) {
      return BrowseChannel.series;
    }
    return null;
  }

  static CategoryChannelDirectory group(List<VodCategory> rawCategories) {
    if (rawCategories.isEmpty) {
      return CategoryChannelDirectory.empty;
    }

    final byId = <String, VodCategory>{};
    final childrenByParent = <String, List<VodCategory>>{};
    for (final cat in rawCategories) {
      byId[cat.id] = cat;
      final pid = cat.parentId.trim();
      if (pid.isNotEmpty && pid != '0') {
        childrenByParent.putIfAbsent(pid, () => <VodCategory>[]).add(cat);
      }
    }

    // 记录哪些分类作为容器父节点（下面挂着至少一个子分类），避免将其当作真实可播子类查询导致空列表。
    final containerParentIds = childrenByParent.keys.toSet();

    final rootByChannel = <BrowseChannel, VodCategory>{};
    final subsByChannel = <BrowseChannel, List<VodCategory>>{
      BrowseChannel.movies: <VodCategory>[],
      BrowseChannel.series: <VodCategory>[],
      BrowseChannel.variety: <VodCategory>[],
      BrowseChannel.anime: <VodCategory>[],
    };
    final seenSubIds = <BrowseChannel, Set<String>>{
      BrowseChannel.movies: <String>{},
      BrowseChannel.series: <String>{},
      BrowseChannel.variety: <String>{},
      BrowseChannel.anime: <String>{},
    };
    final others = <VodCategory>[];

    for (final cat in rawCategories) {
      if (isExcludedCategoryName(cat.name)) {
        continue;
      }

      if (containerParentIds.contains(cat.id)) {
        final inferredRoot = inferChannel(cat.name);
        if (inferredRoot != null && !rootByChannel.containsKey(inferredRoot)) {
          rootByChannel[inferredRoot] = cat;
        }
        continue;
      }

      BrowseChannel? channel = inferChannel(cat.name);
      if (channel == null) {
        final pid = cat.parentId.trim();
        final parent = byId[pid];
        if (parent != null) {
          channel = inferChannel(parent.name);
        }
      }

      if (channel != null && channel != BrowseChannel.home) {
        if (seenSubIds[channel]!.add(cat.id)) {
          subsByChannel[channel]!.add(cat);
        }
      } else {
        others.add(cat);
      }
    }

    final groups = <BrowseChannel, CategoryChannelGroup>{};
    for (final ch in const [
      BrowseChannel.movies,
      BrowseChannel.series,
      BrowseChannel.variety,
      BrowseChannel.anime,
    ]) {
      final subs = subsByChannel[ch]!;
      final root = rootByChannel[ch];
      if (subs.isNotEmpty) {
        groups[ch] = CategoryChannelGroup(
          channel: ch,
          rootCategory: root,
          subCategories: List<VodCategory>.unmodifiable(subs),
        );
      }
    }

    return CategoryChannelDirectory(
      groups: Map<BrowseChannel, CategoryChannelGroup>.unmodifiable(groups),
      otherCategories: List<VodCategory>.unmodifiable(others),
    );
  }
}
