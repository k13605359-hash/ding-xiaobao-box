import '../models/vod_models.dart';

/// 顶层影视浏览频道（按中国人高频观影习惯排序：首页 / 剧集 / 电影 / 动漫 / 综艺）。
enum BrowseChannel {
  home,
  series,
  movies,
  anime,
  variety,
}

extension BrowseChannelMeta on BrowseChannel {
  String get label => switch (this) {
        BrowseChannel.home => '首页',
        BrowseChannel.series => '剧集',
        BrowseChannel.movies => '电影',
        BrowseChannel.anime => '动漫',
        BrowseChannel.variety => '综艺',
      };

  String get shelfTitle => switch (this) {
        BrowseChannel.home => '最新更新',
        BrowseChannel.series => '热播剧集',
        BrowseChannel.movies => '电影精选',
        BrowseChannel.anime => '精选动漫',
        BrowseChannel.variety => '热门综艺',
      };

  String get allChipLabel => switch (this) {
        BrowseChannel.home => '全部',
        BrowseChannel.series => '全部剧集',
        BrowseChannel.movies => '全部电影',
        BrowseChannel.anime => '全部动漫',
        BrowseChannel.variety => '全部综艺',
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

  /// 已过滤空父节点与成人杂类、且按华语优先权重排好序的真实可查询二级分类。
  final List<VodCategory> subCategories;

  bool get isEmpty => subCategories.isEmpty;

  /// 用于「全部<频道>」聚合拉取与首页货架的代表子分类（自动取华语/热门前 [limit] 个，温和控频不猛刷接口）。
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
          BrowseChannel.series,
          BrowseChannel.movies,
          BrowseChannel.anime,
          BrowseChannel.variety,
        ])
          if (groups[ch] != null && !groups[ch]!.isEmpty) groups[ch]!,
      ];

  bool get hasStructuredChannels => availableShelves.isNotEmpty;
}

/// 将任意标准 MacCMS v10 源返回的扁平或父子层级 `class` 分类列表，
/// 智能归组为「剧集 / 电影 / 动漫 / 综艺」四大频道及按华语优先排序的二级子分类：
/// - 完整保留欧美/海外全部内容，仅调整展示与拉取优先级；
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

  /// 华语优先二级分类权重表（越靠前权重越高；未命中保持原顺序排在后面）。
  static const List<List<String>> _seriesPriorityGroups = [
    ['国产剧', '大陆剧', '内地剧'],
    ['短剧'],
    ['香港剧', '港剧', '台湾剧', '台剧', '港台剧'],
    ['韩国剧', '韩剧'],
    ['日本剧', '日剧'],
    ['泰国剧', '泰剧'],
    ['欧美剧', '美剧'],
    ['海外剧'],
  ];

  static const List<List<String>> _animePriorityGroups = [
    ['国产动漫', '国漫', '大陆动漫'],
    ['日韩动漫', '日本动漫', '番剧', '日漫'],
    ['港台动漫'],
    ['欧美动漫', '美漫'],
    ['海外动漫'],
  ];

  static const List<List<String>> _varietyPriorityGroups = [
    ['大陆综艺', '国产综艺', '内地综艺'],
    ['港台综艺'],
    ['日韩综艺'],
    ['欧美综艺'],
  ];

  static const List<List<String>> _moviePriorityGroups = [
    ['喜剧片'],
    ['动作片'],
    ['爱情片'],
    ['剧情片'],
    ['科幻片'],
    ['悬疑片'],
    ['犯罪片'],
    ['战争片'],
    ['纪录片', '记录片'],
    ['动画电影', '动漫电影'],
    ['古装片'],
    ['惊悚片'],
    ['恐怖片'],
  ];

  static const List<String> _chinesePreferredTypeKeywords = [
    '国产剧',
    '大陆剧',
    '内地剧',
    '短剧',
    '香港剧',
    '港剧',
    '台湾剧',
    '台剧',
    '港台剧',
    '国产动漫',
    '国漫',
    '大陆动漫',
    '大陆综艺',
    '国产综艺',
    '内地综艺',
    '港台综艺',
    '华语',
  ];

  static const List<String> _chinesePreferredAreaKeywords = [
    '中国',
    '大陆',
    '内地',
    '香港',
    '台湾',
    '华语',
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

  /// 判断影片是否属于华语优先内容（国产剧/大陆综艺/国产动漫，或地区含中国/大陆/香港/台湾）。
  static bool isChinesePreferredItem(VodSummary item) {
    final typeName = item.typeName.trim();
    for (final kw in _chinesePreferredTypeKeywords) {
      if (typeName.contains(kw)) return true;
    }
    final area = item.vodArea.trim();
    if (area.isNotEmpty) {
      for (final kw in _chinesePreferredAreaKeywords) {
        if (area.contains(kw)) return true;
      }
    }
    return false;
  }

  /// 在不丢失任何影片的前提下，对同批次首页轮播/最新更新给予柔和华语前置加权。
  static List<VodSummary> sortWithChinesePreference(List<VodSummary> items) {
    if (items.length <= 1) return items;
    final preferred = <VodSummary>[];
    final others = <VodSummary>[];
    for (final item in items) {
      if (isChinesePreferredItem(item)) {
        preferred.add(item);
      } else {
        others.add(item);
      }
    }
    if (preferred.isEmpty || others.isEmpty) {
      return List<VodSummary>.of(items);
    }
    return <VodSummary>[...preferred, ...others];
  }

  static int _subCategoryPriority(BrowseChannel channel, String name) {
    final trimmed = name.trim();
    final groups = switch (channel) {
      BrowseChannel.series => _seriesPriorityGroups,
      BrowseChannel.anime => _animePriorityGroups,
      BrowseChannel.variety => _varietyPriorityGroups,
      BrowseChannel.movies => _moviePriorityGroups,
      BrowseChannel.home => const <List<String>>[],
    };
    for (var i = 0; i < groups.length; i++) {
      for (final kw in groups[i]) {
        if (trimmed.contains(kw)) return i;
      }
    }
    return groups.length + 100;
  }

  static List<VodCategory> _sortSubCategories(
    BrowseChannel channel,
    List<VodCategory> subs,
  ) {
    if (subs.length <= 1) return List<VodCategory>.unmodifiable(subs);
    final indexed = <({int index, int priority, VodCategory category})>[
      for (var i = 0; i < subs.length; i++)
        (
          index: i,
          priority: _subCategoryPriority(channel, subs[i].name),
          category: subs[i],
        ),
    ];
    indexed.sort((a, b) {
      final p = a.priority.compareTo(b.priority);
      if (p != 0) return p;
      return a.index.compareTo(b.index);
    });
    return List<VodCategory>.unmodifiable(
      indexed.map((e) => e.category),
    );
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
      BrowseChannel.series: <VodCategory>[],
      BrowseChannel.movies: <VodCategory>[],
      BrowseChannel.anime: <VodCategory>[],
      BrowseChannel.variety: <VodCategory>[],
    };
    final seenSubIds = <BrowseChannel, Set<String>>{
      BrowseChannel.series: <String>{},
      BrowseChannel.movies: <String>{},
      BrowseChannel.anime: <String>{},
      BrowseChannel.variety: <String>{},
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
      BrowseChannel.series,
      BrowseChannel.movies,
      BrowseChannel.anime,
      BrowseChannel.variety,
    ]) {
      final subs = subsByChannel[ch]!;
      final root = rootByChannel[ch];
      if (subs.isNotEmpty) {
        groups[ch] = CategoryChannelGroup(
          channel: ch,
          rootCategory: root,
          subCategories: _sortSubCategories(ch, subs),
        );
      }
    }

    return CategoryChannelDirectory(
      groups: Map<BrowseChannel, CategoryChannelGroup>.unmodifiable(groups),
      otherCategories: List<VodCategory>.unmodifiable(others),
    );
  }
}
