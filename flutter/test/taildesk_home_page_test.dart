import 'package:flutter/material.dart';
import 'package:flutter_hbb/tailnet/taildesk_health.dart';
import 'package:flutter_hbb/tailnet/taildesk_home_page.dart';
import 'package:flutter_hbb/tailnet/tailscale_status.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('opens the selected online computer', (tester) async {
    String? selected;
    const device = TailnetDevice(
        id: 'work',
        name: 'work-pc',
        address: '100.80.1.2',
        os: 'windows',
        online: true);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
      body: TaildeskDeviceTile(
          device: device, onConnect: () => selected = device.address),
    )));

    await tester.tap(find.text('连接'));
    expect(selected, '100.80.1.2');
    expect(find.text('100.80.1.2 · 网络在线'), findsOneWidget);
  });

  testWidgets('does not open an offline computer', (tester) async {
    var connected = false;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
      body: TaildeskDeviceTile(
          device: const TailnetDevice(
              id: 'work',
              name: 'work-mac',
              address: '100.80.1.3',
              os: 'macOS',
              online: false),
          onConnect: () => connected = true),
    )));

    final button = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(button.onPressed, isNull);
    expect(connected, isFalse);
    expect(find.text('100.80.1.3 · 离线'), findsOneWidget);
  });

  testWidgets('shows host controls and reports the requested hosting setting',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var hosting = false;
    var trust = false;
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
              builder: (context, update) => TaildeskHomePage(
                    onConnect: (_) async {},
                    onHostingChanged: (value) async =>
                        update(() => hosting = value),
                    onSetPassword: () {},
                    onSecurity: () {},
                    onStartService: () {},
                    trustOwner: trust,
                    onTrustOwnerChanged: (value) async =>
                        update(() => trust = value),
                    hostingEnabled: hosting,
                    serviceStopped: false,
                    setupHelp: const SizedBox.shrink(),
                  )),
        ),
      ));
    });

    expect(find.text('TailDesk'), findsOneWidget);
    expect(find.text('设置访问密码'), findsOneWidget);
    final owner = find.widgetWithText(SwitchListTile, '同账号 Tailscale 设备免密接入');
    if (isTaildesk) {
      expect(tester.widget<SwitchListTile>(owner).onChanged, isNull);
    }
    await tester.tap(find.widgetWithText(SwitchListTile, '允许此电脑被控制'));
    await tester.pump();
    expect(hosting, isTrue);
    if (isTaildesk) {
      await tester.tap(owner);
      await tester.pump();
      expect(trust, isTrue);
      expect(tester.widget<SwitchListTile>(owner).value, isTrue);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('shows android icon, path status, and triggers ping probe',
      (tester) async {
    var probed = false;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
      body: Column(
        children: [
          TaildeskDeviceTile(
            device: const TailnetDevice(
              id: 'phone',
              name: 'xiaomi-15',
              address: '100.99.80.7',
              os: 'android',
              online: true,
              relay: 'hkg',
            ),
            onProbe: () => probed = true,
            onConnect: () {},
          ),
          TaildeskDeviceTile(
            device: const TailnetDevice(
              id: 'pc',
              name: 'work-pc',
              address: '100.82.7.4',
              os: 'windows',
              online: true,
              curAddr: '112.32.131.201:22328',
            ),
            onConnect: () {},
          ),
        ],
      ),
    )));

    expect(find.byIcon(Icons.smartphone_outlined), findsOneWidget);
    expect(find.text('100.99.80.7 · 网络在线 · 默认中继(hkg)'), findsOneWidget);
    expect(find.text('100.82.7.4 · 网络在线 · 直连'), findsOneWidget);

    await tester.tap(find.byTooltip('探测直连'));
    expect(probed, isTrue);
  });

  testWidgets('relayed desktop offers one rebind action while idle',
      (tester) async {
    int retries = 0;
    Future<void> show(String os,
            {bool online = true,
            String curAddr = '',
            String relay = 'tok',
            bool probing = false}) =>
        tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: TaildeskDeviceTile(
              device: TailnetDevice(
                id: 'peer',
                name: 'peer',
                address: '100.82.7.4',
                os: os,
                online: online,
                curAddr: curAddr,
                relay: relay,
              ),
              onConnect: () {},
              onRebind: () => retries++,
              probing: probing,
            ),
          ),
        ));

    await show('macOS');
    final action = find.byTooltip('重新打洞');
    await tester.tap(action);
    expect(retries, 1);
    await show('windows', probing: true);
    await tester.tap(action);
    expect(retries, 1);
    await show('linux', curAddr: '192.0.2.1:42');
    expect(action, findsNothing);
    await show('linux', relay: '');
    expect(action, findsNothing);
    await show('linux', online: false);
    expect(action, findsNothing);
    for (final os in ['Android', 'iOS']) {
      await show(os);
      expect(action, findsNothing);
    }
  });

  testWidgets('direct peer status overrides stale non-direct cached ping and normalizes :21118',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaildeskDeviceTile(
          device: const TailnetDevice(
            id: 'pc',
            name: 'work-pc',
            address: '100.82.7.4',
            os: 'windows',
            online: true,
            curAddr: '112.32.131.201:22328',
          ),
          ping: const TailnetPingResult(
            ok: true,
            direct: false,
            kind: TailnetPingViaKind.derp,
            via: 'tok',
            latency: '82ms',
            message: '中继(tok) 82ms',
          ),
          onConnect: () {},
        ),
      ),
    ));

    expect(find.text('100.82.7.4 · 网络在线 · 直连'), findsOneWidget);
    expect(find.text('100.82.7.4 · 中继(tok) 82ms'), findsNothing);

    String? connectedTo;
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaildeskHomePage(
          onConnect: (addr) async => connectedTo = addr,
          onHostingChanged: (_) async {},
          onSetPassword: () {},
          onSecurity: () {},
          onStartService: () {},
          hostingEnabled: true,
          trustOwner: false,
          onTrustOwnerChanged: (_) async {},
          serviceStopped: false,
          setupHelp: const SizedBox.shrink(),
          health: TaildeskHealthChecks(
            loadStatus: () async => const TailnetStatus(
              backendState: 'Running',
              self: TailnetDevice(
                id: 'self',
                name: 'ly',
                address: '100.82.7.4',
                os: 'windows',
                online: true,
              ),
            ),
            checkTun: () async => false,
          ),
        ),
      ),
    ));
    await tester.pump();

    await tester.enterText(find.byType(TextField), '100.80.1.2:21118');
    await tester.tap(find.text('连接电脑'));
    await tester.pump();
    expect(connectedTo, '100.80.1.2');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
