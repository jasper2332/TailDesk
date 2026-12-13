import 'package:flutter/material.dart';

import 'taildesk_telemetry.dart';

class TaildeskDesktopSettingsData {
  final bool hostingEnabled;
  final bool trustOwner;
  final bool serviceStopped;
  final TaildeskQualityProfile defaultQuality;
  final bool hwCodec;
  final bool gpuTextureRender;
  final bool d3dRender;
  final bool showD3dOption;
  final bool enableClipboard;
  final bool enableAudio;
  final bool keepAwake;
  final ThemeMode themeMode;

  const TaildeskDesktopSettingsData({
    this.hostingEnabled = false,
    this.trustOwner = false,
    this.serviceStopped = false,
    this.defaultQuality = TaildeskQualityProfile.smartOffice,
    this.hwCodec = true,
    this.gpuTextureRender = true,
    this.d3dRender = true,
    this.showD3dOption = false,
    this.enableClipboard = true,
    this.enableAudio = true,
    this.keepAwake = true,
    this.themeMode = ThemeMode.system,
  });
}

class TaildeskDesktopSettingsView extends StatelessWidget {
  final TaildeskDesktopSettingsData data;
  final ValueChanged<bool> onHostingChanged;
  final ValueChanged<bool> onTrustOwnerChanged;
  final VoidCallback onSetPassword;
  final VoidCallback onStartService;
  final ValueChanged<TaildeskQualityProfile> onDefaultQualityChanged;
  final ValueChanged<bool> onHwCodecChanged;
  final ValueChanged<bool> onGpuTextureRenderChanged;
  final ValueChanged<bool> onD3dRenderChanged;
  final ValueChanged<bool> onClipboardChanged;
  final ValueChanged<bool> onAudioChanged;
  final ValueChanged<bool> onKeepAwakeChanged;
  final ValueChanged<ThemeMode> onThemeModeChanged;

  const TaildeskDesktopSettingsView({
    super.key,
    required this.data,
    required this.onHostingChanged,
    required this.onTrustOwnerChanged,
    required this.onSetPassword,
    required this.onStartService,
    required this.onDefaultQualityChanged,
    required this.onHwCodecChanged,
    required this.onGpuTextureRenderChanged,
    required this.onD3dRenderChanged,
    required this.onClipboardChanged,
    required this.onAudioChanged,
    required this.onKeepAwakeChanged,
    required this.onThemeModeChanged,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '系统设置',
                style: Theme.of(context)
                    .textTheme
                    .headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                '只保留 TailDesk 3.0 核心选项，不显示无关公网 ID 与账号服务。',
                style: TextStyle(
                  fontSize: 13,
                  color: scheme.onSurface.withOpacity(0.68),
                ),
              ),
              const SizedBox(height: 20),
              _SettingsSection(
                title: '本机接入与安全',
                children: [
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('允许此电脑被控制'),
                    subtitle: const Text('开启后，同一 Tailscale 私网内的授权设备可连接本机'),
                    value: data.hostingEnabled,
                    onChanged: onHostingChanged,
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('同账号 Tailscale 设备免密接入'),
                    subtitle: const Text('通过本机 Tailscale WhoIs 校验自有设备，拒绝共享节点'),
                    value: data.trustOwner,
                    onChanged: data.hostingEnabled && !data.serviceStopped
                        ? onTrustOwnerChanged
                        : null,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: onSetPassword,
                        icon: const Icon(Icons.key_outlined, size: 17),
                        label: const Text('设置固定访问密码'),
                      ),
                      if (data.serviceStopped)
                        FilledButton.icon(
                          onPressed: onStartService,
                          icon: const Icon(Icons.play_arrow_outlined, size: 18),
                          label: const Text('启动系统远控服务'),
                        ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _SettingsSection(
                title: '画面与性能',
                children: [
                  const Text(
                    '默认画质模式',
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<TaildeskQualityProfile>(
                    showSelectedIcon: false,
                    segments: TaildeskQualityProfile.values
                        .map((p) => ButtonSegment<TaildeskQualityProfile>(
                              value: p,
                              label: Text(p.label),
                            ))
                        .toList(),
                    selected: {data.defaultQuality},
                    onSelectionChanged: (set) {
                      if (set.isNotEmpty) onDefaultQualityChanged(set.first);
                    },
                  ),
                  const SizedBox(height: 6),
                  Text(
                    data.defaultQuality.description,
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurface.withOpacity(0.68),
                    ),
                  ),
                  const Divider(height: 24),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('优先使用硬件编解码'),
                    subtitle: const Text('Windows DXGI/NVENC/QSV/AMF · macOS VideoToolbox'),
                    value: data.hwCodec,
                    onChanged: onHwCodecChanged,
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('GPU 纹理零拷贝渲染'),
                    value: data.gpuTextureRender,
                    onChanged: onGpuTextureRenderChanged,
                  ),
                  if (data.showD3dOption)
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Windows Direct3D 硬件渲染'),
                      value: data.d3dRender,
                      onChanged: onD3dRenderChanged,
                    ),
                ],
              ),
              const SizedBox(height: 16),
              _SettingsSection(
                title: '输入与协同',
                children: [
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('同步剪贴板'),
                    value: data.enableClipboard,
                    onChanged: onClipboardChanged,
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('远控音频传输'),
                    value: data.enableAudio,
                    onChanged: onAudioChanged,
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('连接期间阻止系统休眠'),
                    value: data.keepAwake,
                    onChanged: onKeepAwakeChanged,
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _SettingsSection(
                title: '外观与版本',
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '主题外观',
                          style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w500),
                        ),
                      ),
                      SegmentedButton<ThemeMode>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(
                              value: ThemeMode.system, label: Text('跟随系统')),
                          ButtonSegment(
                              value: ThemeMode.light, label: Text('浅色')),
                          ButtonSegment(
                              value: ThemeMode.dark, label: Text('深色')),
                        ],
                        selected: {data.themeMode},
                        onSelectionChanged: (set) {
                          if (set.isNotEmpty) onThemeModeChanged(set.first);
                        },
                      ),
                    ],
                  ),
                  const Divider(height: 24),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'TailDesk 3.0.0',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      Text(
                        'AGPL-3.0 · 基于底层远控内核构建',
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurface.withOpacity(0.65),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  final String title;
  final List<Widget> children;

  const _SettingsSection({required this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: scheme.primary,
              ),
            ),
            const SizedBox(height: 10),
            ...children,
          ],
        ),
      ),
    );
  }
}
