import 'dart:async';
import 'dart:convert';
import 'dart:io';

bool isTailnetAddress(String value) {
  final octets = value.split('.');
  if (octets.length != 4) return false;
  if (octets
      .any((value) => !RegExp(r'^(0|[1-9][0-9]{0,2})$').hasMatch(value))) {
    return false;
  }
  final values = octets.map(int.tryParse).toList();
  if (values.any((value) => value == null || value < 0 || value > 255)) {
    return false;
  }
  return values[0] == 100 && values[1]! >= 64 && values[1]! <= 127;
}

class TailnetDevice {
  final String id;
  final String name;
  final String address;
  final String os;
  final bool online;

  const TailnetDevice({
    required this.id,
    required this.name,
    required this.address,
    required this.os,
    required this.online,
  });
}

class TailnetStatus {
  final String backendState;
  final TailnetDevice? self;
  final List<TailnetDevice> peers;
  final String? error;

  const TailnetStatus({
    required this.backendState,
    this.self,
    this.peers = const [],
    this.error,
  });

  bool get connected => backendState == 'Running' && self != null;

  factory TailnetStatus.fromJson(Map<String, dynamic> json) {
    final state = json['BackendState'] is String
        ? json['BackendState'] as String
        : 'Unknown';
    final self = _device(json['Self']);
    final peerMap = json['Peer'];
    final peers = <TailnetDevice>[];
    if (peerMap is Map) {
      for (final entry in peerMap.entries) {
        final device = _device(entry.value, entry.key.toString());
        if (device != null && device.address != self?.address) {
          peers.add(device);
        }
      }
    }
    peers.sort((a, b) {
      if (a.online != b.online) return a.online ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    final error = switch (state) {
      'Running' => self == null ? 'Tailscale 没有可用的 IPv4 地址，请检查连接后刷新。' : null,
      'NeedsLogin' => '请打开 Tailscale 并登录，两台电脑使用同一网络。',
      'NeedsMachineAuth' => '请在 Tailscale 管理页面批准这台电脑后刷新。',
      'Stopped' => 'Tailscale 已断开，请打开 Tailscale 并连接后刷新。',
      'Starting' => 'Tailscale 正在连接，请稍后刷新。',
      _ => 'Tailscale 尚未就绪，请打开 Tailscale 检查连接后刷新。',
    };
    return TailnetStatus(
      backendState: state,
      self: self,
      peers: List.unmodifiable(peers),
      error: error,
    );
  }

  static Future<TailnetStatus> load() async {
    final candidates = <String>[
      if (Platform.isMacOS) ...[
        '/Applications/Tailscale.app/Contents/MacOS/Tailscale',
        '/opt/homebrew/bin/tailscale',
        '/usr/local/bin/tailscale',
      ],
      if (Platform.isWindows)
        '${Platform.environment['ProgramFiles'] ?? r'C:\Program Files'}'
            r'\Tailscale\tailscale.exe',
      'tailscale',
    ];
    TailnetStatus? failure;
    for (final executable in candidates) {
      try {
        final process = await Process.start(executable, ['status', '--json'],
            environment:
                Platform.isMacOS ? const {'TAILSCALE_BE_CLI': '1'} : null);
        final output = process.stdout.transform(utf8.decoder).join();
        final stderr = process.stderr.drain<Object?>();
        try {
          final result = await Future.wait<Object?>([
            output,
            process.exitCode,
            stderr,
          ]).timeout(const Duration(seconds: 5));
          if (result[1] != 0) {
            failure = const TailnetStatus(
              backendState: 'Unavailable',
              error: '无法连接 Tailscale，请启动 Tailscale 并登录后刷新。',
            );
            continue;
          }
          final json = jsonDecode(result[0] as String);
          if (json is Map<String, dynamic>) {
            return TailnetStatus.fromJson(json);
          }
          throw const FormatException('Expected a JSON object');
        } on TimeoutException {
          process.kill();
          failure = const TailnetStatus(
            backendState: 'Unavailable',
            error: 'Tailscale 响应超时，请检查 Tailscale 是否运行后刷新。',
          );
        } on FormatException {
          failure = const TailnetStatus(
            backendState: 'Unavailable',
            error: '无法读取 Tailscale 状态，请更新 Tailscale 后刷新。',
          );
        }
      } on ProcessException {
        continue;
      }
    }
    return failure ??
        const TailnetStatus(
          backendState: 'NotInstalled',
          error: '未找到可用的 Tailscale 命令，请先安装并登录 Tailscale，然后刷新。',
        );
  }
}

TailnetDevice? _device(dynamic json, [String fallbackId = '']) {
  if (json is! Map) return null;
  final addresses = json['TailscaleIPs'];
  if (addresses is! List) return null;
  final tailnetAddresses =
      addresses.whereType<String>().where(isTailnetAddress);
  if (tailnetAddresses.isEmpty) return null;
  final address = tailnetAddresses.first;
  final hostname = json['HostName'];
  final dnsName = json['DNSName'];
  final name = hostname is String && hostname.isNotEmpty
      ? hostname
      : dnsName is String && dnsName.isNotEmpty
          ? dnsName
          : address;
  return TailnetDevice(
    id: json['ID'] is String ? json['ID'] : fallbackId,
    name: name == address ? address : name.split('.').first,
    address: address,
    os: json['OS'] is String ? json['OS'] : '',
    online: json['Online'] == true,
  );
}
