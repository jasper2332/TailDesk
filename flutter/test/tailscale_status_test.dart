import 'package:flutter_hbb/tailnet/tailscale_status.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('lists tailnet peers and excludes the local device', () {
    final self = {
      'ID': 'self',
      'HostName': 'home-mac',
      'TailscaleIPs': ['100.64.0.1', 'fd7a:115c:a1e0::1'],
      'OS': 'macOS',
      'Online': true,
    };
    final status = TailnetStatus.fromJson({
      'BackendState': 'Running',
      'Self': self,
      'Peer': {
        'self-key': self,
        'offline-key': {
          'ID': 'offline',
          'HostName': 'spare-windows',
          'TailscaleIPs': ['100.127.255.254'],
          'OS': 'windows',
          'Online': false,
        },
        'work-key': {
          'ID': 'work',
          'DNSName': 'work-windows.private.ts.net.',
          'TailscaleIPs': ['100.80.0.2'],
          'OS': 'windows',
          'Online': true,
        },
      },
    });

    expect(status.connected, isTrue);
    expect(status.error, isNull);
    expect(status.self?.address, '100.64.0.1');
    expect(status.peers.map((device) => device.name),
        ['work-windows', 'spare-windows']);
    expect(status.peers.map((device) => device.online), [true, false]);
  });

  test('requires Tailscale login before reporting a connection', () {
    final status = TailnetStatus.fromJson({'BackendState': 'NeedsLogin'});

    expect(status.connected, isFalse);
    expect(status.error, contains('登录'));
    expect(status.peers, isEmpty);
  });

  test('rejects non-tailnet and malformed addresses', () {
    final status = TailnetStatus.fromJson({
      'BackendState': 'Running',
      'Self': {
        'TailscaleIPs': ['192.168.1.1']
      },
      'Peer': {
        'public': {
          'TailscaleIPs': ['8.8.8.8']
        },
        'invalid': {
          'TailscaleIPs': ['100.64.300.1']
        },
        'missing': {},
      },
    });

    expect(status.connected, isFalse);
    expect(status.error, contains('IPv4'));
    expect(status.peers, isEmpty);
    expect(isTailnetAddress('100.63.255.255'), isFalse);
    expect(isTailnetAddress('100.128.0.0'), isFalse);
    expect(isTailnetAddress('100.64.0.0:21118'), isFalse);
    expect(isTailnetAddress('100.064.0.1'), isFalse);
    expect(isTailnetAddress('100. 64.0.1'), isFalse);
  });

  test('reads peer direct endpoint and relay region', () {
    final status = TailnetStatus.fromJson({
      'BackendState': 'Running',
      'Self': {
        'HostName': 'home-mac',
        'TailscaleIPs': ['100.64.0.1'],
      },
      'Peer': {
        'direct-key': {
          'HostName': 'work-pc',
          'TailscaleIPs': ['100.80.0.2'],
          'OS': 'windows',
          'Online': true,
          'CurAddr': '112.32.131.201:22328',
          'Relay': 'tok',
        },
        'relay-key': {
          'HostName': 'phone',
          'TailscaleIPs': ['100.80.0.3'],
          'OS': 'android',
          'Online': true,
          'CurAddr': '',
          'Relay': 'hkg',
        },
      },
    });

    final direct = status.peers.firstWhere((d) => d.name == 'work-pc');
    final relayed = status.peers.firstWhere((d) => d.name == 'phone');
    expect(direct.isDirect, isTrue);
    expect(direct.curAddr, '112.32.131.201:22328');
    expect(direct.relay, 'tok');
    expect(relayed.isDirect, isFalse);
    expect(relayed.relay, 'hkg');
  });

  test('parses direct, relay, and timeout tailscale ping output', () {
    final direct = TailnetPingResult.parse(
        'pong from ly-1 (100.82.7.4) via 112.32.131.201:22328 in 11ms');
    expect(direct.ok, isTrue);
    expect(direct.direct, isTrue);
    expect(direct.via, '112.32.131.201:22328');
    expect(direct.latency, '11ms');
    expect(direct.message, '直连 11ms');

    final relay = TailnetPingResult.parse(
        'pong from ly-1 (100.82.7.4) via DERP(tok) in 82ms');
    expect(relay.ok, isTrue);
    expect(relay.direct, isFalse);
    expect(relay.via, 'tok');
    expect(relay.latency, '82ms');
    expect(relay.message, '中继(tok) 82ms');

    final timeout = TailnetPingResult.parse(
        'ping "100.82.7.4" timed out\n2026/12/08 11:40:53 no reply');
    expect(timeout.ok, isFalse);
    expect(timeout.direct, isFalse);
    expect(timeout.message, '探测超时（未响应）');
  });
}
