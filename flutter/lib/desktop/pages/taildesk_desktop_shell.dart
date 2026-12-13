import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/desktop_home_page.dart';
import 'package:flutter_hbb/desktop/pages/desktop_setting_page.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/tailnet/taildesk_desktop_settings.dart';
import 'package:flutter_hbb/tailnet/taildesk_health.dart';
import 'package:flutter_hbb/tailnet/taildesk_home_page.dart';
import 'package:flutter_hbb/tailnet/taildesk_telemetry.dart';
import 'package:flutter_hbb/tailnet/tailscale_status.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';

class TaildeskDesktopShell extends StatefulWidget {
  const TaildeskDesktopShell({super.key});

  static VoidCallback? _openSettingsCallback;

  static void openSettings({SettingsTabKey? initialPage}) {
    _openSettingsCallback?.call();
  }

  @override
  State<TaildeskDesktopShell> createState() => _TaildeskDesktopShellState();
}

class _TaildeskDesktopShellState extends State<TaildeskDesktopShell>
    with WindowListener {
  int _navIndex = 0;
  bool _hosting = false;
  bool _trustOwner = false;
  bool _serviceStopped = false;
  TaildeskDesktopSettingsData _settings = const TaildeskDesktopSettingsData();
  TaildeskHealthReport? _healthReport;
  bool _checkingHealth = false;
  String? _healthNotice;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    TaildeskDesktopShell._openSettingsCallback = _selectSettingsTab;
    windowManager.addListener(this);
    _loadSettingsSync();
    _pollTimer = periodic_immediate(const Duration(seconds: 2), (_) async {
      await _syncRuntimeState();
    });
  }

  void _selectSettingsTab() {
    if (!mounted) return;
    setState(() => _navIndex = 2);
  }

  void _loadSettingsSync() {
    _hosting = mainGetBoolOptionSync(kOptionDirectServer);
    _trustOwner = mainGetBoolOptionSync(kOptionTrustTailnetOwner);
    _serviceStopped = mainGetBoolOptionSync(kOptionStopService);
    final rawQuality = bind.mainGetLocalOption(key: kTaildeskQualityOption);
    final d3dRaw = bind.mainGetLocalOption(key: kOptionD3DRender);
    final awakeRaw =
        bind.mainGetLocalOption(key: kOptionKeepAwakeDuringOutgoingSessions);
    _settings = TaildeskDesktopSettingsData(
      hostingEnabled: _hosting,
      trustOwner: _trustOwner,
      serviceStopped: _serviceStopped,
      defaultQuality: TaildeskQualityProfile.fromValue(rawQuality),
      hwCodec: mainGetBoolOptionSync(kOptionEnableHwcodec),
      gpuTextureRender: bind.mainGetUseTextureRender(),
      d3dRender: option2bool(kOptionD3DRender, d3dRaw),
      showD3dOption: isWindows,
      enableClipboard: mainGetBoolOptionSync(kOptionEnableClipboard),
      enableAudio: mainGetBoolOptionSync(kOptionEnableAudio),
      keepAwake: option2bool(kOptionKeepAwakeDuringOutgoingSessions, awakeRaw),
      themeMode: MyTheme.getThemeModePreference(),
    );
  }

  Future<void> _syncRuntimeState() async {
    await gFFI.serverModel.fetchID();
    final hosting = await mainGetBoolOption(kOptionDirectServer);
    final trust = await mainGetBoolOption(kOptionTrustTailnetOwner);
    final stopped = await mainGetBoolOption(kOptionStopService);
    if (!mounted) return;
    if (hosting != _hosting ||
        trust != _trustOwner ||
        stopped != _serviceStopped) {
      setState(() {
        _hosting = hosting;
        _trustOwner = trust;
        _serviceStopped = stopped;
        _loadSettingsSync();
      });
    }
  }

  Future<void> _runHealthCheck({bool rebind = false}) async {
    if (_checkingHealth) return;
    setState(() {
      _checkingHealth = true;
      _healthNotice = null;
    });
    String? notice;
    try {
      if (rebind) {
        notice = await TailnetStatus.rebind()
            ? '已请求重新打洞，正在更新体检状态。'
            : '重新打洞失败，请检查 Tailscale 是否运行。';
        if (!mounted) return;
      }
      final report = await const TaildeskHealthChecks().run(
        hostingEnabled: _hosting,
        serviceStopped: _serviceStopped,
        trustOwner: _trustOwner,
      );
      if (mounted) {
        setState(() => _healthReport = report);
      }
    } catch (_) {
      notice = '体检未能完成，请重试。';
    } finally {
      if (mounted) {
        setState(() {
          _checkingHealth = false;
          _healthNotice = notice;
        });
      }
    }
  }

  @override
  void onWindowClose() {
    windowManager.hide();
  }

  @override
  void onWindowMaximize() {
    stateGlobal.setMaximized(true);
    setState(() {});
  }

  @override
  void onWindowUnmaximize() {
    stateGlobal.setMaximized(false);
    setState(() {});
  }

  @override
  void onWindowMinimize() {
    stateGlobal.setMinimized(true);
    stateGlobal.setMaximized(false);
  }

  @override
  void dispose() {
    if (TaildeskDesktopShell._openSettingsCallback == _selectSettingsTab) {
      TaildeskDesktopShell._openSettingsCallback = null;
    }
    _pollTimer?.cancel();
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Column(
        children: [
          _buildTitleBar(context, scheme),
          const Divider(height: 1),
          Expanded(
            child: Row(
              children: [
                _buildSidebar(context, scheme),
                const VerticalDivider(width: 1),
                Expanded(child: _buildBody(context)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTitleBar(BuildContext context, ColorScheme scheme) {
    return Container(
      height: 40,
      color: scheme.surface,
      child: Row(
        children: [
          if (isMacOS) const SizedBox(width: 78),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanStart: (_) => windowManager.startDragging(),
              onDoubleTap: () async {
                final maximized = await windowManager.isMaximized();
                if (maximized) {
                  await windowManager.unmaximize();
                  stateGlobal.setMaximized(false);
                } else {
                  await windowManager.maximize();
                  stateGlobal.setMaximized(true);
                }
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: [
                    Icon(Icons.devices_outlined,
                        size: 18, color: scheme.primary),
                    const SizedBox(width: 8),
                    const Text(
                      'TailDesk',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: scheme.primary.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '3.0',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: scheme.primary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (!isMacOS && !kUseCompatibleUiMode) ...[
            ActionIcon(
              message: 'Minimize',
              icon: IconFont.min,
              onTap: () => windowManager.minimize(),
              isClose: false,
            ),
            Obx(() => ActionIcon(
                  message:
                      stateGlobal.isMaximized.isTrue ? 'Restore' : 'Maximize',
                  icon: stateGlobal.isMaximized.isTrue
                      ? IconFont.restore
                      : IconFont.max,
                  onTap: () async {
                    final maximized = await windowManager.isMaximized();
                    if (maximized) {
                      await windowManager.unmaximize();
                      stateGlobal.setMaximized(false);
                    } else {
                      await windowManager.maximize();
                      stateGlobal.setMaximized(true);
                    }
                  },
                  isClose: false,
                )),
            ActionIcon(
              message: 'Close',
              icon: IconFont.close,
              onTap: () => windowManager.close(),
              isClose: true,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSidebar(BuildContext context, ColorScheme scheme) {
    Widget navItem(int index, IconData icon, String label) {
      final selected = _navIndex == index;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () {
            setState(() => _navIndex = index);
            if (index == 1 && _healthReport == null) {
              _runHealthCheck();
            }
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: selected
                  ? scheme.primary.withOpacity(0.12)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 19,
                  color: selected
                      ? scheme.primary
                      : scheme.onSurface.withOpacity(0.68),
                ),
                const SizedBox(width: 10),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected
                        ? scheme.primary
                        : scheme.onSurface.withOpacity(0.84),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      width: 172,
      color: scheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 12),
          navItem(0, Icons.devices_outlined, '我的设备'),
          navItem(1, Icons.monitor_heart_outlined, '连接体检'),
          navItem(2, Icons.tune_outlined, '系统设置'),
          const Spacer(),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(12),
            child: OutlinedButton.icon(
              onPressed: () async {
                final cur = MyTheme.getThemeModePreference();
                final next = switch (cur) {
                  ThemeMode.system => ThemeMode.light,
                  ThemeMode.light => ThemeMode.dark,
                  ThemeMode.dark => ThemeMode.system,
                };
                await MyTheme.changeThemeMode(next);
                if (mounted) {
                  setState(_loadSettingsSync);
                }
              },
              icon: Icon(
                switch (_settings.themeMode) {
                  ThemeMode.light => Icons.light_mode_outlined,
                  ThemeMode.dark => Icons.dark_mode_outlined,
                  ThemeMode.system => Icons.brightness_auto_outlined,
                },
                size: 16,
              ),
              label: Text(
                switch (_settings.themeMode) {
                  ThemeMode.light => '浅色主题',
                  ThemeMode.dark => '深色主题',
                  ThemeMode.system => '跟随系统',
                },
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    switch (_navIndex) {
      case 0:
        return TaildeskHomePage(
          onConnect: (address) async => await connect(context, address),
          hostingEnabled: _hosting,
          trustOwner: _trustOwner,
          onTrustOwnerChanged: (value) async {
            await bind.mainSetOption(
                key: kOptionTrustTailnetOwner, value: value ? 'Y' : '');
            if (mounted) {
              setState(() {
                _trustOwner = value;
                _loadSettingsSync();
              });
            }
          },
          serviceStopped: _serviceStopped,
          onHostingChanged: (enabled) async {
            await mainSetBoolOption(kOptionDirectServer, enabled);
            if (mounted) {
              setState(() {
                _hosting = enabled;
                _loadSettingsSync();
              });
            }
          },
          onSetPassword: () => setPasswordDialog(),
          onSecurity: _selectSettingsTab,
          onStartService: () => start_service(true),
          setupHelp: const SizedBox.shrink(),
        );
      case 1:
        return _buildHealthTab(context);
      case 2:
      default:
        return TaildeskDesktopSettingsView(
          data: _settings,
          onHostingChanged: (v) async {
            await mainSetBoolOption(kOptionDirectServer, v);
            if (mounted) setState(_loadSettingsSync);
          },
          onTrustOwnerChanged: (v) async {
            await bind.mainSetOption(
                key: kOptionTrustTailnetOwner, value: v ? 'Y' : '');
            if (mounted) setState(_loadSettingsSync);
          },
          onSetPassword: () => setPasswordDialog(),
          onStartService: () => start_service(true),
          onDefaultQualityChanged: (p) async {
            await bind.mainSetLocalOption(
                key: kTaildeskQualityOption, value: p.value);
            if (mounted) setState(_loadSettingsSync);
          },
          onHwCodecChanged: (v) async {
            await mainSetBoolOption(kOptionEnableHwcodec, v);
            if (mounted) setState(_loadSettingsSync);
          },
          onGpuTextureRenderChanged: (v) async {
            await bind.mainSetLocalOption(
                key: kOptionTextureRender, value: v ? 'Y' : 'N');
            if (mounted) setState(_loadSettingsSync);
          },
          onD3dRenderChanged: (v) async {
            await bind.mainSetLocalOption(
                key: kOptionD3DRender, value: v ? 'Y' : 'N');
            if (mounted) setState(_loadSettingsSync);
          },
          onClipboardChanged: (v) async {
            await mainSetBoolOption(kOptionEnableClipboard, v);
            if (mounted) setState(_loadSettingsSync);
          },
          onAudioChanged: (v) async {
            await mainSetBoolOption(kOptionEnableAudio, v);
            if (mounted) setState(_loadSettingsSync);
          },
          onKeepAwakeChanged: (v) async {
            await bind.mainSetLocalOption(
                key: kOptionKeepAwakeDuringOutgoingSessions,
                value: bool2option(kOptionKeepAwakeDuringOutgoingSessions, v));
            if (mounted) setState(_loadSettingsSync);
          },
          onThemeModeChanged: (mode) async {
            await MyTheme.changeThemeMode(mode);
            if (mounted) setState(_loadSettingsSync);
          },
        );
    }
  }

  Widget _buildHealthTab(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    '连接健康体检',
                    style: Theme.of(context)
                        .textTheme
                        .headlineSmall
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const Spacer(),
                  OutlinedButton.icon(
                    onPressed: _checkingHealth ? null : () => _runHealthCheck(),
                    icon: const Icon(Icons.refresh, size: 17),
                    label: const Text('重新检测'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _checkingHealth
                        ? null
                        : () => _runHealthCheck(rebind: true),
                    icon: const Icon(Icons.sync, size: 17),
                    label: const Text('全局重新打洞 (Rebind)'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_checkingHealth) const LinearProgressIndicator(),
              if (_healthNotice != null) ...[
                const SizedBox(height: 8),
                Text(_healthNotice!, style: TextStyle(color: scheme.primary)),
              ],
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      if (_healthReport == null && !_checkingHealth)
                        const Text('点击右上角“重新检测”开始体检。')
                      else
                        for (final item in _healthReport?.items ??
                            const <TaildeskHealthItem>[])
                          ListTile(
                            leading: switch (item.level) {
                              TaildeskHealthLevel.ok => Icon(
                                  Icons.check_circle_outline,
                                  color: scheme.primary),
                              TaildeskHealthLevel.warn => Icon(
                                  Icons.warning_amber,
                                  color: scheme.tertiary),
                              TaildeskHealthLevel.error => Icon(
                                  Icons.error_outline,
                                  color: scheme.error),
                            },
                            title: Text(item.title,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600)),
                            subtitle: Text(item.advice),
                          ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
