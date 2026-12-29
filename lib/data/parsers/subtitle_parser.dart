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

  /// 纯 Dart GBK 解码：
  /// - 严格拒绝越界字节（含 trail > 0xFE、trail == 0x7F、截断尾字节等），返回 null；
  /// - 对合法双字节范围内偶发未映射私用区/生僻码位，在整体为高置信 GBK 文本时以 U+FFFD 兜底替换，
  ///   避免单个生僻字导致整份中文字幕拒载。
  static String? decodeGbk(Uint8List bytes) {
    final codes = <int>[];
    var i = 0;
    var validDoubleBytes = 0;
    var unmappedInRange = 0;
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
      if (lead < 0x81 ||
          lead > 0xFE ||
          trail < 0x40 ||
          trail == 0x7F ||
          trail > 0xFE) {
        return null;
      }
      final trailIndex = trail < 0x7F ? trail - 0x40 : trail - 0x41;
      final index = (lead - 0x81) * 190 + trailIndex;
      if (index < 0 || index >= kGbkToUnicode.length) return null;
      final mapped = kGbkToUnicode[index];
      if (mapped == 0) {
        unmappedInRange += 1;
        codes.add(0xFFFD);
      } else {
        validDoubleBytes += 1;
        codes.add(mapped);
      }
      i += 2;
    }
    if (unmappedInRange > 0) {
      final totalDouble = validDoubleBytes + unmappedInRange;
      if (validDoubleBytes == 0 || unmappedInRange * 10 > totalDouble) {
        return null;
      }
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
      return _normalizeWebVtt(text);
    }
    if (!looksLikeSrt(text)) {
      throw const FormatException('仅支持 WebVTT 或 SRT 字幕。');
    }

    final blocks = text.split(RegExp(r'\n[ \t]*\n+'));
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

  /// 规范化 WebVTT：
  /// - 按空行分块，剥离 STYLE / REGION / NOTE 元数据块（防 media-kit#1082 / mpv#13120 静默不显示）；
  /// - 严格校验每一条时间轴（含 `-->` 的非元数据块必须起止合法且 `end > start`、无尾随脏串，P2-C）；
  /// - 校验至少存在一条真实有效的时间轴，拒绝纯 WEBVTT 空头或混合非法时间轴。
  static String _normalizeWebVtt(String text) {
    final blocks = text.split(RegExp(r'\n[ \t]*\n+'));
    final kept = <String>[];
    var hasValidCue = false;
    for (var i = 0; i < blocks.length; i++) {
      final block = blocks[i].trim();
      if (block.isEmpty) continue;
      if (i == 0 && block.startsWith('WEBVTT')) {
        kept.add(block);
        continue;
      }
      final lines = block.split('\n');
      final firstLine = lines.first.trim();
      final isMetadataBlock = firstLine == 'STYLE' ||
          firstLine == 'REGION' ||
          firstLine == 'NOTE' ||
          firstLine.startsWith('NOTE ') ||
          firstLine.startsWith('NOTE\t');
      if (isMetadataBlock) {
        continue;
      }
      final timingLines = lines.where((l) => l.contains('-->')).toList();
      if (timingLines.isNotEmpty) {
        for (final timingLine in timingLines) {
          if (!_isValidVttTimingLine(timingLine)) {
            throw const FormatException('字幕包含无效的时间轴。');
          }
        }
        hasValidCue = true;
        kept.add(block);
        continue;
      }
      kept.add(block);
    }
    if (!hasValidCue) {
      throw const FormatException('字幕中未找到有效时间轴。');
    }
    return '${kept.join('\n\n')}\n';
  }

  static bool _isValidPercentage(String raw) {
    if (!raw.endsWith('%')) return false;
    final numStr = raw.substring(0, raw.length - 1);
    if (!RegExp(r'^\d+(?:\.\d+)?$').hasMatch(numStr)) return false;
    final val = double.tryParse(numStr);
    return val != null && val >= 0 && val <= 100;
  }

  static bool _isValidVttCueSetting(String token) {
    final idx = token.indexOf(':');
    if (idx <= 0 || idx >= token.length - 1) return false;
    final key = token.substring(0, idx);
    final value = token.substring(idx + 1);
    switch (key) {
      case 'vertical':
        return value == 'rl' || value == 'lr';
      case 'align':
        return value == 'start' ||
            value == 'center' ||
            value == 'end' ||
            value == 'left' ||
            value == 'right';
      case 'size':
        return _isValidPercentage(value);
      case 'position':
        final parts = value.split(',');
        if (parts.length > 2) return false;
        if (!_isValidPercentage(parts[0])) return false;
        if (parts.length == 2) {
          return parts[1] == 'line-left' ||
              parts[1] == 'center' ||
              parts[1] == 'line-right';
        }
        return true;
      case 'line':
        final parts = value.split(',');
        if (parts.length > 2) return false;
        final posOk = parts[0].endsWith('%')
            ? _isValidPercentage(parts[0])
            : RegExp(r'^-?\d+$').hasMatch(parts[0]);
        if (!posOk) return false;
        if (parts.length == 2) {
          return parts[1] == 'start' ||
              parts[1] == 'center' ||
              parts[1] == 'end';
        }
        return true;
      default:
        return false;
    }
  }

  static bool _isValidVttTimingLine(String line) {
    final parts = line.split('-->');
    if (parts.length != 2) return false;
    final start = _parseTimestamp(parts[0].trim());
    if (start == null) return false;
    final rightTokens = parts[1].trim().split(RegExp(r'\s+'));
    if (rightTokens.isEmpty || rightTokens.first.isEmpty) return false;
    final end = _parseTimestamp(rightTokens.first);
    if (end == null || end.ms <= start.ms) return false;
    for (final setting in rightTokens.skip(1)) {
      if (!_isValidVttCueSetting(setting)) {
        return false;
      }
    }
    return true;
  }

  static String? _normalizeSrtTiming(String line) {
    final parts = line.split('-->');
    if (parts.length != 2) return null;
    final start = _parseTimestamp(parts[0].trim());
    final end = _parseTimestamp(parts[1].trim());
    if (start == null || end == null || end.ms <= start.ms) return null;
    return '${start.formatted} --> ${end.formatted}';
  }

  static ({String formatted, int ms})? _parseTimestamp(String raw) {
    final cleaned = raw.trim().replaceAll(',', '.');
    final match = RegExp(
      r'^(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?$',
    ).firstMatch(cleaned);
    if (match == null) return null;
    final hoursInt = int.tryParse(match.group(1) ?? '0');
    final minutesInt = int.tryParse(match.group(2)!);
    final secondsInt = int.tryParse(match.group(3)!);
    final millisStr = (match.group(4) ?? '0').padRight(3, '0').substring(0, 3);
    final millisInt = int.tryParse(millisStr);
    if (hoursInt == null ||
        minutesInt == null ||
        secondsInt == null ||
        millisInt == null ||
        minutesInt < 0 ||
        minutesInt >= 60 ||
        secondsInt < 0 ||
        secondsInt >= 60) {
      return null;
    }
    final hours = hoursInt.toString().padLeft(2, '0');
    final minutes = minutesInt.toString().padLeft(2, '0');
    final seconds = secondsInt.toString().padLeft(2, '0');
    final totalMs =
        ((hoursInt * 3600 + minutesInt * 60 + secondsInt) * 1000) + millisInt;
    return (formatted: '$hours:$minutes:$seconds.$millisStr', ms: totalMs);
  }

  static String _stripSrtMarkup(String line) {
    return line
        .replaceAll(RegExp(r'</?font[^>]*>', caseSensitive: false), '')
        .replaceAll(RegExp(r'\{[^}]*\}'), '');
  }
}
