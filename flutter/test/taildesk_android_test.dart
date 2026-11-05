import 'package:flutter/material.dart';
import 'package:flutter_hbb/tailnet/taildesk_android_widgets.dart';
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
      '100.80.1.2:21118',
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
}
