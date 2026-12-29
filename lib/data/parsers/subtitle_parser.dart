/// 字幕文本识别、SRT→WebVTT 转换与体积校验。
abstract final class SubtitleParser {
  static const int maxSubtitleBytes = 2 * 1024 * 1024;

  static bool looksLikeWebVtt(String text) {
    final trimmed = text.trimLeft();
    return trimmed.startsWith('WEBVTT');
  }

  static bool looksLikeSrt(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty || looksLikeWebVtt(trimmed)) return false;
    return RegExp(
      r'\d{1,2}:\d{2}:\d{2}[,.]\d{1,3}\s*-->\s*\d{1,2}:\d{2}:\d{2}[,.]\d{1,3}',
    ).hasMatch(trimmed);
  }

  /// 将 SRT（或已是 VTT 的文本）规范为 media_kit 可直接加载的 WebVTT。
  static String toWebVtt(String raw) {
    var text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    text = text.trim();
    if (text.isEmpty) {
      throw const FormatException('字幕内容为空。');
    }
    if (looksLikeWebVtt(text)) {
      return text.endsWith('\n') ? text : '$text\n';
    }
    if (!looksLikeSrt(text)) {
      throw const FormatException('仅支持 WebVTT 或 SRT 字幕。');
    }

    final blocks = text.split(RegExp(r'\n{2,}'));
    final cues = StringBuffer('WEBVTT\n\n');
    var index = 0;
    for (final block in blocks) {
      final lines = block
          .split('\n')
          .map((l) => l.trimRight())
          .where((l) => l.trim().isNotEmpty)
          .toList();
      if (lines.isEmpty) continue;
      var timeLineIdx = 0;
      if (!lines.first.contains('-->') && lines.length > 1) {
        timeLineIdx = 1;
      }
      if (timeLineIdx >= lines.length || !lines[timeLineIdx].contains('-->')) {
        continue;
      }
      final timing = _normalizeSrtTiming(lines[timeLineIdx]);
      if (timing == null) continue;
      index += 1;
      cues.writeln(index);
      cues.writeln(timing);
      for (var i = timeLineIdx + 1; i < lines.length; i++) {
        cues.writeln(_stripSrtMarkup(lines[i]));
      }
      cues.writeln();
    }
    if (index == 0) {
      throw const FormatException('未能从 SRT 中解析出有效字幕轴。');
    }
    return cues.toString();
  }

  static String? _normalizeSrtTiming(String line) {
    final parts = line.split('-->');
    if (parts.length != 2) return null;
    final start = _normalizeTimestamp(parts[0]);
    final end = _normalizeTimestamp(parts[1]);
    if (start == null || end == null) return null;
    return '$start --> $end';
  }

  static String? _normalizeTimestamp(String raw) {
    final cleaned = raw.trim().split(RegExp(r'\s+')).first.replaceAll(',', '.');
    final match = RegExp(
      r'^(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?$',
    ).firstMatch(cleaned);
    if (match == null) return null;
    final hours = (match.group(1) ?? '0').padLeft(2, '0');
    final minutes = match.group(2)!.padLeft(2, '0');
    final seconds = match.group(3)!;
    final millis = (match.group(4) ?? '0').padRight(3, '0').substring(0, 3);
    return '$hours:$minutes:$seconds.$millis';
  }

  static String _stripSrtMarkup(String line) {
    return line
        .replaceAll(RegExp(r'</?font[^>]*>', caseSensitive: false), '')
        .replaceAll(RegExp(r'\{[^}]*\}'), '');
  }
}
