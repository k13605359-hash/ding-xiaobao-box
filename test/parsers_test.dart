import 'package:ding_xiaobao_box/data/models/m3u_models.dart';
import 'package:ding_xiaobao_box/data/parsers/m3u_parser.dart';
import 'package:ding_xiaobao_box/data/parsers/standard_vod_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('StandardVodParser · docs/m2-prep-brief.md §2.1 脏数据 JSON 样例', () {
    const dirtyJson = '''
\uFEFF{
  "code": "1",
  "msg": "数据列表",
  "page": "1",
  "pagecount": 1,
  "limit": 20,
  "total": "1",
  "list": [
    {
      "vod_id": "1001",
      "vod_name": "示例影片",
      "vod_pic": "https://example.com/pic/1001.jpg",
      "vod_content": "<p><script>alert(1)</script>正文</p>",
      "vod_play_from": "lineA\$\$\$lineB\$\$\$lineC",
      "vod_play_url": "第01集\$https://example.com/a/01.m3u8\\n第02集\$https://example.com/a/02.m3u8\\nhttps://example.com/a/03.m3u8#\$\$\$https://example.com/play/1001-1.html#https://example.com/play/1001-2.html\$\$\$第01集\$https://example.com/c/01.mp4#第02集\$https://example.com/c/02.mp4#"
    }
  ]
}
''';

    test('正确解析全部 7 项脏数据边界', () {
      final result = StandardVodParser.parseResponse(dirtyJson);
      expect(result.page, 1);
      expect(result.pageCount, 1);
      expect(result.limit, 20);
      expect(result.total, 1);
      expect(result.items, hasLength(1));

      final summary = result.items.first;
      expect(summary.id, '1001');
      expect(summary.name, '示例影片');

      final detail = result.detailsById['1001'];
      expect(detail, isNotNull);
      expect(detail!.content, '正文');
      expect(detail.content, isNot(contains('<script>')));
      expect(detail.content, isNot(contains('alert(1)')));

      expect(detail.playSources, hasLength(3));

      // lineA: 换行分隔 + 末尾多余 # + 第 3 集缺标题补齐。
      final lineA = detail.playSources[0];
      expect(lineA.name, 'lineA');
      expect(lineA.episodes, hasLength(3));
      expect(lineA.episodes[0].title, '第01集');
      expect(lineA.episodes[1].title, '第02集');
      expect(lineA.episodes[2].title, '第3集');
      expect(lineA.episodes[2].url, 'https://example.com/a/03.m3u8');
      expect(lineA.hasPlayableEpisodes, isTrue);

      // lineB: 整条线路都是 .html 非直链。
      final lineB = detail.playSources[1];
      expect(lineB.name, 'lineB');
      expect(lineB.episodes, hasLength(2));
      expect(lineB.isNonDirectLine, isTrue);
      expect(lineB.hasPlayableEpisodes, isFalse);

      // lineC: 末尾多余 #。
      final lineC = detail.playSources[2];
      expect(lineC.name, 'lineC');
      expect(lineC.episodes, hasLength(2));
      expect(lineC.hasPlayableEpisodes, isTrue);
    });

    test('buildRequestUri 对自带参数的基准地址不产生双问号', () {
      final uri = StandardVodParser.buildRequestUri(
        'https://example.com/api.php/provide/vod?provide=vod',
        {'ac': 'detail', 'ids': '1001'},
      );
      final text = uri.toString();
      expect('?'.allMatches(text).length, 1);
      expect(uri.queryParameters['provide'], 'vod');
      expect(uri.queryParameters['ac'], 'detail');
      expect(uri.queryParameters['ids'], '1001');
    });

    test('单集无 \$ 默认标题为正片，并剔除尾部多余 \$tag 与危险协议', () {
      final sources = StandardVodParser.parsePlaySources(
        playFromRaw: '',
        playUrlRaw:
            r'https://example.com/movie.mp4$extraTag$$$第1集$file:///etc/passwd#第2集$https://example.com/ok.m3u8',
      );
      expect(sources, hasLength(2));
      expect(sources[0].name, '线路 1');
      expect(sources[0].episodes.single.title, '正片');
      expect(sources[0].episodes.single.url, 'https://example.com/movie.mp4');

      expect(sources[1].name, '线路 2');
      expect(sources[1].episodes, hasLength(1));
      expect(sources[1].episodes.single.url, 'https://example.com/ok.m3u8');
    });
  });

  group('M3uParser · docs/m2-prep-brief.md §2.2 双模式 M3U/M3U8 样例', () {
    test('① 多条目频道列表（含注释、请求头拆分与空标题兜底）', () {
      const playlist = '''
\uFEFF#EXTM3U x-tvg-url="https://example.com/epg.xml"

#EXTINF:-1 tvg-id="demo1" tvg-name="示例一台" tvg-logo="https://example.com/logo/1.png" group-title="央视频道",示例一台
https://example.com/live/demo1.m3u8

# 这是一行注释
#EXTINF:-1 tvg-logo="https://example.com/logo/2.png" group-title="卫视频道",示例二台
https://example.com/live/demo2.m3u8|User-Agent=DemoUA&Referer=https://example.com/
#EXTINF:-1 group-title="卫视频道",
https://example.com/live/demo3.m3u8
''';

      final parsed = M3uParser.parse(playlist);
      expect(parsed.documentType, M3uDocumentType.playlist);
      expect(parsed.channels, hasLength(3));
      expect(parsed.groups, ['央视频道', '卫视频道']);

      expect(parsed.channels[0].title, '示例一台');
      expect(parsed.channels[0].groupTitle, '央视频道');
      expect(parsed.channels[0].logoUrl, 'https://example.com/logo/1.png');

      expect(parsed.channels[1].title, '示例二台');
      expect(parsed.channels[1].url, 'https://example.com/live/demo2.m3u8');
      expect(parsed.channels[1].httpHeaders['User-Agent'], 'DemoUA');
      expect(
        parsed.channels[1].httpHeaders['Referer'],
        'https://example.com/',
      );

      expect(parsed.channels[2].title, 'demo3');
      expect(parsed.channels[2].groupTitle, '卫视频道');
    });

    test('② 独立单流 HLS 识别为 singleStream，且相对分片按目录解析', () {
      const hls = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:6
#EXT-X-MEDIA-SEQUENCE:0
#EXTINF:6.000,
seg0.ts
#EXTINF:6.000,
seg1.ts
#EXT-X-ENDLIST
''';

      final parsed = M3uParser.parse(
        hls,
        sourceUrl: 'https://example.com/hls/movie/index.m3u8',
      );
      expect(parsed.documentType, M3uDocumentType.singleStream);
      expect(parsed.channels, hasLength(1));
      expect(
        parsed.channels.single.url,
        'https://example.com/hls/movie/index.m3u8',
      );
      expect(
        M3uParser.resolveSegmentUri(
          'https://example.com/hls/movie/index.m3u8',
          'seg0.ts',
        ),
        'https://example.com/hls/movie/seg0.ts',
      );
    });

    test('③ 相对 tvg-logo 按 sourceUrl 正确补全，无基准时安全置空', () {
      const playlist = '''
#EXTM3U
#EXTINF:-1 tvg-logo="logos/ch1.png" group-title="测试",频道一
https://example.com/live/1.m3u8
''';

      final withBase = M3uParser.parse(
        playlist,
        sourceUrl: 'https://example.com/iptv/list.m3u',
      );
      expect(
        withBase.channels.single.logoUrl,
        'https://example.com/iptv/logos/ch1.png',
      );

      final withoutBase = M3uParser.parse(playlist);
      expect(withoutBase.channels.single.logoUrl, isEmpty);
    });

    test('④ M4 P2：M3uParser 与 StandardVodParser 仅保留 http/https 封面与台标', () {
      const evilLogoM3u = '''
#EXTM3U
#EXTINF:-1 tvg-logo="file:///C:/Windows/win.ini" group-title="测试",频道A
https://example.com/live/a.m3u8
#EXTINF:-1 tvg-logo="javascript:alert(1)" group-title="测试",频道B
https://example.com/live/b.m3u8
#EXTINF:-1 tvg-logo="logos/c.png" group-title="测试",频道C
https://example.com/live/c.m3u8
''';
      final parsedFromFileBase = M3uParser.parse(
        evilLogoM3u,
        sourceUrl: 'file:///C:/iptv/list.m3u',
      );
      expect(parsedFromFileBase.channels[0].logoUrl, isEmpty);
      expect(parsedFromFileBase.channels[1].logoUrl, isEmpty);
      expect(parsedFromFileBase.channels[2].logoUrl, isEmpty);

      const evilPicJson = '''
{
  "code": 1,
  "page": 1,
  "pagecount": 1,
  "limit": 20,
  "total": 2,
  "list": [
    {"vod_id": "1", "vod_name": "危险封面", "vod_pic": "file:///etc/passwd"},
    {"vod_id": "2", "vod_name": "正常封面", "vod_pic": "https://example.com/ok.webp"}
  ]
}
''';
      final vodRes = StandardVodParser.parseResponse(evilPicJson);
      expect(vodRes.items[0].pic, isEmpty);
      expect(vodRes.items[1].pic, 'https://example.com/ok.webp');
    });
  });
}
