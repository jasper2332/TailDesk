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

String? taildeskPeerAddress(String id) {
  const port = ':21118';
  final host = id.endsWith(port) ? id.substring(0, id.length - port.length) : id;
  return isTailnetAddress(host) ? host : null;
}

class TailnetDevice {
  final String id;
  final String name;
  final String address;
  final String os;
  final bool online;
  final bool? active;
  final String curAddr;
  final String relay;

  const TailnetDevice({
    required this.id,
    required this.name,
    required this.address,
    required this.os,
    required this.online,
    this.active,
    this.curAddr = '',
    this.relay = '',
  });

  bool get isDirect => curAddr.isNotEmpty;

  bool get canRebind =>
      online &&
      !isDirect &&
      relay.isNotEmpty &&
      const {'windows', 'macos', 'darwin', 'linux'}.contains(os.toLowerCase());
}

enum TailnetPingViaKind { timeout, direct, derp, peerRelay, tsmp }

class TailnetPingResult {
  final bool ok;
  final bool direct;
  final TailnetPingViaKind kind;
  final String via;
  final String? latency;
  final String message;

  const TailnetPingResult({
    required this.ok,
    required this.direct,
    TailnetPingViaKind? kind,
    required this.via,
    this.latency,
    required this.message,
  }) : kind = kind ??
            (!ok
                ? TailnetPingViaKind.timeout
                : (direct
                    ? TailnetPingViaKind.direct
                    : TailnetPingViaKind.derp));

  static final _pongLine = RegExp(
    r'pong\s+from\s+.+?\s+via\s+(\S+)\s+in\s+(\S+)',
    caseSensitive: false,
  );
  static final _derpVia = RegExp(r'^DERP\(([^)]+)\)$', caseSensitive: false);
  static final _peerRelayVia =
      RegExp(r'^peer-relay\(([^)]+)\)$', caseSensitive: false);
  static final _tsmpVia = RegExp(r'^TSMP$', caseSensitive: false);

  factory TailnetPingResult.parse(String output) {
    TailnetPingResult? directMatch;
    TailnetPingResult? relayMatch;
    TailnetPingResult? tsmpMatch;

    for (final line in const LineSplitter().convert(output)) {
      final match = _pongLine.firstMatch(line);
      if (match == null) continue;
      final via = match.group(1)!;
      final latency = match.group(2)!;
      final derp = _derpVia.firstMatch(via);
      if (derp != null) {
        final region = derp.group(1)!;
        relayMatch = TailnetPingResult(
          ok: true,
          direct: false,
          kind: TailnetPingViaKind.derp,
          via: region,
          latency: latency,
          message: '中继($region) $latency',
        );
        continue;
      }
      final peerRelay = _peerRelayVia.firstMatch(via);
      if (peerRelay != null) {
        final target = peerRelay.group(1)!;
        relayMatch = TailnetPingResult(
          ok: true,
          direct: false,
          kind: TailnetPingViaKind.peerRelay,
          via: target,
          latency: latency,
          message: '节点中继($target) $latency',
        );
        continue;
      }
      if (_tsmpVia.hasMatch(via)) {
        tsmpMatch = TailnetPingResult(
          ok: true,
          direct: false,
          kind: TailnetPingViaKind.tsmp,
          via: 'TSMP',
          latency: latency,
          message: '隧道可达(TSMP) $latency',
        );
        continue;
      }
      directMatch = TailnetPingResult(
        ok: true,
        direct: true,
        kind: TailnetPingViaKind.direct,
        via: via,
        latency: latency,
        message: '直连 $latency',
      );
    }

    return directMatch ??
        relayMatch ??
        tsmpMatch ??
        const TailnetPingResult(
          ok: false,
          direct: false,
          kind: TailnetPingViaKind.timeout,
          via: '',
          message: '探测超时（未响应）',
        );
  }
}

List<String> _cliCandidates() => <String>[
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

class TailnetNetcheck {
  final bool? udp;
  final bool? mappingVariesByDestIP;
  final String? ipv4;
  final String? ipv6;
  final String? nearestDerp;
  final String? latency;
  final String? error;

  const TailnetNetcheck(
      {this.udp,
      this.mappingVariesByDestIP,
      this.ipv4,
      this.ipv6,
      this.nearestDerp,
      this.latency,
      this.error});

  factory TailnetNetcheck.parse(String output) {
    final fields = <String, String>{};
    final latencies = <String, String>{};
    final field = RegExp(
        r'^\*?\s*(UDP|IPv4|IPv6|MappingVariesByDestIP|Nearest DERP):\s*(.+)$');
    final relay =
        RegExp(r'^-\s*(\S+):\s*([\d.]+(?:ms|s|µs|us|ns))\s+\((.+)\)$');
    for (final rawLine in const LineSplitter().convert(output)) {
      final line = rawLine.trim();
      final entry = field.firstMatch(line);
      if (entry != null) fields[entry[1]!] = entry[2]!.trim();
      final region = relay.firstMatch(line);
      if (region != null) {
        latencies[region[1]!] = region[2]!;
        latencies[region[3]!] = region[2]!;
      }
    }
    final nearest = fields['Nearest DERP'];
    return TailnetNetcheck(
      udp: bool.tryParse(fields['UDP'] ?? ''),
      mappingVariesByDestIP:
          bool.tryParse(fields['MappingVariesByDestIP'] ?? ''),
      ipv4: fields['IPv4'],
      ipv6: fields['IPv6'],
      nearestDerp: nearest == '[none]' || nearest?.startsWith('unknown') == true
          ? null
          : nearest,
      latency: latencies[nearest],
    );
  }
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
    final candidates = _cliCandidates();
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

  static Future<bool> rebind() =>
      _runAction(['debug', 'rebind'], const Duration(seconds: 3));

  static Future<TailnetNetcheck> netcheck() async {
    Process? child;
    var expired = false;
    const timedOut = TailnetNetcheck(error: '网络检测超过 6 秒，请稍后重新检测。');
    Future<TailnetNetcheck> run() async {
      for (final executable in _cliCandidates()) {
        if (expired) return timedOut;
        try {
          final process = await Process.start(executable, ['netcheck'],
              environment:
                  Platform.isMacOS ? const {'TAILSCALE_BE_CLI': '1'} : null);
          child = process;
          if (expired) {
            process.kill();
            return timedOut;
          }
          final (output, _, code) = await (
            process.stdout
                .transform(const Utf8Decoder(allowMalformed: true))
                .join(),
            process.stderr.drain<void>(),
            process.exitCode,
          ).wait;
          return code == 0
              ? TailnetNetcheck.parse(output)
              : const TailnetNetcheck(
                  error: 'netcheck 执行失败，请检查 Tailscale 后重新检测。');
        } on ProcessException {
          continue;
        }
      }
      return const TailnetNetcheck(error: '找不到 Tailscale 命令，请检查安装后重新检测。');
    }

    return run().timeout(const Duration(seconds: 6), onTimeout: () {
      expired = true;
      child?.kill();
      return timedOut;
    });
  }

  static Future<void> warmUpPeer(String address) async {
    if (!isTailnetAddress(address)) return;
    await _runAction(['ping', '-c', '1', '--timeout=1s', address],
        const Duration(milliseconds: 1200));
  }

  static Future<bool> _runAction(List<String> args, Duration budget) {
    final clock = Stopwatch()..start();
    Future<bool> run() async {
      for (final executable in _cliCandidates()) {
        if (clock.elapsed >= budget) return false;
        try {
          final process = await Process.start(executable, args,
              environment:
                  Platform.isMacOS ? const {'TAILSCALE_BE_CLI': '1'} : null);
          try {
            final results = await Future.wait<Object?>([
              process.exitCode,
              process.stdout.drain<void>(),
              process.stderr.drain<void>(),
            ]).timeout(budget - clock.elapsed);
            return results.first == 0;
          } on TimeoutException {
            process.kill();
            return false;
          }
        } on ProcessException {
          continue;
        }
      }
      return false;
    }

    // Process.start itself may outlast the connection's warm-up budget.
    return run().timeout(budget, onTimeout: () => false);
  }

  static final Map<String, Future<TailnetPingResult>> _inflightProbes = {};

  static Future<TailnetPingResult> pingPeer(String address) =>
      _runPing(['ping', '-c', '1', '--timeout=3s', address],
          const Duration(seconds: 5), address);

  static Future<TailnetPingResult> warmUpAndProbePeer(
    String address, {
    Duration budget = const Duration(seconds: 12),
  }) {
    if (!isTailnetAddress(address)) {
      return Future.value(const TailnetPingResult(
        ok: false,
        direct: false,
        kind: TailnetPingViaKind.timeout,
        via: '',
        message: '无效的 Tailscale 地址',
      ));
    }
    return _inflightProbes[address] ??= _doWarmUpAndProbe(address, budget)
        .whenComplete(() => _inflightProbes.remove(address));
  }

  static Future<TailnetPingResult> _doWarmUpAndProbe(
      String address, Duration budget) async {
    final clock = Stopwatch()..start();
    var best = await _runPing(['ping', '-c', '1', '--timeout=2s', address],
        const Duration(seconds: 3), address);
    if (best.direct || clock.elapsed >= budget) return best;

    await _runPing(['ping', '--tsmp', '-c', '1', '--timeout=2s', address],
        const Duration(seconds: 3), address);

    while (clock.elapsed < budget) {
      final remaining = budget - clock.elapsed;
      if (remaining < const Duration(milliseconds: 500)) break;
      await Future.delayed(remaining < const Duration(seconds: 1)
          ? remaining
          : const Duration(seconds: 1));
      if (clock.elapsed >= budget) break;
      final stepBudget = budget - clock.elapsed;
      final probe = await _runPing(
        ['ping', '-c', '1', '--timeout=2s', address],
        stepBudget < const Duration(seconds: 3)
            ? stepBudget
            : const Duration(seconds: 3),
        address,
      );
      if (probe.direct) return probe;
      if (probe.ok) {
        best = probe;
      }
    }
    return best;
  }

  static Future<TailnetPingResult> _runPing(
    List<String> args,
    Duration timeout,
    String address,
  ) async {
    if (!isTailnetAddress(address)) {
      return const TailnetPingResult(
        ok: false,
        direct: false,
        kind: TailnetPingViaKind.timeout,
        via: '',
        message: '无效的 Tailscale 地址',
      );
    }
    for (final executable in _cliCandidates()) {
      try {
        final process = await Process.start(executable, args,
            environment:
                Platform.isMacOS ? const {'TAILSCALE_BE_CLI': '1'} : null);
        final outputFuture = process.stdout.transform(utf8.decoder).join();
        final stderrFuture = process.stderr.transform(utf8.decoder).join();
        try {
          final result = await Future.wait<Object?>([
            outputFuture,
            stderrFuture,
            process.exitCode,
          ]).timeout(timeout);
          final combined = '${result[0]}\n${result[1]}';
          final parsed = TailnetPingResult.parse(combined);
          if (parsed.ok || result[2] != 0) {
            return parsed;
          }
          return parsed;
        } on TimeoutException {
          process.kill();
          return const TailnetPingResult(
            ok: false,
            direct: false,
            kind: TailnetPingViaKind.timeout,
            via: '',
            message: '探测超时（未响应）',
          );
        }
      } on ProcessException {
        continue;
      }
    }
    return const TailnetPingResult(
      ok: false,
      direct: false,
      kind: TailnetPingViaKind.timeout,
      via: '',
      message: '未找到 Tailscale 命令',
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
    active: json['Active'] is bool ? json['Active'] : null,
    curAddr: json['CurAddr'] is String ? json['CurAddr'] : '',
    relay: json['Relay'] is String ? json['Relay'] : '',
  );
}
