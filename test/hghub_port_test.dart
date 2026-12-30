import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ding_xiaobao_box/core/network/proxy_config.dart';
import 'package:media_kit/media_kit.dart' show SubtitleTrack;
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

  group('PR1-FIX 回归 · 代理规则、动态白名单与局域网实时撤销', () {
    test('FIX-02: :80 保留端口、NO_PROXY 直连、协议区分、拒绝 socks5 与逗号注入', () {
      NetworkProxyRuntime.apply(
        const NetworkProxySettings(mode: NetworkProxyMode.system),
      );

      final envPort80 = {'http_proxy': 'http://proxy.local:80'};
      expect(
        NetworkProxyRuntime.mediaKitProxyUrlFor(
          Uri.parse('http://video.example.com/a.m3u8'),
          environment: envPort80,
        ),
        'http://proxy.local:80',
      );

      final envNoProxy = {
        'https_proxy': 'http://127.0.0.1:7890',
        'NO_PROXY': '.example.com,localhost',
      };
      expect(
        NetworkProxyRuntime.mediaKitProxyUrlFor(
          Uri.parse('https://cdn.example.com/a.m3u8'),
          environment: envNoProxy,
        ),
        isEmpty,
      );
      expect(
        NetworkProxyRuntime.mediaKitLavfOptionsFor(
          Uri.parse('https://cdn.example.com/a.m3u8'),
          environment: envNoProxy,
        ),
        contains('http_proxy=none'),
      );
      expect(
        NetworkProxyRuntime.mediaKitDemuxerLavfOptionsFor(
          Uri.parse('https://cdn.example.com/a.m3u8'),
          environment: envNoProxy,
        ),
        contains('protocol_whitelist=[tcp,tls,http,https,crypto]'),
      );

      final envSplit = {
        'http_proxy': 'http://10.0.0.1:8081',
        'https_proxy': 'http://10.0.0.2:8443',
      };
      expect(
        NetworkProxyRuntime.mediaKitProxyUrlFor(
          Uri.parse('http://a.example.org/v.mp4'),
          environment: envSplit,
        ),
        'http://10.0.0.1:8081',
      );
      expect(
        NetworkProxyRuntime.mediaKitProxyUrlFor(
          Uri.parse('https://a.example.org/v.m3u8'),
          environment: envSplit,
        ),
        'http://10.0.0.2:8443',
      );
      expect(
        NetworkProxyRuntime.mediaKitDemuxerLavfOptionsFor(
          Uri.parse('https://a.example.org/v.m3u8'),
          environment: envSplit,
        ),
        contains('protocol_whitelist=[tcp,tls,http,https,crypto,httpproxy]'),
      );

      final envSocks = {'https_proxy': 'socks5://127.0.0.1:1080'};
      expect(
        NetworkProxyRuntime.mediaKitProxyUrlFor(
          Uri.parse('https://a.example.org/v.m3u8'),
          environment: envSocks,
        ),
        isEmpty,
      );

      final envInject = {'https_proxy': 'http://evil.com,foo:7890'};
      expect(
        NetworkProxyRuntime.mediaKitProxyUrlFor(
          Uri.parse('https://a.example.org/v.m3u8'),
          environment: envInject,
        ),
        isEmpty,
      );
    });

    test('FIX-04: 并发队列执行中途撤销局域网权限，后续排队内网源立即收到 allowLan=false', () async {
      var allowLan = true;
      final recorded = <String, bool>{};
      final vod = _AllowLanSpyVodService((source, flag) {
        recorded[source.id] = flag;
        if (source.id == 's1') {
          allowLan = false;
        }
      });
      final agg = AggregateSearchService(vodService: vod, concurrency: 1);
      await agg.search(
        sources: [
          _source('s1', '源1'),
          VideoSource(
            id: 'lan2',
            name: '内网源2',
            url: 'http://192.168.1.50/api.php/provide/vod',
            createdAt: DateTime.utc(2026, 12, 29),
          ),
        ],
        keyword: '测试',
        allowLan: true,
        allowLanProvider: () => allowLan,
      );
      expect(recorded['s1'], isTrue);
      expect(recorded['lan2'], isFalse);
    });
  });

  group('PR1-FIX 回归 · 字幕解析边界、开关状态与备份', () {
    test('FIX-10: GBK 0x81 0xFF 拒绝、空格空行 SRT 分段、非法分钟拒绝、空 VTT 拒绝、剥离 STYLE 块', () {
      expect(
        SubtitleParser.decodeGbk(Uint8List.fromList([0x81, 0xFF])),
        isNull,
      );

      const spacedSrt =
          '1\n00:00:01,000 --> 00:00:02,000\n第一句\n   \n2\n00:00:03,000 --> 00:00:04,000\n第二句\n';
      final converted = SubtitleParser.toWebVtt(spacedSrt);
      expect(converted, contains('第一句'));
      expect(converted, contains('第二句'));
      expect(RegExp(r'-->').allMatches(converted).length, 2);

      const badMinuteSrt = '1\n00:99:00,000 --> 00:99:05,000\n无效\n';
      expect(() => SubtitleParser.toWebVtt(badMinuteSrt), throwsFormatException);

      expect(
        () => SubtitleParser.toWebVtt('WEBVTT\n\n'),
        throwsFormatException,
      );

      const vttWithStyle =
          'WEBVTT\n\nSTYLE\n::cue { color: yellow; }\n\nNOTE 注释块\n\n00:00:01.000 --> 00:00:03.000\n第一行\n第二行\n';
      final normalizedVtt = SubtitleParser.toWebVtt(vttWithStyle);
      expect(normalizedVtt, isNot(contains('STYLE')));
      expect(normalizedVtt, isNot(contains('::cue')));
      expect(normalizedVtt, isNot(contains('NOTE 注释块')));
      expect(normalizedVtt, contains('第一行\n第二行'));
    });

    test('FIX-06 & FIX-08: 字幕开关关再开保留原外挂字幕，切新集清残留，stop 清 hasActiveMedia', () async {
      final player = AppPlayerController(enableNativePlayer: false);
      addTearDown(player.disposeOnce);

      await player.openRemoteStream(
        'https://example.com/ep1.m3u8',
        title: '第1集',
        allowLan: false,
      );
      expect(player.hasActiveMedia, isTrue);

      final loaded = await player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:00.000 --> 00:00:02.000\n你好\n',
        title: '外挂中文',
      );
      expect(loaded, isTrue);
      final extId = player.selectedSubtitle.id;

      await player.setSubtitlesEnabled(false);
      expect(player.subtitlesEnabled, isFalse);
      expect(player.selectedSubtitle.id, 'no');

      await player.setSubtitlesEnabled(true);
      expect(player.subtitlesEnabled, isTrue);
      expect(player.selectedSubtitle.id, extId);

      await player.openRemoteStream(
        'https://example.com/ep2.m3u8',
        title: '第2集',
        allowLan: false,
      );
      expect(player.externalSubtitleTitle, isEmpty);
      expect(player.subtitleTracks, isEmpty);

      await player.stop();
      expect(player.hasActiveMedia, isFalse);
    });

    test('FIX-12: 备份导出与导入保留 subtitleFontSize', () async {
      final settings = AppSettingsController();
      await settings.load();
      await settings.setSubtitleFontSize(28.0);
      final exported = settings.toBackupJson();
      expect(exported['subtitleFontSize'], 28.0);

      final restored = AppSettingsController();
      await restored.load();
      await restored.applyBackupJson(exported);
      expect(restored.subtitleFontSize, 28.0);
    });
  });

  group('PR1-FIX 回归 · 聚合计数、换源对齐、追更闭环与搜索历史性能', () {
    test('FIX-17: 同源两条同名片 sourceCount 记为 1；单源超时不抹掉总页数且跳过已耗尽源', () async {
      final srcA = _source('a', '源A');
      final hits = AggregateSearchService.aggregateHits(
        [
          SearchSourceHit(
            source: srcA,
            summary: const VodSummary(id: '1', name: '三体', typeId: '1'),
            lineCount: 1,
          ),
          SearchSourceHit(
            source: srcA,
            summary: const VodSummary(id: '2', name: '三体', typeId: '1'),
            lineCount: 1,
          ),
        ],
        keyword: '三体',
      );
      expect(hits.single.sourceCount, 1);
      expect(hits.single.sourceLabel, contains('2 条匹配'));

      final srcB = _source('b', '源B');
      final calledPages = <String>[];
      final pagedVod = _PagedTimeoutVodService(calledPages);
      final agg = AggregateSearchService(vodService: pagedVod);

      final p1 = await agg.search(
        sources: [srcA, srcB],
        keyword: '三体',
        allowLan: false,
        page: 1,
      );
      expect(p1.pageCount, 3);
      expect(p1.sourcePageCounts['a'], 3);
      expect(p1.sourcePageCounts['b'], 1);

      calledPages.clear();
      final p2 = await agg.search(
        sources: [srcA, srcB],
        keyword: '三体',
        allowLan: false,
        page: 2,
        knownSourcePageCounts: p1.sourcePageCounts,
      );
      expect(calledPages, ['a:2']);
      expect(p2.pageCount, 3);
      expect(p2.failures.length, 1);
    });

    test('FIX-20 & FIX-21: 跨线路对齐与带括号后缀规范化', () {
      expect(TitleNormalizer.normalize('三体（高清）'), TitleNormalizer.normalize('三体'));
      expect(TitleNormalizer.normalize('三体 [国语中字]'), TitleNormalizer.normalize('三体'));

      const detail = VodDetail(
        id: 'v2',
        name: '三体',
        typeId: '1',
        playSources: [
          PlaySource(
            name: '线路1',
            episodes: [
              PlayEpisode(title: '第01集', url: 'https://b.com/1.m3u8', isDirectStream: true),
              PlayEpisode(title: '第02集', url: 'https://b.com/2.m3u8', isDirectStream: true),
            ],
          ),
          PlaySource(
            name: '线路2',
            episodes: [
              PlayEpisode(title: '第08集', url: 'https://b.com/8.m3u8', isDirectStream: true),
            ],
          ),
        ],
      );
      final hitLine2 = SourceSwitchService.resolveAlignedTarget(
        detail,
        currentTitle: '第08集',
        currentIndex: 7,
      );
      expect(hitLine2.exactMatched, isTrue);
      expect(hitLine2.lineIndex, 1);
      expect(hitLine2.episodeIndex, 0);

      final miss = SourceSwitchService.resolveAlignedTarget(
        detail,
        currentTitle: '第99集',
        currentIndex: 98,
      );
      expect(miss.exactMatched, isFalse);
      expect(miss.lineIndex, 0);
      expect(miss.episodeIndex, 0);
    });

    test('FIX-22 & FIX-23: 0→1 报更新、3→2 不误报、已读闭环不复发且冷却生效', () async {
      VodDetail makeDetail(int count) => VodDetail(
            id: 'v1',
            name: '剧集',
            typeId: '1',
            remarks: count == 0 ? '预告' : '更新至$count集',
            playSources: [
              PlaySource(
                name: '主线',
                episodes: [
                  for (var i = 1; i <= count; i++)
                    PlayEpisode(
                      title: '第${i.toString().padLeft(2, '0')}集',
                      url: 'https://example.com/$i.m3u8',
                      isDirectStream: true,
                    ),
                ],
              ),
            ],
          );

      final base0 = FollowEntry(
        sourceId: 's1',
        sourceName: '源1',
        vodId: 'v1',
        vodName: '剧集',
        knownEpisodeCount: 0,
        addedAt: DateTime.utc(2026, 12, 29),
      );
      expect(FollowUpdateService.detectUpdate(base0, makeDetail(1)), isTrue);

      final base3 = FollowUpdateService.snapshotFromDetail(
        sourceId: 's1',
        sourceName: '源1',
        detail: makeDetail(3),
      );
      expect(FollowUpdateService.detectUpdate(base3, makeDetail(2)), isFalse);

      final base2 = FollowUpdateService.snapshotFromDetail(
        sourceId: 's1',
        sourceName: '源1',
        detail: makeDetail(2),
      );
      expect(FollowUpdateService.detectUpdate(base2, makeDetail(3)), isTrue);

      final follows = FollowRepository();
      final sources = SourceRepository();
      await follows.load();
      await sources.load();
      await sources.addSource(_source('s1', '源1'));
      await follows.upsert(base2);

      final service = FollowUpdateService(
        vodService: _FixedDetailVodService(makeDetail(3)),
        follows: follows,
        sources: sources,
      );
      expect(service.shouldAutoCheck(), isTrue);
      service.markAutoChecked();
      expect(service.shouldAutoCheck(), isFalse);

      final r1 = await service.checkAll(allowLan: false);
      expect(r1.updated, 1);
      expect(follows.items.single.hasUpdate, isTrue);

      await follows.syncSeenSnapshot(
        FollowUpdateService.snapshotFromDetail(
          sourceId: 's1',
          sourceName: '源1',
          detail: makeDetail(3),
        ),
      );
      expect(follows.items.single.hasUpdate, isFalse);
      expect(follows.items.single.knownEpisodeCount, 3);

      final r2 = await service.checkAll(allowLan: false);
      expect(r2.updated, 0);
      expect(follows.items.single.hasUpdate, isFalse);
    });

    test('FIX-24: 搜索历史保序/上限返回/10,000条性能，以及同批重复 URL 合并标签', () async {
      final repo = SearchHistoryRepository();
      await repo.load();
      final added = await repo.mergeImported(const ['乙', '甲']);
      expect(added, 2);
      expect(repo.items, ['乙', '甲']);

      final repoFull = SearchHistoryRepository();
      await repoFull.load();
      await repoFull.clear();
      for (var i = 1; i <= 19; i++) {
        await repoFull.add('旧词$i');
      }
      final addedCap = await repoFull.mergeImported(const ['新词1', '新词2']);
      expect(addedCap, 1);
      expect(repoFull.items.length, 20);
      expect(repoFull.items.contains('新词1'), isTrue);
      expect(repoFull.items.contains('新词2'), isFalse);

      final repoPerf = SearchHistoryRepository();
      await repoPerf.load();
      await repoPerf.clear();
      final bigList = List<String>.generate(10000, (i) => '关键词_$i');
      final sw = Stopwatch()..start();
      final perfAdded = await repoPerf.mergeImported(bigList);
      sw.stop();
      expect(perfAdded, SearchHistoryRepository.maxEntries);
      expect(sw.elapsedMilliseconds, lessThan(500));

      final sources = SourceRepository();
      final favorites = FavoritesRepository();
      final history = WatchHistoryRepository();
      final settings = AppSettingsController();
      await Future.wait([
        sources.load(),
        favorites.load(),
        history.load(),
        settings.load(),
      ]);
      final backup = BackupService(
        sourceRepository: sources,
        favorites: favorites,
        history: history,
        settings: settings,
      );
      final payload = jsonEncode({
        'format': BackupService.formatId,
        'schemaVersion': BackupService.schemaVersion,
        'sources': [
          {
            'id': 'dup1',
            'name': '同源A',
            'url': 'https://dup.example.com/api.php/provide/vod',
            'tags': ['国漫'],
          },
          {
            'id': 'dup2',
            'name': '同源B',
            'url': 'https://dup.example.com/api.php/provide/vod/',
            'tags': ['高清'],
          },
        ],
      });
      final report = await backup.importJson(payload);
      expect(report.sourcesAdded, 1);
      expect(sources.sources.single.tags, containsAll(['国漫', '高清']));
    });
  });

  group('二审 P0/P1/P2 终极回归测试', () {
    test('P0-A: socks5/NO_PROXY/缺省端口下 isProxied、findProxy、mediaKit 三者 100% 一致', () {
      NetworkProxyRuntime.apply(
        const NetworkProxySettings(mode: NetworkProxyMode.system),
      );
      final targetHttps = Uri.parse('https://video.example.com/a.m3u8');
      final targetHttp = Uri.parse('http://video.example.com/a.m3u8');

      // 1) SOCKS5：三者均回退直连，绝不出现“跳过 DNS 预检但播放器直连”
      const socksEnv = {
        'http_proxy': 'socks5://127.0.0.1:7890',
        'https_proxy': 'socks5://127.0.0.1:7890',
      };
      expect(NetworkProxyRuntime.isProxied(targetHttps, environment: socksEnv), isFalse);
      expect(NetworkProxyRuntime.findProxy(targetHttps, environment: socksEnv), 'DIRECT');
      expect(NetworkProxyRuntime.mediaKitProxyUrlFor(targetHttps, environment: socksEnv), isEmpty);
      expect(
        NetworkProxyRuntime.mediaKitDemuxerLavfOptionsFor(targetHttps, environment: socksEnv),
        allOf(
          contains('protocol_whitelist=[tcp,tls,http,https,crypto]'),
          isNot(contains('httpproxy')),
          contains('http_proxy=none'),
        ),
      );

      // 2) NO_PROXY=*：三者均回退直连
      const noProxyStar = {
        'https_proxy': 'http://127.0.0.1:7890',
        'NO_PROXY': '*',
      };
      expect(NetworkProxyRuntime.isProxied(targetHttps, environment: noProxyStar), isFalse);
      expect(NetworkProxyRuntime.findProxy(targetHttps, environment: noProxyStar), 'DIRECT');
      expect(NetworkProxyRuntime.mediaKitProxyUrlFor(targetHttps, environment: noProxyStar), isEmpty);

      // 3) 仅设 HTTP_PROXY 访问 HTTPS：三者一致走该代理
      const onlyHttpEnv = {'HTTP_PROXY': 'http://proxy.local:8080'};
      expect(NetworkProxyRuntime.isProxied(targetHttps, environment: onlyHttpEnv), isTrue);
      expect(NetworkProxyRuntime.findProxy(targetHttps, environment: onlyHttpEnv), 'PROXY proxy.local:8080');
      expect(NetworkProxyRuntime.mediaKitProxyUrlFor(targetHttps, environment: onlyHttpEnv), 'http://proxy.local:8080');

      // 4) 缺省端口：接口与播放器使用同一端口（80）
      const noPortEnv = {'http_proxy': 'http://proxy.local'};
      expect(NetworkProxyRuntime.findProxy(targetHttp, environment: noPortEnv), 'PROXY proxy.local:80');
      expect(NetworkProxyRuntime.mediaKitProxyUrlFor(targetHttp, environment: noPortEnv), 'http://proxy.local:80');
    });

    test('P1-A: 原生代理与协议白名单回读校验（Fail-Closed，空值/残留 httpproxy/file 均拒绝，域名含 data 不误判）', () {
      const direct = ProxyResolution.direct();
      const proxied = ProxyResolution.proxy(
        findProxyDirective: 'PROXY data.proxy.local:8080',
        mediaKitProxyUrl: 'http://data.proxy.local:8080',
      );

      // 合法直连（不带括号或带括号均接受）
      expect(
        AppPlayerController.verifyNativeProxyReadback(
          expected: direct,
          actualHttpProxy: '',
          actualStreamLavf: 'reconnect=1,http_proxy=none',
          actualDemuxerLavf:
              'seg_max_retry=5,protocol_whitelist=[tcp,tls,http,https,crypto],http_proxy=none',
        ),
        isTrue,
      );
      // 合法代理（即使代理域名含 data 也不误判）
      expect(
        AppPlayerController.verifyNativeProxyReadback(
          expected: proxied,
          actualHttpProxy: 'http://data.proxy.local:8080',
          actualStreamLavf: 'reconnect=1,http_proxy=http://data.proxy.local:8080',
          actualDemuxerLavf:
              'seg_max_retry=5,protocol_whitelist="tcp,tls,http,https,crypto,httpproxy",http_proxy=http://data.proxy.local:8080',
        ),
        isTrue,
      );
      // 直连残留 httpproxy -> 拒绝
      expect(
        AppPlayerController.verifyNativeProxyReadback(
          expected: direct,
          actualHttpProxy: '',
          actualStreamLavf: 'reconnect=1,http_proxy=none',
          actualDemuxerLavf:
              'protocol_whitelist=tcp,tls,http,https,crypto,httpproxy,http_proxy=none',
        ),
        isFalse,
      );
      // 白名单含 file/data -> 拒绝
      expect(
        AppPlayerController.verifyNativeProxyReadback(
          expected: direct,
          actualHttpProxy: '',
          actualStreamLavf: 'reconnect=1,http_proxy=none',
          actualDemuxerLavf:
              'protocol_whitelist=tcp,tls,http,https,crypto,file,http_proxy=none',
        ),
        isFalse,
      );
      // 空回读 / 代理未写入 -> 拒绝
      expect(
        AppPlayerController.verifyNativeProxyReadback(
          expected: direct,
          actualHttpProxy: '',
          actualStreamLavf: 'reconnect=1,http_proxy=none',
          actualDemuxerLavf: '',
        ),
        isFalse,
      );
      expect(
        AppPlayerController.verifyNativeProxyReadback(
          expected: direct,
          actualHttpProxy: 'http://stale.proxy:7890',
          actualStreamLavf: 'reconnect=1,http_proxy=none',
          actualDemuxerLavf:
              'protocol_whitelist=tcp,tls,http,https,crypto,http_proxy=none',
        ),
        isFalse,
      );
      // P1-A 补强：代理模式下 demuxer-lavf-o 残留 http_proxy=none -> 拒绝
      expect(
        AppPlayerController.verifyNativeProxyReadback(
          expected: proxied,
          actualHttpProxy: 'http://data.proxy.local:8080',
          actualStreamLavf:
              'reconnect=1,http_proxy=http://data.proxy.local:8080',
          actualDemuxerLavf:
              'seg_max_retry=5,protocol_whitelist=[tcp,tls,http,https,crypto,httpproxy],http_proxy=none',
        ),
        isFalse,
      );
      // 直连模式下 demuxer-lavf-o 残留旧代理 -> 拒绝
      expect(
        AppPlayerController.verifyNativeProxyReadback(
          expected: direct,
          actualHttpProxy: '',
          actualStreamLavf: 'reconnect=1,http_proxy=none',
          actualDemuxerLavf:
              'seg_max_retry=5,protocol_whitelist=[tcp,tls,http,https,crypto],http_proxy=http://stale.proxy:7890',
        ),
        isFalse,
      );
    });

    test('P0-B: 播放器起播 DNS 等待期间与重连期间撤销局域网权限，解析出内网 IP 立即拦截', () async {
      NetworkProxyRuntime.apply(
        const NetworkProxySettings(mode: NetworkProxyMode.off),
      );
      var liveAllowLan = true;
      final dnsCompleter = Completer<List<InternetAddress>>();
      final player = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) => dnsCompleter.future,
      );
      addTearDown(player.disposeOnce);

      // 起播前允许局域网，DNS 等待期间用户关闭局域网权限，随后域名解析出内网 IP -> 必须拦截
      final openFuture = player.openRemoteStream(
        'https://lan-alias.example.com/live.m3u8',
        title: '内网别名流',
        allowLan: true,
        allowLanProvider: () => liveAllowLan,
      );
      liveAllowLan = false;
      dnsCompleter.complete([InternetAddress('192.168.1.66')]);
      final opened = await openFuture;
      expect(opened, isFalse);

      // 允许局域网时先起播成功，随后重连前撤权 -> verifyReconnectSafety 必须拦截
      var liveAllowLan2 = true;
      final player2 = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) async => [InternetAddress('192.168.1.77')],
      );
      addTearDown(player2.disposeOnce);
      final opened2 = await player2.openRemoteStream(
        'https://lan-alias2.example.com/live.m3u8',
        title: '内网别名流2',
        allowLan: true,
        allowLanProvider: () => liveAllowLan2,
      );
      expect(opened2, isTrue);
      liveAllowLan2 = false;
      expect(await player2.debugVerifyActiveReconnectSafety(), isFalse);
    });

    test('P1-B/P1-C/P2-A: 严格标题匹配拒绝无关新增轨、超时回滚，且等待期间手动切内置轨不被超时回滚覆盖', () async {
      final player = AppPlayerController(
        enableNativePlayer: false,
        requireExternalTrackSyncForTest: true,
        externalSyncTimeout: const Duration(milliseconds: 80),
      );
      addTearDown(player.disposeOnce);
      await player.openRemoteStream(
        'https://example.com/ep1.m3u8',
        title: '第1集',
        allowLan: false,
      );
      final builtin1 = SubtitleTrack('1', '中文字幕', 'zh');
      final builtin2 = SubtitleTrack('2', '英文字幕', 'en');
      player.debugSetSubtitleTracks([builtin1, builtin2]);
      await player.selectSubtitleTrack(builtin1);

      // 1) 加载外挂A期间，内核只新增了无关轨 B（标题不匹配）：绝不误认，超时后完整回滚到 builtin1
      final loadAFuture = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n外挂A\n',
        title: '外挂A',
      );
      player.debugHandleNativeTracks([
        builtin1,
        builtin2,
        SubtitleTrack('3', '无关轨B', 'en'),
      ]);
      expect(await loadAFuture, isFalse);
      expect(player.selectedSubtitle.id, '1');

      // 2) 外挂A重试时自动分配唯一标题，旧迟到同名轨不误认，匹配唯一标题后确认成功；
      //    随后加载外挂B挂起时用户手动切到 builtin2 -> B 超时绝不覆盖回外挂A
      final loadAOkFuture = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n外挂A\n',
        title: '外挂A',
      );
      final assignedTitleA = player.externalSubtitleTitle;
      expect(assignedTitleA, '外挂A (2)');
      player.debugHandleNativeTracks([
        builtin1,
        builtin2,
        SubtitleTrack('4', assignedTitleA, 'und'),
      ]);
      expect(await loadAOkFuture, isTrue);
      expect(player.selectedSubtitle.id, '4');

      final loadBFuture = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:03.000 --> 00:00:04.000\n外挂B\n',
        title: '外挂B',
      );
      // 等待期间用户主动切换为内置轨 builtin2
      await player.selectSubtitleTrack(builtin2);
      expect(await loadBFuture, isFalse);
      expect(player.selectedSubtitle.id, '2');
    });

    test('P1-B/P1-C 连续导入竞态：双失败绝不恢复未确认外挂，同名远程字幕不串轨', () async {
      final player = AppPlayerController(
        enableNativePlayer: false,
        requireExternalTrackSyncForTest: true,
        externalSyncTimeout: const Duration(milliseconds: 80),
      );
      addTearDown(player.disposeOnce);
      await player.openRemoteStream(
        'https://example.com/ep1.m3u8',
        title: '第1集',
        allowLan: false,
      );
      final builtin1 = SubtitleTrack('1', '中文字幕', 'zh');
      player.debugSetSubtitleTracks([builtin1]);
      await player.selectSubtitleTrack(builtin1);

      // 路径 A：连续导入外挂A → 外挂B，均无轨道回报超时 -> 必须回滚到最初已确认的 builtin1，绝不恢复未确认的 A！
      final failA = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n未确认A\n',
        title: '远程字幕',
      );
      final failB = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:03.000 --> 00:00:04.000\n未确认B\n',
        title: '远程字幕',
      );
      expect(await failA, isFalse);
      expect(await failB, isFalse);
      expect(player.selectedSubtitle.id, '1');
      expect(player.externalSubtitleTitle, isEmpty);

      // 路径 B：同名连续加载「远程字幕」C → D，C 的迟到轨道绝不被 D 误认，只有 D 自己的唯一标题轨才能确认！
      final loadC = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:05.000 --> 00:00:06.000\n远程C\n',
        title: '远程字幕',
      );
      final titleC = player.externalSubtitleTitle;
      final loadD = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:07.000 --> 00:00:08.000\n远程D\n',
        title: '远程字幕',
      );
      final titleD = player.externalSubtitleTitle;
      expect(titleD, isNot(titleC));

      // C 的迟到轨道到达：不能触发 D 确认
      player.debugHandleNativeTracks([
        builtin1,
        SubtitleTrack('10', titleC, 'und'),
      ]);
      // 随后 D 的真实轨道到达：精准锁定 id=11
      player.debugHandleNativeTracks([
        builtin1,
        SubtitleTrack('10', titleC, 'und'),
        SubtitleTrack('11', titleD, 'und'),
      ]);
      expect(await loadC, isFalse);
      expect(await loadD, isTrue);
      expect(player.selectedSubtitle.id, '11');
      expect(player.selectedSubtitle.title, titleD);
    });

    test('P1-A: 快速切换代理 A→B→A 序号保护，B 的迟到成功结果绝不覆盖回 A', () async {
      final completerB = Completer<bool>();
      final completerA2 = Completer<bool>();
      var callIdx = 0;
      final player = AppPlayerController(
        enableNativePlayer: false,
        proxyApplyOverrideForTest: (_) {
          callIdx += 1;
          if (callIdx == 1) return Future<bool>.value(true); // 初始 A
          if (callIdx == 2) return completerB.future; // 切 B（慢）
          return completerA2.future; // 快速切回 A（快）
        },
      );
      addTearDown(player.disposeOnce);

      const proxyA = NetworkProxySettings(mode: NetworkProxyMode.off);
      const proxyB = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7890,
      );

      NetworkProxyRuntime.apply(proxyA);
      expect(await player.applyNetworkProxy(), isTrue);
      expect(player.lastAppliedProxySettings, proxyA);
      expect(player.appliedProxyUrl, isEmpty);

      // 切到 B（尚未完成）
      NetworkProxyRuntime.apply(proxyB);
      final futureB = player.applyNetworkProxy();
      // 立即切回 A
      NetworkProxyRuntime.apply(proxyA);
      final futureA2 = player.applyNetworkProxy();
      // 同目标并发调用应复用同一个 future（零重复写入）
      final futureA2Dup = player.applyNetworkProxy();
      expect(identical(futureA2, futureA2Dup), isTrue);

      // A2 先完成，B 稍后才迟到返回 true
      completerA2.complete(true);
      expect(await futureA2, isTrue);
      completerB.complete(true);
      expect(await futureB, isFalse);

      // 最终记录必须牢牢停在 A，绝不被迟到的 B 覆盖！
      expect(player.lastAppliedProxySettings, proxyA);
      expect(player.appliedProxyUrl, isEmpty);
    });

    test('P2-A: 原生轨道回传未出现新增轨时绝不盲选已有最后一轨', () async {
      final player = AppPlayerController(enableNativePlayer: false);
      addTearDown(player.disposeOnce);
      await player.openRemoteStream(
        'https://example.com/ep1.m3u8',
        title: '第1集',
        allowLan: false,
      );
      final builtin1 = SubtitleTrack('1', '中文字幕', 'zh');
      final builtin2 = SubtitleTrack('2', '英文字幕', 'en');
      player.debugSetSubtitleTracks([builtin1, builtin2]);
      await player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n外挂内容\n',
        title: '英文字幕',
      );
      // 模拟原生上报相同旧轨（并无新增轨）：绝不把原有 builtin2 当成新外挂
      player.debugHandleNativeTracks([builtin1, builtin2]);
      expect(player.selectedSubtitle.id, isNot('2'));
      // 真正出现新增轨 id=3 后，精准锁定轨道 3
      final addedExt = SubtitleTrack('3', '英文字幕', 'und');
      player.debugHandleNativeTracks([builtin1, builtin2, addedExt]);
      expect(player.selectedSubtitle.id, '3');
    });

    test('P1-C & P2-C: 切回内置字幕与离页彻底清空外挂，VTT 拒绝假时间轴与倒置时间', () async {
      final player = AppPlayerController(enableNativePlayer: false);
      addTearDown(player.disposeOnce);
      final owner = Object();
      await player.openRemoteStream(
        'https://example.com/ep1.m3u8',
        title: '第1集',
        allowLan: false,
        callbackOwner: owner,
      );
      expect(player.hasActiveMedia, isTrue);

      final loaded = await player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:03.000\n外挂字幕\n',
        title: '外挂A',
      );
      expect(loaded, isTrue);

      // 切回内置字幕轨后，停用再启用应恢复内置轨而非复活外挂A
      final builtin = SubtitleTrack('1', '中文字幕', 'zh');
      player.debugSetSubtitleTracks([builtin]);
      await player.selectSubtitleTrack(builtin);
      await player.setSubtitlesEnabled(false);
      await player.setSubtitlesEnabled(true);
      expect(player.selectedSubtitle.id, '1');

      // 离开页面后完整清空所有字幕状态与外挂记忆
      await player.leavePage(owner);
      expect(player.hasActiveMedia, isFalse);
      expect(player.subtitleTracks, isEmpty);
      expect(player.externalSubtitleTitle, isEmpty);

      // P2-C: 拒绝伪时间轴 bad --> time、结束早于开始的 SRT、混合非法时间轴与尾随脏串，保留合法 cue settings
      expect(
        () => SubtitleParser.toWebVtt('WEBVTT\n\nbad --> time\nfoo\n'),
        throwsFormatException,
      );
      expect(
        () => SubtitleParser.toWebVtt('1\n00:00:05,000 --> 00:00:02,000\n倒置\n'),
        throwsFormatException,
      );
      expect(
        () => SubtitleParser.toWebVtt(
          'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n正常\n\n00:00:05.000 --> 00:00:03.000\n倒置\n',
        ),
        throwsFormatException,
      );
      expect(
        () => SubtitleParser.toWebVtt(
          'WEBVTT\n\n00:00:01.000 --> 00:00:02.000 invalid_tail\n脏尾\n',
        ),
        throwsFormatException,
      );
      expect(
        () => SubtitleParser.toWebVtt(
          'WEBVTT\n\n00:00:01.000 --> 00:00:02.000 size:150%\n越界宽度\n',
        ),
        throwsFormatException,
      );
      expect(
        () => SubtitleParser.toWebVtt(
          'WEBVTT\n\n00:00:01.000 --> 00:00:02.000 position:999%\n越界位置\n',
        ),
        throwsFormatException,
      );
      expect(
        SubtitleParser.toWebVtt(
          'WEBVTT\n\n00:00:01.000 --> 00:00:02.000 align:center line:90% position:50% size:80%\n合法设置\n',
        ),
        contains('合法设置'),
      );
    });

    test('P1-H: 换源遇到上下篇、不同季度（含 S02E05 / S02EP05 / 第二季）与复合特典（SP01 第01集（上））时绝不误判精确匹配', () {
      const detail = VodDetail(
        id: 'v_part',
        name: '分篇剧',
        typeId: '1',
        playSources: [
          PlaySource(
            name: '主线',
            episodes: [
              PlayEpisode(
                title: '第08集（上）',
                url: 'https://b.example.com/8a.m3u8',
                isDirectStream: true,
              ),
              PlayEpisode(
                title: '第1季 第05集',
                url: 'https://b.example.com/s1e5.m3u8',
                isDirectStream: true,
              ),
              PlayEpisode(
                title: 'S01E05',
                url: 'https://b.example.com/s01e05.m3u8',
                isDirectStream: true,
              ),
              PlayEpisode(
                title: 'S01EP05',
                url: 'https://b.example.com/s01ep05.m3u8',
                isDirectStream: true,
              ),
              PlayEpisode(
                title: '第01集（上）',
                url: 'https://b.example.com/ep01a.m3u8',
                isDirectStream: true,
              ),
            ],
          ),
        ],
      );
      final partMismatch = SourceSwitchService.resolveAlignedTarget(
        detail,
        currentTitle: '第08集（下）',
        currentIndex: 0,
      );
      expect(partMismatch.exactMatched, isFalse);

      final seasonMismatch = SourceSwitchService.resolveAlignedTarget(
        detail,
        currentTitle: '第2季 第05集',
        currentIndex: 1,
      );
      expect(seasonMismatch.exactMatched, isFalse);

      final compactSeasonMismatch = SourceSwitchService.resolveAlignedTarget(
        detail,
        currentTitle: 'S02E05',
        currentIndex: 2,
      );
      expect(compactSeasonMismatch.exactMatched, isFalse);

      final compactEpSeasonMismatch = SourceSwitchService.resolveAlignedTarget(
        detail,
        currentTitle: 'S02EP05',
        currentIndex: 3,
      );
      expect(compactEpSeasonMismatch.exactMatched, isFalse);

      final cnSeasonMismatch = SourceSwitchService.resolveAlignedTarget(
        detail,
        currentTitle: '第二季 第05集',
        currentIndex: 1,
      );
      expect(cnSeasonMismatch.exactMatched, isFalse);

      // 复合特典+上下篇：两者都能提取第 1 集且均含「（上）」，必须真实进入限定词比较并因 SP 冲突拒绝！
      final compoundSpMismatch = SourceSwitchService.resolveAlignedTarget(
        detail,
        currentTitle: 'SP01 第01集（上）',
        currentIndex: 4,
      );
      expect(compoundSpMismatch.exactMatched, isFalse);
    });

    test('P1-I: 不可播网页预告不计基线、首集带全12集备注后第2集不漏报、旧2集+全12集备注绝不覆盖或误亮红点', () async {
      final sources = SourceRepository();
      final follows = FollowRepository();
      await Future.wait([sources.load(), follows.load()]);
      await sources.addSource(_source('s1', '源1'));

      // 1) 非直链网页预告（isDirectStream: false）不计入可播基线 -> 首集直链上线触发更新
      const webOnlyTeaser = VodDetail(
        id: 'v_web_teaser',
        name: '网页预告剧',
        typeId: '1',
        remarks: '全12集',
        playSources: [
          PlaySource(
            name: '网页线',
            episodes: [
              PlayEpisode(
                title: '预告片',
                url: 'https://example.com/play.html',
                isDirectStream: false,
                resumeId: 'web1',
              ),
            ],
          ),
        ],
      );
      final teaserSnap = FollowUpdateService.snapshotFromDetail(
        sourceId: 's1',
        sourceName: '源1',
        detail: webOnlyTeaser,
      );
      expect(teaserSnap.knownEpisodeCount, 0);

      // 2) 首集上线且备注仍写「全12集」-> 已知集数应为真实可播 1 集 -> 第 2 集上线（备注「更新至2集」）必须触发更新
      const ep1WithFullRemarks = VodDetail(
        id: 'v_web_teaser',
        name: '网页预告剧',
        typeId: '1',
        remarks: '全12集',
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
            ],
          ),
        ],
      );
      expect(FollowUpdateService.detectUpdate(teaserSnap, ep1WithFullRemarks), isTrue);
      final ep1Snap = FollowUpdateService.snapshotFromDetail(
        sourceId: 's1',
        sourceName: '源1',
        detail: ep1WithFullRemarks,
      );
      expect(ep1Snap.knownEpisodeCount, 1);

      const ep2Updating = VodDetail(
        id: 'v_web_teaser',
        name: '网页预告剧',
        typeId: '1',
        remarks: '更新至2集',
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
            ],
          ),
        ],
      );
      expect(FollowUpdateService.detectUpdate(ep1Snap, ep2Updating), isTrue);

      // 3) 并发检查中途详情已读到 3 集，旧检查返回只有 2 集但备注「全12集」-> 绝不误亮红点且基线保持 3
      await follows.upsert(
        FollowEntry(
          sourceId: 's1',
          sourceName: '源1',
          vodId: 'v_race',
          vodName: '竞态剧',
          knownEpisodeCount: 2,
          latestEpisodeTitle: '第02集',
          latestEpisodeId: 'ep2',
          addedAt: DateTime.utc(2026, 12, 28),
        ),
      );
      final raceVod = _RaceReadDuringCheckVodService(follows);
      final service = FollowUpdateService(
        vodService: raceVod,
        follows: follows,
        sources: sources,
      );
      await service.checkAll(allowLan: false);
      final after = follows.findFor('s1', 'v_race')!;
      expect(after.knownEpisodeCount, 3);
      expect(after.hasUpdate, isFalse);
    });
  });

  group('PR1-R5 并发竞态回归 · 字幕闭环与代理串行/DNS 重裁决', () {
    test('P1-C 路径1: 已确认外挂X→连续导入未确认A/B→重连打断，B失败不清空X且重连保留X', () async {
      final player = AppPlayerController(
        enableNativePlayer: false,
        requireExternalTrackSyncForTest: true,
        externalSyncTimeout: const Duration(milliseconds: 250),
      );
      addTearDown(player.disposeOnce);

      expect(
        await player.openRemoteStream(
          'https://example.com/ep1.m3u8',
          title: '第1集',
          allowLan: false,
        ),
        isTrue,
      );

      final loadX = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n外挂X\n',
        title: '外挂X',
      );
      player.debugHandleNativeTracks([SubtitleTrack('10', '外挂X', 'und')]);
      expect(await loadX, isTrue);
      expect(player.externalSubtitleTitle, '外挂X');

      final loadA = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n未确认A\n',
        title: '未确认A',
      );
      final loadB = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n未确认B\n',
        title: '未确认B',
      );

      // B 尚未超时前触发断流重连
      final reconnectFuture = player.debugTriggerReconnect('socket closed');
      expect(await loadA, isFalse);
      expect(await loadB, isFalse);

      await Future<void>.delayed(const Duration(milliseconds: 10));
      player.debugHandleNativeTracks([SubtitleTrack('20', '外挂X', 'und')]);
      await reconnectFuture;

      expect(player.subtitlesEnabled, isTrue);
      expect(player.externalSubtitleTitle, '外挂X');
      expect(player.selectedSubtitle.id, '20');
    });

    test('P1-C 路径2: 旧A迟到抛错不误杀新B的 _externalSyncCompleter', () async {
      final holdA = Completer<void>();
      final player = AppPlayerController(
        enableNativePlayer: false,
        requireExternalTrackSyncForTest: true,
        externalSyncTimeout: const Duration(milliseconds: 300),
        setSubtitleTrackOverrideForTest: (track) async {
          if ((track.title ?? '').startsWith('旧A')) {
            await holdA.future;
            throw StateError('late native setSubtitleTrack error');
          }
        },
      );
      addTearDown(player.disposeOnce);

      expect(
        await player.openRemoteStream(
          'https://example.com/ep1.m3u8',
          title: '第1集',
          allowLan: false,
        ),
        isTrue,
      );

      final loadA = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n旧A\n',
        title: '旧A',
      );
      final loadB = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n新B\n',
        title: '新B',
      );

      // 让旧 A 迟到抛错，必须被 loadSeq 守卫忽略，不得误杀 B 的等待
      holdA.complete();
      expect(await loadA, isFalse);

      player.debugHandleNativeTracks([SubtitleTrack('30', '新B', 'und')]);
      expect(await loadB, isTrue);
      expect(player.selectedSubtitle.id, '30');
      expect(player.externalSubtitleTitle, '新B');
    });

    test('P1-C 延伸: 未确认A挂起期间 setSubtitlesEnabled(false) 再 (true) 不复活A', () async {
      final player = AppPlayerController(
        enableNativePlayer: false,
        requireExternalTrackSyncForTest: true,
        externalSyncTimeout: const Duration(milliseconds: 200),
      );
      addTearDown(player.disposeOnce);

      expect(
        await player.openRemoteStream(
          'https://example.com/ep1.m3u8',
          title: '第1集',
          allowLan: false,
        ),
        isTrue,
      );
      final builtin1 = SubtitleTrack('1', '中文字幕', 'zh');
      player.debugSetSubtitleTracks([builtin1]);
      await player.selectSubtitleTrack(builtin1);

      final loadA = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n未确认A\n',
        title: '未确认A',
      );
      await player.setSubtitlesEnabled(false);
      await player.setSubtitlesEnabled(true);

      expect(await loadA, isFalse);
      expect(player.subtitlesEnabled, isTrue);
      expect(player.selectedSubtitle.id, '1');
      expect(player.externalSubtitleTitle, isEmpty);
    });

    test('P1-A 路径1: 起播 DNS 等待期间代理 B→A 切回，不被旧 B 覆盖内核', () async {
      const proxyA = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7890,
      );
      const proxyB = NetworkProxySettings(mode: NetworkProxyMode.off);

      final dnsGate = Completer<List<InternetAddress>>();
      final appliedUrls = <String>[];
      final player = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) => dnsGate.future,
        proxyApplyOverrideForTest: (res) async {
          appliedUrls.add(res.mediaKitProxyUrl);
          return true;
        },
      );
      addTearDown(player.disposeOnce);

      NetworkProxyRuntime.apply(proxyB);
      final openFuture = player.openRemoteStream(
        'https://stream.example.com/ep1.m3u8',
        title: '第1集',
        allowLan: false,
      );
      await Future<void>.delayed(Duration.zero);

      // DNS 等待期间切回 A 并先落盘内核
      NetworkProxyRuntime.apply(proxyA);
      expect(await player.applyNetworkProxy(), isTrue);

      // 放行旧直连 DNS
      dnsGate.complete([InternetAddress('93.184.216.34')]);
      expect(await openFuture, isTrue);

      expect(player.lastAppliedProxySettings, proxyA);
      expect(player.appliedProxyUrl, 'http://127.0.0.1:7890');
      expect(appliedUrls, isNotEmpty);
      expect(appliedUrls.last, 'http://127.0.0.1:7890');
    });

    test('P1-A 起播与重连 Proxy→Direct 中途切回强制补做本机 DNS 预检（私网 IP 与超时均 Fail-Closed）', () async {
      const proxyA = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7890,
      );
      const direct = NetworkProxySettings(mode: NetworkProxyMode.off);

      // 子场景 1：起播起步代理跳过 DNS，写入前切直连，补做 DNS 命中私网 IP 必须拦播
      var openDnsCalls = 0;
      var switchedOnce = false;
      final openPlayer = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) async {
          openDnsCalls += 1;
          return [InternetAddress('192.168.1.10')];
        },
        proxyApplyOverrideForTest: (_) async {
          if (!switchedOnce) {
            switchedOnce = true;
            NetworkProxyRuntime.apply(direct);
          }
          return true;
        },
      );
      addTearDown(openPlayer.disposeOnce);

      NetworkProxyRuntime.apply(proxyA);
      final openOk = await openPlayer.openRemoteStream(
        'https://private-hop.example.com/live.m3u8',
        allowLan: false,
      );
      expect(openOk, isFalse);
      expect(openDnsCalls, 1);
      expect(openPlayer.hasPlaybackError, isTrue);

      // 子场景 2：重连中途 Proxy→Direct，补做 DNS 超时必须 Fail-Closed 拦播
      var retryDnsCalls = 0;
      var retrySwitched = false;
      final retryPlayer = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) async {
          retryDnsCalls += 1;
          throw TimeoutException('dns timeout');
        },
        proxyApplyOverrideForTest: (_) async {
          if (retrySwitched) {
            NetworkProxyRuntime.apply(direct);
            retrySwitched = false;
          }
          return true;
        },
      );
      addTearDown(retryPlayer.disposeOnce);

      NetworkProxyRuntime.apply(proxyA);
      expect(
        await retryPlayer.openRemoteStream(
          'https://timeout-hop.example.com/live.m3u8',
          allowLan: false,
        ),
        isTrue,
      );
      expect(retryDnsCalls, 0);

      retrySwitched = true;
      await retryPlayer.debugTriggerReconnect('eof');
      expect(retryDnsCalls, 1);
      expect(retryPlayer.hasPlaybackError, isTrue);
      expect(retryPlayer.statusText, contains('重连已拦截'));
    });

    test('P1-A 播放中活动流 Proxy→Direct 强制补做本机 DNS 预检（私网 IP 停播拦截并写空闲内核为直连）', () async {
      const proxyA = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7890,
      );
      const direct = NetworkProxySettings(mode: NetworkProxyMode.off);

      var dnsCalls = 0;
      final appliedUrls = <String>[];
      final player = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) async {
          dnsCalls += 1;
          return [InternetAddress('10.0.0.8')];
        },
        proxyApplyOverrideForTest: (res) async {
          appliedUrls.add(res.mediaKitProxyUrl);
          return true;
        },
      );
      addTearDown(player.disposeOnce);

      NetworkProxyRuntime.apply(proxyA);
      expect(
        await player.openRemoteStream(
          'https://active-lan.example.com/live.m3u8',
          allowLan: false,
        ),
        isTrue,
      );
      expect(dnsCalls, 0);
      expect(player.isPlaying, isTrue);

      // 播放中切回直连：必须补检 DNS → 命中私网 IP → 停播拦截并把空闲内核写为直连
      NetworkProxyRuntime.apply(direct);
      final applied = await player.applyNetworkProxy();
      expect(applied, isFalse);
      expect(dnsCalls, 1);
      expect(player.isPlaying, isFalse);
      expect(player.hasPlaybackError, isTrue);
      expect(player.statusText, contains('代理切换已拦截'));
      expect(player.appliedProxyUrl, isEmpty);
      expect(player.lastAppliedProxySettings, direct);
      expect(appliedUrls.last, isEmpty);
    });

    test('P1-A 有限重裁决超过 3 轮仍持续变动时 Fail-Closed 安全中止', () async {
      const proxyA = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7890,
      );
      const proxyB = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7891,
      );

      var applyCalls = 0;
      final player = AppPlayerController(
        enableNativePlayer: false,
        proxyApplyOverrideForTest: (_) async {
          applyCalls += 1;
          NetworkProxyRuntime.apply(applyCalls.isOdd ? proxyB : proxyA);
          return true;
        },
      );
      addTearDown(player.disposeOnce);

      NetworkProxyRuntime.apply(proxyA);
      final ok = await player.openRemoteStream(
        'https://example.com/flapping.m3u8',
        allowLan: false,
      );
      expect(ok, isFalse);
      expect(applyCalls, 3);
      expect(player.hasPlaybackError, isTrue);
      expect(player.statusText, contains('代理配置持续变更'));
    });

    test('P1 延伸: 旧剧集重连延迟退出时不误清当前新剧集活跃的 _retrying 状态', () async {
      final player = AppPlayerController(enableNativePlayer: false);
      addTearDown(player.disposeOnce);

      expect(
        await player.openRemoteStream(
          'https://example.com/ep1.m3u8',
          title: '第1集',
          allowLan: false,
        ),
        isTrue,
      );
      final retryEp1 = player.debugTriggerReconnect(
        'ep1 drop',
        delay: const Duration(milliseconds: 60),
      );
      expect(player.isRetryingForTest, isTrue);

      // 立即切换第2集并立刻进入重连
      expect(
        await player.openRemoteStream(
          'https://example.com/ep2.m3u8',
          title: '第2集',
          allowLan: false,
        ),
        isTrue,
      );
      final retryEp2 = player.debugTriggerReconnect(
        'ep2 drop',
        delay: const Duration(milliseconds: 180),
      );
      expect(player.isRetryingForTest, isTrue);

      // 第1集旧重连先醒来退出，绝不能把第2集的 _retrying 清成 false
      await retryEp1;
      expect(player.isRetryingForTest, isTrue);

      await retryEp2;
      expect(player.isRetryingForTest, isFalse);
    });

    test('总控挑刺补强1: 同代理代次下 applyNetworkProxy 与 openRemoteStream 并发绝不互相误杀', () async {
      const proxyA = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7890,
      );
      final holdFirstApply = Completer<bool>();
      var calls = 0;
      final player = AppPlayerController(
        enableNativePlayer: false,
        proxyApplyOverrideForTest: (_) {
          calls += 1;
          if (calls == 1) return holdFirstApply.future;
          return Future<bool>.value(true);
        },
      );
      addTearDown(player.disposeOnce);

      NetworkProxyRuntime.apply(proxyA);
      // 1) 设置页 applyNetworkProxy(A) 挂起中
      final settingsApplyFuture = player.applyNetworkProxy();
      // 2) 同代次下起播 openRemoteStream() 并发执行并完成
      final openOk = await player.openRemoteStream(
        'https://example.com/same-gen.m3u8',
        allowLan: false,
      );
      expect(openOk, isTrue);
      // 3) 放行设置页 applyNetworkProxy(A)，因代次未变绝不应被起播误杀返回 false
      holdFirstApply.complete(true);
      expect(await settingsApplyFuture, isTrue);
      expect(player.appliedProxyUrl, 'http://127.0.0.1:7890');
    });

    test('总控挑刺补强2: 连续二次重连打断第一次重挂外挂X的等待期，已确认外挂X仍不丢失', () async {
      final player = AppPlayerController(
        enableNativePlayer: false,
        requireExternalTrackSyncForTest: true,
        externalSyncTimeout: const Duration(milliseconds: 250),
      );
      addTearDown(player.disposeOnce);

      expect(
        await player.openRemoteStream(
          'https://example.com/ep1.m3u8',
          title: '第1集',
          allowLan: false,
        ),
        isTrue,
      );
      final loadX = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n外挂X\n',
        title: '外挂X',
      );
      player.debugHandleNativeTracks([SubtitleTrack('10', '外挂X', 'und')]);
      expect(await loadX, isTrue);

      // 第一次重连开始重挂外挂 X（尚未回报确认）
      final reconnect1 = player.debugTriggerReconnect('drop1');
      await Future<void>.delayed(const Duration(milliseconds: 15));
      // 模拟在 X 重挂等待期间关闭再开启字幕，必须仍保留已确认外挂 X 并可再次挂回
      await player.setSubtitlesEnabled(false);
      final reenableFuture = player.setSubtitlesEnabled(true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      player.debugHandleNativeTracks([SubtitleTrack('22', '外挂X', 'und')]);
      await reenableFuture;
      await reconnect1;

      expect(player.subtitlesEnabled, isTrue);
      expect(player.externalSubtitleTitle, '外挂X');
      expect(player.selectedSubtitle.id, '22');
    });

    test('R6-ARCH 回归1: 重连1完成后立即释放_retrying，外挂X等待期内触发真·重连2不被吞且保住外挂X', () async {
      final player = AppPlayerController(
        enableNativePlayer: false,
        requireExternalTrackSyncForTest: true,
        externalSyncTimeout: const Duration(milliseconds: 300),
      );
      addTearDown(player.disposeOnce);

      expect(
        await player.openRemoteStream(
          'https://example.com/r6-reconnect.m3u8',
          title: '第1集',
          allowLan: false,
        ),
        isTrue,
      );
      final loadX = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n外挂X\n',
        title: '外挂X',
      );
      player.debugHandleNativeTracks([SubtitleTrack('10', '外挂X', 'und')]);
      expect(await loadX, isTrue);

      var openCount = 0;
      // 重连1：完成 open() 后异步恢复外挂X，绝不占着 _retrying 阻塞后续断流重连
      await player.debugTriggerReconnect(
        'drop1',
        onOpen: () async {
          openCount += 1;
        },
      );
      expect(openCount, 1);
      expect(player.isRetryingForTest, isFalse);

      // 此时外挂X仍在 300ms 确认等待期，立即触发第2次断流重连
      await player.debugTriggerReconnect(
        'drop2',
        onOpen: () async {
          openCount += 1;
        },
      );
      expect(openCount, 2);
      expect(player.isRetryingForTest, isFalse);

      // 上报重连2的原生新轨道，确认外挂X完整保住并挂回，且重连1旧等待已作废
      await Future<void>.delayed(const Duration(milliseconds: 10));
      player.debugHandleNativeTracks([SubtitleTrack('33', '外挂X', 'und')]);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(player.subtitlesEnabled, isTrue);
      expect(player.externalSubtitleTitle, '外挂X');
      expect(player.selectedSubtitle.id, '33');
    });

    test('R6-ARCH 回归2: 完整4步 直连(allowLan=true, 10.0.0.8) → 代理 → 撤allowLan → 再直连，必重跑DNS并停播拦截', () async {
      var allowLan = true;
      var dnsCalls = 0;
      final writes = <({bool isProxied, Uri? targetUri})>[];
      final player = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (host) async {
          dnsCalls += 1;
          return [InternetAddress('10.0.0.8')];
        },
        nativeProxyWriteHookForTest: (liveRes, targetUri) async {
          writes.add((isProxied: liveRes.isProxied, targetUri: targetUri));
          return true;
        },
      );
      addTearDown(player.disposeOnce);

      const proxyOff = NetworkProxySettings(mode: NetworkProxyMode.off);
      const proxyCustom = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7890,
      );

      // 1) allowLan=true 直连起播内网解析域名
      NetworkProxyRuntime.apply(proxyOff);
      expect(
        await player.openRemoteStream(
          'https://lan-vod.example.com/live.m3u8',
          title: '内网测试',
          allowLan: true,
          allowLanProvider: () => allowLan,
        ),
        isTrue,
      );
      expect(dnsCalls, 1);

      // 2) 播中切代理
      NetworkProxyRuntime.apply(proxyCustom);
      expect(await player.applyNetworkProxy(), isTrue);
      expect(player.appliedProxyUrl, 'http://127.0.0.1:7890');

      // 3) 撤销局域网权限
      allowLan = false;

      // 4) 再次切回直连：废除跨切换缓存后必须重跑第2次DNS并停播拦截，随后仅写空闲严格直连
      NetworkProxyRuntime.apply(proxyOff);
      expect(await player.applyNetworkProxy(), isFalse);
      expect(dnsCalls, 2);
      expect(player.isPlaying, isFalse);
      expect(player.hasActiveMedia, isFalse);
      expect(player.hasPlaybackError, isTrue);
      expect(player.statusText, contains('代理切换已拦截'));
      expect(writes.last.isProxied, isFalse);
      expect(writes.last.targetUri, isNull);
    });

    test('R6-ARCH 回归3: 真实 _nativeProxyQueue FIFO 门控下 A1(挂起) → B1 → A2 仅落盘最终有效配置，过期代次出队零写入', () async {
      final holdA1 = Completer<bool>();
      final entered = <String>[];
      final player = AppPlayerController(
        enableNativePlayer: false,
        nativeProxyWriteHookForTest: (liveRes, _) {
          final label = liveRes.isProxied ? liveRes.mediaKitProxyUrl : 'DIRECT';
          entered.add(label);
          if (entered.length == 1) {
            return holdA1.future;
          }
          return Future<bool>.value(true);
        },
      );
      addTearDown(player.disposeOnce);

      const proxyA = NetworkProxySettings(mode: NetworkProxyMode.off);
      const proxyB = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7890,
      );

      NetworkProxyRuntime.apply(proxyA);
      final fA1 = player.applyNetworkProxy();
      await Future<void>.delayed(Duration.zero);
      expect(entered, ['DIRECT']);

      // A1 占住真实 FIFO 队头期间，连续切 B1 再切回 A2
      NetworkProxyRuntime.apply(proxyB);
      final fB1 = player.applyNetworkProxy();
      NetworkProxyRuntime.apply(proxyA);
      final fA2 = player.applyNetworkProxy();

      // 放行 A1：B1 已过期应在队内被 isStale() 丢弃（零写入），最终仅 A2 落盘
      holdA1.complete(true);
      expect(await fA1, isFalse);
      expect(await fB1, isFalse);
      expect(await fA2, isTrue);
      expect(entered, ['DIRECT', 'DIRECT']);
      expect(player.lastAppliedProxySettings, proxyA);
      expect(player.appliedProxyUrl, isEmpty);
    });

    test('R6-ARCH 回归4: _nativeProxyQueue 排队等待写入期间撤销 allowLan，队内写前复核拦截且零直连写入并停播收口', () async {
      var allowLan = true;
      final holdHead = Completer<bool>();
      final writes = <({bool isProxied, Uri? targetUri})>[];
      var writeIdx = 0;
      final player = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) async => [InternetAddress('10.0.0.8')],
        nativeProxyWriteHookForTest: (liveRes, targetUri) {
          writeIdx += 1;
          writes.add((isProxied: liveRes.isProxied, targetUri: targetUri));
          // 第2次写入（播中切代理）卡住队头，让随后的切直连请求在真实队列中排队等待
          if (writeIdx == 2) {
            return holdHead.future;
          }
          return Future<bool>.value(true);
        },
      );
      addTearDown(player.disposeOnce);

      const proxyOff = NetworkProxySettings(mode: NetworkProxyMode.off);
      const proxyCustom = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7890,
      );

      // 起播走代理（不触发内网直连）
      NetworkProxyRuntime.apply(proxyCustom);
      expect(
        await player.openRemoteStream(
          'https://lan-queue.example.com/ep1.m3u8',
          title: '队列撤权测试',
          allowLan: true,
          allowLanProvider: () => allowLan,
        ),
        isTrue,
      );
      expect(writes.length, 1);

      // 切到另一代理占住 _nativeProxyQueue 队头
      const proxyCustom2 = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7891,
      );
      NetworkProxyRuntime.apply(proxyCustom2);
      final headFuture = player.applyNetworkProxy();
      await Future<void>.delayed(Duration.zero);
      expect(writes.length, 2);

      // 此时 allowLan 仍为 true，发起切直连：前置 DNS 通过后进入 _nativeProxyQueue 排队
      NetworkProxyRuntime.apply(proxyOff);
      final directFuture = player.applyNetworkProxy();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // 排队期间撤销局域网权限，再放行队头
      allowLan = false;
      holdHead.complete(true);
      await headFuture;
      expect(await directFuture, isFalse);

      // 断言：活动流目标从未被写成直连，停播后仅落盘 targetUri==null 的空闲严格直连
      final activeDirectWrites = writes.where(
        (w) => !w.isProxied && w.targetUri != null,
      );
      expect(activeDirectWrites, isEmpty);
      expect(player.isPlaying, isFalse);
      expect(player.hasActiveMedia, isFalse);
      expect(player.statusText, contains('代理切换已拦截'));
      expect(writes.last.isProxied, isFalse);
      expect(writes.last.targetUri, isNull);
    });

    test('R6-ARCH 回归5: system+NO_PROXY 跨剧集隔离，流X等DNS期间切流Y起播，X返回绝不覆盖Y', () async {
      NetworkProxyRuntime.environmentOverrideForTest = {
        'HTTP_PROXY': 'http://127.0.0.1:7890',
        'HTTPS_PROXY': 'http://127.0.0.1:7890',
        'NO_PROXY': 'ep-x.example.com',
      };
      addTearDown(() => NetworkProxyRuntime.environmentOverrideForTest = null);

      final holdDnsX = Completer<List<InternetAddress>>();
      var xDnsCalls = 0;
      final writes = <({bool isProxied, Uri? targetUri})>[];
      final player = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (host) {
          if (host == 'ep-x.example.com') {
            xDnsCalls += 1;
            if (xDnsCalls == 1) {
              return Future<List<InternetAddress>>.value(
                [InternetAddress('93.184.216.34')],
              );
            }
            return holdDnsX.future;
          }
          return Future<List<InternetAddress>>.value(
            [InternetAddress('93.184.216.35')],
          );
        },
        nativeProxyWriteHookForTest: (liveRes, targetUri) async {
          writes.add((isProxied: liveRes.isProxied, targetUri: targetUri));
          return true;
        },
      );
      addTearDown(player.disposeOnce);

      // 起播流 X（命中 NO_PROXY → 直连）
      NetworkProxyRuntime.apply(
        const NetworkProxySettings(mode: NetworkProxyMode.system),
      );
      expect(
        await player.openRemoteStream(
          'https://ep-x.example.com/1.m3u8',
          title: '流X',
          allowLan: false,
        ),
        isTrue,
      );
      writes.clear();

      // 对流 X 发起一次播中 applyNetworkProxy，并让其卡在第2次 DNS 解析
      final applyXFuture = player.applyNetworkProxy();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(xDnsCalls, 2);

      // DNS 挂起期间切换新流 Y（不命中 NO_PROXY → 必须走代理）
      expect(
        await player.openRemoteStream(
          'https://ep-y.example.com/2.m3u8',
          title: '流Y',
          allowLan: false,
        ),
        isTrue,
      );
      expect(writes.length, 1);
      expect(writes.single.isProxied, isTrue);
      expect(writes.single.targetUri?.host, 'ep-y.example.com');

      // 放行流 X 的迟到 DNS（即使返回内网 IP 也绝不能停播或覆写新流 Y）
      holdDnsX.complete([InternetAddress('127.0.0.1')]);
      expect(await applyXFuture, isFalse);

      expect(player.isPlaying, isTrue);
      expect(player.hasPlaybackError, isFalse);
      expect(player.currentTitle, '流Y');
      expect(player.appliedProxyUrl, 'http://127.0.0.1:7890');
      // 确认流 X 零次落盘覆写
      expect(writes.length, 1);
    });

    test('R6-ARCH 回归6: 重连 open() 期间切代理成功完整恢复倍速与外挂X，切直连DNS拦截则停播且零恢复', () async {
      // 子场景 A：重连 open() 期间合法切换代理 → 不受起步旧 _hasPlaybackError 误杀，完整执行恢复
      final playerOk = AppPlayerController(
        enableNativePlayer: false,
        requireExternalTrackSyncForTest: true,
        externalSyncTimeout: const Duration(milliseconds: 250),
        nativeProxyWriteHookForTest: (_, _) async => true,
      );
      addTearDown(playerOk.disposeOnce);

      const proxyA = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7890,
      );
      const proxyB = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7891,
      );
      NetworkProxyRuntime.apply(proxyA);
      expect(
        await playerOk.openRemoteStream(
          'https://example.com/reconnect-ok.m3u8',
          title: '恢复成功测试',
          rate: 1.5,
          allowLan: false,
        ),
        isTrue,
      );
      final loadXOk = playerOk.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n外挂X\n',
        title: '外挂X',
      );
      playerOk.debugHandleNativeTracks([SubtitleTrack('10', '外挂X', 'und')]);
      expect(await loadXOk, isTrue);

      final restoredRatesOk = <double>[];
      await playerOk.debugTriggerReconnect(
        'socket drop',
        onOpen: () async {
          // open() 期间切换到合法代理 B
          NetworkProxyRuntime.apply(proxyB);
        },
        onPostReconnectRestore: (rate, _) => restoredRatesOk.add(rate),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      playerOk.debugHandleNativeTracks([SubtitleTrack('40', '外挂X', 'und')]);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(playerOk.appliedProxyUrl, 'http://127.0.0.1:7891');
      expect(restoredRatesOk, [1.5]);
      expect(playerOk.externalSubtitleTitle, '外挂X');
      expect(playerOk.selectedSubtitle.id, '40');

      // 子场景 B：重连 open() 期间切回直连且 DNS 解析为内网 IP（allowLan=false）→ 停播拦截且零恢复
      final playerBlocked = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) async => [InternetAddress('10.0.0.9')],
        nativeProxyWriteHookForTest: (_, _) async => true,
      );
      addTearDown(playerBlocked.disposeOnce);

      NetworkProxyRuntime.apply(proxyA);
      expect(
        await playerBlocked.openRemoteStream(
          'https://lan-reconnect.example.com/ep1.m3u8',
          title: '恢复拦截测试',
          rate: 1.5,
          allowLan: false,
        ),
        isTrue,
      );
      final restoredRatesBlocked = <double>[];
      await playerBlocked.debugTriggerReconnect(
        'socket drop',
        onOpen: () async {
          // open() 期间切回直连，触发 post-open DNS 安全拦截
          NetworkProxyRuntime.apply(
            const NetworkProxySettings(mode: NetworkProxyMode.off),
          );
        },
        onPostReconnectRestore: (rate, _) => restoredRatesBlocked.add(rate),
      );

      expect(restoredRatesBlocked, isEmpty);
      expect(playerBlocked.isPlaying, isFalse);
      expect(playerBlocked.hasActiveMedia, isFalse);
      expect(playerBlocked.hasPlaybackError, isTrue);
      expect(playerBlocked.statusText, contains('代理切换已拦截'));
    });

    test('R6-ARCH 总控红队补强: 空闲态 system 代理排队期间起播 NO_PROXY 直连流 Y，空闲代理出队零覆写 Y', () async {
      NetworkProxyRuntime.environmentOverrideForTest = {
        'HTTP_PROXY': 'http://127.0.0.1:7890',
        'HTTPS_PROXY': 'http://127.0.0.1:7890',
        'NO_PROXY': 'direct-y.example.com',
      };
      addTearDown(() => NetworkProxyRuntime.environmentOverrideForTest = null);

      final holdHead = Completer<bool>();
      final writes = <({bool isProxied, Uri? targetUri})>[];
      final player = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) async => [InternetAddress('93.184.216.34')],
        nativeProxyWriteHookForTest: (liveRes, targetUri) {
          writes.add((isProxied: liveRes.isProxied, targetUri: targetUri));
          if (writes.length == 1) {
            return holdHead.future;
          }
          return Future<bool>.value(true);
        },
      );
      addTearDown(player.disposeOnce);

      // 1) 初始占住队头（关闭代理）
      NetworkProxyRuntime.apply(
        const NetworkProxySettings(mode: NetworkProxyMode.off),
      );
      final head = player.applyNetworkProxy();
      await Future<void>.delayed(Duration.zero);
      expect(writes.length, 1);

      // 2) 空闲态切到 system（targetUri==null -> 解析为代理），排在队头后面等待
      NetworkProxyRuntime.apply(
        const NetworkProxySettings(mode: NetworkProxyMode.system),
      );
      final idleSystemApply = player.applyNetworkProxy();

      // 3) 排队期间起播命中 NO_PROXY 的直连流 Y（openGeneration 递增且 _activeCleanUrl 非空）
      final openYFuture = player.openRemoteStream(
        'https://direct-y.example.com/1.m3u8',
        title: '直连流Y',
        allowLan: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // 4) 放行队头：空闲态 system 代理出队前因 openGeneration 变更直接跳过（零写入），流 Y 写入直连
      holdHead.complete(true);
      await head;
      expect(await idleSystemApply, isFalse);
      expect(await openYFuture, isTrue);

      // 确认流 Y 最终落盘为直连，且空闲态的代理写入从未落盘覆盖 Y
      final proxyWrites = writes.where((w) => w.isProxied).toList();
      expect(proxyWrites, isEmpty);
      expect(writes.last.isProxied, isFalse);
      expect(writes.last.targetUri?.host, 'direct-y.example.com');
      expect(player.appliedProxyUrl, isEmpty);
    });
  });

  group('PR1-R7 最小化收口回归 · DNS 代理代次绑定、90秒进度恢复与拦截封顶', () {
    test('R7-01: 重连首次直连DNS通过后队列挂起，期间直连→代理→直连，最新DNS返回内网IP必拦截且禁止open()', () async {
      const direct = NetworkProxySettings(mode: NetworkProxyMode.off);
      const proxy = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7890,
      );

      final queueEntered = Completer<void>();
      final holdQueue = Completer<bool>();
      final latestDnsEntered = Completer<void>();
      final holdLatestDns = Completer<List<InternetAddress>>();
      var dnsCalls = 0;
      var writeCalls = 0;
      var reconnectOpenCount = 0;
      var inReconnect = false;

      final player = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) {
          dnsCalls += 1;
          // 1) 起播初检公网 IP；2) 重连第 1 轮直连公网 IP；3) 快速双切换后重连第 2 轮直连挂起等待内网 IP
          if (!inReconnect || dnsCalls == 2) {
            return Future<List<InternetAddress>>.value(
              [InternetAddress('93.184.216.34')],
            );
          }
          if (!latestDnsEntered.isCompleted) {
            latestDnsEntered.complete();
          }
          return holdLatestDns.future;
        },
        nativeProxyWriteHookForTest: (_, _) {
          writeCalls += 1;
          // 重连第 1 轮进入真实 _nativeProxyQueue 后挂起（起播占第 1 次写，重连第 1 轮占第 2 次写）
          if (inReconnect && writeCalls == 2) {
            if (!queueEntered.isCompleted) {
              queueEntered.complete();
            }
            return holdQueue.future;
          }
          return Future<bool>.value(true);
        },
      );
      addTearDown(player.disposeOnce);

      NetworkProxyRuntime.apply(direct);
      expect(
        await player.openRemoteStream(
          'https://r7-double-switch.example.com/live.m3u8',
          title: '双切换拦截测试',
          allowLan: false,
        ),
        isTrue,
      );
      expect(dnsCalls, 1);
      expect(writeCalls, 1);

      inReconnect = true;
      final reconnectFuture = player.debugTriggerReconnect(
        'drop',
        onOpen: () async {
          reconnectOpenCount += 1;
        },
      );
      // 通过 Completer 精确等待重连完成第 1 次 DNS 并进入真实队列挂起
      await queueEntered.future;
      expect(dnsCalls, 2);
      expect(writeCalls, 2);
      expect(reconnectOpenCount, 0);

      // 队列挂起期间快速双切换：直连 → 代理 → 直连（代理代次连续递增两次，但落回直连）
      NetworkProxyRuntime.apply(proxy);
      NetworkProxyRuntime.apply(direct);

      // 放行旧队列：必须判定旧 DNS 代次失效并发起最新 DNS 查询，精确等到进入最新 DNS 时断言尚未调用 open()
      holdQueue.complete(true);
      await latestDnsEntered.future;
      expect(dnsCalls, 3);
      expect(reconnectOpenCount, 0);

      // 最新 DNS 返回内网 IP：Fail-Closed 拦截，禁止播放且重试封顶
      holdLatestDns.complete([InternetAddress('10.0.0.8')]);
      await reconnectFuture;

      expect(reconnectOpenCount, 0);
      expect(player.hasPlaybackError, isTrue);
      expect(player.statusText, contains('重连已拦截'));
      expect(player.retryCountForTest, 3);
    });

    test('R7-02: 同样队列挂起期间直连→代理→直连，最新DNS返回合法公网IP必重查DNS并正常恢复播放', () async {
      const direct = NetworkProxySettings(mode: NetworkProxyMode.off);
      const proxy = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7890,
      );

      final queueEntered = Completer<void>();
      final holdQueue = Completer<bool>();
      final latestDnsEntered = Completer<void>();
      final holdLatestDns = Completer<List<InternetAddress>>();
      var dnsCalls = 0;
      var writeCalls = 0;
      var reconnectOpenCount = 0;
      var inReconnect = false;

      final player = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) {
          dnsCalls += 1;
          if (!inReconnect || dnsCalls == 2) {
            return Future<List<InternetAddress>>.value(
              [InternetAddress('93.184.216.34')],
            );
          }
          if (!latestDnsEntered.isCompleted) {
            latestDnsEntered.complete();
          }
          return holdLatestDns.future;
        },
        nativeProxyWriteHookForTest: (_, _) {
          writeCalls += 1;
          if (inReconnect && writeCalls == 2) {
            if (!queueEntered.isCompleted) {
              queueEntered.complete();
            }
            return holdQueue.future;
          }
          return Future<bool>.value(true);
        },
      );
      addTearDown(player.disposeOnce);

      NetworkProxyRuntime.apply(direct);
      expect(
        await player.openRemoteStream(
          'https://r7-double-ok.example.com/live.m3u8',
          title: '双切换放行测试',
          allowLan: false,
        ),
        isTrue,
      );

      inReconnect = true;
      final reconnectFuture = player.debugTriggerReconnect(
        'drop',
        onOpen: () async {
          reconnectOpenCount += 1;
        },
      );
      await queueEntered.future;
      expect(dnsCalls, 2);
      expect(writeCalls, 2);

      // 快速双切换：直连 → 代理 → 直连
      NetworkProxyRuntime.apply(proxy);
      NetworkProxyRuntime.apply(direct);

      holdQueue.complete(true);
      await latestDnsEntered.future;
      expect(dnsCalls, 3);
      expect(reconnectOpenCount, 0);

      // 最新 DNS 返回合法公网 IP：通过安全校验并正常恢复 open()
      holdLatestDns.complete([InternetAddress('93.184.216.35')]);
      await reconnectFuture;

      expect(reconnectOpenCount, 1);
      expect(player.isRetryingForTest, isFalse);
    });

    test('R7-03: 重连期间切换合法代理，完整恢复90秒非零进度、1.5倍速与外挂字幕X', () async {
      const proxyA = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7890,
      );
      const proxyB = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7891,
      );

      final player = AppPlayerController(
        enableNativePlayer: false,
        requireExternalTrackSyncForTest: true,
        externalSyncTimeout: const Duration(milliseconds: 250),
        nativeProxyWriteHookForTest: (_, _) async => true,
      );
      addTearDown(player.disposeOnce);

      NetworkProxyRuntime.apply(proxyA);
      expect(
        await player.openRemoteStream(
          'https://example.com/r7-restore-90s.m3u8',
          title: '进度恢复测试',
          rate: 1.5,
          allowLan: false,
        ),
        isTrue,
      );
      // 设定真实非零播放进度 90 秒 / 总时长 10 分钟，并确认外挂字幕 X
      player.debugEmitProgress(
        const Duration(seconds: 90),
        const Duration(minutes: 10),
      );
      final loadX = player.loadExternalSubtitleData(
        'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n外挂X\n',
        title: '外挂X',
      );
      player.debugHandleNativeTracks([SubtitleTrack('10', '外挂X', 'und')]);
      expect(await loadX, isTrue);

      final restored = <({double rate, Duration? seek})>[];
      await player.debugTriggerReconnect(
        'socket drop',
        onOpen: () async {
          NetworkProxyRuntime.apply(proxyB);
        },
        onPostReconnectRestore: (rate, seek) {
          restored.add((rate: rate, seek: seek));
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      player.debugHandleNativeTracks([SubtitleTrack('44', '外挂X', 'und')]);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(player.appliedProxyUrl, 'http://127.0.0.1:7891');
      expect(restored.length, 1);
      expect(restored.single.rate, 1.5);
      expect(restored.single.seek, const Duration(seconds: 90));
      expect(player.externalSubtitleTitle, '外挂X');
      expect(player.selectedSubtitle.id, '44');
    });

    test('R7-04: 重连期间DNS拦截与代理写入失败均停播、零恢复且retryCount封顶为3，新剧集正常重置为0', () async {
      const proxyA = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7890,
      );
      const proxyB = NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: '127.0.0.1',
        port: 7891,
      );
      const direct = NetworkProxySettings(mode: NetworkProxyMode.off);

      // 场景 A：重连 open() 期间切回直连触发 DNS 拦截 -> 停播、零恢复、retryCount==3 -> 起播新剧集重置为 0
      final playerDns = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) async => [InternetAddress('10.0.0.9')],
        nativeProxyWriteHookForTest: (_, _) async => true,
      );
      addTearDown(playerDns.disposeOnce);

      NetworkProxyRuntime.apply(proxyA);
      expect(
        await playerDns.openRemoteStream(
          'https://lan-r7.example.com/ep1.m3u8',
          title: 'DNS拦截封顶测试',
          rate: 1.5,
          allowLan: false,
        ),
        isTrue,
      );
      playerDns.debugEmitProgress(
        const Duration(seconds: 90),
        const Duration(minutes: 10),
      );
      var dnsRestoreCalled = false;
      await playerDns.debugTriggerReconnect(
        'drop',
        onOpen: () async {
          NetworkProxyRuntime.apply(direct);
        },
        onPostReconnectRestore: (_, _) => dnsRestoreCalled = true,
      );
      expect(dnsRestoreCalled, isFalse);
      expect(playerDns.isPlaying, isFalse);
      expect(playerDns.hasActiveMedia, isFalse);
      expect(playerDns.retryCountForTest, 3);

      // 起播新剧集（合法代理）后 _retryCount 必须正常重置为 0
      NetworkProxyRuntime.apply(proxyA);
      expect(
        await playerDns.openRemoteStream(
          'https://pub-r7.example.com/ep2.m3u8',
          title: '新剧集',
          allowLan: false,
        ),
        isTrue,
      );
      expect(playerDns.retryCountForTest, 0);

      // 场景 B：重连 open() 期间切代理写入失败 -> 停播、零恢复、retryCount==3 -> 新剧集重置为 0
      var failProxyWrite = false;
      final playerFail = AppPlayerController(
        enableNativePlayer: false,
        nativeProxyWriteHookForTest: (_, _) async => !failProxyWrite,
      );
      addTearDown(playerFail.disposeOnce);

      NetworkProxyRuntime.apply(proxyA);
      expect(
        await playerFail.openRemoteStream(
          'https://pub-r7-fail.example.com/ep1.m3u8',
          title: '代理写失败封顶测试',
          allowLan: false,
        ),
        isTrue,
      );
      var failRestoreCalled = false;
      await playerFail.debugTriggerReconnect(
        'drop',
        onOpen: () async {
          failProxyWrite = true;
          NetworkProxyRuntime.apply(proxyB);
        },
        onPostReconnectRestore: (_, _) => failRestoreCalled = true,
      );
      expect(failRestoreCalled, isFalse);
      expect(playerFail.isPlaying, isFalse);
      expect(playerFail.hasPlaybackError, isTrue);
      expect(playerFail.retryCountForTest, 3);

      failProxyWrite = false;
      expect(
        await playerFail.openRemoteStream(
          'https://pub-r7-fail.example.com/ep2.m3u8',
          title: '恢复新剧集',
          allowLan: false,
        ),
        isTrue,
      );
      expect(playerFail.retryCountForTest, 0);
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
    bool Function()? allowLanProvider,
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
    bool Function()? allowLanProvider,
    Duration? timeout,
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

class _AllowLanSpyVodService extends VodService {
  _AllowLanSpyVodService(this.onCall);
  final void Function(VideoSource source, bool allowLan) onCall;

  @override
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    Duration? timeout,
  }) async {
    onCall(source, allowLan);
    return const VodPageResult(
      page: 1,
      pageCount: 1,
      limit: 20,
      total: 0,
      categories: [],
      items: [],
    );
  }
}

class _PagedTimeoutVodService extends VodService {
  _PagedTimeoutVodService(this.calledPages);
  final List<String> calledPages;

  @override
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    Duration? timeout,
  }) async {
    calledPages.add('${source.id}:$page');
    if (source.id == 'a' && page == 2) {
      throw TimeoutException('mock timeout');
    }
    return VodPageResult(
      page: page,
      pageCount: source.id == 'a' ? 3 : 1,
      limit: 20,
      total: source.id == 'a' ? 60 : 10,
      categories: const [],
      items: [
        VodSummary(
          id: '${source.id}_p$page',
          name: '三体',
          typeId: '1',
        ),
      ],
    );
  }
}

class _FixedDetailVodService extends VodService {
  _FixedDetailVodService(this.detail);
  final VodDetail detail;

  @override
  Future<VodDetail> fetchDetail(
    VideoSource source,
    VodSummary summary, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async =>
      detail;
}

class _RaceReadDuringCheckVodService extends VodService {
  _RaceReadDuringCheckVodService(this.follows);
  final FollowRepository follows;

  @override
  Future<VodDetail> fetchDetail(
    VideoSource source,
    VodSummary summary, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async {
    // 模拟检查请求在途期间，用户打开详情页并同步了最新的 3 集已读基线。
    await follows.syncSeenSnapshot(
      FollowEntry(
        sourceId: source.id,
        sourceName: source.name,
        vodId: summary.id,
        vodName: '竞态剧',
        knownEpisodeCount: 3,
        latestEpisodeTitle: '第03集',
        latestEpisodeId: 'ep3',
        hasUpdate: false,
        addedAt: DateTime.utc(2026, 12, 28),
      ),
    );
    // 而后台旧检查返回了落后的 2 集数据且备注仍带「全12集」。
    return const VodDetail(
      id: 'v_race',
      name: '竞态剧',
      typeId: '1',
      remarks: '全12集',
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
          ],
        ),
      ],
    );
  }
}
