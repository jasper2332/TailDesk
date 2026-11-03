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
}
