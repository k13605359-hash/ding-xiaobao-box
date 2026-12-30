/// 作品标题规范化与匹配（聚合搜索去重、换源候选打分共用）。
abstract final class TitleNormalizer {
  static final RegExp _noise = RegExp(
    r'[\s\-_.:：·•,，。!！?？、/\\|()（）\[\]【】<>《》"“”'
    "'"
    r']+',
  );
  static const String _suffixPattern =
      r'(?:第\s*\d+\s*[集话回期]|更新至?\s*\d+\s*集|全\s*\d+\s*集|完结|高清|超清|蓝光|国语|粤语|中字|中英双字|双语|原声|4k|1080p|720p)';
  static final RegExp _trailingBracketedHint = RegExp(
    r'[\s\-_.:：·•]*[（(\[【<《]\s*(?:' +
        _suffixPattern +
        r'\s*)+[）)\]】>》]\s*$',
  );
  static final RegExp _episodeHint = RegExp(
    r'[\s\-_.:：·•]*(?:' + _suffixPattern + r')\s*$',
  );

  /// 去掉空白、标点与常见备注后缀（含带括号画质/语言后缀），便于跨源同名聚合。
  static String normalize(String raw) {
    var text = raw.trim().toLowerCase();
    if (text.isEmpty) return '';
    while (true) {
      final before = text;
      text = text.replaceFirst(_trailingBracketedHint, '').trimRight();
      text = text.replaceFirst(_episodeHint, '').trimRight();
      if (text == before) break;
    }
    text = text.replaceAll(_noise, '');
    return text;
  }

  /// 从剧集标题或备注中提取集数；无法识别时返回 null。
  static int? extractEpisodeNumber(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final patterns = <RegExp>[
      RegExp(r'第\s*0*(\d+)\s*[集话回期]'),
      RegExp(r'(?:ep|e|第)\s*0*(\d+)\b', caseSensitive: false),
      RegExp(r'更新至?\s*0*(\d+)\s*集'),
      RegExp(r'^0*(\d+)$'),
    ];
    for (final pattern in patterns) {
      final match = pattern.firstMatch(text);
      if (match != null) {
        return int.tryParse(match.group(1)!);
      }
    }
    return null;
  }

  /// 从「全12集 / 更新至08集」类备注提取已知总集数。
  static int extractKnownEpisodeCount(String remarks, {int fallback = 0}) {
    final text = remarks.trim();
    if (text.isEmpty) return fallback;
    final full = RegExp(r'全\s*0*(\d+)\s*集').firstMatch(text);
    if (full != null) {
      return int.tryParse(full.group(1)!) ?? fallback;
    }
    final updated = RegExp(r'(?:更新至?|更至)\s*0*(\d+)\s*集').firstMatch(text);
    if (updated != null) {
      return int.tryParse(updated.group(1)!) ?? fallback;
    }
    final numbered = extractEpisodeNumber(text);
    return numbered ?? fallback;
  }

  /// 标题匹配度 0–100：全等 100，互相包含 78–90，否则按字符重叠给分。
  static int matchScore(String query, String candidate) {
    final a = normalize(query);
    final b = normalize(candidate);
    if (a.isEmpty || b.isEmpty) return 0;
    if (a == b) return 100;
    if (a.contains(b) || b.contains(a)) {
      final shorter = a.length < b.length ? a.length : b.length;
      final longer = a.length > b.length ? a.length : b.length;
      final ratio = shorter / longer;
      return (78 + (ratio * 12)).round().clamp(78, 90);
    }
    final overlap = _overlapRatio(a, b);
    return (overlap * 70).round().clamp(0, 70);
  }

  static double _overlapRatio(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0;
    final shorter = a.length <= b.length ? a : b;
    final longer = a.length <= b.length ? b : a;
    var hits = 0;
    for (var i = 0; i < shorter.length; i++) {
      if (longer.contains(shorter[i])) hits += 1;
    }
    return hits / longer.length;
  }
}
