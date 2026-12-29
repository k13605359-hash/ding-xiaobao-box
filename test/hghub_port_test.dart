import 'dart:typed_data';

import 'package:ding_xiaobao_box/core/network/proxy_config.dart';
import 'package:ding_xiaobao_box/data/models/library_models.dart';
import 'package:ding_xiaobao_box/data/models/search_models.dart';
import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/models/vod_models.dart';
import 'package:ding_xiaobao_box/data/parsers/subtitle_parser.dart';
import 'package:ding_xiaobao_box/data/parsers/title_normalizer.dart';
import 'package:ding_xiaobao_box/data/repositories/association_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/library_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/search_history_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/source_repository.dart';
import 'package:ding_xiaobao_box/services/aggregate_search_service.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:ding_xiaobao_box/services/backup_service.dart';
import 'package:ding_xiaobao_box/services/follow_update_service.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/source_switch_service.dart';
import 'package:ding_xiaobao_box/services/vod_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NetworkProxyRuntime.apply(NetworkProxySettings.defaults);
  });

  group('聚合搜索 · 去重、失败隔离与排序', () {
    test('按规范化标题聚合去重，并标注来源与线路数', () {
      final sourceA = _source('a', '源A');
      final sourceB = _source('b', '源B');
      final hits = AggregateSearchService.aggregateHits(
        [
          SearchSourceHit(
            source: sourceA,
            summary: const VodSummary(
              id: '1',
              name: '星际穿越',
              typeId: '1',
              playFrom: '线路1\$\$\$线路2',
            ),
            lineCount: 2,
          ),
          SearchSourceHit(
            source: sourceB,
            summary: const VodSummary(
              id: '9',
              name: '星际穿越 ',
              typeId: '1',
              playFrom: '主线',
            ),
            lineCount: 1,
          ),
        ],
        keyword: '星际',
      );
      expect(hits, hasLength(1));
      expect(hits.single.sourceCount, 2);
      expect(hits.single.totalLineCount, 3);
      expect(hits.single.sourceLabel, contains('2 个来源'));
    });

    test('单源失败隔离：失败源记入 failures，成功源结果仍返回', () async {
      final vod = _SelectiveVodService();
      final service = AggregateSearchService(
        vodService: vod,
        concurrency: 2,
        perSourceTimeout: const Duration(seconds: 2),
      );
      final result = await service.search(
        sources: [_source('ok', '可用源'), _source('bad', '故障源')],
        keyword: '测试',
        allowLan: false,
      );
      expect(result.hits, isNotEmpty);
      expect(result.hits.single.displayName, '测试影片');
      expect(result.failures, hasLength(1));
      expect(result.failures.single.sourceName, '故障源');
    });

    test('支持按来源数与标题排序', () {
      final hits = [
        const AggregatedSearchHit(
          titleKey: 'b',
          displayName: 'B片',
          pic: '',
          remarks: '',
          typeName: '',
          hits: [],
          score: 80,
        ),
        AggregatedSearchHit(
          titleKey: 'a',
          displayName: 'A片',
          pic: '',
          remarks: '',
          typeName: '',
          hits: [
            SearchSourceHit(
              source: _source('a', 'A'),
              summary: const VodSummary(id: '1', name: 'A片', typeId: '1'),
              lineCount: 1,
            ),
            SearchSourceHit(
              source: _source('b', 'B'),
              summary: const VodSummary(id: '2', name: 'A片', typeId: '1'),
              lineCount: 1,
            ),
          ],
          score: 70,
        ),
      ];
      final byCount =
          AggregateSearchService.sortHits(hits, SearchSortKind.sourceCount);
      expect(byCount.first.displayName, 'A片');
      final byTitle =
          AggregateSearchService.sortHits(hits, SearchSortKind.title);
      expect(byTitle.first.displayName, 'A片');
    });
  });

  group('搜索历史 · 最多 20 条、单删与清空', () {
    test('去重置顶、截断到 20 条，支持单删与清空并持久化', () async {
      final repo = SearchHistoryRepository();
      await repo.load();
      for (var i = 0; i < 22; i++) {
        await repo.add('关键词$i');
      }
      expect(repo.items, hasLength(20));
      expect(repo.items.first, '关键词21');
      await repo.add('关键词10');
      expect(repo.items.first, '关键词10');
      await repo.remove('关键词10');
      expect(repo.items.contains('关键词10'), isFalse);
      final reloaded = SearchHistoryRepository();
      await reloaded.load();
      expect(reloaded.items, hasLength(19));
      await repo.clear();
      expect(repo.items, isEmpty);
    });
  });

  group('换源匹配与剧集对齐', () {
    test('标题匹配度对全等与包含给出高分', () {
      expect(TitleNormalizer.matchScore('星际穿越', '星际穿越'), 100);
      expect(TitleNormalizer.matchScore('星际穿越', '星际穿越 国语'), greaterThan(70));
      expect(TitleNormalizer.extractEpisodeNumber('第08集'), 8);
    });

    test('换源时候选按匹配度过滤，并按集数对齐当前剧集', () async {
      final vod = _SelectiveVodService();
      final switcher = SourceSwitchService(
        aggregateSearch: AggregateSearchService(vodService: vod),
      );
      final current = _source('ok', '当前源');
      final other = _source('ok2', '备用源');
      final candidates = await switcher.findCandidates(
        sources: [current, other],
        currentSource: current,
        title: '测试影片',
        allowLan: false,
      );
      expect(candidates, isNotEmpty);
      expect(candidates.first.source.id, 'ok2');
      expect(candidates.first.score, greaterThanOrEqualTo(70));

      const line = PlaySource(
        name: '主线',
        episodes: [
          PlayEpisode(
            title: '第01集',
            url: 'https://example.com/1.m3u8',
            isDirectStream: true,
          ),
          PlayEpisode(
            title: '第02集',
            url: 'https://example.com/2.m3u8',
            isDirectStream: true,
          ),
        ],
      );
      expect(
        SourceSwitchService.resolveAlignedEpisodeIndex(
          line: line,
          currentTitle: '第02集',
          currentIndex: 0,
        ),
        1,
      );
    });

    test('来源关联可持久化并按标题找回', () async {
      final repo = AssociationRepository();
      await repo.load();
      await repo.rememberPair(
        title: '测试影片',
        a: const SourceAssociationLink(
          sourceId: 's1',
          sourceName: '源1',
          vodId: '1',
          vodName: '测试影片',
        ),
        b: const SourceAssociationLink(
          sourceId: 's2',
          sourceName: '源2',
          vodId: '2',
          vodName: '测试影片',
        ),
      );
      final reloaded = AssociationRepository();
      await reloaded.load();
      expect(reloaded.findByTitle('测试影片')?.links, hasLength(2));
    });
  });

  group('追更更新检测', () {
    test('总集数或最新剧集标识变化时判定为有更新', () {
      final baseline = FollowEntry(
        sourceId: 's1',
        sourceName: '源',
        vodId: 'v1',
        vodName: '剧',
        knownEpisodeCount: 2,
        latestEpisodeTitle: '第02集',
        latestEpisodeId: 'ep2',
        addedAt: DateTime.utc(2026, 12, 1),
      );
      const updated = VodDetail(
        id: 'v1',
        name: '剧',
        typeId: '1',
        remarks: '更新至3集',
        playSources: [
          PlaySource(
            name: '主线',
            episodes: [
              PlayEpisode(
                title: '第01集',
                url: 'https://example.com/1.m3u8',
                isDirectStream: true,
                resumeId: 'ep1',
              ),
              PlayEpisode(
                title: '第02集',
                url: 'https://example.com/2.m3u8',
                isDirectStream: true,
                resumeId: 'ep2',
              ),
              PlayEpisode(
                title: '第03集',
                url: 'https://example.com/3.m3u8',
                isDirectStream: true,
                resumeId: 'ep3',
              ),
            ],
          ),
        ],
      );
      expect(FollowUpdateService.detectUpdate(baseline, updated), isTrue);
      expect(
        FollowUpdateService.inspectDetail(updated).episodeCount,
        3,
      );
    });
  });

  group('字幕解析与播放器切换', () {
    test('SRT 可转换为 WebVTT，已是 VTT 的文本保持可用', () {
      const srt = '''
1
00:00:01,000 --> 00:00:03,500
你好世界

2
00:00:04,000 --> 00:00:06,000
第二行
''';
      final vtt = SubtitleParser.toWebVtt(srt);
      expect(vtt.startsWith('WEBVTT'), isTrue);
      expect(vtt, contains('00:00:01.000 --> 00:00:03.500'));
      expect(vtt, contains('你好世界'));
      expect(
        SubtitleParser.toWebVtt('WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nHi\n'),
        contains('WEBVTT'),
      );
    });

    test('字幕字节可识别 UTF-16 BOM 与 GBK 中文', () {
      final utf16 = Uint8List.fromList([
        0xFF,
        0xFE,
        0x4B,
        0x6D,
        0xD5,
        0x8B,
      ]);
      expect(SubtitleParser.decodeBytes(utf16), '测试');
      final gbk = Uint8List.fromList([0xB2, 0xE2, 0xCA, 0xD4]);
      expect(SubtitleParser.decodeBytes(gbk), '测试');
    });

    test('测试模式下可加载外部字幕并开关字幕轨', () async {
      final player = AppPlayerController(enableNativePlayer: false);
      addTearDown(player.disposeOnce);
      await player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nHello\n',
        title: '测试字幕',
      );
      expect(player.subtitlesEnabled, isTrue);
      expect(player.externalSubtitleTitle, '测试字幕');
      await player.setSubtitlesEnabled(false);
      expect(player.subtitlesEnabled, isFalse);
    });
  });

  group('代理配置与源标签', () {
    test('代理模式可持久化，自定义主机端口会被规范化', () async {
      final settings = AppSettingsController();
      await settings.load();
      expect(settings.proxy.mode, NetworkProxyMode.system);
      await settings.setProxy(
        const NetworkProxySettings(
          mode: NetworkProxyMode.custom,
          host: 'https://127.0.0.1:7890/path',
          port: 7890,
        ),
      );
      expect(settings.proxy.host, '127.0.0.1');
      expect(settings.proxy.port, 7890);
      expect(NetworkProxyRuntime.findProxy(Uri.parse('https://example.com')),
          'PROXY 127.0.0.1:7890');
      await settings.setProxy(
        const NetworkProxySettings(mode: NetworkProxyMode.off),
      );
      expect(
        NetworkProxyRuntime.findProxy(Uri.parse('https://example.com')),
        'DIRECT',
      );
      final reloaded = AppSettingsController();
      await reloaded.load();
      expect(reloaded.proxy.mode, NetworkProxyMode.off);
    });

    test('关闭代理时 libmpv 通过 stream-lavf-o 强制直连，IPv6 主机加方括号', () {
      NetworkProxyRuntime.apply(
        const NetworkProxySettings(mode: NetworkProxyMode.off),
      );
      expect(NetworkProxyRuntime.mediaKitProxyUrl(), isEmpty);
      expect(
        NetworkProxyRuntime.mediaKitLavfOptions(),
        contains('http_proxy='),
      );
      expect(
        NetworkProxyRuntime.findProxy(Uri.parse('https://example.com')),
        'DIRECT',
      );

      expect(NetworkProxySettings.sanitizeHost('bad host!'), isEmpty);
      expect(NetworkProxySettings.sanitizeHost('evil.com;drop'), isEmpty);
      NetworkProxyRuntime.apply(
        const NetworkProxySettings(
          mode: NetworkProxyMode.custom,
          host: '2001:db8::1',
          port: 7890,
        ),
      );
      expect(
        NetworkProxyRuntime.mediaKitProxyUrl(),
        'http://[2001:db8::1]:7890',
      );
      expect(
        NetworkProxyRuntime.findProxy(Uri.parse('https://example.com')),
        'PROXY [2001:db8::1]:7890',
      );
    });

    test('视频源标签可规范化、筛选并随 JSON 持久化', () async {
      expect(
        VideoSource.normalizeTags([' 主力 ', '主力', '4K', '']),
        ['主力', '4K'],
      );
      final repo = SourceRepository();
      await repo.load();
      await repo.addSource(
        _source('s1', '源1').copyWith(tags: ['主力', '4K']),
      );
      await repo.addSource(_source('s2', '源2').copyWith(tags: ['动漫']));
      expect(repo.allTags, ['主力', '4K', '动漫']);
      expect(repo.sourcesWithTag('4k').single.id, 's1');
      await repo.setSourceTags('s2', ['动漫', '追番']);
      expect(repo.findById('s2')?.tags, ['动漫', '追番']);
      final reloaded = SourceRepository();
      await reloaded.load();
      expect(reloaded.findById('s1')?.tags, ['主力', '4K']);
    });
  });

  group('历史批量删除与备份兼容', () {
    test('观看历史支持按 key 批量删除', () async {
      final repo = WatchHistoryRepository();
      await repo.load();
      await repo.upsert(_history('v1'));
      await repo.upsert(_history('v2'));
      await repo.upsert(_history('v3'));
      final removed = await repo.removeMany(['s1|v1', 's1|v3']);
      expect(removed, 2);
      expect(repo.items.single.vodId, 'v2');
    });

    test('旧版 schemaVersion=1 备份仍可导入，新字段缺失不报错', () async {
      final src = SourceRepository();
      final fav = FavoritesRepository();
      final hist = WatchHistoryRepository();
      final follows = FollowRepository();
      final assoc = AssociationRepository();
      final search = SearchHistoryRepository();
      final settings = AppSettingsController();
      await Future.wait([
        src.load(),
        fav.load(),
        hist.load(),
        follows.load(),
        assoc.load(),
        search.load(),
        settings.load(),
      ]);
      final backup = BackupService(
        sourceRepository: src,
        favorites: fav,
        history: hist,
        settings: settings,
        follows: follows,
        associations: assoc,
        searchHistory: search,
      );
      const legacy = '''
{
  "format": "dingxiaobao-box-backup",
  "schemaVersion": 1,
  "appVersion": "1.1.0",
  "sources": [
    {
      "id": "src_legacy",
      "name": "旧备份源",
      "type": "standardJson",
      "url": "https://legacy.example.com/api.php/provide/vod",
      "createdAt": "2026-12-27T00:00:00.000Z"
    }
  ],
  "favorites": [],
  "history": [],
  "settings": {"themeMode": "dark"}
}
''';
      final report = await backup.importJson(legacy);
      expect(report.sourcesAdded, 1);
      expect(src.sources.single.tags, isEmpty);
      expect(follows.items, isEmpty);

      await follows.upsert(
        FollowEntry(
          sourceId: 'src_legacy',
          sourceName: '旧备份源',
          vodId: 'v1',
          vodName: '追更片',
          knownEpisodeCount: 2,
          addedAt: DateTime.utc(2026, 12, 28),
        ),
      );
      await search.add('星际');
      final exported = backup.exportJson();
      expect(exported, contains('"follows"'));
      expect(exported, contains('"searchHistory"'));
    });

    test('导入同 URL 既有源时合并备份标签且不覆盖源身份', () async {
      final src = SourceRepository();
      final fav = FavoritesRepository();
      final hist = WatchHistoryRepository();
      final settings = AppSettingsController();
      await Future.wait([src.load(), fav.load(), hist.load(), settings.load()]);
      await src.addSource(
        VideoSource(
          id: 'local_src',
          name: '本地源',
          url: 'https://same.example.com/api.php/provide/vod',
          createdAt: DateTime.utc(2026, 12, 27),
          tags: const ['主力'],
        ),
      );
      final backup = BackupService(
        sourceRepository: src,
        favorites: fav,
        history: hist,
        settings: settings,
      );
      const incoming = '''
{
  "format": "dingxiaobao-box-backup",
  "schemaVersion": 1,
  "sources": [
    {
      "id": "remote_src",
      "name": "备份源",
      "type": "standardJson",
      "url": "https://same.example.com/api.php/provide/vod",
      "createdAt": "2026-12-27T00:00:00.000Z",
      "tags": ["4K", "主力"]
    }
  ],
  "favorites": [],
  "history": []
}
''';
      await backup.importJson(incoming);
      expect(src.sources, hasLength(1));
      expect(src.sources.single.id, 'local_src');
      expect(src.sources.single.tags, ['主力', '4K']);
    });
  });

  group('追更取消竞态', () {
    test('检查过程中取消追更后不会把条目写回列表', () async {
      final sources = SourceRepository();
      final follows = FollowRepository();
      await Future.wait([sources.load(), follows.load()]);
      await sources.addSource(_source('s1', '源1'));
      final entry = FollowEntry(
        sourceId: 's1',
        sourceName: '源1',
        vodId: 'v1',
        vodName: '测试影片',
        knownEpisodeCount: 2,
        addedAt: DateTime.utc(2026, 12, 27),
      );
      await follows.upsert(entry);

      final vod = _CancelDuringCheckVodService(follows);
      final service = FollowUpdateService(
        vodService: vod,
        follows: follows,
        sources: sources,
      );
      await service.checkAll(allowLan: false);
      expect(follows.items, isEmpty);
    });
  });
}

VideoSource _source(String id, String name) => VideoSource(
      id: id,
      name: name,
      url: 'https://$id.example.com/api.php/provide/vod',
      createdAt: DateTime.utc(2026, 12, 27),
    );

WatchHistoryEntry _history(String vodId) => WatchHistoryEntry(
      sourceId: 's1',
      sourceName: '源',
      vodId: vodId,
      vodName: vodId,
      lineIndex: 0,
      episodeIndex: 0,
      updatedAt: DateTime.utc(2026, 12, 27),
    );

class _CancelDuringCheckVodService extends VodService {
  _CancelDuringCheckVodService(this.follows);
  final FollowRepository follows;

  @override
  Future<VodDetail> fetchDetail(
    VideoSource source,
    VodSummary summary, {
    required bool allowLan,
  }) async {
    await follows.remove(LibraryKeys.of(source.id, summary.id));
    return const VodDetail(
      id: 'v1',
      name: '测试影片',
      typeId: '1',
      remarks: '更新至3集',
      playSources: [
        PlaySource(
          name: '主线',
          episodes: [
            PlayEpisode(
              title: '第01集',
              url: 'https://example.com/1.m3u8',
              isDirectStream: true,
            ),
          ],
        ),
      ],
    );
  }
}

class _SelectiveVodService extends VodService {
  @override
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
  }) async {
    if (source.id == 'bad') {
      throw Exception('源站暂时不可用');
    }
    return VodPageResult(
      page: 1,
      pageCount: 1,
      limit: 20,
      total: 1,
      categories: const [],
      items: [
        VodSummary(
          id: source.id == 'ok2' ? '22' : '11',
          name: '测试影片',
          typeId: '1',
          playFrom: '主线\$\$\$备用',
          remarks: '更新至2集',
        ),
      ],
    );
  }
}
