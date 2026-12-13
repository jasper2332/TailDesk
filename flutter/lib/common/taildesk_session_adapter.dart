import 'dart:async';
import 'dart:convert';
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../common.dart';
import '../common/widgets/toolbar.dart';
import '../consts.dart';
import '../models/model.dart';
import '../models/platform_model.dart';
import '../tailnet/taildesk_remote_toolbar.dart';
import '../tailnet/taildesk_telemetry.dart';

class TaildeskSessionAdapter extends ChangeNotifier {
  final FFI ffi;
  final String peerId;
  final TaildeskPresentTracker _presentTracker = TaildeskPresentTracker();

  TaildeskQualityProfile _profile = TaildeskQualityProfile.smartOffice;
  String _viewStyle = kRemoteViewStyleShrink;
  bool _muted = false;
  bool _clipboardDisabled = false;
  bool _followWindowResolution = false;
  bool _postFrameScheduled = false;
  Timer? _fitDebounceTimer;
  int _lastKnownDisplay = -1;
  bool _timingsAttached = false;
  bool _disposed = false;

  TaildeskSessionAdapter({required this.ffi, required this.peerId}) {
    final localDefault = bind.mainGetLocalOption(key: kTaildeskQualityOption);
    _profile = TaildeskQualityProfile.fromValue(localDefault);
    _lastKnownDisplay = ffi.ffiModel.pi.currentDisplay;
    ffi.imageModel.addListener(_onRemoteImage);
    ffi.qualityMonitorModel.addListener(_onTelemetryUpdated);
    ffi.ffiModel.addListener(_onFfiChanged);
  }

  TaildeskQualityProfile get profile => _profile;
  String get viewStyle => _viewStyle;
  bool get muted => _muted;
  bool get clipboardDisabled => _clipboardDisabled;
  bool get followWindowResolution => _followWindowResolution;
  bool get showDiagnostics => ffi.qualityMonitorModel.show;

  void attachPresentTracker() {
    if (_timingsAttached || _disposed) return;
    _timingsAttached = true;
    SchedulerBinding.instance.addTimingsCallback(_onFrameTimings);
  }

  Future<void> refreshOptions() async {
    if (_disposed) return;
    try {
      final rawQuality = await bind.sessionGetPeerOption(
        sessionId: ffi.sessionId,
        name: kTaildeskQualityOption,
      );
      final rawView = await bind.sessionGetViewStyle(sessionId: ffi.sessionId);
      final muted = bind.sessionGetToggleOptionSync(
        sessionId: ffi.sessionId,
        arg: 'disable-audio',
      );
      final clip = bind.sessionGetToggleOptionSync(
        sessionId: ffi.sessionId,
        arg: 'disable-clipboard',
      );
      if (_disposed) return;
      if (rawQuality.isNotEmpty) {
        _profile = TaildeskQualityProfile.fromValue(rawQuality);
      }
      if (rawView != null && rawView.isNotEmpty) {
        _viewStyle = rawView;
      }
      _muted = muted;
      _clipboardDisabled = clip;
      notifyListeners();
    } catch (_) {}
  }

  TaildeskRemoteToolbarState buildToolbarState({bool fullscreen = false}) {
    final pi = ffi.ffiModel.pi;
    final displays = <TaildeskDisplayItem>[
      for (var i = 0; i < pi.displays.length; i++)
        TaildeskDisplayItem(
          index: i,
          label: '屏幕 ${i + 1}',
          active: pi.currentDisplay == i,
        ),
    ];
    final virtualDisplays = <TaildeskVirtualDisplayItem>[];
    if (showVirtualDisplayMenu(ffi) && pi.isRustDeskIdd) {
      final active = pi.RustDeskVirtualDisplays;
      for (var i = 1; i <= kMaxVirtualDisplayCount; i++) {
        virtualDisplays.add(
          TaildeskVirtualDisplayItem(index: i, active: active.contains(i)),
        );
      }
    }
    final telemetryProfile = ffi.qualityMonitorModel.data.taildesk?.profile;
    final resolvedName = getPeerName(peerId);
    final label = (resolvedName == peerId && pi.hostname.isNotEmpty)
        ? pi.hostname
        : resolvedName;
    return TaildeskRemoteToolbarState(
      peerLabel: label,
      profile: telemetryProfile ?? _profile,
      viewStyle: _viewStyle,
      displays: displays,
      virtualDisplays: virtualDisplays,
      canChangeResolution:
          pi.resolutions.isNotEmpty && pi.currentDisplay != kAllDisplayValue,
      followWindowResolution: _followWindowResolution,
      muted: _muted,
      clipboardDisabled: _clipboardDisabled,
      showDiagnostics: ffi.qualityMonitorModel.show,
      fullscreen: fullscreen,
      allowFileTransfer: ffi.ffiModel.permissions['file'] != false &&
          !bind.isDisableFileTransfer(),
      allowAudio: ffi.ffiModel.permissions['audio'] != false,
      allowClipboard:
          ffi.ffiModel.keyboard && ffi.ffiModel.permissions['clipboard'] != false,
    );
  }

  Future<void> setQuality(TaildeskQualityProfile next) async {
    _profile = next;
    notifyListeners();
    await bind.sessionPeerOption(
      sessionId: ffi.sessionId,
      name: kTaildeskQualityOption,
      value: next.value,
    );
  }

  Future<void> setViewStyle(String value) async {
    _viewStyle = value;
    notifyListeners();
    await bind.sessionSetViewStyle(sessionId: ffi.sessionId, value: value);
    await ffi.canvasModel.updateViewStyle();
  }

  Future<void> switchDisplay(int displayIndex) async {
    await openMonitorInTheSameTab(displayIndex, ffi, ffi.ffiModel.pi);
    notifyListeners();
  }

  Future<void> fitDisplayResolution(Size logicalSize, double dpr) async {
    final pi = ffi.ffiModel.pi;
    if (pi.currentDisplay == kAllDisplayValue ||
        logicalSize.width <= 0 ||
        logicalSize.height <= 0 ||
        !dpr.isFinite ||
        dpr <= 0) {
      return;
    }
    await bind.sessionSetCommon(
      sessionId: ffi.sessionId,
      key: kTaildeskFitDisplayKey,
      value: jsonEncode({
        'display': pi.currentDisplay,
        'width': logicalSize.width.round(),
        'height': logicalSize.height.round(),
        'dpr': double.parse(dpr.toStringAsFixed(2)),
      }),
    );
  }

  void setFollowWindowResolution(
    bool enabled, {
    Size? logicalSize,
    double? dpr,
  }) {
    _followWindowResolution = enabled;
    if (!enabled) {
      _fitDebounceTimer?.cancel();
      _fitDebounceTimer = null;
    } else if (logicalSize != null && dpr != null) {
      final pi = ffi.ffiModel.pi;
      if (pi.resolutions.isNotEmpty && pi.currentDisplay != kAllDisplayValue) {
        unawaited(fitDisplayResolution(logicalSize, dpr));
      }
    }
    notifyListeners();
  }

  void scheduleFollowWindowFit(Size logicalSize, double dpr) {
    if (_disposed || !_followWindowResolution) return;
    final pi = ffi.ffiModel.pi;
    if (pi.resolutions.isEmpty || pi.currentDisplay == kAllDisplayValue) {
      return;
    }
    _fitDebounceTimer?.cancel();
    _fitDebounceTimer = Timer(const Duration(milliseconds: 450), () {
      if (_disposed || !_followWindowResolution) return;
      unawaited(fitDisplayResolution(logicalSize, dpr));
    });
  }

  Future<void> toggleVirtualDisplay(int index, bool on) async {
    await bind.sessionToggleVirtualDisplay(
      sessionId: ffi.sessionId,
      index: index,
      on: on,
    );
    notifyListeners();
  }

  Future<void> unplugAllVirtualDisplays() async {
    await bind.sessionToggleVirtualDisplay(
      sessionId: ffi.sessionId,
      index: kAllVirtualDisplay,
      on: false,
    );
    notifyListeners();
  }

  Future<void> toggleMute() async {
    _muted = !_muted;
    notifyListeners();
    await bind.sessionToggleOption(
      sessionId: ffi.sessionId,
      value: 'disable-audio',
    );
  }

  Future<void> toggleClipboard() async {
    _clipboardDisabled = !_clipboardDisabled;
    notifyListeners();
    await bind.sessionToggleOption(
      sessionId: ffi.sessionId,
      value: 'disable-clipboard',
    );
  }

  Future<void> toggleDiagnostics() async {
    await bind.sessionToggleOption(
      sessionId: ffi.sessionId,
      value: 'show-quality-monitor',
    );
    await ffi.qualityMonitorModel.checkShowQualityMonitor(ffi.sessionId);
    notifyListeners();
  }

  Future<void> releaseModifiers() => ffi.inputModel.releaseTaildeskModifiers();

  void openFileTransfer(BuildContext context) {
    connect(context, peerId, isFileTransfer: true);
  }

  void _onRemoteImage() {
    if (_disposed || ffi.imageModel.useTextureRender == true) return;
    final frameId = ffi.imageModel.lastFrameId;
    if (frameId == null || frameId <= 0) return;
    _presentTracker.markFrameSubmitted(
      frameId,
      readyWallUs: DateTime.now().microsecondsSinceEpoch,
    );
    if (!_postFrameScheduled) {
      _postFrameScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _postFrameScheduled = false;
        if (_disposed) return;
        _presentTracker.markFramePainted(
          paintWallUs: DateTime.now().microsecondsSinceEpoch,
        );
      });
    }
  }

  void _onTelemetryUpdated() {
    if (_disposed) return;
    final tel = ffi.qualityMonitorModel.data.taildesk;
    if (tel != null) {
      _profile = tel.profile;
    }
    notifyListeners();
  }

  void _onFfiChanged() {
    if (_disposed) return;
    final currentDisplay = ffi.ffiModel.pi.currentDisplay;
    if (currentDisplay != _lastKnownDisplay) {
      _lastKnownDisplay = currentDisplay;
      _presentTracker.reset();
    }
    notifyListeners();
  }

  void _onFrameTimings(List<FrameTiming> timings) {
    if (_disposed || timings.isEmpty) return;
    for (final timing in timings) {
      final rasterMs = timing.rasterDuration.inMicroseconds / 1000.0;
      final finishWallUs =
          timing.timestampInMicroseconds(FramePhase.rasterFinishWallTime);
      final sample = _presentTracker.recordFrameTiming(
        rasterMs: rasterMs,
        rasterFinishWallUs: finishWallUs > 0 ? finishWallUs : null,
      );
      if (sample != null) {
        unawaited(bind.sessionSetCommon(
          sessionId: ffi.sessionId,
          key: kTaildeskPresentKey,
          value: sample.toJsonString(),
        ));
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _fitDebounceTimer?.cancel();
    _fitDebounceTimer = null;
    if (_timingsAttached) {
      SchedulerBinding.instance.removeTimingsCallback(_onFrameTimings);
      _timingsAttached = false;
    }
    ffi.imageModel.removeListener(_onRemoteImage);
    ffi.qualityMonitorModel.removeListener(_onTelemetryUpdated);
    ffi.ffiModel.removeListener(_onFfiChanged);
    super.dispose();
  }
}

String getPeerName(String peerId) {
  for (final p in gFFI.recentPeersModel.peers) {
    if (p.id == peerId) {
      if (p.alias.isNotEmpty) return p.alias;
      if (p.hostname.isNotEmpty) return p.hostname;
      break;
    }
  }
  return peerId;
}
