import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'tailscale_status.dart';

const isTaildesk = bool.fromEnvironment('TAILDESK');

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
  });

  @override
  State<TaildeskHomePage> createState() => _TaildeskHomePageState();
}

class _TaildeskHomePageState extends State<TaildeskHomePage> {
  TailnetStatus? _status;
  bool _refreshing = false;
  final Map<String, TailnetPingResult> _pings = {};
  final Set<String> _probing = {};
  final _address = TextEditingController();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    final status = await TailnetStatus.load();
    if (mounted) {
      setState(() {
        _status = status;
        _refreshing = false;
      });
    }
  }

  Future<void> _probe(TailnetDevice device, {bool rebind = false}) async {
    if (_probing.contains(device.address)) return;
    setState(() => _probing.add(device.address));
    if (rebind && !await TailnetStatus.rebind()) {
      _message('重新打洞未成功，正在探测当前连接。');
    }
    final result = await TailnetStatus.pingPeer(device.address);
    if (!mounted) return;
    setState(() {
      _pings[device.address] = result;
      _probing.remove(device.address);
    });
    await _refresh();
  }

  Future<void> _connect(String address) async {
    final target = address.trim();
    if (!isTailnetAddress(target)) {
      _message('请输入 Tailscale 的 IPv4 地址，例如 100.80.1.2。');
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
      if (isTaildesk &&
          _status!.peers
              .any((peer) => peer.address == target && !peer.isDirect)) {
        await TailnetStatus.warmUpPeer(target);
        if (!mounted) return;
      }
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
    final status = _status;
    final self = status?.self;
    final devicesList = status?.peers.where((device) =>
            ['windows', 'macos', 'darwin', 'android', 'linux']
                .contains(device.os.toLowerCase())) ??
        const <TailnetDevice>[];
    final host = Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('这台电脑', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 14),
            Text(self?.name ?? '等待 Tailscale 连接',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: SelectableText(self?.address ?? '尚未获取地址')),
              IconButton(
                tooltip: '复制本机地址',
                onPressed: self == null
                    ? null
                    : () async {
                        await Clipboard.setData(
                            ClipboardData(text: self.address));
                        _message('本机地址已复制。');
                      },
                icon: const Icon(Icons.copy_outlined, size: 18),
              ),
            ]),
            const Divider(height: 28),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('允许此电脑被控制'),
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
                title: const Text('同账号 Tailscale 设备免密接入'),
                subtitle: const Text(
                    '本机通过 Tailscale WhoIs 校验同一账号的自有设备，拒绝标签与共享节点。仅在开启被控接入时可用。'),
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
              const SizedBox(height: 12),
              const Text('远控服务已停止'),
              TextButton(
                  onPressed: widget.onStartService,
                  child: const Text('启动远控服务')),
            ],
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: widget.onSetPassword,
              icon: const Icon(Icons.key_outlined, size: 18),
              label: const Text('设置访问密码'),
            ),
            TextButton(
                onPressed: widget.onSecurity, child: const Text('安全与无人值守设置')),
            const SizedBox(height: 12),
            const Text('首次使用', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            const Text('两台电脑登录同一个 Tailscale 网络，启动 TailDesk，并开启被控接入。',
                style: TextStyle(fontSize: 12)),
            const SizedBox(height: 8),
            widget.setupHelp,
          ],
        ),
      ),
    );
    final devices = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Expanded(
              child:
                  Text('你的设备', style: Theme.of(context).textTheme.titleLarge)),
          TextButton.icon(
            onPressed: _refreshing ? null : _refresh,
            icon: const Icon(Icons.refresh, size: 18),
            label: Text(_refreshing ? '正在刷新' : '刷新'),
          ),
        ]),
        const SizedBox(height: 12),
        if (status?.connected != true)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Text(status?.error ?? '正在读取 Tailscale 状态…'),
            ),
          )
        else if (devicesList.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('还没有发现其他设备。\n请在另一台电脑或手机上连接 Tailscale。'),
            ),
          )
        else
          ...devicesList.map((device) => TaildeskDeviceTile(
                device: device,
                ping: _pings[device.address],
                probing: _probing.contains(device.address),
                onProbe: () => _probe(device),
                onRebind: isTaildesk ? () => _probe(device, rebind: true) : null,
                onConnect: () => _connect(device.address),
              )),
        const SizedBox(height: 24),
        const Text('通过地址连接', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        TextField(
          controller: _address,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            hintText: '对方的 Tailscale IPv4 地址，例如 100.80.1.2',
          ),
          onSubmitted: _connect,
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed:
              status?.connected == true ? () => _connect(_address.text) : null,
          icon: const Icon(Icons.open_in_new, size: 18),
          label: const Text('连接电脑'),
        ),
        const SizedBox(height: 16),
        const Text('对方需开启被控接入。接入验证由对方电脑的安全设置决定。',
            style: TextStyle(fontSize: 12)),
      ],
    );
    return LayoutBuilder(builder: (context, constraints) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              const Icon(Icons.devices_outlined, size: 30),
              const SizedBox(width: 12),
              Text('TailDesk',
                  style: Theme.of(context).textTheme.headlineSmall),
              const Spacer(),
              Text(status?.connected == true ? 'Tailscale 已连接' : '等待连接',
                  style: const TextStyle(fontSize: 12)),
            ]),
            const SizedBox(height: 6),
            const Text('家里与公司，随时连接。'),
            const SizedBox(height: 24),
            if (constraints.maxWidth >= 760)
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 280, child: host),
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
    if (ping != null) {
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

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        leading: Icon(_deviceIcon()),
        title: Text(device.name),
        subtitle: Text(_subtitleText()),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (device.online && onProbe != null)
              IconButton(
                tooltip: '探测直连',
                onPressed: probing ? null : onProbe,
                icon: const Icon(Icons.network_ping, size: 18),
              ),
            if (device.canRebind && onRebind != null)
              IconButton(
                tooltip: '重新打洞',
                onPressed: probing ? null : onRebind,
                icon: const Icon(Icons.sync, size: 18),
              ),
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
