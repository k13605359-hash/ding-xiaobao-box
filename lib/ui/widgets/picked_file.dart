import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';

/// 安全读取用户选取的本地文件：先查文件体积防 OOM，读完再复核字节数防读取期间文件膨胀。
Future<Uint8List?> readPickedFile(XFile file, {required int maxBytes}) async {
  if (await file.length() > maxBytes) {
    return null;
  }
  final bytes = await file.readAsBytes();
  return bytes.length > maxBytes ? null : bytes;
}
