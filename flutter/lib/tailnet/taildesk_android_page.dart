import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../common.dart';
import '../consts.dart';
import '../mobile/pages/home_page.dart';
import '../models/peer_model.dart';
import '../models/platform_model.dart';
import 'taildesk_android_network.dart';
import 'taildesk_android_widgets.dart';

const isTaildeskAndroid = bool.fromEnvironment('TAILDESK');
const isTaildeskControllerOnly = bool.fromEnvironment('TAILDESK_CONTROLLER_ONLY');

const _channel = MethodChannel('mChannel');

Future<String?> _localAddress() async {
  final address = await _channel.invokeMethod<String>('get_tailnet_ipv4');
  return address != null && isAndroidTailnetAddress(address) ? address : null;
}

Future<void> _openTailscale(BuildContext context) async {
  bool opened = false;
  try {
    opened = await _channel.invokeMethod<bool>('open_tailscale') ?? false;
  } catch (_) {}
  if (!opened && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未找到 Tailscale，请先安装并登录。')));
  }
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
  static const _maxProbes = 20;

  String? _address;
  String? _error;
  bool _refreshing = false;
  Timer? _timer;
  final Map<String, TaildeskProbe> _probes = {};
  final Set<String> _probing = {};

  List<TaildeskComputer> get _computers => gFFI.recentPeersModel.peers
      .where((peer) => isAndroidTailnetAddress(peer.id))
      .map((Peer peer) => TaildeskComputer(
            address: peer.id,
            alias: peer.alias,
            hostname: peer.hostname,
            platform: peer.platform,
          ))
      .toList();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    gFFI.recentPeersModel.addListener(_onPeersChanged);
    _refreshAll();
    // Picks up the latest connection order after returning from a session.
    _timer = Timer.periodic(const Duration(seconds: 10), (_) {
      _refresh();
      bind.mainLoadRecentPeers();
    });
  }

  void _onPeersChanged() {
    if (!mounted) return;
    setState(() {});
    _probeAll(onlyMissing: true);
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

  Future<void> _refreshAll() async {
    await bind.mainLoadRecentPeers();
    await Future.wait([_refresh(), _probeAll()]);
  }

  Future<void> _probeAll({bool onlyMissing = false}) async {
    final targets = _computers
        .take(_maxProbes)
        .map((computer) => computer.address)
        .where((address) =>
            !_probing.contains(address) &&
            (!onlyMissing || !_probes.containsKey(address)))
        .toList();
    if (targets.isEmpty) return;
    setState(() => _probing.addAll(targets));
    await Future.wait(targets.map((address) async {
      final result = await probeTaildesk(address);
      if (!mounted) return;
      setState(() {
        _probes[address] = result;
        _probing.remove(address);
      });
    }));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshAll();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    gFFI.recentPeersModel.removeListener(_onPeersChanged);
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _connect(String address) async {
    if (_address == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('请先打开 Tailscale 并连接同一网络。')));
      return;
    }
    await connect(context, address);
  }

  Future<void> _rename(TaildeskComputer computer) async {
    final controller = TextEditingController(text: computer.alias);
    final alias = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('修改备注名'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            hintText: computer.hostname.isNotEmpty
                ? computer.hostname
                : computer.address,
            helperText: '留空则显示电脑名',
          ),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: const Text('保存')),
        ],
      ),
    );
    controller.dispose();
    if (alias == null) return;
    await bind.mainSetPeerAlias(id: computer.address, alias: alias.trim());
    await bind.mainLoadRecentPeers();
  }

  Future<void> _remove(TaildeskComputer computer) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('移除 ${computer.name}？'),
        content: const Text('只从列表移除，不影响电脑本身。下次输入地址即可重新添加。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('移除')),
        ],
      ),
    );
    if (confirmed != true) return;
    await bind.mainRemovePeer(id: computer.address);
    _probes.remove(computer.address);
    await bind.mainLoadRecentPeers();
  }

  void _showActions(TaildeskComputer computer) {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            title: Text(computer.name),
            subtitle: Text(computer.address),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.connected_tv),
            title: const Text('连接'),
            onTap: () {
              Navigator.pop(sheetContext);
              _connect(computer.address);
            },
          ),
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text('修改备注名'),
            onTap: () {
              Navigator.pop(sheetContext);
              _rename(computer);
            },
          ),
          ListTile(
            leading: const Icon(Icons.copy_outlined),
            title: const Text('复制地址'),
            onTap: () {
              Navigator.pop(sheetContext);
              Clipboard.setData(ClipboardData(text: computer.address));
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline),
            title: const Text('从列表移除'),
            onTap: () {
              Navigator.pop(sheetContext);
              _remove(computer);
            },
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final computers = _computers;
    final last = computers.isEmpty ? null : computers.first;
    return RefreshIndicator(
      onRefresh: _refreshAll,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        children: [
          TaildeskAndroidNetworkCard(
            address: _address,
            refreshing: _refreshing,
            onRefresh: _refreshAll,
            onOpenTailscale: () => _openTailscale(context),
            error: _error,
          ),
          if (last != null)
            TaildeskAndroidResumeCard(
              computer: last,
              probe: _probes[last.address],
              probing: _probing.contains(last.address),
              onConnect: () => _connect(last.address),
              onMore: () => _showActions(last),
            ),
          if (computers.length > 1) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 16, 8, 4),
              child: Text('我的电脑',
                  style: Theme.of(context).textTheme.titleSmall),
            ),
            Card(
              child: Column(children: [
                for (final computer in computers.skip(1))
                  TaildeskAndroidComputerTile(
                    computer: computer,
                    probe: _probes[computer.address],
                    probing: _probing.contains(computer.address),
                    onConnect: () => _connect(computer.address),
                    onMore: () => _showActions(computer),
                  ),
              ]),
            ),
          ],
          const SizedBox(height: 8),
          TaildeskAndroidConnectForm(
            localAddress: _address,
            onConnect: (address) async => connect(context, address),
          ),
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
                isTaildeskControllerOnly
                    ? '下拉可重新测量延迟，长按电脑可修改备注或移除。'
                    : '下拉可重新测量延迟，长按电脑可修改备注或移除。需要从电脑控制手机时，打开下方“共享屏幕”。',
                style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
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
        onOpenTailscale: () => _openTailscale(context),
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
