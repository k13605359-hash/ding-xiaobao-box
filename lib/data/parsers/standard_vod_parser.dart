import 'dart:convert';

import '../../core/security/html_sanitizer.dart';
import '../../core/security/security_guard.dart';
import '../models/vod_models.dart';
import 'media_identity.dart';

/// 标准影视 JSON 解析异常（面向用户白话提示）。
class VodParseException implements Exception {
  const VodParseException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 通用标准分页影视目录 JSON 解析器（遵循 docs/protocol-v1.md）。
abstract final class StandardVodParser {
  static final RegExp _episodeSplitRegex = RegExp(r'#|\r\n|\n|\r');

  /// 使用 Uri.replace 合并查询参数，避免自带 `?provide=vod` 的基准地址出现双问号。
  static Uri buildRequestUri(String baseUrl, Map<String, String> params) {
    final baseUri = Uri.parse(baseUrl.trim());
    final merged = <String, String>{
      ...baseUri.queryParameters,
      ...params,
    };
    return baseUri.replace(queryParameters: merged);
  }

  /// 解析标准分页 JSON 响应文本（宽松容错 UTF-8 BOM、int/string 混用与相对封面路径补全）。
  static VodPageResult parseResponse(String rawBody, {Uri? baseUri}) {
    var body = rawBody;
    if (body.startsWith('\uFEFF')) {
      body = body.substring(1);
    }
    body = body.trim();
    if (body.isEmpty) {
      throw const VodParseException('接口返回为空，请检查源地址是否有效。');
    }

    dynamic decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {
      throw const VodParseException('接口返回内容不是合法的 JSON 格式。');
    }

    if (decoded is! Map) {
      throw const VodParseException('接口返回结构不符合标准（顶层应为 JSON 对象）。');
    }

    final map = Map<String, dynamic>.from(decoded);
    final codeStr = map['code']?.toString().trim() ?? '';
    if (codeStr != '1') {
      final msg = map['msg']?.toString().trim() ?? '';
      throw VodParseException(
        msg.isNotEmpty ? '接口返回业务异常：$msg' : '接口返回业务失败（code=$codeStr）。',
      );
    }

    final page = _parseInt(map['page'], fallback: 1);
    final pageCount = _parseInt(map['pagecount'], fallback: 1);
    final limit = _parseInt(map['limit'], fallback: 20);
    final total = _parseInt(map['total'], fallback: 0);

    final categories = <VodCategory>[];
    final rawClass = map['class'];
    if (rawClass is List) {
      for (final entry in rawClass) {
        if (entry is! Map) continue;
        final c = Map<String, dynamic>.from(entry);
        final id = c['type_id']?.toString().trim() ?? '';
        final name = c['type_name']?.toString().trim() ?? '';
        if (id.isEmpty || name.isEmpty) continue;
        final pid = c['type_pid']?.toString().trim() ?? '0';
        categories.add(
          VodCategory(
            id: id,
            name: name,
            parentId: pid.isEmpty ? '0' : pid,
          ),
        );
      }
    }

    final items = <VodSummary>[];
    final detailsById = <String, VodDetail>{};
    final rawList = map['list'];
    if (rawList is List) {
      for (final entry in rawList) {
        if (entry is! Map) continue;
        final m = Map<String, dynamic>.from(entry);
        final id = m['vod_id']?.toString().trim() ?? '';
        final name = m['vod_name']?.toString().trim() ?? '';
        if (id.isEmpty || name.isEmpty) continue;

        final typeId = m['type_id']?.toString().trim() ?? '';
        final typeName = m['type_name']?.toString().trim() ?? '';
        final pic = SecurityGuard.resolveHttpImageUrl(
          m['vod_pic']?.toString(),
          baseUri: baseUri,
        );
        final remarks = m['vod_remarks']?.toString().trim() ?? '';
        final time = m['vod_time']?.toString().trim() ?? '';
        final playFrom = m['vod_play_from']?.toString() ?? '';
        final vodEn = m['vod_en']?.toString().trim() ?? '';
        final rawHits = _parseInt(m['vod_hits'], fallback: 0);
        final vodHits = rawHits > 0 ? rawHits : 0;
        final vodScore = _parseScore(m['vod_score'], m['vod_douban_score']);
        final vodYear = m['vod_year']?.toString().trim() ?? '';
        final vodArea = m['vod_area']?.toString().trim() ?? '';

        items.add(
          VodSummary(
            id: id,
            name: name,
            typeId: typeId,
            typeName: typeName,
            pic: pic,
            remarks: remarks,
            time: time,
            playFrom: playFrom,
            vodEn: vodEn,
            vodHits: vodHits,
            vodScore: vodScore,
            vodYear: vodYear,
            vodArea: vodArea,
          ),
        );

        final playUrlRaw = m['vod_play_url']?.toString();
        final hasDetailFields =
            (playUrlRaw != null && playUrlRaw.trim().isNotEmpty) ||
                m.containsKey('vod_content') ||
                m.containsKey('vod_blurb') ||
                m.containsKey('vod_actor') ||
                m.containsKey('vod_director');

        if (hasDetailFields) {
          final playSources = parsePlaySources(
            playFromRaw: playFrom,
            playUrlRaw: playUrlRaw,
          );
          detailsById[id] = VodDetail(
            id: id,
            name: name,
            typeId: typeId,
            typeName: typeName,
            pic: pic,
            remarks: remarks,
            time: time,
            playFrom: playFrom,
            vodEn: vodEn,
            blurb: HtmlSanitizer.toPlainText(m['vod_blurb']?.toString()),
            content: HtmlSanitizer.toPlainText(m['vod_content']?.toString()),
            year: m['vod_year']?.toString().trim() ?? '',
            area: m['vod_area']?.toString().trim() ?? '',
            lang: m['vod_lang']?.toString().trim() ?? '',
            actor: m['vod_actor']?.toString().trim() ?? '',
            director: m['vod_director']?.toString().trim() ?? '',
            playSources: playSources,
          );
        }
      }
    }

    return VodPageResult(
      page: page < 1 ? 1 : page,
      pageCount: pageCount < 1 ? 1 : pageCount,
      limit: limit < 1 ? 20 : limit,
      total: total < 0 ? 0 : total,
      categories: categories,
      items: items,
      detailsById: detailsById,
    );
  }

  /// 按 `$$$`（线路）→ `#` 或换行（剧集）→ 首个 `$`（标题与地址）拆解多线路选集。
  static List<PlaySource> parsePlaySources({
    required String? playFromRaw,
    required String? playUrlRaw,
  }) {
    if (playUrlRaw == null || playUrlRaw.trim().isEmpty) {
      return const [];
    }

    final fromBlocks = (playFromRaw ?? '').split(r'$$$');
    final urlBlocks = playUrlRaw.split(r'$$$');
    final sources = <PlaySource>[];

    for (var i = 0; i < urlBlocks.length; i++) {
      final rawBlock = urlBlocks[i].trim();
      if (rawBlock.isEmpty) {
        continue;
      }

      final rawName = i < fromBlocks.length ? fromBlocks[i].trim() : '';
      final lineName = rawName.isNotEmpty ? rawName : '线路 ${i + 1}';

      final rawEntries = rawBlock
          .split(_episodeSplitRegex)
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);

      final episodes = <PlayEpisode>[];
      for (var j = 0; j < rawEntries.length; j++) {
        final entry = rawEntries[j];
        final epNum = j + 1;
        final dollarIdx = entry.indexOf(r'$');

        String title;
        String identityTitle = '';
        String urlPart;
        if (dollarIdx != -1) {
          final beforeDollar = entry.substring(0, dollarIdx).trim();
          final afterDollar = entry.substring(dollarIdx + 1).trim();
          final lowerBefore = beforeDollar.toLowerCase();
          // 兼容单集省略标题但尾部附带 `$tag` 的写法：`https://.../a.mp4$extraTag`。
          if (lowerBefore.startsWith('http://') ||
              lowerBefore.startsWith('https://')) {
            urlPart = beforeDollar;
            title = rawEntries.length == 1 ? '正片' : '第$epNum集';
          } else {
            identityTitle = beforeDollar;
            title = beforeDollar.isNotEmpty ? beforeDollar : '第$epNum集';
            urlPart = afterDollar;
            // 若 URL 尾部混入多余 `$xxx` 标识，只取前半部分地址。
            final extraDollar = urlPart.indexOf(r'$');
            if (extraDollar != -1) {
              urlPart = urlPart.substring(0, extraDollar).trim();
            }
          }
        } else {
          urlPart = entry;
          title = rawEntries.length == 1 ? '正片' : '第$epNum集';
        }

        if (urlPart.isEmpty) {
          continue;
        }

        final extracted = StreamUrlExtractor.extract(urlPart);
        final cleanUrl = extracted.url;
        final uri = Uri.tryParse(cleanUrl);
        if (uri == null || !uri.hasScheme) {
          continue;
        }
        final scheme = uri.scheme.toLowerCase();
        // 严格剔除非 http/https 协议，绝不让 file://、javascript: 等危险地址进入选集。
        if (scheme != 'http' && scheme != 'https') {
          continue;
        }

        final isDirect = SecurityGuard.isDirectPlayableStreamUrl(cleanUrl);
        episodes.add(
          PlayEpisode(
            title: title,
            url: cleanUrl,
            isDirectStream: isDirect,
            // 仅将源显式给出的集名纳入稳定标识，避免自动生成的「第N集」在删集重排后失配。
            resumeId: mediaIdentity('ep', [lineName, identityTitle], uri: uri),
            httpHeaders: extracted.headers,
            blockReason: isDirect ? null : '非标准直链，暂不支持播放',
          ),
        );
      }

      if (episodes.isNotEmpty) {
        sources.add(PlaySource(name: lineName, episodes: episodes));
      }
    }

    return sources;
  }

  static double _parseScore(dynamic primary, dynamic secondary) {
    final first = _tryPositiveDouble(primary);
    if (first > 0) return first;
    return _tryPositiveDouble(secondary);
  }

  static double _tryPositiveDouble(dynamic raw) {
    if (raw is num) {
      final v = raw.toDouble();
      return (v.isFinite && v > 0) ? v : 0.0;
    }
    if (raw is String) {
      final v = double.tryParse(raw.trim());
      if (v != null && v.isFinite && v > 0) return v;
    }
    return 0.0;
  }

  static int _parseInt(dynamic value, {required int fallback}) {
    final parsed = int.tryParse(value?.toString().trim() ?? '');
    return parsed ?? fallback;
  }
}
