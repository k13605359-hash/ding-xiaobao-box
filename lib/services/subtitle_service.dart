import 'dart:io';
import 'dart:typed_data';

import '../core/network/safe_http_client.dart';
import '../core/security/security_guard.dart';
import '../data/parsers/subtitle_parser.dart';

/// 外部字幕加载：远程走 SafeHttpClient，本地拦截 UNC，统一转为 WebVTT。
class SubtitleService {
  SubtitleService({SafeHttpClient? httpClient})
      : _httpClient = httpClient ?? SafeHttpClient();

  final SafeHttpClient _httpClient;

  Future<String> loadRemote(
    String rawUrl, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async {
    final response = await _httpClient.getBytes(
      rawUrl.trim(),
      allowLan: allowLanProvider?.call() ?? allowLan,
      allowLanProvider: allowLanProvider,
      maxBytes: SubtitleParser.maxSubtitleBytes,
      accept: 'text/vtt, application/x-subrip, text/plain, */*',
    );
    return _decodeAndNormalize(response.bytes);
  }

  Future<String> loadLocalFile(String path) async {
    final clean = path.trim();
    if (clean.isEmpty) {
      throw const FormatException('请选择字幕文件。');
    }
    if (SecurityGuard.isUncOrDevicePath(clean)) {
      throw const FormatException('字幕仅支持本机文件，不支持网络共享路径。');
    }
    final file = File(clean);
    if (!await file.exists()) {
      throw const FormatException('找不到字幕文件。');
    }
    if (await file.length() > SubtitleParser.maxSubtitleBytes) {
      throw const FormatException('字幕文件超过 2 MB 安全上限。');
    }
    final bytes = await file.readAsBytes();
    return _decodeAndNormalize(bytes);
  }

  String loadFromBytes(Uint8List bytes) => _decodeAndNormalize(bytes);

  String _decodeAndNormalize(Uint8List bytes) {
    if (bytes.isEmpty) {
      throw const FormatException('字幕内容为空。');
    }
    if (bytes.length > SubtitleParser.maxSubtitleBytes) {
      throw const FormatException('字幕超过 2 MB 安全上限。');
    }
    final text = SubtitleParser.decodeBytes(bytes);
    return SubtitleParser.toWebVtt(text);
  }
}
