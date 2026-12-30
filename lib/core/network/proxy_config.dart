import 'dart:io';

import 'package:flutter/foundation.dart';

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

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is NetworkProxySettings &&
        other.mode == mode &&
        other.host == host &&
        other.port == port;
  }

  @override
  int get hashCode => Object.hash(mode, host, port);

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

/// 单次请求的唯一代理裁决结果：
/// 供 DNS 预检、Dart HttpClient 与 libmpv/media_kit 共同使用，确保三者 100% 同频一致。
class ProxyResolution {
  const ProxyResolution.direct()
      : isProxied = false,
        findProxyDirective = 'DIRECT',
        mediaKitProxyUrl = '';

  const ProxyResolution.proxy({
    required this.findProxyDirective,
    required this.mediaKitProxyUrl,
  }) : isProxied = true;

  final bool isProxied;
  final String findProxyDirective;
  final String mediaKitProxyUrl;
}

/// 进程内当前代理快照。SafeHttpClient 每次建连时读取，变更即时生效。
abstract final class NetworkProxyRuntime {
  static NetworkProxySettings _current = NetworkProxySettings.defaults;
  static int _generation = 0;

  /// 测试辅助：覆盖系统代理环境变量（仅用于 system + NO_PROXY 并发回归单测）。
  @visibleForTesting
  static Map<String, String>? environmentOverrideForTest;

  static const String reconnectLavfOptions =
      'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5';

  /// 严格直连协议白名单（绝不放行 file / data / ftp / smb）。
  static const String strictProtocolWhitelist = 'tcp,tls,http,https,crypto';

  /// 实际走 HTTP 代理时的协议白名单：仅额外允许 httpproxy 以建立 HTTPS CONNECT 隧道。
  static const String proxyProtocolWhitelist =
      'tcp,tls,http,https,crypto,httpproxy';

  static NetworkProxySettings get current => _current;
  static int get generation => _generation;

  static void apply(NetworkProxySettings settings) {
    _current = settings;
    _generation += 1;
  }

  /// 全应用唯一代理裁决源：
  /// - 仅接受 http / https 代理（遇到 socks5:// 等不支持协议统一回退 DIRECT，绝不出现“跳过 DNS 但实际直连”）；
  /// - 统一尊重 NO_PROXY / no_proxy（含 `*`、后缀与带端口写法）；
  /// - 统一端口语义（显式 :80 / :443 保留原端口，无端口按代理协议默认 80 / 443）；
  /// - 严格过滤 host 杜绝逗号/空白/换行注入 stream-lavf-o / demuxer-lavf-o。
  static ProxyResolution resolveFor(
    Uri? targetUri, {
    Map<String, String>? environment,
  }) {
    switch (_current.mode) {
      case NetworkProxyMode.off:
        return const ProxyResolution.direct();
      case NetworkProxyMode.custom:
        if (!_current.isCustomReady) return const ProxyResolution.direct();
        final safeHost = NetworkProxySettings.sanitizeHost(_current.host);
        final safePort = NetworkProxySettings.sanitizePort(_current.port);
        if (safeHost.isEmpty || safePort == 0) {
          return const ProxyResolution.direct();
        }
        final formattedHost = NetworkProxySettings.formatHostForUrl(safeHost);
        return ProxyResolution.proxy(
          findProxyDirective: 'PROXY $formattedHost:$safePort',
          mediaKitProxyUrl: 'http://$formattedHost:$safePort',
        );
      case NetworkProxyMode.system:
        final env =
            environment ?? environmentOverrideForTest ?? Platform.environment;
        if (targetUri != null && _matchesNoProxy(targetUri.host, env)) {
          return const ProxyResolution.direct();
        }
        final scheme = targetUri?.scheme.toLowerCase();
        final raw = (scheme == 'http'
                ? (env['http_proxy'] ?? env['HTTP_PROXY'] ?? '')
                : (env['https_proxy'] ??
                    env['HTTPS_PROXY'] ??
                    env['http_proxy'] ??
                    env['HTTP_PROXY'] ??
                    ''))
            .trim();
        if (raw.isEmpty) return const ProxyResolution.direct();
        final hasScheme = raw.contains('://');
        final proxyScheme = hasScheme
            ? raw.substring(0, raw.indexOf('://')).toLowerCase()
            : 'http';
        // 仅支持 HTTP(S) 代理；遇到 socks5:// 等统一直连，保证 DNS 预检、Dart 请求与 libmpv 行为一致。
        if (proxyScheme != 'http' && proxyScheme != 'https') {
          return const ProxyResolution.direct();
        }
        final uri = Uri.tryParse(hasScheme ? raw : 'http://$raw');
        if (uri == null || uri.host.isEmpty) {
          return const ProxyResolution.direct();
        }
        if (uri.host.contains(',') ||
            RegExp(r'[\r\n\0\s]').hasMatch(uri.host)) {
          return const ProxyResolution.direct();
        }
        final safeHost = NetworkProxySettings.sanitizeHost(uri.host);
        if (safeHost.isEmpty) return const ProxyResolution.direct();
        final safePort = NetworkProxySettings.sanitizePort(uri.port);
        if (safePort == 0) return const ProxyResolution.direct();
        final formattedHost = NetworkProxySettings.formatHostForUrl(safeHost);
        return ProxyResolution.proxy(
          findProxyDirective: 'PROXY $formattedHost:$safePort',
          mediaKitProxyUrl: 'http://$formattedHost:$safePort',
        );
    }
  }

  /// 供 `HttpClient.findProxy` 使用的 PAC 风格指令（复用唯一裁决源）。
  static String findProxy(
    Uri uri, {
    Map<String, String>? environment,
  }) {
    return resolveFor(uri, environment: environment).findProxyDirective;
  }

  /// 判断目标 URI 在当前配置下是否实际经由 HTTP 代理转发（复用唯一裁决源）。
  static bool isProxied(
    Uri uri, {
    Map<String, String>? environment,
  }) {
    return resolveFor(uri, environment: environment).isProxied;
  }

  /// 判断主机名是否命中环境变量中的 no_proxy / NO_PROXY。
  static bool _matchesNoProxy(String host, Map<String, String> env) {
    final normalizedHost =
        host.trim().toLowerCase().replaceFirst(RegExp(r'\.$'), '');
    if (normalizedHost.isEmpty) return false;
    final raw = (env['no_proxy'] ?? env['NO_PROXY'] ?? '').trim();
    if (raw.isEmpty) return false;
    for (final part in raw.split(',')) {
      var token = part.trim().toLowerCase();
      if (token.isEmpty) continue;
      if (token == '*') return true;
      // 去掉非 IPv6 项末尾可能携带的 :port（如 example.com:8080）。
      if (!token.startsWith('[')) {
        final colon = token.lastIndexOf(':');
        if (colon > 0 && token.indexOf(':') == colon) {
          token = token.substring(0, colon);
        }
      }
      final suffix = token.startsWith('.') ? token.substring(1) : token;
      if (suffix.isEmpty) continue;
      if (normalizedHost == suffix || normalizedHost.endsWith('.$suffix')) {
        return true;
      }
    }
    return false;
  }

  /// 供 media_kit / libmpv `http-proxy` 使用（复用唯一裁决源）。
  static String mediaKitProxyUrlFor(
    Uri? targetUri, {
    Map<String, String>? environment,
  }) {
    return resolveFor(targetUri, environment: environment).mediaKitProxyUrl;
  }

  /// 兼容无参调用。
  static String mediaKitProxyUrl({Map<String, String>? environment}) =>
      mediaKitProxyUrlFor(null, environment: environment);

  /// 供 libmpv `stream-lavf-o` 使用。
  static String mediaKitLavfOptionsFor(
    Uri? targetUri, {
    Map<String, String>? environment,
    ProxyResolution? resolution,
  }) {
    final res =
        resolution ?? resolveFor(targetUri, environment: environment);
    if (!res.isProxied || res.mediaKitProxyUrl.isEmpty) {
      return '$reconnectLavfOptions,http_proxy=none';
    }
    return '$reconnectLavfOptions,http_proxy=${res.mediaKitProxyUrl}';
  }

  /// 兼容无参调用。
  static String mediaKitLavfOptions({Map<String, String>? environment}) =>
      mediaKitLavfOptionsFor(null, environment: environment);

  /// 供 libmpv `demuxer-lavf-o` 整串重写使用（方案 A 动态切换）：
  /// - 仅在本次目标实际走代理时临时加入 `httpproxy`（满足 HTTPS HLS CONNECT 隧道）；
  /// - 直连 / 关闭代理 / 命中 NO_PROXY 时双向切回严格白名单 `tcp,tls,http,https,crypto`；
  /// - 同步写入 `http_proxy` 覆盖 HLS demuxer 上下文，防止分片漏读环境变量代理；
  /// - 绝不放行 file / data / ftp / smb。
  static String mediaKitDemuxerLavfOptionsFor(
    Uri? targetUri, {
    Map<String, String>? environment,
    ProxyResolution? resolution,
  }) {
    final res =
        resolution ?? resolveFor(targetUri, environment: environment);
    final whitelist =
        res.isProxied ? proxyProtocolWhitelist : strictProtocolWhitelist;
    final proxyOpt = res.isProxied && res.mediaKitProxyUrl.isNotEmpty
        ? 'http_proxy=${res.mediaKitProxyUrl}'
        : 'http_proxy=none';
    return 'seg_max_retry=5,strict=experimental,allowed_extensions=ALL,'
        'protocol_whitelist=[$whitelist],$proxyOpt';
  }
}
