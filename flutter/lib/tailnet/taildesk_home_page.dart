import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'taildesk_health.dart';
import 'tailscale_status.dart';

const isTaildesk = bool.fromEnvironment('TAILDESK');

class _PingCacheEntry {
  final TailnetPingResult result;
  final DateTime fetchedAt;

  const _PingCacheEntry(this.result, this.fetchedAt);

  bool isExpired(DateTime now) =>
      now.difference(fetchedAt) >= const Duration(seconds: 10);
}

class TaildeskHomePage extends StatefulWidget {
  final Future<void> Function(String) onConnect;
  final Future<void> Function(bool) onHostingChanged;
  final VoidCallback onSetPassword;
  final VoidCallback onSecurity;
  final VoidCallback onStartService;
  final bool hostingEnabled;
  final bool trustOwner;
  final Future<void> Function(bool) onTrustOwnerChanged;
  final bool serviceStopped;
  final Widget setupHelp;
  final TaildeskHealthChecks health;

  const TaildeskHomePage({
    super.key,
    required this.onConnect,
    required this.onHostingChanged,
    required this.onSetPassword,
    required this.onSecurity,
    required this.onStartService,
    required this.hostingEnabled,
    required this.trustOwner,
    required this.onTrustOwnerChanged,
    required this.serviceStopped,
    required this.setupHelp,
    this.health = const TaildeskHealthChecks(),
  });

  @override
  State<TaildeskHomePage> createState() => _TaildeskHomePageState();
}

class _TaildeskHomePageState extends State<TaildeskHomePage> {
  TailnetStatus? _status;
  bool _refreshing = false;
  final Map<String, _PingCacheEntry> _pings = {};
  final Set<String> _probing = {};
  final _address = TextEditingController();
  Timer? _timer;
  bool _tunConflict = false;
  bool _bannerDismissed = false;

  @override
  void initState() {
    super.initState();
    _refresh();
    if (isTaildesk) widget.health.checkTun().then(_updateTunBanner);
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    final status = await widget.health.loadStatus();
    if (!mounted) return;
    final now = DateTime.now();
    _pings.removeWhere((address, entry) {
      if (entry.isExpired(now)) return true;
      for (final peer in status.peers) {
        if (peer.address == address && peer.isDirect && !entry.result.direct) {
          return true;
        }
      }
      return false;
    });
    setState(() {
      _status = status;
      _refreshing = false;
    });
  }

  TailnetPingResult? _activePing(TailnetDevice device) {
    final entry = _pings[device.address];
    if (entry == null) return null;
    if (entry.isExpired(DateTime.now())) return null;
    if (device.isDirect && !entry.result.direct) return null;
    return entry.result;
  }

  void _updateTunBanner(bool? detected) {
    if (mounted && _tunConflict != (detected == true)) {
      setState(() => _tunConflict = detected == true);
    }
  }

  void _openHealth() {
    showDialog<void>(
      context: context,
      builder: (_) => _HealthDialog(
        rebind: widget.health.rebind,
        check: () async {
          final report = await widget.health.run(
            hostingEnabled: widget.hostingEnabled,
            serviceStopped: widget.serviceStopped,
            trustOwner: widget.trustOwner,
          );
          _updateTunBanner(report.tunConflict);
          return report;
        },
      ),
    );
  }

  Future<void> _probe(TailnetDevice device, {bool rebind = false}) async {
    if (_probing.contains(device.address)) return;
    setState(() => _probing.add(device.address));
    if (rebind && !await TailnetStatus.rebind()) {
      _message('重新打洞未成功，正在探测当前连接。');
    }
    final result = (rebind || !device.isDirect)
        ? await TailnetStatus.warmUpAndProbePeer(device.address)
        : await TailnetStatus.pingPeer(device.address);
    if (!mounted) return;
    setState(() {
      _pings[device.address] = _PingCacheEntry(result, DateTime.now());
      _probing.remove(device.address);
    });
    await _refresh();
  }

  Future<void> _connect(String address) async {
    final target = taildeskPeerAddress(address.trim());
    if (target == null) {
      _message('请输入 Tailscale 的 IPv4 地址（可带 :21118），例如 100.80.1.2。');
      return;
    }
    if (_status?.connected != true) {
      _message('请先连接 Tailscale。');
      return;
    }
    if (target == _status?.self?.address) {
      _message('这是本机地址，请选择另一台电脑。');
      return;
    }
    try {
      await widget.onConnect(target);
    } catch (_) {
      _message('无法打开远控连接，请检查对方是否已启动 TailDesk。');
    }
  }

  void _message(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = _status;
    final self = status?.self;
    final devicesList = status?.peers
            .where((device) => ['windows', 'macos', 'darwin', 'android', 'linux']
                .contains(device.os.toLowerCase()))
            .toList() ??
        const <TailnetDevice>[];
    final onlineCount = devicesList.where((d) => d.online).length;

    final host = _SurfacePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: scheme.primary.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.computer_outlined,
                    size: 18, color: scheme.primary),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  '这台电脑',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            self?.name ?? '等待 Tailscale 连接',
            style: theme.textTheme.titleLarge
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: scheme.primary.withOpacity(0.06),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Expanded(
                  child: SelectableText(
                    self?.address ?? '尚未获取地址',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '复制本机地址',
                  visualDensity: VisualDensity.compact,
                  onPressed: self == null
                      ? null
                      : () async {
                          await Clipboard.setData(
                              ClipboardData(text: self.address));
                          _message('本机地址已复制。');
                        },
                  icon: const Icon(Icons.copy_outlined, size: 17),
                ),
              ],
            ),
          ),
          const Divider(height: 24),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('允许此电脑被控制',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
            value: widget.hostingEnabled,
            onChanged: (value) async {
              try {
                await widget.onHostingChanged(value);
              } catch (_) {
                _message('修改接入设置失败，请在安全设置中检查。');
              }
            },
          ),
          if (isTaildesk)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('同账号 Tailscale 设备免密接入',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
              subtitle: const Text(
                '本机通过 Tailscale WhoIs 校验同一账号的自有设备，拒绝标签与共享节点。仅在开启被控接入时可用。',
                style: TextStyle(fontSize: 11.5),
              ),
              value: widget.trustOwner,
              onChanged: widget.hostingEnabled && !widget.serviceStopped
                  ? (value) async {
                      try {
                        await widget.onTrustOwnerChanged(value);
                      } catch (_) {
                        _message('修改免密接入设置失败。');
                      }
                    }
                  : null,
            ),
          if (widget.serviceStopped) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: scheme.errorContainer.withOpacity(0.55),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '远控服务已停止',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: scheme.onErrorContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: widget.onStartService,
                    child: const Text('启动远控服务'),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: widget.onSetPassword,
                icon: const Icon(Icons.key_outlined, size: 17),
                label: const Text('设置访问密码'),
              ),
              TextButton(
                onPressed: widget.onSecurity,
                child: const Text('安全与无人值守设置'),
              ),
            ],
          ),
          const Divider(height: 24),
          const Text('首次使用',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5)),
          const SizedBox(height: 6),
          Text(
            '两台电脑登录同一个 Tailscale 网络，启动 TailDesk，并开启被控接入。',
            style: TextStyle(
              fontSize: 12,
              color: scheme.onSurface.withOpacity(0.72),
            ),
          ),
          const SizedBox(height: 8),
          widget.setupHelp,
        ],
      ),
    );

    final devices = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('你的设备',
                style: theme.textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w700)),
            if (devicesList.isNotEmpty) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: scheme.primary.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '$onlineCount/${devicesList.length} 在线',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: scheme.primary,
                  ),
                ),
              ),
            ],
            const Spacer(),
            TextButton.icon(
              onPressed: _refreshing ? null : _refresh,
              icon: _refreshing
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh, size: 18),
              label: Text(_refreshing ? '正在刷新' : '刷新'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (status?.connected != true)
          _SurfacePanel(
            child: Row(
              children: [
                Icon(Icons.cloud_off_outlined, color: scheme.error),
                const SizedBox(width: 12),
                Expanded(child: Text(status?.error ?? '正在读取 Tailscale 状态…')),
              ],
            ),
          )
        else if (devicesList.isEmpty)
          const _SurfacePanel(
            child: Text('还没有发现其他设备。\n请在另一台电脑或手机上连接 Tailscale。'),
          )
        else
          ...devicesList.map((device) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TaildeskDeviceTile(
                  device: device,
                  ping: _activePing(device),
                  probing: _probing.contains(device.address),
                  onProbe: () => _probe(device),
                  onRebind:
                      isTaildesk ? () => _probe(device, rebind: true) : null,
                  onConnect: () => _connect(device.address),
                ),
              )),
        const SizedBox(height: 16),
        _SurfacePanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('通过地址连接',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _address,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        isDense: true,
                        hintText: '对方的 Tailscale IPv4 地址，例如 100.80.1.2',
                      ),
                      onSubmitted: _connect,
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    onPressed: status?.connected == true
                        ? () => _connect(_address.text)
                        : null,
                    icon: const Icon(Icons.open_in_new, size: 18),
                    label: const Text('连接电脑'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '支持 100.x.x.x 或 100.x.x.x:21118。对方需开启被控接入，验证由对方安全设置决定。',
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurface.withOpacity(0.68),
                ),
              ),
            ],
          ),
        ),
      ],
    );

    return LayoutBuilder(builder: (context, constraints) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: scheme.primary.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(Icons.devices_outlined,
                      size: 24, color: scheme.primary),
                ),
                const SizedBox(width: 12),
                Text('TailDesk',
                    style: theme.textTheme.headlineSmall
                        ?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '3.0',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                ),
                const Spacer(),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: (status?.connected == true
                            ? const Color(0xFF16A34A)
                            : scheme.outline)
                        .withOpacity(0.12),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.circle,
                        size: 8,
                        color: status?.connected == true
                            ? const Color(0xFF16A34A)
                            : scheme.outline,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        status?.connected == true ? 'Tailscale 已连接' : '等待连接',
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
                if (isTaildesk) ...[
                  const SizedBox(width: 8),
                  TextButton.icon(
                    onPressed: _openHealth,
                    icon: const Icon(Icons.monitor_heart_outlined, size: 18),
                    label: const Text('连接体检'),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '低延迟硬件加速 · 家里与公司随时直连',
              style: TextStyle(
                fontSize: 13,
                color: scheme.onSurface.withOpacity(0.70),
              ),
            ),
            if (isTaildesk && _tunConflict && !_bannerDismissed) ...[
              const SizedBox(height: 12),
              Card(
                color: scheme.tertiaryContainer,
                child: ListTile(
                  title: const Text('检测到代理 TUN 网段，可能影响直连。'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    TextButton(onPressed: _openHealth, child: const Text('详情')),
                    IconButton(
                      tooltip: '收起告警',
                      onPressed: () => setState(() => _bannerDismissed = true),
                      icon: const Icon(Icons.close),
                    ),
                  ]),
                ),
              ),
            ],
            const SizedBox(height: 20),
            if (constraints.maxWidth >= 760)
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 300, child: host),
                const SizedBox(width: 24),
                Expanded(child: devices),
              ])
            else ...[
              host,
              const SizedBox(height: 20),
              devices,
            ],
          ],
        ),
      );
    });
  }
}

class _SurfacePanel extends StatelessWidget {
  final Widget child;

  const _SurfacePanel({required this.child});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant.withOpacity(0.5)),
      ),
      child: child,
    );
  }
}

class _HealthDialog extends StatefulWidget {
  final Future<TaildeskHealthReport> Function() check;
  final Future<bool> Function() rebind;

  const _HealthDialog({required this.check, required this.rebind});

  @override
  State<_HealthDialog> createState() => _HealthDialogState();
}

class _HealthDialogState extends State<_HealthDialog> {
  TaildeskHealthReport? _report;
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run({bool rebind = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    String? message;
    try {
      if (rebind) {
        message =
            await widget.rebind() ? '已请求重新打洞。' : '重新打洞失败，请检查 Tailscale 是否运行。';
        if (!mounted) return;
      }
      final report = await widget.check();
      if (mounted) setState(() => _report = report);
    } catch (_) {
      message = '未能完成体检，请重新检测。';
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _message = message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('连接健康体检'),
      scrollable: true,
      content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_busy) const LinearProgressIndicator(semanticsLabel: '正在检测'),
              for (final item in _report?.items ?? const <TaildeskHealthItem>[])
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: switch (item.level) {
                    TaildeskHealthLevel.ok => Icon(Icons.check_circle_outline,
                        color: scheme.primary, semanticLabel: '正常'),
                    TaildeskHealthLevel.warn => Icon(Icons.warning_amber,
                        color: scheme.tertiary, semanticLabel: '提醒'),
                    TaildeskHealthLevel.error => Icon(Icons.error_outline,
                        color: scheme.error, semanticLabel: '异常'),
                  },
                  title: Text(item.title),
                  subtitle: Text(item.advice),
                ),
              if (_message != null) Text(_message!),
            ],
          )),
      actions: [
        TextButton(onPressed: _busy ? null : _run, child: const Text('重新检测')),
        TextButton(
            onPressed: _busy ? null : () => _run(rebind: true),
            child: const Text('全局重新打洞 (Rebind)')),
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭')),
      ],
    );
  }
}

class TaildeskDeviceTile extends StatelessWidget {
  final TailnetDevice device;
  final VoidCallback onConnect;
  final TailnetPingResult? ping;
  final bool probing;
  final VoidCallback? onProbe;
  final VoidCallback? onRebind;

  const TaildeskDeviceTile({
    super.key,
    required this.device,
    required this.onConnect,
    this.ping,
    this.probing = false,
    this.onProbe,
    this.onRebind,
  });

  IconData _deviceIcon() {
    switch (device.os.toLowerCase()) {
      case 'windows':
        return Icons.desktop_windows_outlined;
      case 'macos':
      case 'darwin':
        return Icons.laptop_mac_outlined;
      case 'android':
        return Icons.smartphone_outlined;
      default:
        return Icons.computer_outlined;
    }
  }

  String _subtitleText() {
    if (!device.online) {
      return '${device.address} · 离线';
    }
    if (probing) {
      return '${device.address} · 探测直连中…';
    }
    if (ping != null && !(device.isDirect && !ping!.direct)) {
      return '${device.address} · ${ping!.message}';
    }
    if (device.isDirect) {
      return '${device.address} · 网络在线 · 直连';
    }
    if (device.relay.isNotEmpty) {
      return '${device.address} · 网络在线 · 默认中继(${device.relay})';
    }
    return '${device.address} · 网络在线';
  }

  Color _accentColor(ColorScheme scheme) {
    if (!device.online) return scheme.outline;
    if (probing) return const Color(0xFF06B6D4);
    if (device.isDirect || ping?.direct == true) {
      return const Color(0xFF16A34A);
    }
    if (ping?.kind == TailnetPingViaKind.peerRelay) {
      return const Color(0xFF0284C7);
    }
    if (device.relay.isNotEmpty || ping?.kind == TailnetPingViaKind.derp) {
      return const Color(0xFFD97706);
    }
    return scheme.primary;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = _accentColor(scheme);
    return Container(
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: device.online
              ? scheme.outlineVariant.withOpacity(0.55)
              : scheme.outlineVariant.withOpacity(0.28),
        ),
      ),
      child: ListTile(
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: accent.withOpacity(0.10),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(_deviceIcon(), color: accent),
        ),
        title: Text(
          device.name,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: device.online ? null : scheme.onSurface.withOpacity(0.55),
          ),
        ),
        subtitle: Text(_subtitleText(), style: const TextStyle(fontSize: 12.5)),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (device.online && onProbe != null)
              IconButton(
                tooltip: '探测直连',
                onPressed: probing ? null : onProbe,
                icon: probing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.network_ping, size: 18),
              ),
            if (device.canRebind && onRebind != null)
              IconButton(
                tooltip: '重新打洞',
                onPressed: probing ? null : onRebind,
                icon: const Icon(Icons.sync, size: 18),
              ),
            const SizedBox(width: 4),
            FilledButton(
              onPressed: device.online ? onConnect : null,
              child: const Text('连接'),
            ),
          ],
        ),
      ),
    );
  }
}
