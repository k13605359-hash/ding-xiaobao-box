import 'dart:async';
import 'dart:io';

import 'package:ding_xiaobao_box/core/network/proxy_config.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:flutter_test/flutter_test.dart';

const _remote = 'https://cdn.example.com/video.mp4';
const _proxy = NetworkProxySettings(
  mode: NetworkProxyMode.custom,
  host: '127.0.0.1',
  port: 7890,
);
const _demuxer = 'demuxer-lavf-o';
const _local =
    'allowed_extensions=ALL,protocol_whitelist=[file,crypto],'
    'http_proxy=none';

// 只替代原生 I/O。写入、回读、FIFO 与起播判断均由控制器完成。
class _Native {
  final properties = <String, String>{};
  final writes = <(String, String)>[];
  final reads = <String>[];
  Future<void> Function(String, String)? beforeWrite;
  String Function(String, String)? onRead;
  bool stopFails = false;
  Future<void> Function()? beforeStop;
  int stops = 0;
  int localOpens = 0;
  Future<bool> Function()? onLocalOpen;

  late final controller = AppPlayerController(
    enableNativePlayer: false,
    nativePropertyWriteHookForTest: (key, value) async {
      writes.add((key, value));
      await beforeWrite?.call(key, value);
      properties[key] = value;
    },
    nativePropertyReadHookForTest: (key) async {
      reads.add(key);
      final value = properties[key]!;
      return onRead?.call(key, value) ?? value;
    },
    nativeStopForTest: () async {
      stops++;
      await beforeStop?.call();
      if (stopFails) throw StateError('stop failed');
    },
    localOpenForTest: () async {
      localOpens++;
      return await onLocalOpen?.call() ?? true;
    },
  );

  void expectStrict() {
    expect(controller.nativeWhitelistModeForTest, 'remoteStrict');
    expect(properties['http-proxy'], isEmpty);
    expect(properties['http-header-fields'], isEmpty);
    expect(properties['stream-lavf-o'], contains('http_proxy=none'));
    expect(properties[_demuxer], contains('[tcp,tls,http,https,crypto]'));
    expect(properties[_demuxer], isNot(contains('file')));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late String path;
  late _Native native;
  late AppPlayerController player;

  setUp(() async {
    NetworkProxyRuntime.apply(NetworkProxySettings.defaults);
    final build = await Directory('build').absolute.create(recursive: true);
    final folder = await build.createTemp('player_guard_');
    addTearDown(() => folder.delete(recursive: true));
    path = (await File('${folder.path}/demo.mp4').writeAsString('demo')).path;
    native = _Native();
    player = native.controller;
    addTearDown(player.disposeOnce);
    addTearDown(() => NetworkProxyRuntime.apply(NetworkProxySettings.defaults));
  });

  test('P0-01 旧流停播失败拒绝下发本地白名单，重试仍须先停播', () async {
    expect(await player.openRemoteStream(_remote, allowLan: false), isTrue);
    native.writes.clear();
    native.stopFails = true;
    expect(await player.openLocalFile(path), isFalse);
    expect(native.stops, 1);
    expect(native.writes, isEmpty);
    expect(native.localOpens, 0);
    expect(player.hasPlaybackError, isTrue);
    expect(player.isLocalPlayback, isFalse);
    native.stopFails = false;
    expect(await player.openLocalFile(path), isTrue);
    expect(native.stops, 2);
    expect(native.localOpens, 1);
  });

  test('P0-01 本地属性写入抛错后回滚，无起播', () async {
    native.beforeWrite = (key, value) async {
      if (key == 'http-header-fields' &&
          native.properties[_demuxer] == _local) {
        throw StateError('header reset failed');
      }
    };
    expect(await player.openLocalFile(path), isFalse);
    expect(native.localOpens, 0);
    expect(native.writes, contains((_demuxer, _local)));
    expect(player.hasPlaybackError, isTrue);
    native.expectStrict();
  });

  for (final stale in {
    'http-proxy': 'http://127.0.0.1:7890',
    'stream-lavf-o': 'http_proxy=http://127.0.0.1:7890',
    _demuxer: 'protocol_whitelist=[file,crypto,http],http_proxy=none',
    'http-header-fields': 'Cookie: stale',
  }.entries) {
    test('P0-01 本地 ${stale.key} 回读残留必须阻断并恢复直连', () async {
      native.onRead = (key, value) =>
          key == stale.key && native.properties[_demuxer] == _local
          ? stale.value
          : value;
      expect(await player.openLocalFile(path), isFalse);
      expect(native.localOpens, 0);
      expect(native.reads.where((key) => key == stale.key), hasLength(2));
      expect(player.isLocalPlayback, isFalse);
      expect(player.isBuffering, isFalse);
      native.expectStrict();
    });
  }

  test('P0-01 leavePage 直连恢复首次回读失败后重新写入并验证', () async {
    final owner = Object();
    expect(await player.openLocalFile(path, callbackOwner: owner), isTrue);
    var attempts = 0;
    native.onRead = (key, value) {
      if (key == _demuxer && ++attempts == 1) return _local;
      return value;
    };
    await player.leavePage(owner);
    expect(attempts, 2);
    expect(player.hasPlaybackError, isFalse);
    native.expectStrict();
  });

  test('P0-01 stop 三次恢复失败显式报错，后续远程起播和重连均拒绝 file', () async {
    expect(await player.openLocalFile(path), isTrue);
    var attempts = 0;
    native.onRead = (key, value) {
      if (key != _demuxer) return value;
      attempts++;
      return '$value,protocol_whitelist=[file,crypto]';
    };
    await player.stop();
    expect(attempts, 3);
    expect(player.hasPlaybackError, isTrue);
    expect(player.nativeWhitelistModeForTest, 'unknown');
    expect(await player.openRemoteStream(_remote, allowLan: false), isFalse);
    expect(attempts, 4);
    expect(player.isPlaying, isFalse);
    native.onRead = null;
    expect(await player.openRemoteStream(_remote, allowLan: false), isTrue);
    native.expectStrict();
    native.onRead = (key, value) => key == _demuxer ? _local : value;
    var reopened = false;
    await player.debugTriggerReconnect(
      'lost',
      onOpen: () async {
        reopened = true;
      },
    );
    expect(reopened, isFalse);
    expect(player.retryCountForTest, 3);
    expect(player.hasPlaybackError, isTrue);
  });

  for (final action in ['stop', 'leavePage', 'openRemoteStream']) {
    test('P1-02 等待旧进度时 $action 使本地起播失效', () async {
      final owner = Object();
      final flushing = Completer<void>();
      final release = Completer<void>();
      expect(
        await player.openRemoteStream(
          _remote,
          allowLan: false,
          startPosition: const Duration(seconds: 15),
          onProgress: (position, duration) async {
            if (!flushing.isCompleted) {
              flushing.complete();
              await release.future;
            }
          },
        ),
        isTrue,
      );
      final request = player.playbackRequestEpoch;
      final opening = player.openLocalFile(path, callbackOwner: owner);
      await flushing.future;
      expect(player.playbackRequestEpoch, greaterThan(request));
      if (action == 'stop') {
        final stopping = player.stop();
        release.complete();
        await stopping;
      } else if (action == 'leavePage') {
        await player.leavePage(owner);
        release.complete();
      } else {
        expect(
          await player.openRemoteStream(
            'https://cdn.example.com/new.mp4',
            title: 'new',
            allowLan: false,
          ),
          isTrue,
        );
        release.complete();
      }
      expect(await opening, isFalse);
      expect(native.localOpens, 0);
      expect(native.writes, isNot(contains((_demuxer, _local))));
      expect(player.isLocalPlayback, isFalse);
      expect(player.isPlaying, action != 'stop');
      if (action == 'openRemoteStream') expect(player.currentTitle, 'new');
    });
  }

  test('P1-02 本地白名单写到一半切换代理不会覆盖本地会话', () async {
    final writing = Completer<void>();
    final release = Completer<void>();
    native.beforeWrite = (key, value) async {
      if (key == _demuxer && value == _local) {
        writing.complete();
        await release.future;
      }
    };
    final opening = player.openLocalFile(path);
    await writing.future;
    NetworkProxyRuntime.apply(_proxy);
    final applying = player.applyNetworkProxy();
    release.complete();
    expect(await opening, isTrue);
    expect(await applying, isTrue);
    expect(native.properties[_demuxer], _local);
    expect(native.writes.where((e) => e.$1 == _demuxer), hasLength(1));
    expect(player.nativeWhitelistModeForTest, 'localOnly');
    await player.stop();
    native.expectStrict();
    expect(await player.openRemoteStream(_remote, allowLan: false), isTrue);
    expect(native.properties[_demuxer], contains('httpproxy'));
    expect(native.properties[_demuxer], isNot(contains('file')));
  });

  test('P1-02 本地配置中停播，迟到写入不再起播并由 FIFO 恢复直连', () async {
    final writing = Completer<void>();
    final release = Completer<void>();
    native.beforeWrite = (key, value) async {
      if (key == _demuxer && value == _local) {
        writing.complete();
        await release.future;
      }
    };
    final opening = player.openLocalFile(path);
    await writing.future;
    final stopping = player.stop();
    release.complete();
    expect(await opening, isFalse);
    await stopping;
    expect(native.localOpens, 0);
    native.expectStrict();
  });

  test('P2-06 本地起播中收到致命错误，结束等待、提示并恢复直连', () async {
    native.onLocalOpen = () async {
      player.debugEmitError('invalid container');
      return false;
    };
    expect(await player.openLocalFile(path), isFalse);
    expect(player.statusText, contains('invalid container'));
    expect(player.hasPlaybackError, isTrue);
    expect(player.isOpening, isFalse);
    expect(player.isBuffering, isFalse);
    expect(player.retryCountForTest, 0);
    native.expectStrict();
  });

  test('P2-08 字幕偏移和解码写失败保留原值，重试成功才更新', () async {
    expect(await player.setSubtitleDelay(0.3), isTrue);
    native.beforeWrite = (key, value) async => throw StateError('write failed');
    expect(await player.adjustSubtitleDelay(0.1), isFalse);
    expect(player.subtitleDelaySeconds, 0.3);
    expect(player.subtitleDelayWriteFailed, isTrue);
    expect(await player.setCompatibleDecodeMode(true), isFalse);
    expect(player.compatibleDecodeMode, isFalse);
    native.beforeWrite = null;
    expect(await player.adjustSubtitleDelay(0.1), isTrue);
    expect(player.subtitleDelaySeconds, 0.4);
    expect(player.subtitleDelayWriteFailed, isFalse);
    expect(await player.setCompatibleDecodeMode(true), isTrue);
    expect(player.compatibleDecodeMode, isTrue);
  });

  test('P1-1 本地播放 stop 抛错不得改写白名单，再切代理拒写，重停成功才恢复直连', () async {
    expect(await player.openLocalFile(path), isTrue);
    expect(native.properties[_demuxer], _local);
    native.writes.clear();
    native.stopFails = true;
    await player.stop();
    expect(native.stops, 1);
    expect(native.writes, isEmpty);
    expect(native.properties[_demuxer], _local);
    expect(player.hasPlaybackError, isTrue);
    expect(player.nativeWhitelistModeForTest, 'unknown');

    NetworkProxyRuntime.apply(_proxy);
    expect(await player.applyNetworkProxy(), isFalse);
    expect(native.writes, isEmpty);
    expect(native.properties[_demuxer], _local);

    native.stopFails = false;
    await player.stop();
    expect(native.stops, 2);
    expect(player.hasPlaybackError, isFalse);
    native.expectStrict();
    expect(await player.applyNetworkProxy(), isTrue);
    expect(native.properties[_demuxer], contains('httpproxy'));
  });

  test('P1-1 切流停播抛错后切换代理拒绝向未停本地/远程旧流写入', () async {
    expect(await player.openLocalFile(path), isTrue);
    native.writes.clear();
    native.stopFails = true;
    expect(await player.openRemoteStream(_remote, allowLan: false), isFalse);
    expect(native.writes, isEmpty);
    expect(native.properties[_demuxer], _local);

    NetworkProxyRuntime.apply(_proxy);
    expect(await player.applyNetworkProxy(), isFalse);
    expect(native.writes, isEmpty);
    expect(native.properties[_demuxer], _local);

    native.stopFails = false;
    expect(await player.openRemoteStream(_remote, allowLan: false), isTrue);
    expect(native.properties[_demuxer], contains('httpproxy'));
    expect(native.properties[_demuxer], isNot(contains('file')));

    native.writes.clear();
    native.stopFails = true;
    expect(await player.openLocalFile(path), isFalse);
    expect(native.writes, isEmpty);
    NetworkProxyRuntime.apply(
      const NetworkProxySettings(mode: NetworkProxyMode.off),
    );
    expect(await player.applyNetworkProxy(), isFalse);
    expect(native.writes, isEmpty);
  });

  test('P1-1 / P2-F 空闲切代理在途被本地起播打断不覆写本地白名单，并验证去括号实机回读与扩展键名', () async {
    final idleWriting = Completer<void>();
    final releaseIdle = Completer<void>();
    native.beforeWrite = (key, value) async {
      if (key == _demuxer &&
          value.contains('httpproxy') &&
          !idleWriting.isCompleted) {
        idleWriting.complete();
        await releaseIdle.future;
      }
    };
    // 模拟真实 libmpv print_keyvalue_list 去方括号后的回读格式。
    native.onRead = (key, value) =>
        key == _demuxer ? value.replaceAll('[', '').replaceAll(']', '') : value;

    NetworkProxyRuntime.apply(_proxy);
    final idleApply = player.applyNetworkProxy();
    await idleWriting.future;

    final localOpening = player.openLocalFile(path);
    releaseIdle.complete();
    expect(await idleApply, isFalse);
    expect(await localOpening, isTrue);
    expect(player.isLocalPlayback, isTrue);
    expect(player.nativeWhitelistModeForTest, 'localOnly');
    expect(native.properties[_demuxer], _local);

    // P2-F：protocol_whitelist 后紧跟其他 lavf 选项（如 rw_timeout）时回读仍准确校验。
    expect(
      AppPlayerController.verifyNativeProxyReadback(
        expected: const ProxyResolution.direct(),
        actualHttpProxy: '',
        actualStreamLavf: 'reconnect=1,http_proxy=none',
        actualDemuxerLavf:
            'allowed_extensions=ALL,protocol_whitelist=tcp,tls,http,https,crypto,rw_timeout=10000,http_proxy=none',
      ),
      isTrue,
    );
    // P1-03 / R3-P1-01：带括号与真实无括号回读中混入未知键、裸 file、重复键、不闭合括号或尾部脏串必须全拒。
    for (final bad in [
      'allowed_extensions=ALL,protocol_whitelist=[tcp,tls,http,https,crypto,foo=bar,file],http_proxy=none',
      'allowed_extensions=ALL,protocol_whitelist=tcp,tls,http,https,crypto,foo=bar,file,http_proxy=none',
      'allowed_extensions=ALL,protocol_whitelist=tcp,tls,http,https,crypto,http_proxy=none,file',
      'allowed_extensions=ALL,protocol_whitelist=tcp,tls,http,https,crypto,rw_timeout=10000,file,http_proxy=none',
      'allowed_extensions=ALL,protocol_whitelist=tcp,tls,http,https,crypto,http_proxy=none,http_proxy=none',
      'allowed_extensions=ALL,protocol_whitelist=[tcp,tls,http,https,crypto,http_proxy=none',
      'allowed_extensions=ALL,protocol_whitelist=tcp,tls,http,https,crypto],http_proxy=none',
      'allowed_extensions=ALL,protocol_whitelist=[tcp,tls,http,https,crypto]junk,http_proxy=none',
      'allowed_extensions=ALL,protocol_whitelist=[tcp,tls,http,https,crypto],protocol_whitelist=[file],http_proxy=none',
      'allowed_extensions=ALL,protocol_whitelist=file,crypto,rw_timeout=10000,http_proxy=none',
    ]) {
      expect(
        AppPlayerController.verifyNativeProxyReadback(
          expected: const ProxyResolution.direct(),
          actualHttpProxy: '',
          actualStreamLavf: 'reconnect=1,http_proxy=none',
          actualDemuxerLavf: bad,
        ),
        isFalse,
        reason: bad,
      );
    }
    for (final good in [
      'allowed_extensions=ALL,protocol_whitelist=[tcp,tls,http,https,crypto],rw_timeout=10000,http_proxy=none',
      'allowed_extensions=ALL,protocol_whitelist="tcp,tls,http,https,crypto",http_proxy=none',
      'allowed_extensions=ALL,protocol_whitelist="[tcp,tls,http,https,crypto]",http_proxy=none',
    ]) {
      expect(
        AppPlayerController.verifyNativeProxyReadback(
          expected: const ProxyResolution.direct(),
          actualHttpProxy: '',
          actualStreamLavf: 'reconnect=1,http_proxy=none',
          actualDemuxerLavf: good,
        ),
        isTrue,
        reason: good,
      );
    }
    // IPv6 代理地址含方括号时回读校验正常通过。
    const ipv6Proxy = ProxyResolution.proxy(
      findProxyDirective: 'PROXY [2001:db8::1]:8080',
      mediaKitProxyUrl: 'http://[2001:db8::1]:8080',
    );
    expect(
      AppPlayerController.verifyNativeProxyReadback(
        expected: ipv6Proxy,
        actualHttpProxy: 'http://[2001:db8::1]:8080',
        actualStreamLavf: 'reconnect=1,http_proxy=http://[2001:db8::1]:8080',
        actualDemuxerLavf:
            'seg_max_retry=5,strict=experimental,allowed_extensions=ALL,protocol_whitelist=tcp,tls,http,https,crypto,httpproxy,http_proxy=http://[2001:db8::1]:8080',
      ),
      isTrue,
    );
    // stream-lavf-o 侧逗号后带空白的 protocol_whitelist、重复 http_proxy 或未知键同样拒绝。
    for (final badStream in [
      'http_proxy=none, protocol_whitelist=file',
      'http_proxy=none, http_proxy=http://evil:1',
      'reconnect=1,foo=bar,http_proxy=none',
    ]) {
      expect(
        AppPlayerController.verifyNativeProxyReadback(
          expected: const ProxyResolution.direct(),
          actualHttpProxy: '',
          actualStreamLavf: badStream,
          actualDemuxerLavf:
              'allowed_extensions=ALL,protocol_whitelist=tcp,tls,http,https,crypto,http_proxy=none',
        ),
        isFalse,
        reason: badStream,
      );
    }
  });

  test('P0-01 停播失败后重新起播远程，第二次 stop 等待期间切代理必须零写入', () async {
    expect(await player.openLocalFile(path), isTrue);
    expect(native.properties[_demuxer], _local);
    native.writes.clear();

    // 第 1 次停播失败：保留 _nativeStopRequired = true，旧本地流仍存活。
    native.stopFails = true;
    await player.stop();
    expect(native.stops, 1);
    expect(native.writes, isEmpty);

    // 重新起播远程流，卡住第 2 次原生 stop（此时 openRemoteStream 已提前清 _manualStop）。
    final secondStopEntered = Completer<void>();
    final releaseSecondStop = Completer<void>();
    native.stopFails = false;
    native.beforeStop = () async {
      if (!secondStopEntered.isCompleted) {
        secondStopEntered.complete();
        await releaseSecondStop.future;
      }
    };
    final remoteOpening = player.openRemoteStream(_remote, allowLan: false);
    await secondStopEntered.future;

    // 第 2 次 stop 尚未返回前切换代理：必须拒写，绝不能往未停稳的本地流写入远端代理配置。
    NetworkProxyRuntime.apply(_proxy);
    expect(await player.applyNetworkProxy(), isFalse);
    expect(native.writes, isEmpty);
    expect(native.properties[_demuxer], _local);

    // 放行第 2 次 stop 成功后，新远程流按最新代理起播并彻底清除 file 协议。
    releaseSecondStop.complete();
    expect(await remoteOpening, isTrue);
    expect(native.stops, 2);
    expect(native.properties[_demuxer], contains('httpproxy'));
    expect(native.properties[_demuxer], isNot(contains('file')));
  });

  test('P1-04 代理属性写入途中停播失败，立即中止剩余属性下发并在停播成功后可恢复', () async {
    expect(await player.openRemoteStream(_remote, allowLan: false), isTrue);
    native.writes.clear();

    // 卡住第 1 项属性 http-proxy 的写入。
    final firstWriteEntered = Completer<void>();
    final releaseFirstWrite = Completer<void>();
    native.beforeWrite = (name, value) async {
      if (name == 'http-proxy' && !firstWriteEntered.isCompleted) {
        firstWriteEntered.complete();
        await releaseFirstWrite.future;
      }
    };

    NetworkProxyRuntime.apply(_proxy);
    final applying = player.applyNetworkProxy();
    await firstWriteEntered.future;

    // 写入途中触发 stop() 且原生停播抛错（_nativeStopRequired 置为 true）。
    native.stopFails = true;
    await player.stop();
    expect(native.stops, 1);

    // 放行第 1 项写入后，剩余 stream-lavf-o / demuxer-lavf-o / http-header-fields 必须零下发。
    native.beforeWrite = null;
    releaseFirstWrite.complete();
    expect(await applying, isFalse);
    expect(native.writes, hasLength(1));
    expect(native.writes.single.$1, 'http-proxy');
    expect(player.nativeWhitelistModeForTest, 'unknown');

    // 重新停播成功后恢复正常代理写入。
    native.stopFails = false;
    await player.stop();
    expect(native.stops, 2);
    native.writes.clear();
    expect(await player.applyNetworkProxy(), isTrue);
    expect(native.writes.map((e) => e.$1), [
      'http-proxy',
      'stream-lavf-o',
      'demuxer-lavf-o',
      'http-header-fields',
    ]);
  });
}
