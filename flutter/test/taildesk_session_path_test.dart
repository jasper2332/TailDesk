import 'dart:async';

import 'package:flutter_hbb/tailnet/taildesk_android_network.dart';
import 'package:flutter_hbb/tailnet/taildesk_session_path.dart';
import 'package:flutter_hbb/tailnet/tailscale_status.dart';
import 'package:flutter_test/flutter_test.dart';

const address = '100.82.7.4';

TailnetStatus snapshot({bool direct = false, bool active = true}) =>
    TailnetStatus.fromJson({
      'BackendState': 'Running',
      'Self': {
        'TailscaleIPs': ['100.64.0.1'],
      },
      'Peer': {
        'work': {
          'TailscaleIPs': [address],
          'Online': true,
          'Active': active,
          'CurAddr': direct ? '192.0.2.3:42' : '',
          'Relay': 'tok',
        }
      },
    });

void main() {
  for (final high in ['best', 'custom']) {
    testWidgets(
        'two consecutive relay samples lower $high and direct restores it',
        (tester) async {
      var current = high;
      var loads = 0;
      var status = snapshot();
      final writes = <String>[];
      final controller = TaildeskSessionPathController(
        peerAddress: address,
        load: () async {
          loads++;
          return status;
        },
        getImageQuality: () async => current,
        setImageQuality: (q) async {
          current = q;
          writes.add(q);
        },
      );
      controller.start();
      await tester.pump();
      expect(controller.label, '中继(tok)');
      expect(writes, isEmpty);
      status = snapshot(active: false);
      await tester.pump(const Duration(seconds: 8));
      expect(controller.path, TaildeskPath.unknown);
      status = snapshot();
      await tester.pump(const Duration(seconds: 8));
      expect(writes, isEmpty);
      await tester.pump(const Duration(seconds: 8));
      expect(writes, ['balanced']);
      status = snapshot(direct: true);
      await tester.pump(const Duration(seconds: 8));
      expect(controller.path, TaildeskPath.direct);
      expect(writes, ['balanced', high]);
      controller.dispose();
      await tester.pump(const Duration(seconds: 16));
      expect(loads, 5);
    });
  }

  test('user changes during relay take precedence, including choosing balanced',
      () async {
    for (final choice in ['low', 'best', 'balanced']) {
      var q = 'best';
      var status = snapshot();
      final writes = <String>[];
      final controller = TaildeskSessionPathController(
        peerAddress: address,
        load: () async => status,
        getImageQuality: () async => q,
        setImageQuality: (value) async {
          q = value;
          writes.add(value);
        },
      );
      await controller.refresh();
      await controller.refresh();
      if (choice == 'balanced') controller.userSelectedQuality();
      q = choice;
      await controller.refresh();
      await controller.refresh();
      status = snapshot(direct: true);
      await controller.refresh();
      expect(q, choice);
      expect(writes, ['balanced']);
      controller.dispose();
    }
  });

  test('closing a relayed session releases its temporary quality setting',
      () async {
    var quality = 'custom';
    final controller = TaildeskSessionPathController(
      peerAddress: address,
      load: () async => snapshot(),
      getImageQuality: () async => quality,
      setImageQuality: (next) async => quality = next,
    );
    await controller.refresh();
    await controller.refresh();
    expect(quality, 'balanced');
    await controller.finish();
    expect(quality, 'custom');
    controller.dispose();
  });

  test('ending a session does not wait for a stalled status request', () async {
    final status = Completer<TailnetStatus>();
    final controller = TaildeskSessionPathController(
      peerAddress: address,
      load: () => status.future,
      getImageQuality: () async => 'best',
      setImageQuality: (_) async => fail('quality write after close'),
    );
    final pending = controller.refresh();
    await controller.finish();
    controller.dispose();
    status.complete(snapshot());
    await pending;
  });

  test('rebind coalesces clicks, pings and refreshes the path immediately',
      () async {
    final gate = Completer<bool>();
    final calls = <String>[];
    var direct = false;
    final controller = TaildeskSessionPathController(
      peerAddress: address,
      load: () async {
        calls.add('status');
        return snapshot(direct: direct);
      },
      rebind: () {
        calls.add('rebind');
        return gate.future;
      },
      ping: (ip) async {
        calls.add('ping $ip');
        direct = true;
        return TailnetPingResult.parse('pong from pc via 192.0.2.3:42 in 5ms');
      },
      getImageQuality: () async => 'balanced',
      setImageQuality: (_) async => fail('unexpected quality change'),
    );
    await controller.refresh();
    final first = controller.triggerRebind();
    expect(controller.rebindInProgress, isTrue);
    await controller.triggerRebind();
    gate.complete(true);
    await first;
    expect(calls, ['status', 'rebind', 'ping $address', 'status']);
    expect(controller.rebindInProgress, isFalse);
    expect(controller.path, TaildeskPath.direct);
    controller.dispose();
  });

  test('only transport failures for the current tailnet peer are retryable',
      () {
    bool retry(String text, {String id = address}) =>
        isTaildeskReconnectableError('error', 'Connection Error', text,
            peerId: id);
    for (final text in [
      'Failed to connect to $address:21118: Please try later',
      'Connection reset',
      'Reset by peer',
      'Reset by the peer',
      'Connection reset by peer (os error 54)',
      'Broken pipe',
      'forcibly closed',
      'An existing connection was forcibly closed by the remote host. (os error 10054)',
      'Operation timed out',
      'timed out',
      'Timeout',
      'unexpected EOF',
      'network is unreachable',
      'Connection aborted',
      'aborted',
      'closed',
      'Connection refused (os error 61): Please try later',
    ]) {
      expect(retry(text), isTrue, reason: text);
    }
    for (final text in [
      'Wrong Password',
      'No password access',
      'Access denied',
      'Permission denied (os error 13)',
      'Connection not allowed',
      'Privacy mode',
      'Kicked out',
      'Closed manually by the peer',
      'Closed manually by web console',
      'Connection closed by administrator',
      'Connection failed due to inactivity',
      '2FA required',
      'Reset by peer: Access denied',
      'Failed to connect to $address:21118: Wrong Password',
      'Failed to connect to 100.64.2.3:21118',
      'Failed to connect to $address:1234',
    ]) {
      expect(retry(text), isFalse, reason: text);
    }
    expect(retry('Broken pipe', id: '$address:21118'), isTrue);
    expect(retry('Broken pipe', id: '$address:21119'), isFalse);
    expect(retry('Broken pipe', id: '12345678'), isFalse);
    expect(retry('Broken pipe', id: '100.128.0.1'), isFalse);
    expect(
        isTaildeskReconnectableError('error', 'Privacy mode', 'closed',
            peerId: address),
        isFalse);
  });
}
