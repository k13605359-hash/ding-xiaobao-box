import 'dart:convert';
import 'dart:typed_data';

import '../../core/security/security_guard.dart';
import '../models/video_source.dart';

/// 批量订阅清单解析异常（白话提示）。
class SubscriptionParseException implements Exception {
  const SubscriptionParseException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 批量订阅候选项连通状态。
enum SubscriptionProbeStatus {
  idle,
  checking,
  ok,
  failed,
}

/// 从批量订阅清单解析出的单条标准 JSON 候选源。
class SubscriptionCandidate {
  const SubscriptionCandidate({
    required this.name,
    required this.url,
    required this.originFormat,
    this.alreadyExists = false,
  });

  final String name;
  final String url;
  final String originFormat;
  final bool alreadyExists;

  VideoSource toVideoSource({required String id, DateTime? createdAt}) {
    return VideoSource(
      id: id,
      name: name,
      type: VideoSourceType.standardJson,
      url: url,
      createdAt: createdAt ?? DateTime.now(),
    );
  }
}

/// 批量订阅解析结果与跳过统计。
class SubscriptionParseResult {
  const SubscriptionParseResult({
    required this.formatLabel,
    required this.candidates,
    required this.skippedNonStandard,
    required this.skippedUnsafe,
    required this.skippedDuplicate,
  });

  final String formatLabel;
  final List<SubscriptionCandidate> candidates;
  final int skippedNonStandard;
  final int skippedUnsafe;
  final int skippedDuplicate;

  int get totalSkipped => skippedNonStandard + skippedUnsafe + skippedDuplicate;
}

/// 批量标准 JSON 订阅清单解析器：
/// - 自动识别明文 JSON、Base64 / Base64URL、Base58 编码封装
/// - 兼容 MoonTV `api_site` 对象、TVBox `sites`（仅保留 `type: 1` 或标准 `/provide/vod` JSON 接口）以及简单 JSON 数组
/// - 严格执行纯数据解析：自动跳过 JS/JAR 爬虫插件与非 `http(s)` 危险链接，绝不执行任何脚本
abstract final class SubscriptionParser {
  static const int maxCandidates = 200;
  static const int _maxBase58Length = 64 * 1024;
  static const String _base58Alphabet =
      '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';

  static final Map<int, int> _base58Index = {
    for (var i = 0; i < _base58Alphabet.length; i++)
      _base58Alphabet.codeUnitAt(i): i,
  };

  static const Set<String> _blockedApiExtensions = {
    '.js',
    '.jar',
    '.py',
    '.html',
    '.htm',
    '.xml',
    '.apk',
    '.exe',
    '.zip',
  };

  /// 解析批量订阅文本（明文 JSON / Base64 / Base58）。
  static SubscriptionParseResult parse(
    String rawInput, {
    required bool allowLan,
    Set<String> existingUrlKeys = const {},
  }) {
    var text = rawInput.trim();
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1).trim();
    }
    if (text.isEmpty) {
      throw const SubscriptionParseException('订阅内容为空，请粘贴 JSON / Base64 内容或订阅链接。');
    }

    final decodedInfo = _decodeEnvelope(text);
    final decoded = decodedInfo.json;
    final encodingNote = decodedInfo.encodingLabel;

    final candidates = <SubscriptionCandidate>[];
    final seenUrlKeys = <String>{};
    var skippedNonStandard = 0;
    var skippedUnsafe = 0;
    var skippedDuplicate = 0;
    String schemaLabel = 'JSON 清单';

    void consider({
      required String rawName,
      required String rawUrl,
      required String originFormat,
      bool isStandard = true,
    }) {
      if (!isStandard) {
        skippedNonStandard += 1;
        return;
      }
      final url = rawUrl.trim();
      if (url.isEmpty || !_looksLikeStandardJsonApiUrl(url)) {
        skippedNonStandard += 1;
        return;
      }
      final check = SecurityGuard.checkUrl(url, allowLan: allowLan);
      if (!check.allowed) {
        skippedUnsafe += 1;
        return;
      }
      final urlKey = VideoSource.normalizedUrlKey(url);
      if (!seenUrlKeys.add(urlKey)) {
        skippedDuplicate += 1;
        return;
      }
      if (candidates.length >= maxCandidates) {
        return;
      }

      var name = rawName.trim();
      if (name.isEmpty) {
        name = check.normalizedUri?.host ?? '未命名源';
      }
      if (name.length > 60) {
        name = name.substring(0, 60);
      }

      candidates.add(
        SubscriptionCandidate(
          name: name,
          url: url,
          originFormat: originFormat,
          alreadyExists: existingUrlKeys.contains(urlKey),
        ),
      );
    }

    if (decoded is Map) {
      final map = Map<String, dynamic>.from(decoded);

      // 检测是否误把单个 MacCMS v10 影片列表响应粘贴进了批量导入框。
      if (map.containsKey('code') &&
          map.containsKey('list') &&
          !map.containsKey('api_site') &&
          !map.containsKey('sites') &&
          !map.containsKey('sources')) {
        throw const SubscriptionParseException(
          '识别到这是单个视频源的影片列表接口响应，请使用“添加单个 JSON 源”直接填入它的网址。',
        );
      }

      if (map['api_site'] is Map) {
        schemaLabel = 'MoonTV 订阅';
        final apiSite = Map<String, dynamic>.from(map['api_site'] as Map);
        apiSite.forEach((key, value) {
          if (value is! Map) {
            skippedNonStandard += 1;
            return;
          }
          final site = Map<String, dynamic>.from(value);
          final name = (site['name']?.toString().trim().isNotEmpty ?? false)
              ? site['name'].toString().trim()
              : key.toString().trim();
          final api = (site['api'] ?? site['url'] ?? '').toString().trim();
          consider(
            rawName: name,
            rawUrl: api,
            originFormat: 'MoonTV',
          );
        });
      } else if (map['sites'] is List) {
        schemaLabel = 'TVBox 订阅';
        for (final entry in map['sites'] as List) {
          if (entry is! Map) {
            skippedNonStandard += 1;
            continue;
          }
          final site = Map<String, dynamic>.from(entry);
          final api = (site['api'] ?? site['url'] ?? '').toString().trim();
          final name = (site['name'] ?? site['key'] ?? '').toString().trim();
          final standard = _isStandardTvBoxSite(site, api);
          consider(
            rawName: name,
            rawUrl: api,
            originFormat: 'TVBox',
            isStandard: standard,
          );
        }
      } else if (map['sources'] is List) {
        schemaLabel = '标准 JSON 清单';
        for (final entry in map['sources'] as List) {
          if (entry is! Map) {
            skippedNonStandard += 1;
            continue;
          }
          final item = Map<String, dynamic>.from(entry);
          final rawType = item['type']?.toString().trim() ?? '';
          final isStandard = rawType.isEmpty ||
              rawType == VideoSourceType.standardJson.name ||
              rawType == '1';
          consider(
            rawName: (item['name'] ?? '').toString(),
            rawUrl: (item['url'] ?? item['api'] ?? '').toString(),
            originFormat: 'JSON 清单',
            isStandard: isStandard,
          );
        }
      } else if (_looksLikeDirectApiSiteMap(map)) {
        schemaLabel = 'MoonTV 站点映射';
        map.forEach((key, value) {
          if (value is! Map) {
            skippedNonStandard += 1;
            return;
          }
          final site = Map<String, dynamic>.from(value);
          final name = (site['name']?.toString().trim().isNotEmpty ?? false)
              ? site['name'].toString().trim()
              : key.toString().trim();
          final api = (site['api'] ?? site['url'] ?? '').toString().trim();
          consider(
            rawName: name,
            rawUrl: api,
            originFormat: 'MoonTV',
          );
        });
      } else if (_looksLikeSingleSourceObject(map)) {
        schemaLabel = '单条 JSON 源';
        final api = (map['url'] ?? map['api'] ?? '').toString().trim();
        final name = (map['name'] ?? map['key'] ?? '').toString().trim();
        final hasTvBoxType = map.containsKey('type');
        final isStandard = hasTvBoxType
            ? _isStandardTvBoxSite(map, api) ||
                map['type']?.toString().trim() ==
                    VideoSourceType.standardJson.name
            : true;
        consider(
          rawName: name,
          rawUrl: api,
          originFormat: '单条 JSON',
          isStandard: isStandard,
        );
      } else {
        throw const SubscriptionParseException(
          '未识别到受支持的批量订阅结构（支持 MoonTV api_site、TVBox sites、标准 JSON 源数组或单条源对象）。',
        );
      }
    } else if (decoded is List) {
      schemaLabel = 'JSON 源列表';
      for (final entry in decoded) {
        if (entry is! Map) {
          skippedNonStandard += 1;
          continue;
        }
        final item = Map<String, dynamic>.from(entry);
        final api = (item['api'] ?? item['url'] ?? '').toString().trim();
        final name = (item['name'] ?? item['key'] ?? '').toString().trim();
        final hasTvBoxType = item.containsKey('type');
        final isStandard = hasTvBoxType
            ? _isStandardTvBoxSite(item, api) ||
                item['type']?.toString().trim() ==
                    VideoSourceType.standardJson.name
            : true;
        consider(
          rawName: name,
          rawUrl: api,
          originFormat: 'JSON 列表',
          isStandard: isStandard,
        );
      }
    } else {
      throw const SubscriptionParseException('订阅内容顶层必须是 JSON 对象或数组。');
    }

    if (candidates.isEmpty) {
      if (skippedUnsafe > 0 && skippedNonStandard == 0) {
        throw SubscriptionParseException(
          '解析到 $skippedUnsafe 条地址，但均未通过安全校验（如内网/回环或非法协议）；如需内网源请先开启“允许局域网源”。',
        );
      }
      if (skippedNonStandard > 0) {
        throw SubscriptionParseException(
          '未发现可用的标准 JSON 视频源（已自动跳过 $skippedNonStandard 条非标准/脚本插件项）。',
        );
      }
      throw const SubscriptionParseException('订阅清单中没有可导入的标准 JSON 视频源。');
    }

    final fullLabel = encodingNote == null
        ? schemaLabel
        : '$schemaLabel（$encodingNote）';
    return SubscriptionParseResult(
      formatLabel: fullLabel,
      candidates: List<SubscriptionCandidate>.unmodifiable(candidates),
      skippedNonStandard: skippedNonStandard,
      skippedUnsafe: skippedUnsafe,
      skippedDuplicate: skippedDuplicate,
    );
  }

  static bool _looksLikeSingleSourceObject(Map<String, dynamic> map) {
    final url = map['url'];
    if (url is String && url.trim().isNotEmpty) return true;
    final api = map['api'];
    if (api is String && api.trim().isNotEmpty) return true;
    return false;
  }

  static bool _looksLikeDirectApiSiteMap(Map<String, dynamic> map) {
    // 明确指定的单源地址优先，避免把 meta.url 等附属字段当成站点。
    if (map.isEmpty || _looksLikeSingleSourceObject(map)) return false;
    var matches = 0;
    for (final value in map.values) {
      if (value is Map &&
          (value.containsKey('api') || value.containsKey('url'))) {
        matches += 1;
      }
    }
    return matches > 0;
  }

  static bool _isStandardTvBoxSite(Map<String, dynamic> site, String api) {
    final lowerApi = api.toLowerCase();
    if (!lowerApi.startsWith('http://') && !lowerApi.startsWith('https://')) {
      return false;
    }
    if (lowerApi.startsWith('csp_')) {
      return false;
    }
    final rawType = site['type'];
    if (rawType != null) {
      final typeStr = rawType.toString().trim();
      // TVBox 规范：type == 1 为标准 MacCMS v10 JSON 接口；type 0=XML、3/4=JAR/JS 插件均跳过。
      if (typeStr == '1') {
        return true;
      }
      return false;
    }
    // 未显式写 type 时，仅放行明确指向标准 JSON provide/vod 且非 xml 的地址。
    return lowerApi.contains('/provide/vod') && !lowerApi.contains('/at/xml');
  }

  static bool _looksLikeStandardJsonApiUrl(String url) {
    final lower = url.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return false;
    }
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return false;
    final path = uri.path.toLowerCase();
    for (final ext in _blockedApiExtensions) {
      if (path.endsWith(ext)) {
        return false;
      }
    }
    if (path.contains('/at/xml')) {
      return false;
    }
    return true;
  }

  static ({Object json, String? encodingLabel}) _decodeEnvelope(String raw) {
    // 1) 明文 JSON（兼容 TVBox 常见 // 注释与尾逗号）
    final direct = _tryDecodeJson(raw);
    if (direct != null) {
      return (json: direct, encodingLabel: null);
    }

    // 2) Base64 / Base64URL（兼容 base64:// 前缀）
    final b64Decoded = _tryDecodeBase64Text(raw);
    if (b64Decoded != null) {
      final parsed = _tryDecodeJson(b64Decoded);
      if (parsed != null) {
        return (json: parsed, encodingLabel: 'Base64 解码');
      }
    }

    // 3) Base58（兼容 base58:// 前缀）
    final b58Decoded = _tryDecodeBase58Text(raw);
    if (b58Decoded != null) {
      final parsed = _tryDecodeJson(b58Decoded);
      if (parsed != null) {
        return (json: parsed, encodingLabel: 'Base58 解码');
      }
    }

    throw const SubscriptionParseException(
      '无法识别订阅内容：请确认是标准 JSON、Base64 或 Base58 编码的订阅清单。',
    );
  }

  static Object? _tryDecodeJson(String raw) {
    var trimmed = raw.trim();
    if (trimmed.startsWith('\uFEFF')) {
      trimmed = trimmed.substring(1).trim();
    }
    if (trimmed.isEmpty) return null;
    try {
      final direct = jsonDecode(trimmed);
      if (direct is Map || direct is List) return direct;
    } catch (_) {}

    // 仅在看起来像注释化 JSON 时执行安全去注释与去尾逗号。
    final cleaned = _stripJsonCommentsAndTrailingCommas(trimmed);
    if (cleaned.isEmpty ||
        (!cleaned.startsWith('{') && !cleaned.startsWith('['))) {
      return null;
    }
    try {
      final parsed = jsonDecode(cleaned);
      if (parsed is Map || parsed is List) return parsed;
    } catch (_) {}
    return null;
  }

  static String? _tryDecodeBase64Text(String raw) {
    var s = raw.trim();
    if (s.toLowerCase().startsWith('base64://')) {
      s = s.substring(9);
    }
    s = s.replaceAll(RegExp(r'\s+'), '');
    if (s.length < 8) return null;
    s = s.replaceAll('-', '+').replaceAll('_', '/');
    final rem = s.length % 4;
    if (rem == 1) return null;
    if (rem == 2) s = '$s==';
    if (rem == 3) s = '$s=';
    try {
      final bytes = base64Decode(s);
      return utf8.decode(bytes, allowMalformed: false);
    } catch (_) {
      return null;
    }
  }

  static String? _tryDecodeBase58Text(String raw) {
    var s = raw.trim();
    final hasPrefix = s.toLowerCase().startsWith('base58://');
    if (hasPrefix) {
      s = s.substring(9);
    }
    s = s.replaceAll(RegExp(r'\s+'), '');
    if (s.length < 8) return null;
    if (s.length > _maxBase58Length) {
      if (hasPrefix) {
        throw const SubscriptionParseException(
          'Base58 订阅过长，最多支持 $_maxBase58Length 个字符。',
        );
      }
      return null;
    }

    var leadingZeros = 0;
    while (leadingZeros < s.length && s.codeUnitAt(leadingZeros) == 0x31) {
      leadingZeros += 1;
    }

    // 校验字符全部属于 Base58 字母表，快速拒绝无关文本。
    final digits = <int>[];
    for (var i = leadingZeros; i < s.length; i++) {
      final val = _base58Index[s.codeUnitAt(i)];
      if (val == null) return null;
      digits.add(val);
    }

    // 分块（每 9 位 58^9 < 2^53）加速大整数累乘，避免逐字符 BigInt 性能退化。
    var acc = BigInt.zero;
    var i = 0;
    while (i < digits.length) {
      final chunkEnd = (i + 9 < digits.length) ? i + 9 : digits.length;
      var chunkVal = 0;
      var chunkMul = 1;
      for (var k = i; k < chunkEnd; k++) {
        chunkVal = chunkVal * 58 + digits[k];
        chunkMul *= 58;
      }
      acc = acc * BigInt.from(chunkMul) + BigInt.from(chunkVal);
      i = chunkEnd;
    }

    final bodyBytes = <int>[];
    if (acc > BigInt.zero) {
      var hex = acc.toRadixString(16);
      if (hex.length.isOdd) {
        hex = '0$hex';
      }
      for (var k = 0; k < hex.length; k += 2) {
        bodyBytes.add(int.parse(hex.substring(k, k + 2), radix: 16));
      }
    }
    final bytes = Uint8List(leadingZeros + bodyBytes.length);
    for (var j = 0; j < bodyBytes.length; j++) {
      bytes[leadingZeros + j] = bodyBytes[j];
    }

    try {
      return utf8.decode(bytes, allowMalformed: false);
    } catch (_) {
      return null;
    }
  }

  /// 字符串感知的 JSON 注释与尾逗号清洗器（绝不破坏字符串内的 `https://`）。
  static String _stripJsonCommentsAndTrailingCommas(String input) {
    final withoutComments = StringBuffer();
    var inString = false;
    var escaped = false;
    var i = 0;

    while (i < input.length) {
      final ch = input[i];
      if (inString) {
        withoutComments.write(ch);
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        i += 1;
        continue;
      }

      if (ch == '"') {
        inString = true;
        withoutComments.write(ch);
        i += 1;
        continue;
      }

      if (ch == '/' && i + 1 < input.length && input[i + 1] == '/') {
        i += 2;
        while (i < input.length && input[i] != '\n') {
          i += 1;
        }
        continue;
      }

      if (ch == '/' && i + 1 < input.length && input[i + 1] == '*') {
        i += 2;
        while (i + 1 < input.length &&
            !(input[i] == '*' && input[i + 1] == '/')) {
          i += 1;
        }
        i += 2;
        continue;
      }

      withoutComments.write(ch);
      i += 1;
    }

    // 去除对象/数组末尾多余逗号（如 `{"a": 1,}`），同样严格避开字符串内部。
    final pass1 = withoutComments.toString();
    final result = StringBuffer();
    inString = false;
    escaped = false;
    for (var j = 0; j < pass1.length; j++) {
      final ch = pass1[j];
      if (inString) {
        result.write(ch);
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        continue;
      }
      if (ch == '"') {
        inString = true;
        result.write(ch);
        continue;
      }
      if (ch == ',') {
        var look = j + 1;
        while (look < pass1.length &&
            (pass1[look] == ' ' ||
                pass1[look] == '\t' ||
                pass1[look] == '\r' ||
                pass1[look] == '\n')) {
          look += 1;
        }
        if (look < pass1.length &&
            (pass1[look] == '}' || pass1[look] == ']')) {
          continue;
        }
      }
      result.write(ch);
    }

    return result.toString().trim();
  }
}
