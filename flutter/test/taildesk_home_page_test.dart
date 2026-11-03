import 'package:flutter/material.dart';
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
    bool? hosting;
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
        body: TaildeskHomePage(
          onConnect: (_) async {},
          onHostingChanged: (value) async => hosting = value,
          onSetPassword: () {},
          onSecurity: () {},
          onStartService: () {},
          hostingEnabled: false,
          serviceStopped: false,
          setupHelp: const SizedBox.shrink(),
        ),
      )));
    });

    expect(find.text('TailDesk'), findsOneWidget);
    expect(find.text('设置访问密码'), findsOneWidget);
    await tester.tap(find.byType(SwitchListTile));
    await tester.pump();
    expect(hosting, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
