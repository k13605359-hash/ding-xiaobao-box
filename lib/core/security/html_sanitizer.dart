/// 将含 HTML 的简介或描述安全清洗为纯文本。
abstract final class HtmlSanitizer {
  static final RegExp _scriptBlockRegex = RegExp(
    r'<script\b[^>]*>[\s\S]*?</script\s*>',
    caseSensitive: false,
  );
  static final RegExp _styleBlockRegex = RegExp(
    r'<style\b[^>]*>[\s\S]*?</style\s*>',
    caseSensitive: false,
  );
  static final RegExp _unclosedScriptOrStyleRegex = RegExp(
    r'<(script|style)\b[^>]*>[\s\S]*$',
    caseSensitive: false,
  );
  static final RegExp _lineBreakTagRegex = RegExp(
    r'<\s*(?:br\s*/?|/\s*(?:p|div|li|tr|h[1-6]))\s*>',
    caseSensitive: false,
  );
  static final RegExp _anyTagRegex = RegExp(r'<[^>]*>');
  static final RegExp _numericEntityRegex = RegExp(r'&#(\d+);');
  static final RegExp _hexEntityRegex = RegExp(r'&#x([0-9a-fA-F]+);');
  static final RegExp _multiSpaceRegex = RegExp(r'[ \t\f\v]+');
  static final RegExp _multiNewlineRegex = RegExp(r'\n{3,}');

  static String toPlainText(String? raw) {
    if (raw == null || raw.isEmpty) {
      return '';
    }

    var text = raw;
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }

    // 先剔除 script/style 整块及未闭合尾部。
    text = text.replaceAll(_scriptBlockRegex, '');
    text = text.replaceAll(_styleBlockRegex, '');
    text = text.replaceAll(_unclosedScriptOrStyleRegex, '');

    // 将常见块级结束标签与 br 转为换行。
    text = text.replaceAll(_lineBreakTagRegex, '\n');

    // 剥离剩余所有 HTML 标签。
    text = text.replaceAll(_anyTagRegex, '');

    // 解码常见及数字/十六进制 HTML 实体。
    text = _decodeEntities(text);

    // 规范化换行与空白。
    text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = text
        .split('\n')
        .map((line) => line.replaceAll(_multiSpaceRegex, ' ').trim())
        .toList();
    final joined = lines.join('\n').replaceAll(_multiNewlineRegex, '\n\n').trim();
    return joined;
  }

  static String _decodeEntities(String input) {
    var result = input
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'");

    result = result.replaceAllMapped(_numericEntityRegex, (match) {
      final code = int.tryParse(match.group(1)!);
      if (code == null || code < 0 || code > 0x10FFFF) {
        return match.group(0)!;
      }
      return String.fromCharCode(code);
    });

    result = result.replaceAllMapped(_hexEntityRegex, (match) {
      final code = int.tryParse(match.group(1)!, radix: 16);
      if (code == null || code < 0 || code > 0x10FFFF) {
        return match.group(0)!;
      }
      return String.fromCharCode(code);
    });

    // 最后解码 &amp;，避免二次解码出意外实体。
    result = result.replaceAll('&amp;', '&');
    return result;
  }
}
