import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../common.dart';
import '../consts.dart';
import '../mobile/pages/home_page.dart';
import 'taildesk_android_widgets.dart';

const isTaildeskAndroid = bool.fromEnvironment('TAILDESK');

Future<String?> _localAddress() async {
  final address = await const MethodChannel('mChannel')
      .invokeMethod<String>('get_tailnet_ipv4');
  return address != null && isAndroidTailnetAddress(address) ? address : null;
}

class TaildeskAndroidConnectionPage extends StatefulWidget
    implements PageShape {
  @override
  final title = '控制电脑';
  @override
  final icon = const Icon(Icons.connected_tv);
  @override
  final List<Widget> appBarActions = const [];

  const TaildeskAndroidConnectionPage({super.key});

  @override
  State<TaildeskAndroidConnectionPage> createState() =>
      _TaildeskAndroidConnectionPageState();
}

class _TaildeskAndroidConnectionPageState
    extends State<TaildeskAndroidConnectionPage> with WidgetsBindingObserver {
  String? _address;
  String? _error;
  bool _refreshing = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    String? address;
    String? error;
    try {
      address = await _localAddress();
    } on PlatformException {
      error = '无法读取手机地址，请打开 Tailscale 检查连接后刷新。';
    } on MissingPluginException {
      error = '本机地址读取不可用，请安装完整的 TailDesk 安卓版。';
    }
    if (mounted) {
      setState(() {
        _address = address;
        _error = error;
        _refreshing = false;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(12), children: [
      TaildeskAndroidNetworkCard(
        address: _address,
        refreshing: _refreshing,
        onRefresh: _refresh,
        error: _error,
      ),
      TaildeskAndroidConnectForm(
        localAddress: _address,
        onConnect: (address) async => connect(context, address),
      ),
      const Padding(
        padding: EdgeInsets.all(16),
        child: Text('需要从电脑控制手机时，打开下方“共享屏幕”，开启手机接入并完成屏幕录制与辅助功能授权。'),
      ),
    ]);
  }
}

class TaildeskAndroidHostInfo extends StatefulWidget {
  final String? temporaryPassword;
  final VoidCallback? onSetPassword;
  final VoidCallback onRefreshPassword;

  const TaildeskAndroidHostInfo({
    super.key,
    required this.temporaryPassword,
    required this.onSetPassword,
    required this.onRefreshPassword,
  });

  @override
  State<TaildeskAndroidHostInfo> createState() =>
      _TaildeskAndroidHostInfoState();
}

class _TaildeskAndroidHostInfoState extends State<TaildeskAndroidHostInfo>
    with WidgetsBindingObserver {
  String? _address;
  String? _error;
  bool _hosting = false;
  bool _refreshing = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      final address = await _localAddress();
      final hosting = await mainGetBoolOption(kOptionDirectServer);
      if (mounted) {
        setState(() {
          _address = address;
          _hosting = hosting;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _address = null;
          _error = '无法读取接入状态，请检查 Tailscale 并刷新。';
        });
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _setHosting(bool value) async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await mainSetBoolOption(kOptionDirectServer, value);
      if (mounted) setState(() => _hosting = value);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('修改手机接入设置失败，请重试。')));
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      TaildeskAndroidNetworkCard(
        address: _address,
        refreshing: _refreshing,
        onRefresh: _refresh,
        error: _error,
      ),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('允许此手机被控制'),
              value: _hosting,
              onChanged: _refreshing || isOptionFixed(kOptionDirectServer)
                  ? null
                  : _setHosting,
            ),
            const Text('开启接入后，在下方启动共享服务并授权屏幕录制；授权辅助功能后，电脑才能操作手机。',
                style: TextStyle(fontSize: 12)),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: widget.onSetPassword,
              icon: const Icon(Icons.key_outlined),
              label: const Text('设置访问密码'),
            ),
            if (widget.temporaryPassword != null) ...[
              const SizedBox(height: 12),
              const Text('本次连接密码'),
              Row(children: [
                Expanded(
                  child: SelectableText(widget.temporaryPassword!,
                      style: Theme.of(context).textTheme.titleLarge),
                ),
                IconButton(
                  tooltip: '更换本次连接密码',
                  onPressed: widget.onRefreshPassword,
                  icon: const Icon(Icons.refresh),
                ),
              ]),
            ],
            const Text('电脑端输入本机 100.x 地址和访问密码。连接同意方式可在右上角菜单调整。',
                style: TextStyle(fontSize: 12)),
          ]),
        ),
      ),
    ]);
  }
}
