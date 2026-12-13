import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'taildesk_android_network.dart';

bool isAndroidTailnetAddress(String address) {
  final parts = address.split('.');
  if (parts.length != 4 ||
      parts.any((part) => !RegExp(r'^(0|[1-9][0-9]{0,2})$').hasMatch(part))) {
    return false;
  }
  final octets = parts.map(int.parse).toList();
  return octets.every((octet) => octet <= 255) &&
      octets[0] == 100 &&
      octets[1] >= 64 &&
      octets[1] <= 127;
}

/// A computer the phone has connected to before, keyed by its 100.x address.
class TaildeskComputer {
  final String address;
  final String alias;
  final String hostname;
  final String platform;

  const TaildeskComputer({
    required this.address,
    this.alias = '',
    this.hostname = '',
    this.platform = '',
  });

  String get name => alias.isNotEmpty
      ? alias
      : hostname.isNotEmpty
          ? hostname
          : address;

  IconData get icon {
    final value = platform.toLowerCase();
    if (value.contains('windows')) return Icons.desktop_windows_outlined;
    if (value.contains('mac')) return Icons.laptop_mac_outlined;
    if (value.contains('android')) return Icons.phone_android_outlined;
    if (value.contains('linux')) return Icons.computer_outlined;
    return Icons.devices_other_outlined;
  }
}

Color _levelColor(
    BuildContext context, TaildeskLinkLevel level, bool onPrimaryContainer) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  switch (level) {
    case TaildeskLinkLevel.good:
      if (onPrimaryContainer) {
        return dark ? Colors.green.shade200 : Colors.green.shade800;
      }
      return Colors.green.shade600;
    case TaildeskLinkLevel.fair:
    case TaildeskLinkLevel.timeout:
      if (onPrimaryContainer) {
        return dark ? Colors.orange.shade200 : Colors.brown.shade700;
      }
      return Colors.orange.shade700;
    case TaildeskLinkLevel.poor:
    case TaildeskLinkLevel.unreachable:
      return Theme.of(context).colorScheme.error;
  }
}

/// Small latency badge; [probe] is null until the first measurement.
class TaildeskLatencyBadge extends StatelessWidget {
  final TaildeskProbe? probe;
  final bool probing;
  final bool onPrimaryContainer;

  const TaildeskLatencyBadge(
      {super.key,
      this.probe,
      this.probing = false,
      this.onPrimaryContainer = false});

  @override
  Widget build(BuildContext context) {
    final probe = this.probe;
    if (probe == null) {
      return SizedBox(
        width: 16,
        height: 16,
        child: probing
            ? const CircularProgressIndicator(strokeWidth: 2)
            : const SizedBox.shrink(),
      );
    }
    final color = _levelColor(context, probe.level, onPrimaryContainer);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: onPrimaryContainer
            ? Theme.of(context).colorScheme.surface.withOpacity(0.92)
            : color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(probe.label,
          style: TextStyle(
              color: color, fontSize: 12, fontWeight: FontWeight.w600)),
    );
  }
}

String? taildeskLinkHint(TaildeskProbe? probe) {
  switch (probe?.level) {
    case TaildeskLinkLevel.poor:
      return '延迟较高，可能经过中继';
    case TaildeskLinkLevel.timeout:
      return '5G 或中继唤醒较慢，可直接点击连接';
    case TaildeskLinkLevel.unreachable:
      return '电脑未开机、未开启被控接入或 Tailscale 未连接';
    default:
      return null;
  }
}

/// One-line Tailscale state shown at the top of the TailDesk pages.
class TaildeskAndroidNetworkCard extends StatelessWidget {
  final String? address;
  final bool refreshing;
  final VoidCallback onRefresh;
  final VoidCallback? onOpenTailscale;
  final String? error;

  const TaildeskAndroidNetworkCard({
    super.key,
    required this.address,
    required this.refreshing,
    required this.onRefresh,
    this.onOpenTailscale,
    this.error,
  });

  @override
  Widget build(BuildContext context) {
    final address = this.address;
    final connected = address != null;
    final scheme = Theme.of(context).colorScheme;
    final color =
        connected ? Colors.green.shade600 : (refreshing ? scheme.outline : scheme.error);
    final title = connected
        ? 'Tailscale 已连接'
        : refreshing
            ? '正在读取 Tailscale 状态'
            : 'Tailscale 未连接';
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.circle, size: 10, color: color),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: Theme.of(context).textTheme.titleSmall),
                    if (connected)
                      Text('本机 $address',
                          style: Theme.of(context).textTheme.bodySmall),
                  ]),
            ),
            if (connected)
              IconButton(
                tooltip: '复制本机地址',
                onPressed: () =>
                    Clipboard.setData(ClipboardData(text: address)),
                icon: const Icon(Icons.copy_outlined, size: 20),
              )
            else if (onOpenTailscale != null && !refreshing)
              TextButton(
                  onPressed: onOpenTailscale, child: const Text('打开 Tailscale')),
            IconButton(
              tooltip: '刷新',
              onPressed: refreshing ? null : onRefresh,
              icon: const Icon(Icons.refresh, size: 20),
            ),
          ]),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 4, right: 12),
              child: Text(error!,
                  style: TextStyle(color: scheme.error, fontSize: 12)),
            ),
        ]),
      ),
    );
  }
}

/// Prominent one-tap reconnect to the most recently used computer.
class TaildeskAndroidResumeCard extends StatelessWidget {
  final TaildeskComputer computer;
  final TaildeskProbe? probe;
  final bool probing;
  final VoidCallback onConnect;
  final VoidCallback? onMore;

  const TaildeskAndroidResumeCard({
    super.key,
    required this.computer,
    required this.onConnect,
    this.onMore,
    this.probe,
    this.probing = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.primaryContainer,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onConnect,
        onLongPress: onMore,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            Icon(computer.icon, size: 36, color: scheme.onPrimaryContainer),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('继续上次连接',
                        style: TextStyle(
                            fontSize: 12, color: scheme.onPrimaryContainer)),
                    const SizedBox(height: 2),
                    Text(computer.name,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                            color: scheme.onPrimaryContainer)),
                    Text(
                        [computer.address, taildeskLinkHint(probe)]
                            .whereType<String>()
                            .join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 12, color: scheme.onPrimaryContainer)),
                  ]),
            ),
            TaildeskLatencyBadge(
                probe: probe, probing: probing, onPrimaryContainer: true),
            const SizedBox(width: 8),
            FilledButton(onPressed: onConnect, child: const Text('连接')),
          ]),
        ),
      ),
    );
  }
}

class TaildeskAndroidComputerTile extends StatelessWidget {
  final TaildeskComputer computer;
  final TaildeskProbe? probe;
  final bool probing;
  final VoidCallback onConnect;
  final VoidCallback onMore;

  const TaildeskAndroidComputerTile({
    super.key,
    required this.computer,
    required this.onConnect,
    required this.onMore,
    this.probe,
    this.probing = false,
  });

  @override
  Widget build(BuildContext context) {
    final hint = taildeskLinkHint(probe);
    return ListTile(
      leading: Icon(computer.icon, size: 30),
      title: Text(computer.name, overflow: TextOverflow.ellipsis),
      subtitle: Text(hint == null ? computer.address : '${computer.address} · $hint',
          maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        TaildeskLatencyBadge(probe: probe, probing: probing),
        IconButton(
          tooltip: '更多操作',
          onPressed: onMore,
          icon: const Icon(Icons.more_vert),
        ),
      ]),
      onTap: onConnect,
      onLongPress: onMore,
    );
  }
}

class TaildeskAndroidConnectForm extends StatefulWidget {
  final String? localAddress;
  final Future<void> Function(String) onConnect;
  final Future<String?> Function(String) resolve;

  const TaildeskAndroidConnectForm({
    super.key,
    required this.localAddress,
    required this.onConnect,
    this.resolve = resolveTaildeskTarget,
  });

  @override
  State<TaildeskAndroidConnectForm> createState() =>
      _TaildeskAndroidConnectFormState();
}

class _TaildeskAndroidConnectFormState
    extends State<TaildeskAndroidConnectForm> {
  final _address = TextEditingController();
  String? _error;
  bool _connecting = false;

  Future<void> _connect() async {
    if (_connecting) return;
    final input = _address.text.trim();
    setState(() {
      _error = null;
      _connecting = true;
    });
    String? error;
    String? target;
    if (widget.localAddress == null) {
      error = '请先打开 Tailscale 并连接同一网络。';
    } else {
      target = input.isEmpty ? null : await widget.resolve(input);
      if (target == null) {
        error = '找不到这台电脑：请输入 100.x 地址或 Tailscale 设备名，例如 ly-1。';
      } else if (target == widget.localAddress) {
        error = '这是手机本机地址，请输入电脑的地址。';
      }
    }
    if (error == null) {
      try {
        await widget.onConnect(target!);
        _address.clear();
      } catch (_) {
        error = '无法打开连接，请检查电脑的 TailDesk 是否运行。';
      }
    }
    if (mounted) {
      setState(() {
        _error = error;
        _connecting = false;
      });
    }
  }

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('添加电脑', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          TextField(
            controller: _address,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: '电脑的 100.x 地址或设备名',
              hintText: '100.80.1.2、100.80.1.2:21118 或 ly-1',
              errorText: _error,
              errorMaxLines: 3,
              border: const OutlineInputBorder(),
            ),
            onSubmitted: (_) => _connect(),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _connecting ? null : _connect,
            icon: const Icon(Icons.connected_tv),
            label: Text(_connecting ? '正在打开连接' : '连接电脑'),
          ),
          const SizedBox(height: 8),
          const Text('电脑端需开启被控接入。连接过的电脑会自动出现在上方列表。',
              style: TextStyle(fontSize: 12)),
        ]),
      ),
    );
  }
}
