import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/tailnet/taildesk_android_network.dart';
import 'package:flutter_hbb/tailnet/taildesk_android_remote_controls.dart';
import 'package:flutter_hbb/tailnet/taildesk_android_settings.dart';
import 'package:flutter_hbb/tailnet/taildesk_android_widgets.dart';
import 'package:flutter_hbb/tailnet/taildesk_telemetry.dart';
import 'package:flutter_hbb/tailnet/taildesk_theme.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('opens a computer through its Tailscale address', (tester) async {
    String? connected;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaildeskAndroidConnectForm(
          localAddress: '100.80.1.1',
          onConnect: (address) async => connected = address,
        ),
      ),
    ));

    await tester.enterText(find.byType(TextField), ' 100.80.1.2 ');
    await tester.tap(find.text('连接电脑'));
    await tester.pumpAndSettle();

    expect(connected, '100.80.1.2');
  });

  testWidgets('rejects public IDs, other networks and the phone itself',
      (tester) async {
    var connections = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaildeskAndroidConnectForm(
          localAddress: '100.80.1.1',
          onConnect: (_) async => connections++,
        ),
      ),
    ));

    for (final address in [
      '123456789',
      '192.168.1.2',
      '100.128.0.1',
      '100.80.1.2:21119',
      '100.080.1.2',
      '100.80.1.1',
    ]) {
      await tester.enterText(find.byType(TextField), address);
      await tester.tap(find.text('连接电脑'));
      await tester.pumpAndSettle();
    }

    expect(connections, 0);
    expect(find.text('这是手机本机地址，请输入电脑的地址。'), findsOneWidget);
  });

  testWidgets('accepts :21118 port and normalizes to bare tailnet IPv4',
      (tester) async {
    String? connected;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaildeskAndroidConnectForm(
          localAddress: '100.80.1.1',
          onConnect: (address) async => connected = address,
        ),
      ),
    ));

    await tester.enterText(find.byType(TextField), ' 100.80.1.2:21118 ');
    await tester.tap(find.text('连接电脑'));
    await tester.pumpAndSettle();

    expect(connected, '100.80.1.2');
    expect(await resolveTaildeskTarget('100.82.7.4:21118'), '100.82.7.4');
    expect(await resolveTaildeskTarget('100.82.7.4:21119'), isNull);
  });

  testWidgets('requires the phone to connect to Tailscale', (tester) async {
    var connected = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaildeskAndroidConnectForm(
          localAddress: null,
          onConnect: (_) async => connected = true,
        ),
      ),
    ));

    await tester.enterText(find.byType(TextField), '100.80.1.2');
    await tester.tap(find.text('连接电脑'));
    await tester.pumpAndSettle();

    expect(connected, isFalse);
    expect(find.text('请先打开 Tailscale 并连接同一网络。'), findsOneWidget);
  });

  testWidgets('connects to a computer by its Tailscale device name',
      (tester) async {
    String? connected;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaildeskAndroidConnectForm(
          localAddress: '100.80.1.1',
          resolve: (input) async => input == 'ly-1' ? '100.82.7.4' : null,
          onConnect: (address) async => connected = address,
        ),
      ),
    ));

    await tester.enterText(find.byType(TextField), 'ly-1');
    await tester.tap(find.text('连接电脑'));
    await tester.pumpAndSettle();

    expect(connected, '100.82.7.4');
  });

  test('resolves device names to Tailscale addresses only', () async {
    var lookups = 0;
    Future<List<InternetAddress>> lookup(String host) async {
      lookups++;
      return [InternetAddress('192.168.1.5'), InternetAddress('100.82.7.4')];
    }

    expect(await resolveTaildeskTarget('ly-1', lookup: lookup), '100.82.7.4');
    expect(await resolveTaildeskTarget('123456789', lookup: lookup), isNull);
    expect(await resolveTaildeskTarget('192.168.1.5', lookup: lookup), isNull);
    expect(lookups, 1);
  });

  test('measures latency to an open port and reports a closed one', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((socket) => socket.destroy());
    final open = await probeTaildesk('127.0.0.1', port: server.port);
    final port = server.port;
    await server.close();
    final closed = await probeTaildesk('127.0.0.1', port: port);

    expect(open.reachable, isTrue);
    expect(closed.reachable, isFalse);
    expect(closed.level, TaildeskLinkLevel.unreachable);
    expect(closed.label, '连不上');
  });

  test('a six-second cold connection timeout is distinct from refusal',
      () async {
    for (final failure in [
      TimeoutException('deadline'),
      const SocketException(
          'Connection timed out, host: 100.80.1.2, port: 21118'),
      const SocketException('Connection failed',
          osError: OSError('Connection timed out', 110)),
      const SocketException('Connection refused'),
    ]) {
      final result = await IOOverrides.runZoned(
          () => probeTaildesk('100.80.1.2'), socketConnect: (host, port,
              {sourceAddress, sourcePort = 0, timeout}) async {
        expect(timeout, const Duration(seconds: 6));
        throw failure;
      });
      final refused =
          failure is SocketException && failure.message == 'Connection refused';
      expect(result.level,
          refused ? TaildeskLinkLevel.unreachable : TaildeskLinkLevel.timeout);
      expect(result.label, refused ? '连不上' : '响应慢');
      expect(taildeskLinkHint(result), contains(refused ? '未开启被控接入' : '5G'));
    }
  });

  testWidgets(
      'resume card badges are legible and allow connecting at every level',
      (tester) async {
    var connections = 0;
    for (final brightness in Brightness.values) {
      final scheme =
          ColorScheme.fromSeed(seedColor: Colors.blue, brightness: brightness);
      for (final probe in const [
        TaildeskProbe(Duration(milliseconds: 12)),
        TaildeskProbe(Duration(milliseconds: 55)),
        TaildeskProbe(Duration(milliseconds: 120)),
        TaildeskProbe.timeout(),
        TaildeskProbe.unreachable(),
      ]) {
        await tester.pumpWidget(MaterialApp(
          theme: ThemeData(colorScheme: scheme),
          home: Scaffold(
              body: TaildeskAndroidResumeCard(
            computer: const TaildeskComputer(address: '100.80.1.2'),
            probe: probe,
            onConnect: () => connections++,
          )),
        ));
        await tester.pumpAndSettle();
        final badge = find.byType(TaildeskLatencyBadge);
        expect(tester.widget<TaildeskLatencyBadge>(badge).onPrimaryContainer,
            isTrue);
        final capsule = tester.widget<Container>(
            find.descendant(of: badge, matching: find.byType(Container)));
        final background = (capsule.decoration as BoxDecoration).color!;
        expect(background, scheme.surface.withOpacity(0.92));
        final text = tester.widget<Text>(find.text(probe.label)).style!.color!;
        final surface = Color.alphaBlend(background, scheme.primaryContainer)
            .computeLuminance();
        final ink = text.computeLuminance();
        expect((max(ink, surface) + 0.05) / (min(ink, surface) + 0.05),
            greaterThanOrEqualTo(4.5));
        await tester.tap(find.text('连接'));
      }
    }
    expect(connections, 10);
  });

  test('retries a dropped session only for Tailscale direct connections', () {
    expect(
        isTaildeskReconnectableError('error', 'Connection Error',
            'Failed to connect to 100.82.7.4:21118: Please try later'),
        isTrue);
    expect(
        isTaildeskReconnectableError('error', 'Connection Error',
            'Failed to connect to 192.168.1.5:21118: Please try later'),
        isFalse);
    expect(
        isTaildeskReconnectableError(
            'error', 'Connection Error', 'Wrong Password'),
        isFalse);
  });

  testWidgets('Android controller settings, control sheet and Mac/Win keybars work cleanly',
      (tester) async {
    var released = 0;
    await tester.pumpWidget(MaterialApp(
      theme: TaildeskTheme.light(),
      home: Scaffold(
        body: TaildeskAndroidSettingsView(
          data: const TaildeskAndroidSettingsData(),
          onDefaultQualityChanged: (_) {},
          onHwCodecChanged: (_) {},
          onTouchModeChanged: (_) {},
          onKeepScreenOnChanged: (_) {},
          onThemeModeChanged: (_) {},
        ),
      ),
    ));
    expect(find.textContaining('纯主控端'), findsOneWidget);

    await tester.pumpWidget(MaterialApp(
      theme: TaildeskTheme.dark(),
      home: Scaffold(
        body: Column(
          children: [
            Expanded(
              child: TaildeskAndroidControlSheet(
                profile: TaildeskQualityProfile.smartOffice,
                touchMode: false,
                viewStyle: 'adaptive',
                onSelectQuality: (_) {},
                onTouchModeChanged: (_) {},
                onViewStyleChanged: (_) {},
                onSwitchDisplay: (_) {},
                onFitResolution: () {},
                onToggleKeyBar: () {},
                onOpenKeyboard: () {},
                onToggleDiagnostics: () {},
                onToggleMute: () {},
                onReleaseModifiers: () => released++,
                onDisconnect: () {},
              ),
            ),
            TaildeskAndroidKeyBar(
              isMacPeer: true,
              ctrl: false,
              alt: false,
              shift: false,
              command: true,
              onCtrlChanged: (_) {},
              onAltChanged: (_) {},
              onShiftChanged: (_) {},
              onCommandChanged: (_) {},
              onSendKey: (_) {},
              onCopy: () {},
              onPaste: () {},
              onUndo: () {},
              onReleaseAll: () => released++,
              onClose: () {},
            ),
          ],
        ),
      ),
    ));
    expect(find.text('TailDesk 控制台'), findsOneWidget);
    expect(find.text('Opt'), findsOneWidget);
    expect(find.text('Cmd'), findsOneWidget);
    await tester.ensureVisible(find.text('松键'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('松键'));
    expect(released, 1);
  });
}
