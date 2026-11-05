import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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

class TaildeskAndroidNetworkCard extends StatelessWidget {
  final String? address;
  final bool refreshing;
  final VoidCallback onRefresh;
  final String? error;

  const TaildeskAndroidNetworkCard({
    super.key,
    required this.address,
    required this.refreshing,
    required this.onRefresh,
    this.error,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Expanded(child: Text('这台手机的 VPN 私网地址')),
            IconButton(
              tooltip: '刷新本机地址',
              onPressed: refreshing ? null : onRefresh,
              icon: const Icon(Icons.refresh),
            ),
          ]),
          Row(children: [
            Expanded(
              child: SelectableText(
                address ?? (refreshing ? '正在读取地址' : '尚未获取 VPN 地址'),
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            IconButton(
              tooltip: '复制本机地址',
              onPressed: address == null
                  ? null
                  : () => Clipboard.setData(ClipboardData(text: address!)),
              icon: const Icon(Icons.copy_outlined),
            ),
          ]),
          if (error != null)
            Text(error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          const SizedBox(height: 8),
          const Text('请确认手机和电脑已连接同一个 Tailscale 网络。',
              style: TextStyle(fontSize: 12)),
        ]),
      ),
    );
  }
}

class TaildeskAndroidConnectForm extends StatefulWidget {
  final String? localAddress;
  final Future<void> Function(String) onConnect;

  const TaildeskAndroidConnectForm({
    super.key,
    required this.localAddress,
    required this.onConnect,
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
    final target = _address.text.trim();
    String? error;
    if (!isAndroidTailnetAddress(target)) {
      error = '请输入电脑的 Tailscale IPv4 地址，例如 100.80.1.2。';
    } else if (widget.localAddress == null) {
      error = '请先打开 Tailscale 并连接同一网络。';
    } else if (target == widget.localAddress) {
      error = '这是手机本机地址，请输入电脑的地址。';
    }
    setState(() => _error = error);
    if (error != null) return;
    setState(() => _connecting = true);
    try {
      await widget.onConnect(target);
    } catch (_) {
      if (mounted) {
        setState(() => _error = '无法打开连接，请检查电脑的 TailDesk 是否运行。');
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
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
          Text('连接 Windows 或 Mac',
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 16),
          TextField(
            controller: _address,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.go,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: '电脑的 Tailscale IPv4 地址',
              hintText: '100.80.1.2',
              errorText: _error,
              errorMaxLines: 3,
              border: const OutlineInputBorder(),
            ),
            onSubmitted: (_) => _connect(),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _connecting ? null : _connect,
            icon: const Icon(Icons.connected_tv),
            label: Text(_connecting ? '正在打开连接' : '连接电脑'),
          ),
          const SizedBox(height: 8),
          const Text('在电脑端开启被控接入，连接后输入电脑的访问密码。',
              style: TextStyle(fontSize: 12)),
        ]),
      ),
    );
  }
}
