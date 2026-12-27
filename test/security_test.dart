import 'dart:async';
import 'dart:io';

import 'package:ding_xiaobao_box/core/security/html_sanitizer.dart';
import 'package:ding_xiaobao_box/core/security/log_sanitizer.dart';
import 'package:ding_xiaobao_box/core/security/security_guard.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SecurityGuard · 全部 13 条攻击/边界用例', () {
    test('#1 拒绝 file:///etc/passwd', () {
      final res = SecurityGuard.checkUrl('file:///etc/passwd', allowLan: true);
      expect(res.allowed, isFalse);
      expect(res.reason, SecurityBlockReason.unsupportedScheme);
    });

    test('#2 拒绝 file:///C:/Windows/win.ini', () {
      final res =
          SecurityGuard.checkUrl('file:///C:/Windows/win.ini', allowLan: true);
      expect(res.allowed, isFalse);
      expect(res.reason, SecurityBlockReason.unsupportedScheme);
    });

    test('#3 拒绝 javascript:alert(1)', () {
      final res = SecurityGuard.checkUrl('javascript:alert(1)', allowLan: true);
      expect(res.allowed, isFalse);
      expect(res.reason, SecurityBlockReason.unsupportedScheme);
    });

    test('#4 拒绝 intent://scan/#Intent;end', () {
      final res =
          SecurityGuard.checkUrl('intent://scan/#Intent;end', allowLan: true);
      expect(res.allowed, isFalse);
      expect(res.reason, SecurityBlockReason.unsupportedScheme);
    });

    test('#5 拒绝 cmd://calc', () {
      final res = SecurityGuard.checkUrl('cmd://calc', allowLan: true);
      expect(res.allowed, isFalse);
      expect(res.reason, SecurityBlockReason.unsupportedScheme);
    });

    test('#6 拒绝 http://127.0.0.1:8080/a.m3u8（即使开启局域网开关）', () {
      expect(
        SecurityGuard.checkUrl('http://127.0.0.1:8080/a.m3u8').allowed,
        isFalse,
      );
      final res = SecurityGuard.checkUrl(
        'http://127.0.0.1:8080/a.m3u8',
        allowLan: true,
      );
      expect(res.allowed, isFalse);
      expect(res.reason, SecurityBlockReason.loopbackAddress);
    });

    test('#7 拒绝 http://localhost/a.m3u8（即使开启局域网开关）', () {
      expect(
        SecurityGuard.checkUrl('http://localhost/a.m3u8').allowed,
        isFalse,
      );
      final res = SecurityGuard.checkUrl(
        'http://localhost/a.m3u8',
        allowLan: true,
      );
      expect(res.allowed, isFalse);
      expect(res.reason, SecurityBlockReason.loopbackAddress);
    });

    test('#8 192.168.1.1 默认拒绝，开启局域网后放行', () {
      final blocked = SecurityGuard.checkUrl('http://192.168.1.1/a.m3u8');
      expect(blocked.allowed, isFalse);
      expect(blocked.reason, SecurityBlockReason.lanAddressBlocked);

      final allowed = SecurityGuard.checkUrl(
        'http://192.168.1.1/a.m3u8',
        allowLan: true,
      );
      expect(allowed.allowed, isTrue);
    });

    test('#9 10.0.0.5 与 172.16.0.5 默认拒绝，开启局域网后放行', () {
      expect(SecurityGuard.checkUrl('http://10.0.0.5/a.m3u8').allowed, isFalse);
      expect(
        SecurityGuard.checkUrl('http://10.0.0.5/a.m3u8', allowLan: true)
            .allowed,
        isTrue,
      );

      expect(
        SecurityGuard.checkUrl('http://172.16.0.5/a.m3u8').allowed,
        isFalse,
      );
      expect(
        SecurityGuard.checkUrl('http://172.16.0.5/a.m3u8', allowLan: true)
            .allowed,
        isTrue,
      );
    });

    test('#10 拒绝 http://169.254.169.254/latest/meta-data（即使开启局域网开关）', () {
      final res = SecurityGuard.checkUrl(
        'http://169.254.169.254/latest/meta-data',
        allowLan: true,
      );
      expect(res.allowed, isFalse);
      expect(res.reason, SecurityBlockReason.linkLocalAddress);
    });

    test('#11 带 token 的公网地址放行播放，日志脱敏为 token=***', () {
      const url = 'https://example.com/api?token=SECRET123&ac=list';
      expect(SecurityGuard.checkUrl(url).allowed, isTrue);
      expect(
        LogSanitizer.sanitize(url),
        'https://example.com/api?token=***&ac=list',
      );
    });

    test('#12 URL userinfo 脱敏为 ***@', () {
      const url = 'https://user:pass@example.com/a.m3u8';
      expect(
        LogSanitizer.sanitize(url),
        'https://***@example.com/a.m3u8',
      );
    });

    test('#13 .html 网页标记为非直链，不送入播放器', () {
      expect(
        SecurityGuard.isDirectPlayableStreamUrl(
          'https://example.com/play/1001.html',
        ),
        isFalse,
      );
      expect(
        SecurityGuard.isDirectPlayableStreamUrl(
          'https://example.com/streams/1001/ep01.m3u8',
        ),
        isTrue,
      );
    });
  });

  group('SecurityGuard · IPv6、混淆 IPv4 与代理 Fake-IP', () {
    test('拦截 IPv6 回环 / 链路本地 / 映射回环与普通 ULA，放行代理 fc00::/18 Fake-IP', () {
      expect(
        SecurityGuard.checkUrl('http://[::1]:8080/a.m3u8', allowLan: true)
            .allowed,
        isFalse,
      );
      expect(
        SecurityGuard.checkUrl('http://[fe80::1]/a.m3u8', allowLan: true)
            .allowed,
        isFalse,
      );
      expect(
        SecurityGuard.checkIpAddress(
          InternetAddress('::ffff:127.0.0.1'),
          allowLan: true,
        ).allowed,
        isFalse,
      );
      expect(
        SecurityGuard.checkUrl('http://[fd00::1]/a.m3u8').allowed,
        isFalse,
      );
      expect(
        SecurityGuard.checkUrl('http://[fc00:4000::1]/a.m3u8').allowed,
        isFalse,
      );
      expect(
        SecurityGuard.checkUrl('http://[fd00::1]/a.m3u8', allowLan: true)
            .allowed,
        isTrue,
      );
      // 代理软件 IPv6 Fake-IP (fc00::/18) 默认放行不误拦。
      expect(
        SecurityGuard.checkUrl('https://[fc00::1234]/a.m3u8').allowed,
        isTrue,
      );
      expect(
        SecurityGuard.checkUrl('https://[fc00:0:3fff::1]/a.m3u8').allowed,
        isTrue,
      );
    });

    test('拦截十进制整数、十六进制、八进制及省略点分回环 IPv4', () {
      expect(
        SecurityGuard.checkUrl('http://2130706433/a.m3u8', allowLan: true)
            .allowed,
        isFalse,
      );
      expect(
        SecurityGuard.checkUrl('http://0x7f000001/a.m3u8', allowLan: true)
            .allowed,
        isFalse,
      );
      expect(
        SecurityGuard.checkUrl('http://0177.0.0.1/a.m3u8', allowLan: true)
            .allowed,
        isFalse,
      );
      expect(
        SecurityGuard.checkUrl('http://127.1/a.m3u8', allowLan: true).allowed,
        isFalse,
      );
    });

    test('拦截 IPv4-compatible IPv6 (::7f00:1) 与 NAT64 (64:ff9b::7f00:1)', () {
      expect(
        SecurityGuard.checkUrl('http://[::7f00:1]/a.m3u8', allowLan: true)
            .allowed,
        isFalse,
      );
      expect(
        SecurityGuard.checkIpAddress(
          InternetAddress('::7f00:1'),
          allowLan: true,
        ).allowed,
        isFalse,
      );
      expect(
        SecurityGuard.checkUrl('http://[::c0a8:101]/a.m3u8', allowLan: false)
            .allowed,
        isFalse,
      );
      expect(
        SecurityGuard.checkUrl('http://[::c0a8:101]/a.m3u8', allowLan: true)
            .allowed,
        isTrue,
      );
      expect(
        SecurityGuard.checkUrl(
          'http://[64:ff9b::7f00:1]/a.m3u8',
          allowLan: true,
        ).allowed,
        isFalse,
      );
    });

    test('保留代理软件 Fake-IP 198.18.0.0/15 不误拦', () {
      expect(
        SecurityGuard.checkUrl('https://198.18.0.12/a.m3u8').allowed,
        isTrue,
      );
    });
  });

  group('HtmlSanitizer & LogSanitizer 边界', () {
    test('剔除 script 与标签后保留纯文本正文', () {
      expect(
        HtmlSanitizer.toPlainText('<p><script>alert(1)</script>正文</p>'),
        '正文',
      );
      expect(
        HtmlSanitizer.toPlainText(
          '<div><style>.a{color:red}</style>第一行<br/>第二行&amp;测试</div>',
        ),
        '第一行\n第二行&测试',
      );
    });

    test('脱敏错误文本中的多个敏感参数和附加头', () {
      const msg =
          '失败：https://example.com/live?auth=abc&api_key=xyz&pg=1|Cookie=sid123&Referer=https://example.com/';
      final sanitized = LogSanitizer.sanitize(msg);
      expect(sanitized, isNot(contains('abc')));
      expect(sanitized, isNot(contains('xyz')));
      expect(sanitized, isNot(contains('sid123')));
      expect(sanitized, contains('pg=1'));
    });
  });

  group('AppPlayerController · 安全加固、leavePage 隔离与软解告警过滤', () {
    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
    });

    test('播放直链域名解析为 127.0.0.1 时立即拦截（即使开启局域网开关）', () async {
      final controller = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) async => [InternetAddress('127.0.0.1')],
      );
      addTearDown(controller.disposeOnce);

      final ok = await controller.openRemoteStream(
        'https://rebind.example.com/live.m3u8',
        allowLan: true,
      );
      expect(ok, isFalse);
      expect(controller.statusText, contains('回环地址'));
    });

    test('播放直链域名解析为 192.168.1.50：默认拦截，开启局域网后放行', () async {
      final controller = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) async => [InternetAddress('192.168.1.50')],
      );
      addTearDown(controller.disposeOnce);

      final blocked = await controller.openRemoteStream(
        'https://nas.example.com/live.m3u8',
        allowLan: false,
      );
      expect(blocked, isFalse);
      expect(controller.statusText, contains('局域网地址'));

      final allowed = await controller.openRemoteStream(
        'https://nas.example.com/live.m3u8',
        allowLan: true,
      );
      expect(allowed, isTrue);
    });

    test('非法 URL 不会破坏当前已在播的合法流，且快速切集不会旧覆盖新', () async {
      final slowCompleter = Completer<List<InternetAddress>>();
      final controller = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (host) {
          if (host == 'slow.example.com') {
            return slowCompleter.future;
          }
          return Future.value([InternetAddress('93.184.216.34')]);
        },
      );
      addTearDown(controller.disposeOnce);

      final firstFuture = controller.openRemoteStream(
        'https://slow.example.com/ep1.m3u8',
        title: '第1集',
        allowLan: false,
      );
      final secondOk = await controller.openRemoteStream(
        'https://fast.example.com/ep2.m3u8',
        title: '第2集',
        allowLan: false,
      );
      slowCompleter.complete([InternetAddress('93.184.216.34')]);
      final firstOk = await firstFuture;

      expect(secondOk, isTrue);
      expect(firstOk, isFalse);
      expect(controller.currentTitle, '第2集');

      // 传入非法地址被拦截，当前合法流元信息保持不被清空。
      final badOk = await controller.openRemoteStream(
        'file:///etc/passwd',
        allowLan: true,
      );
      expect(badOk, isFalse);
      expect(controller.currentTitle, '第2集');
      expect(controller.currentUrlSanitized, contains('ep2.m3u8'));
    });

    test('leavePage(owner) 仅停止本页会话，绝不误杀已接管的新详情页', () async {
      final controller = AppPlayerController(enableNativePlayer: false);
      addTearDown(controller.disposeOnce);

      final ownerA = Object();
      final ownerB = Object();

      await controller.openRemoteStream(
        'https://example.com/movieA.m3u8',
        title: '影片A',
        allowLan: false,
        callbackOwner: ownerA,
      );
      await controller.openRemoteStream(
        'https://example.com/movieB.m3u8',
        title: '影片B',
        allowLan: false,
        callbackOwner: ownerB,
      );

      // 旧页 A 销毁触发 leavePage(ownerA) -> 不影响正在播的影片 B。
      await controller.leavePage(ownerA);
      expect(controller.currentTitle, '影片B');
      expect(controller.hasActiveMedia, isTrue);

      // 当前页 B 离开触发 leavePage(ownerB) -> 彻底清空状态杜绝残影。
      await controller.leavePage(ownerB);
      expect(controller.currentTitle, isEmpty);
      expect(controller.hasActiveMedia, isFalse);
      expect(controller.isPlaying, isFalse);
    });

    test('过滤 libmpv 软硬解回退非致命告警，起播期间保护快捷键操作', () async {
      expect(
        AppPlayerController.isRecoverableWarning(
          'vd: Using hardware decoding (d3d11va) failed, falling back to software',
        ),
        isTrue,
      );
      expect(
        AppPlayerController.isRecoverableWarning('Failed to open https://...'),
        isFalse,
      );

      final controller = AppPlayerController(enableNativePlayer: false);
      addTearDown(controller.disposeOnce);
      controller.debugOpening = true;
      final beforeStatus = controller.statusText;
      await controller.playOrPause();
      expect(controller.statusText, beforeStatus);
    });

    test('播放前 DNS 超时、报错或返回空列表时必须 Fail-Closed 拦截', () async {
      final emptyDnsController = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) async => const <InternetAddress>[],
      );
      addTearDown(emptyDnsController.disposeOnce);
      expect(
        await emptyDnsController.openRemoteStream(
          'https://empty.example.com/live.m3u8',
          allowLan: true,
        ),
        isFalse,
      );

      final errorDnsController = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) async => throw const SocketException('NXDOMAIN'),
      );
      addTearDown(errorDnsController.disposeOnce);
      expect(
        await errorDnsController.openRemoteStream(
          'https://nxdomain.example.com/live.m3u8',
          allowLan: true,
        ),
        isFalse,
      );
      expect(errorDnsController.statusText, contains('无法解析播放域名'));

      final timeoutDnsController = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) => Future<List<InternetAddress>>.error(
          TimeoutException('slow dns'),
        ),
      );
      addTearDown(timeoutDnsController.disposeOnce);
      expect(
        await timeoutDnsController.openRemoteStream(
          'https://slowdns.example.com/live.m3u8',
          allowLan: true,
        ),
        isFalse,
      );
      expect(timeoutDnsController.statusText, contains('超时'));
    });

    test('断流重连前复检 DNS，拦截 TTL=0 DNS Rebinding 切往 127.0.0.1', () async {
      var lookupCount = 0;
      final controller = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (_) async {
          lookupCount += 1;
          if (lookupCount == 1) {
            return [InternetAddress('93.184.216.34')];
          }
          return [InternetAddress('127.0.0.1')];
        },
      );
      addTearDown(controller.disposeOnce);

      final initialOk = await controller.openRemoteStream(
        'https://rebinding.example.com/live.m3u8',
        allowLan: true,
      );
      expect(initialOk, isTrue);

      final reconnectOk = await controller.debugVerifyActiveReconnectSafety();
      expect(reconnectOk, isFalse);
      expect(controller.statusText, contains('重连已拦截'));
      expect(controller.statusText, contains('回环地址'));
    });

    test('_handleCompleted 按代次去重，且在 stop() 或重连中绝不误触发连播', () async {
      final controller = AppPlayerController(enableNativePlayer: false);
      addTearDown(controller.disposeOnce);

      var completedCalls = 0;
      await controller.openRemoteStream(
        'https://example.com/ep1.m3u8',
        allowLan: false,
        onCompleted: () => completedCalls += 1,
      );

      controller.debugRetrying = true;
      controller.debugEmitCompleted();
      await Future<void>.delayed(Duration.zero);
      expect(completedCalls, 0);

      controller.debugRetrying = false;
      controller.debugEmitCompleted();
      controller.debugEmitCompleted();
      await Future<void>.delayed(Duration.zero);
      expect(completedCalls, 1);

      await controller.openRemoteStream(
        'https://example.com/ep2.m3u8',
        allowLan: false,
        onCompleted: () => completedCalls += 1,
      );
      await controller.stop();
      controller.debugEmitCompleted();
      await Future<void>.delayed(Duration.zero);
      expect(completedCalls, 1);
    });

    test('SecurityGuard.isUncOrDevicePath 精准拦截 Windows UNC 与设备路径', () {
      expect(
        SecurityGuard.isUncOrDevicePath(r'\\attacker\share\evil.json'),
        isTrue,
      );
      expect(
        SecurityGuard.isUncOrDevicePath('//attacker/share/evil.json'),
        isTrue,
      );
      expect(
        SecurityGuard.isUncOrDevicePath(r'\/attacker\share\evil.json'),
        isTrue,
      );
      expect(
        SecurityGuard.isUncOrDevicePath(r'\\?\UNC\attacker\share\evil.json'),
        isTrue,
      );
      expect(
        SecurityGuard.isUncOrDevicePath(r'\\.\PhysicalDrive0'),
        isTrue,
      );
      expect(
        SecurityGuard.isUncOrDevicePath('file:///C:/backup.json'),
        isTrue,
      );
      expect(
        SecurityGuard.isUncOrDevicePath(r'D:\backups\box.json'),
        isFalse,
      );
      expect(
        SecurityGuard.isUncOrDevicePath('/storage/emulated/0/Download/box.json'),
        isFalse,
      );
    });
  });
}
