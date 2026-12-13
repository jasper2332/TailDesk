import 'package:flutter/material.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/platform_model.dart';
import '../../tailnet/taildesk_android_settings.dart';
import '../../tailnet/taildesk_telemetry.dart';
import 'home_page.dart';

class TaildeskAndroidSettingsPage extends StatefulWidget implements PageShape {
  @override
  final title = '设置';

  @override
  final icon = const Icon(Icons.tune_outlined);

  @override
  final List<Widget> appBarActions = const [];

  const TaildeskAndroidSettingsPage({super.key});

  @override
  State<TaildeskAndroidSettingsPage> createState() =>
      _TaildeskAndroidSettingsPageState();
}

class _TaildeskAndroidSettingsPageState
    extends State<TaildeskAndroidSettingsPage> {
  late TaildeskAndroidSettingsData _data;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    final quality = bind.mainGetLocalOption(key: kTaildeskQualityOption);
    final hwCodec = option2bool(
      kOptionEnableHwcodec,
      bind.mainGetOptionSync(key: kOptionEnableHwcodec),
    );
    final touch = option2bool(
      kOptionTouchMode,
      bind.mainGetLocalOption(key: kOptionTouchMode),
    );
    final keepScreen = bind.mainGetLocalOption(key: kOptionKeepScreenOn);
    _data = TaildeskAndroidSettingsData(
      defaultQuality: TaildeskQualityProfile.fromValue(quality),
      hwCodec: hwCodec,
      touchMode: touch,
      keepScreenOn: keepScreen != 'never',
      themeMode: MyTheme.getThemeModePreference(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return TaildeskAndroidSettingsView(
      data: _data,
      onDefaultQualityChanged: (p) async {
        await bind.mainSetLocalOption(
            key: kTaildeskQualityOption, value: p.value);
        if (mounted) setState(_load);
      },
      onHwCodecChanged: (v) async {
        await mainSetBoolOption(kOptionEnableHwcodec, v);
        if (mounted) setState(_load);
      },
      onTouchModeChanged: (v) async {
        await bind.mainSetLocalOption(
            key: kOptionTouchMode, value: v ? 'Y' : 'N');
        if (mounted) setState(_load);
      },
      onKeepScreenOnChanged: (v) async {
        await bind.mainSetLocalOption(
          key: kOptionKeepScreenOn,
          value: v ? 'during-controlled' : 'never',
        );
        if (mounted) setState(_load);
      },
      onThemeModeChanged: (mode) async {
        await MyTheme.changeThemeMode(mode);
        if (mounted) setState(_load);
      },
    );
  }
}
