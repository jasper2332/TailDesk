import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/tailnet/taildesk_health.dart';
import 'package:flutter_hbb/tailnet/taildesk_home_page.dart';
import 'package:flutter_hbb/tailnet/tailscale_status.dart';
import 'package:flutter_test/flutter_test.dart';

const _status = TailnetStatus(
  backendState: 'Running',
  self: TailnetDevice(
      id: 'self',
      name: 'host',
      address: '100.80.1.2',
      os: 'linux',
      online: true),
);
const _easy = '''
Report:
  * UDP: true
  * IPv4: yes, 192.0.2.1:41641
  * IPv6: no, but OS has support
  * MappingVariesByDestIP: false
  * Nearest DERP: Hong Kong
  * DERP latency:
    - tok: 11ms    (Tokyo)
    - hkg: 12.4ms  (Hong Kong)
''';

void main() {
  test('flags only IPv4 interfaces inside 198.18.0.0/15', () {
    final ordinary = [
      '198.17.255.255',
      '198.20.0.0',
      '100.80.1.2',
      '192.168.1.1',
      'fd00::1'
    ].map(InternetAddress.new);
    expect(hasFakeIpInterface(ordinary), isFalse);
    expect(hasFakeIpInterface([]), isFalse);
    for (final address in ['198.18.0.0', '198.19.255.255']) {
      expect(
          hasFakeIpInterface([...ordinary, InternetAddress(address)]), isTrue);
    }
  });

  test('parses NAT, IP availability and latency of the named DERP', () {
    final easy = TailnetNetcheck.parse(_easy);
    expect(easy.udp, isTrue);
    expect(easy.mappingVariesByDestIP, isFalse);
    expect(easy.ipv4, 'yes, 192.0.2.1:41641');
    expect(easy.ipv6, 'no, but OS has support');
    expect(easy.nearestDerp, 'Hong Kong');
    expect(easy.latency, '12.4ms');
    final hard =
        TailnetNetcheck.parse(_easy.replaceFirst('IP: false', 'IP: true'));
    expect(hard.mappingVariesByDestIP, isTrue);
    final partial = TailnetNetcheck.parse(
        '* UDP: false\n* MappingVariesByDestIP: \n* Nearest DERP: unknown (no response to latency probes)');
    expect(partial.udp, isFalse);
    expect(partial.mappingVariesByDestIP, isNull);
    expect(partial.ipv4, isNull);
    expect(partial.ipv6, isNull);
    expect(partial.nearestDerp, isNull);
    expect(partial.latency, isNull);
  });

  test('reports failures and incomplete probes independently of local settings',
      () {
    TaildeskHealthReport report(TailnetNetcheck net,
            {bool? tun = false,
            bool stopped = false,
            bool hosting = true,
            bool trust = false}) =>
        TaildeskHealthReport(
            status: stopped
                ? const TailnetStatus(backendState: 'Stopped')
                : _status,
            netcheck: net,
            tunConflict: tun,
            serviceStopped: stopped,
            hostingEnabled: hosting,
            trustOwner: trust);
    TaildeskHealthItem item(TaildeskHealthReport r, String title) =>
        r.items.singleWhere((i) => i.title == title);
    final healthy = report(TailnetNetcheck.parse(_easy));
    expect(
        healthy.items.every((i) => i.level == TaildeskHealthLevel.ok), isTrue);
    expect(item(healthy, 'NAT 打洞友好度').advice, contains('Easy NAT'));
    expect(item(healthy, '同账号免密信任').advice, contains('已关闭'));
    final hard = report(
        const TailnetNetcheck(udp: true, mappingVariesByDestIP: true),
        tun: true,
        hosting: false,
        trust: true);
    expect(item(hard, 'NAT 打洞友好度').level, TaildeskHealthLevel.warn);
    expect(item(hard, 'NAT 打洞友好度').advice, contains('对称 NAT'));
    expect(item(hard, '代理 TUN 冲突').advice, contains('放行'));
    expect(item(hard, '被控服务').level, TaildeskHealthLevel.warn);
    expect(item(hard, '同账号免密信任').level, TaildeskHealthLevel.warn);
    final offline =
        report(const TailnetNetcheck(udp: false), tun: null, stopped: true);
    expect(item(offline, 'Tailscale 连接').level, TaildeskHealthLevel.error);
    expect(item(offline, 'NAT 打洞友好度').level, TaildeskHealthLevel.error);
    expect(item(offline, '代理 TUN 冲突').advice, contains('无法读取'));
    final missing = report(const TailnetNetcheck(error: '超时'));
    expect(item(missing, 'NAT 打洞友好度').level, TaildeskHealthLevel.warn);
    expect(item(missing, 'NAT 打洞友好度').advice, contains('超时'));
    expect(item(missing, '最近 DERP 中继').level, TaildeskHealthLevel.warn);
  });

  testWidgets(
      'home detects TUN in the background and runs diagnostics on demand',
      (tester) async {
    var checks = 0;
    var tun = true;
    var tunChecks = 0;
    var rebinds = 0;
    final rebound = Completer<bool>();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: TaildeskHomePage(
      onConnect: (_) async {},
      onHostingChanged: (_) async {},
      onSetPassword: () {},
      onSecurity: () {},
      onStartService: () {},
      hostingEnabled: true,
      trustOwner: true,
      onTrustOwnerChanged: (_) async {},
      serviceStopped: false,
      setupHelp: const SizedBox.shrink(),
      health: TaildeskHealthChecks(
          loadStatus: () async => _status,
          checkTun: () async {
            tunChecks++;
            return tun;
          },
          netcheck: () async {
            checks++;
            return TailnetNetcheck.parse(_easy);
          },
          rebind: () {
            rebinds++;
            return rebound.future;
          }),
    ))));
    await tester.pump();
    expect(checks, 0);
    if (isTaildesk) {
      expect(tunChecks, 1);
      await tester.tap(find.text('详情'));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      for (final title in [
        '连接健康体检',
        'Tailscale 连接',
        '代理 TUN 冲突',
        'NAT 打洞友好度',
        '最近 DERP 中继',
        '被控服务',
        '同账号免密信任'
      ]) {
        expect(find.descendant(of: dialog, matching: find.text(title)),
            findsOneWidget);
      }
      expect(find.text('Hong Kong · 12.4ms'), findsOneWidget);
      expect(checks, 1);
      await tester.tap(find.text('重新检测'));
      await tester.pumpAndSettle();
      expect(checks, 2);
      final rebind = find.widgetWithText(TextButton, '全局重新打洞 (Rebind)');
      await tester.tap(rebind);
      await tester.pump();
      expect(tester.widget<TextButton>(rebind).onPressed, isNull);
      rebound.complete(true);
      await tester.pumpAndSettle();
      expect(rebinds, 1);
      expect(checks, 3);
      expect(find.text('已请求重新打洞。'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('收起告警'));
      await tester.pump();
      expect(find.text('详情'), findsNothing);
      tun = false;
      await tester.tap(find.text('连接体检'));
      await tester.pumpAndSettle();
      expect(find.text('本机网卡未使用 198.18.0.0/15 网段。'), findsOneWidget);
    } else {
      expect(tunChecks, 0);
      expect(find.text('详情'), findsNothing);
      expect(find.text('连接体检'), findsNothing);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
