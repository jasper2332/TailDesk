import 'package:flutter/material.dart';

import 'taildesk_telemetry.dart';

class TaildeskAndroidSettingsData {
  final TaildeskQualityProfile defaultQuality;
  final bool hwCodec;
  final bool touchMode;
  final bool keepScreenOn;
  final ThemeMode themeMode;

  const TaildeskAndroidSettingsData({
    this.defaultQuality = TaildeskQualityProfile.smartOffice,
    this.hwCodec = true,
    this.touchMode = false,
    this.keepScreenOn = true,
    this.themeMode = ThemeMode.system,
  });
}

class TaildeskAndroidSettingsView extends StatelessWidget {
  final TaildeskAndroidSettingsData data;
  final ValueChanged<TaildeskQualityProfile> onDefaultQualityChanged;
  final ValueChanged<bool> onHwCodecChanged;
  final ValueChanged<bool> onTouchModeChanged;
  final ValueChanged<bool> onKeepScreenOnChanged;
  final ValueChanged<ThemeMode> onThemeModeChanged;

  const TaildeskAndroidSettingsView({
    super.key,
    required this.data,
    required this.onDefaultQualityChanged,
    required this.onHwCodecChanged,
    required this.onTouchModeChanged,
    required this.onKeepScreenOnChanged,
    required this.onThemeModeChanged,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '默认画质与解码',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(height: 10),
                SegmentedButton<TaildeskQualityProfile>(
                  showSelectedIcon: false,
                  segments: TaildeskQualityProfile.values
                      .map((p) => ButtonSegment<TaildeskQualityProfile>(
                            value: p,
                            label: Text(p.label, style: const TextStyle(fontSize: 12)),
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
                const Divider(height: 22),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('优先启用硬件解码'),
                  subtitle: const Text('按设备能力启用硬件解码，Android 当前 H.26x 不支持时自动回退软件解码'),
                  value: data.hwCodec,
                  onChanged: onHwCodecChanged,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '操控与屏幕',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(height: 10),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('直接触控模式'),
                  subtitle: const Text('关闭为高精度虚拟触控板，开启为指哪点哪'),
                  value: data.touchMode,
                  onChanged: onTouchModeChanged,
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('远控期间屏幕常亮'),
                  value: data.keepScreenOn,
                  onChanged: onKeepScreenOnChanged,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '外观与说明',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(height: 10),
                SegmentedButton<ThemeMode>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: ThemeMode.system, label: Text('系统')),
                    ButtonSegment(value: ThemeMode.light, label: Text('浅色')),
                    ButtonSegment(value: ThemeMode.dark, label: Text('深色')),
                  ],
                  selected: {data.themeMode},
                  onSelectionChanged: (set) {
                    if (set.isNotEmpty) onThemeModeChanged(set.first);
                  },
                ),
                const Divider(height: 22),
                Text(
                  'TailDesk 3.0.0 · 纯主控端\n仅发起出站控制，不包含手机录屏、无障碍和入站后台服务。',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurface.withOpacity(0.68),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
