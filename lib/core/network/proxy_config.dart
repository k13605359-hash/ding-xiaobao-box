import 'dart:io';

/// 应用内网络代理模式（对标 HGhub ProxySettings：跟随系统 / 自定义 / 关闭）。
enum NetworkProxyMode {
  system,
  custom,
  off,
}

/// 已校验的 HTTP(S) 代理配置。
class NetworkProxySettings {
  const NetworkProxySettings({
    this.mode = NetworkProxyMode.system,
    this.host = '',
    this.port = 0,
  });

  static const NetworkProxySettings defaults = NetworkProxySettings();

  final NetworkProxyMode mode;
  final String host;
  final int port;

  bool get isCustomReady =>
      mode == NetworkProxyMode.custom &&
      host.trim().isNotEmpty &&
      port > 0 &&
      port <= 65535;

  NetworkProxySettings copyWith({
    NetworkProxyMode? mode,
    String? host,
    int? port,
  }) {
    return NetworkProxySettings(
      mode: mode ?? this.mode,
      host: host ?? this.host,
      port: port ?? this.port,
    );
  }

  Map<String, dynamic> toJson() => {
        'mode': mode.name,
        if (host.trim().isNotEmpty) 'host': host.trim(),
        if (port > 0) 'port': port,
      };

  static NetworkProxyMode parseMode(String? raw) {
    return NetworkProxyMode.values.firstWhere(
      (m) => m.name == raw,
      orElse: () => NetworkProxyMode.system,
    );
  }

  /// 规范化主机名：去掉协议前缀、路径与空白；非法则返回空串。
  static String sanitizeHost(String raw) {
    var host = raw.trim();
    if (host.isEmpty) return '';
    host = host.replaceAll(RegExp(r'[\r\n\0\s]'), '');
    final schemeIdx = host.indexOf('://');
    if (schemeIdx != -1) {
      host = host.substring(schemeIdx + 3);
    }
    final slash = host.indexOf('/');
    if (slash != -1) {
      host = host.substring(0, slash);
    }
    final at = host.lastIndexOf('@');
    if (at != -1) {
      host = host.substring(at + 1);
    }
    if (host.startsWith('[') && host.contains(']')) {
      host = host.substring(1, host.indexOf(']'));
    } else if (InternetAddress.tryParse(host)?.type != InternetAddressType.IPv6) {
      final colon = host.lastIndexOf(':');
      if (colon > 0 && host.indexOf(':') == colon) {
        host = host.substring(0, colon);
      }
    }
    if (host.isEmpty || host.length > 253) return '';
    if (!_isValidHost(host)) return '';
    return host;
  }

  static bool _isValidHost(String host) {
    final ip = InternetAddress.tryParse(host);
    if (ip != null) return true;
    if (host.contains('..') || host.startsWith('.') || host.endsWith('.')) {
      return false;
    }
    final labels = host.split('.');
    if (labels.isEmpty) return false;
    final labelRe = RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$');
    for (final label in labels) {
      if (label.isEmpty || !labelRe.hasMatch(label)) return false;
    }
    return true;
  }

  static int sanitizePort(Object? raw) {
    final value = raw is int
        ? raw
        : int.tryParse(raw?.toString().trim() ?? '') ?? 0;
    if (value <= 0 || value > 65535) return 0;
    return value;
  }

  static NetworkProxySettings fromJson(Map<String, dynamic>? json) {
    if (json == null) return defaults;
    return NetworkProxySettings(
      mode: parseMode(json['mode']?.toString()),
      host: sanitizeHost(json['host']?.toString() ?? ''),
      port: sanitizePort(json['port']),
    );
  }

  /// IPv6 主机在 URL / PAC 中必须加方括号。
  static String formatHostForUrl(String host) {
    if (host.contains(':') && !host.startsWith('[')) {
      return '[$host]';
    }
    return host;
  }
}

/// 进程内当前代理快照。SafeHttpClient 每次建连时读取，变更即时生效。
abstract final class NetworkProxyRuntime {
  static NetworkProxySettings _current = NetworkProxySettings.defaults;
  static int _generation = 0;

  static const String reconnectLavfOptions =
      'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5';

  static NetworkProxySettings get current => _current;
  static int get generation => _generation;

  static void apply(NetworkProxySettings settings) {
    _current = settings;
    _generation += 1;
  }

  /// 供 `HttpClient.findProxy` 使用的 PAC 风格指令。
  static String findProxy(Uri uri) {
    switch (_current.mode) {
      case NetworkProxyMode.off:
        return 'DIRECT';
      case NetworkProxyMode.custom:
        if (!_current.isCustomReady) return 'DIRECT';
        return 'PROXY ${NetworkProxySettings.formatHostForUrl(_current.host)}:${_current.port}';
      case NetworkProxyMode.system:
        return HttpClient.findProxyFromEnvironment(uri);
    }
  }

  /// 供 media_kit / libmpv `http-proxy` 使用。
  /// 关闭模式返回空串；mpv 仅在非空时把该值传给 FFmpeg，因此必须同时写
  /// [mediaKitLavfOptions] 里的 `http_proxy=` 才能覆盖进程环境变量。
  static String mediaKitProxyUrl() {
    switch (_current.mode) {
      case NetworkProxyMode.off:
        return '';
      case NetworkProxyMode.custom:
        if (!_current.isCustomReady) return '';
        return 'http://${NetworkProxySettings.formatHostForUrl(_current.host)}:${_current.port}';
      case NetworkProxyMode.system:
        final env = Platform.environment;
        final raw = (env['https_proxy'] ??
                env['HTTPS_PROXY'] ??
                env['http_proxy'] ??
                env['HTTP_PROXY'] ??
                '')
            .trim();
        if (raw.isEmpty) return '';
        final uri = Uri.tryParse(raw.contains('://') ? raw : 'http://$raw');
        if (uri == null || uri.host.isEmpty) return '';
        final port = uri.hasPort ? uri.port : 8080;
        return 'http://${NetworkProxySettings.formatHostForUrl(uri.host)}:$port';
    }
  }

  /// 供 libmpv `stream-lavf-o` 使用。关闭模式显式写入空 `http_proxy`，
  /// 覆盖 FFmpeg 读取的 `http_proxy` / `https_proxy` 环境变量，强制直连。
  static String mediaKitLavfOptions() {
    switch (_current.mode) {
      case NetworkProxyMode.off:
        return '$reconnectLavfOptions,http_proxy=';
      case NetworkProxyMode.custom:
        if (!_current.isCustomReady) {
          return '$reconnectLavfOptions,http_proxy=';
        }
        return '$reconnectLavfOptions,http_proxy=${mediaKitProxyUrl()}';
      case NetworkProxyMode.system:
        final url = mediaKitProxyUrl();
        if (url.isEmpty) return reconnectLavfOptions;
        return '$reconnectLavfOptions,http_proxy=$url';
    }
  }
}
