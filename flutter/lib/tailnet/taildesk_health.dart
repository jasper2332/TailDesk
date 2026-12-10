import 'dart:io';

import 'tailscale_status.dart';

bool hasFakeIpInterface(Iterable<InternetAddress> addresses) =>
    addresses.any((address) {
      if (address.type != InternetAddressType.IPv4) return false;
      final bytes = address.rawAddress;
      return bytes[0] == 198 && (bytes[1] == 18 || bytes[1] == 19);
    });

Future<bool?> checkTaildeskTun() async {
  try {
    final interfaces =
        await NetworkInterface.list(type: InternetAddressType.IPv4);
    return hasFakeIpInterface(interfaces.expand((item) => item.addresses));
  } on IOException {
    return null;
  }
}

enum TaildeskHealthLevel { ok, warn, error }

class TaildeskHealthItem {
  final TaildeskHealthLevel level;
  final String title;
  final String advice;

  const TaildeskHealthItem(this.level, this.title, this.advice);
}

class TaildeskHealthReport {
  final List<TaildeskHealthItem> items;
  final bool? tunConflict;

  TaildeskHealthReport({
    required TailnetStatus status,
    required TailnetNetcheck netcheck,
    required this.tunConflict,
    required bool hostingEnabled,
    required bool serviceStopped,
    required bool trustOwner,
  }) : items = [
          TaildeskHealthItem(
            status.connected
                ? TaildeskHealthLevel.ok
                : TaildeskHealthLevel.error,
            'Tailscale 连接',
            status.connected
                ? '已连接，本机地址 ${status.self!.address}。'
                : status.error ?? '请打开 Tailscale 并连接，然后重新检测。',
          ),
          TaildeskHealthItem(
            tunConflict == false
                ? TaildeskHealthLevel.ok
                : TaildeskHealthLevel.warn,
            '代理 TUN 冲突',
            switch (tunConflict) {
              true =>
                '检测到 198.18.0.0/15 网卡地址。代理 TUN 可能劫持 Tailscale 的 UDP 打洞流量。请改用系统代理，或在 TUN 规则中放行 Tailscale。',
              false => '本机网卡未使用 198.18.0.0/15 网段。',
              null => '无法读取本机网卡。请检查系统网络设置后重新检测。',
            },
          ),
          _natItem(netcheck),
          TaildeskHealthItem(
            netcheck.nearestDerp == null || netcheck.latency == null
                ? TaildeskHealthLevel.warn
                : TaildeskHealthLevel.ok,
            '最近 DERP 中继',
            netcheck.nearestDerp == null
                ? '未测得中继节点，请检查网络后重新检测。'
                : '${netcheck.nearestDerp} · ${netcheck.latency ?? "未测得延迟，请重新检测。"}',
          ),
          TaildeskHealthItem(
            hostingEnabled && !serviceStopped
                ? TaildeskHealthLevel.ok
                : TaildeskHealthLevel.warn,
            '被控服务',
            serviceStopped
                ? '服务已停止。需要接入时请启动远控服务。'
                : hostingEnabled
                    ? '被控接入已开启。'
                    : '需要接入时请开启「允许此电脑被控制」。',
          ),
          TaildeskHealthItem(
            trustOwner && (!hostingEnabled || serviceStopped)
                ? TaildeskHealthLevel.warn
                : TaildeskHealthLevel.ok,
            '同账号免密信任',
            !trustOwner
                ? '已关闭。需要免密接入时，可在首页开启同账号设备校验。'
                : hostingEnabled && !serviceStopped
                    ? '已开启。接入时由本机 WhoIs 校验同账号自有设备。'
                    : '已开启，待被控服务运行并允许接入后生效。',
          ),
        ];

  static TaildeskHealthItem _natItem(TailnetNetcheck netcheck) {
    final (level, advice) =
        switch ((netcheck.udp, netcheck.mappingVariesByDestIP)) {
      (false, _) => (TaildeskHealthLevel.error, 'UDP 不通，请检查防火墙或代理的 UDP 放行规则。'),
      (_, true) => (TaildeskHealthLevel.warn, '对称 NAT，打洞较难。可换用支持 IPv6 的网络后重试。'),
      (true, false) => (TaildeskHealthLevel.ok, 'Easy NAT，UDP 可用且端口映射稳定，适合打洞。'),
      _ => (
          TaildeskHealthLevel.warn,
          netcheck.error ?? '探测数据不足，请重新检测后查看 NAT 类型。'
        ),
    };
    final udp =
        switch (netcheck.udp) { true => '可用', false => '不可用', null => '未知' };
    return TaildeskHealthItem(level, 'NAT 打洞友好度',
        '$advice\nUDP $udp · IPv4 ${netcheck.ipv4 ?? "未知"} · IPv6 ${netcheck.ipv6 ?? "未知"}');
  }
}

class TaildeskHealthChecks {
  final Future<TailnetStatus> Function() loadStatus;
  final Future<TailnetNetcheck> Function() netcheck;
  final Future<bool?> Function() checkTun;
  final Future<bool> Function() rebind;

  const TaildeskHealthChecks({
    this.loadStatus = TailnetStatus.load,
    this.netcheck = TailnetStatus.netcheck,
    this.checkTun = checkTaildeskTun,
    this.rebind = TailnetStatus.rebind,
  });

  Future<TaildeskHealthReport> run({
    required bool hostingEnabled,
    required bool serviceStopped,
    required bool trustOwner,
  }) async {
    final (status, network, tun) =
        await (loadStatus(), netcheck(), checkTun()).wait;
    return TaildeskHealthReport(
      status: status,
      netcheck: network,
      tunConflict: tun,
      hostingEnabled: hostingEnabled,
      serviceStopped: serviceStopped,
      trustOwner: trustOwner,
    );
  }
}
