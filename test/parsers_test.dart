import 'dart:convert';
import 'dart:typed_data';

import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/parsers/media_identity.dart';
import 'package:ding_xiaobao_box/data/parsers/standard_vod_parser.dart';
import 'package:ding_xiaobao_box/data/parsers/subscription_parser.dart';
import 'package:flutter_test/flutter_test.dart';

String _encodeBase58(String text) {
  const alphabet = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';
  final bytes = Uint8List.fromList(utf8.encode(text));
  var leadingZeros = 0;
  while (leadingZeros < bytes.length && bytes[leadingZeros] == 0) {
    leadingZeros += 1;
  }
  var value = BigInt.zero;
  for (final b in bytes) {
    value = (value << 8) + BigInt.from(b);
  }
  final chars = <String>[];
  final fiftyEight = BigInt.from(58);
  while (value > BigInt.zero) {
    final rem = (value % fiftyEight).toInt();
    chars.add(alphabet[rem]);
    value = value ~/ fiftyEight;
  }
  return '${'1' * leadingZeros}${chars.reversed.join()}';
}

void main() {
  group('StandardVodParser · 脏数据、封面补全与稳定 resumeId', () {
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

      final lineA = detail.playSources[0];
      expect(lineA.name, 'lineA');
      expect(lineA.episodes, hasLength(3));
      expect(lineA.episodes[0].title, '第01集');
      expect(lineA.episodes[0].resumeId, startsWith('ep_'));
      expect(lineA.episodes[1].title, '第02集');
      expect(lineA.episodes[2].title, '第3集');
      expect(lineA.episodes[2].url, 'https://example.com/a/03.m3u8');
      expect(lineA.hasPlayableEpisodes, isTrue);

      final lineB = detail.playSources[1];
      expect(lineB.name, 'lineB');
      expect(lineB.episodes, hasLength(2));
      expect(lineB.isNonDirectLine, isTrue);
      expect(lineB.hasPlayableEpisodes, isFalse);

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

    test('按 baseUri 自动补全相对路径、// 与 mac:// 封面，并拒绝危险协议封面', () {
      const picJson = '''
{
  "code": 1,
  "page": 1,
  "pagecount": 1,
  "limit": 20,
  "total": 6,
  "list": [
    {"vod_id": "1", "vod_name": "危险文件", "vod_pic": "file:///etc/passwd"},
    {"vod_id": "2", "vod_name": "危险脚本", "vod_pic": "javascript:alert(1)"},
    {"vod_id": "3", "vod_name": "无协议头", "vod_pic": "//img.example.com/3.jpg"},
    {"vod_id": "4", "vod_name": "mac协议", "vod_pic": "mac://cdn.example.com/4.webp"},
    {"vod_id": "5", "vod_name": "相对路径", "vod_pic": "/upload/vod/5.png"},
    {"vod_id": "6", "vod_name": "正常封面", "vod_pic": "https://example.com/ok.webp"}
  ]
}
''';
      final res = StandardVodParser.parseResponse(
        picJson,
        baseUri: Uri.parse('https://api.example.com/api.php/provide/vod'),
      );
      expect(res.items[0].pic, isEmpty);
      expect(res.items[1].pic, isEmpty);
      expect(res.items[2].pic, 'https://img.example.com/3.jpg');
      expect(res.items[3].pic, 'https://cdn.example.com/4.webp');
      expect(res.items[4].pic, 'https://api.example.com/upload/vod/5.png');
      expect(res.items[5].pic, 'https://example.com/ok.webp');
    });

    test('mediaIdentity 忽略动态 CDN 过期时间戳与鉴权签名参数', () {
      final idA = mediaIdentity(
        'ep',
        ['线路1', '第01集'],
        uri: Uri.parse(
          'https://cdn.example.com/v/1.m3u8?vid=42&txTime=65A1B2&sign=aaa&expires=1700000100&wsTime=111',
        ),
      );
      final idB = mediaIdentity(
        'ep',
        ['线路1', '第01集'],
        uri: Uri.parse(
          'https://cdn.example.com/v/1.m3u8?vid=42&txTime=65C3D4&sign=bbb&expires=1700009999&wsTime=222',
        ),
      );
      final idDifferent = mediaIdentity(
        'ep',
        ['线路1', '第01集'],
        uri: Uri.parse('https://cdn.example.com/v/1.m3u8?vid=99'),
      );
      expect(idA, idB);
      expect(idA, isNot(idDifferent));
    });

    test('P1-3：未提供集名自动生成「第 N 集」时，删除前序剧集重排不改变原剧集 resumeId', () {
      final before = StandardVodParser.parsePlaySources(
        playFromRaw: '线路A',
        playUrlRaw:
            'https://cdn.example.com/a.m3u8#https://cdn.example.com/b.m3u8#https://cdn.example.com/c.m3u8',
      ).single;
      final after = StandardVodParser.parsePlaySources(
        playFromRaw: '线路A',
        playUrlRaw:
            'https://cdn.example.com/a.m3u8#https://cdn.example.com/c.m3u8',
      ).single;
      expect(before.episodes[2].title, '第3集');
      expect(after.episodes[1].title, '第2集');
      expect(after.episodes[1].resumeId, before.episodes[2].resumeId);
    });
  });

  group('SubscriptionParser · MoonTV / TVBox 批量 JSON / Base64 / Base58 订阅解析', () {
    test('解析 MoonTV api_site 明文 JSON，自动去重并标记已存在源', () {
      const moonJson = '''
{
  "api_site": {
    "demo1": {"name": "示例资源一", "api": "https://a.example.com/api.php/provide/vod"},
    "demo2": {"name": "示例资源二", "api": "https://b.example.com/api.php/provide/vod/"},
    "dup": {"name": "重复站点", "api": "https://b.example.com/api.php/provide/vod"},
    "evil": {"name": "恶意源", "api": "http://127.0.0.1/api.php/provide/vod"}
  }
}
''';
      final result = SubscriptionParser.parse(
        moonJson,
        allowLan: false,
        existingUrlKeys: {
          VideoSource.normalizedUrlKey('https://a.example.com/api.php/provide/vod'),
        },
      );
      expect(result.formatLabel, contains('MoonTV'));
      expect(result.candidates, hasLength(2));
      expect(result.candidates[0].name, '示例资源一');
      expect(result.candidates[0].alreadyExists, isTrue);
      expect(result.candidates[1].name, '示例资源二');
      expect(result.candidates[1].alreadyExists, isFalse);
      expect(result.skippedDuplicate, 1);
      expect(result.skippedUnsafe, 1);
    });

    test('解析带 // 注释与尾逗号的 TVBox sites：只保留 type:1 标准接口，自动跳过 JS/JAR/XML 插件', () {
      const tvboxJson = '''
{
  // 这是 TVBox 常见单行注释
  "sites": [
    {"key": "ok1", "name": "标准站A", "type": 1, "api": "https://vod1.example.com/api.php/provide/vod"},
    {"key": "ok2", "name": "标准站B", "type": "1", "api": "https://vod2.example.com/api.php/provide/vod"},
    {"key": "jar_spider", "name": "JAR爬虫", "type": 3, "api": "csp_DemoSpider"},
    {"key": "js_plugin", "name": "JS脚本", "type": 3, "api": "https://cdn.example.com/drpy.js"},
    {"key": "xml_old", "name": "旧XML站", "type": 0, "api": "https://xml.example.com/api.php/provide/vod/at/xml"},
    {"key": "lan_api", "name": "内网测试站", "type": 1, "api": "http://192.168.1.10/api.php/provide/vod"},
  ]
}
''';
      final strictRes = SubscriptionParser.parse(tvboxJson, allowLan: false);
      expect(strictRes.formatLabel, contains('TVBox'));
      expect(strictRes.candidates.map((e) => e.name), ['标准站A', '标准站B']);
      expect(strictRes.skippedNonStandard, 3);
      expect(strictRes.skippedUnsafe, 1);

      final lanRes = SubscriptionParser.parse(tvboxJson, allowLan: true);
      expect(lanRes.candidates, hasLength(3));
    });

    test('自动识别 Base64 / Base64URL 与 Base58 编码封装', () {
      const inner = '{"api_site":{"s1":{"name":"编码站","api":"https://enc.example.com/api.php/provide/vod"}}}';

      final b64 = 'base64://${base64Url.encode(utf8.encode(inner)).replaceAll('=', '')}';
      final b64Res = SubscriptionParser.parse(b64, allowLan: false);
      expect(b64Res.formatLabel, contains('Base64'));
      expect(b64Res.candidates.single.name, '编码站');

      final b58 = 'base58://${_encodeBase58(inner)}';
      final b58Res = SubscriptionParser.parse(b58, allowLan: false);
      expect(b58Res.formatLabel, contains('Base58'));
      expect(b58Res.candidates.single.url, 'https://enc.example.com/api.php/provide/vod');

      // 显式超长 base58:// 给出明确上限提示。
      final hugeB58 = 'base58://${'2' * (64 * 1024 + 10)}';
      expect(
        () => SubscriptionParser.parse(hugeB58, allowLan: false),
        throwsA(
          predicate<SubscriptionParseException>(
            (e) => e.message.contains('Base58 订阅过长'),
          ),
        ),
      );
    });

    test('误贴单个 MacCMS 影片列表 JSON 时给出明确白话提示', () {
      const singleVodResp = '{"code":1,"page":1,"list":[{"vod_id":1,"vod_name":"测试"}]}';
      expect(
        () => SubscriptionParser.parse(singleVodResp, allowLan: false),
        throwsA(
          predicate<SubscriptionParseException>(
            (e) => e.message.contains('单个视频源'),
          ),
        ),
      );
    });
  });
}
