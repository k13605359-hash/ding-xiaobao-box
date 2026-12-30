import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';

import '../../core/security/security_guard.dart';

/// 安全读取用户选取的本地文件：先查文件体积防 OOM，读完再复核字节数防读取期间文件膨胀。
Future<Uint8List?> readPickedFile(XFile file, {required int maxBytes}) async {
  // 即使只查询长度，Windows 也可能发起共享目录连接。
  if (SecurityGuard.isUncOrDevicePath(file.path)) {
    throw Exception('文件路径不安全，请先将文件保存到本机普通目录再选择。');
  }
  if (await file.length() > maxBytes) {
    return null;
  }
  final bytes = await file.readAsBytes();
  return bytes.length > maxBytes ? null : bytes;
}
