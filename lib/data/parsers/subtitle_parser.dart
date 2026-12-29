import 'dart:convert';
import 'dart:typed_data';

import 'gbk_table.dart';

/// 字幕文本识别、编码探测、SRT→WebVTT 转换与体积校验。
abstract final class SubtitleParser {
  static const int maxSubtitleBytes = 2 * 1024 * 1024;

  /// 按 UTF-8 / UTF-16 BOM / GBK 顺序解码字幕字节。
  static String decodeBytes(Uint8List bytes) {
    if (bytes.isEmpty) {
      throw const FormatException('字幕内容为空。');
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return utf8.decode(bytes.sublist(3), allowMalformed: false);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return _decodeUtf16(bytes.sublist(2), littleEndian: true);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return _decodeUtf16(bytes.sublist(2), littleEndian: false);
    }
    try {
      return utf8.decode(bytes, allowMalformed: false);
    } on FormatException {
      final gbk = decodeGbk(bytes);
      if (gbk != null) return gbk;
      throw const FormatException(
        '字幕编码无法识别，请使用 UTF-8、UTF-16 或 GBK 后重新导入。',
      );
    }
  }

  static String _decodeUtf16(Uint8List bytes, {required bool littleEndian}) {
    if (bytes.length.isOdd) {
      throw const FormatException('UTF-16 字幕字节长度无效。');
    }
    final units = <int>[];
    for (var i = 0; i < bytes.length; i += 2) {
      final unit = littleEndian
          ? bytes[i] | (bytes[i + 1] << 8)
          : (bytes[i] << 8) | bytes[i + 1];
      units.add(unit);
    }
    return String.fromCharCodes(units);
  }

  /// 纯 Dart GBK 解码；遇到无法映射的字节时返回 null。
  static String? decodeGbk(Uint8List bytes) {
    final codes = <int>[];
    var i = 0;
    while (i < bytes.length) {
      final b = bytes[i];
      if (b <= 0x7F) {
        codes.add(b);
        i += 1;
        continue;
      }
      if (i + 1 >= bytes.length) return null;
      final lead = b;
      final trail = bytes[i + 1];
      if (lead < 0x81 || lead > 0xFE || trail == 0x7F || trail < 0x40) {
        return null;
      }
      final trailIndex = trail < 0x7F ? trail - 0x40 : trail - 0x41;
      final index = (lead - 0x81) * 190 + trailIndex;
      if (index < 0 || index >= kGbkToUnicode.length) return null;
      final mapped = kGbkToUnicode[index];
      if (mapped == 0) return null;
      codes.add(mapped);
      i += 2;
    }
    return String.fromCharCodes(codes);
  }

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
