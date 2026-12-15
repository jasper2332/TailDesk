import 'dart:async';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/main.dart';

typedef MacOSVisibilityQuery = Future<({bool visible, bool isKey})?> Function();

/// Keeps macOS secondary Flutter engines out of stale `hidden`/`paused` states
/// while their native `NSWindow` is visible (`SchedulerBinding.framesEnabled == false`
/// drops `scheduleFrame()` calls on macOS secondary engines).
class MacOSSubWindowLifecycle with WidgetsBindingObserver {
  MacOSSubWindowLifecycle({
    bool Function()? isSupportedPlatform,
    MacOSVisibilityQuery? queryVisibility,
    bool Function()? isFramesEnabled,
    void Function(AppLifecycleState state)? applyLifecycleState,
    MethodChannel? channel,
  })  : _isSupportedPlatform =
            isSupportedPlatform ?? _defaultIsSupportedPlatform,
        _queryVisibility = queryVisibility ?? _defaultQueryVisibility,
        _isFramesEnabled =
            isFramesEnabled ?? (() => SchedulerBinding.instance.framesEnabled),
        _applyLifecycleState = applyLifecycleState ??
            ((state) =>
                WidgetsBinding.instance.handleAppLifecycleStateChanged(state)),
        _channel = channel ??
            const MethodChannel('org.rustdesk.rustdesk/macos_window_lifecycle');

  static final MacOSSubWindowLifecycle instance = MacOSSubWindowLifecycle();

  final bool Function() _isSupportedPlatform;
  final MacOSVisibilityQuery _queryVisibility;
  final bool Function() _isFramesEnabled;
  final void Function(AppLifecycleState state) _applyLifecycleState;
  final MethodChannel _channel;

  bool _initialized = false;
  Future<void>? _inFlightSync;

  static bool _defaultIsSupportedPlatform() =>
      isMacOS && kWindowId != null && kWindowId != kMainWindowId;

  static Future<({bool visible, bool isKey})?> _defaultQueryVisibility() async {
    const channel =
        MethodChannel('org.rustdesk.rustdesk/macos_window_lifecycle');
    try {
      final raw = await channel
          .invokeMapMethod<dynamic, dynamic>('getWindowVisibility');
      if (raw != null) {
        return (
          visible: raw['visible'] == true,
          isKey: raw['isKey'] == true,
        );
      }
    } on MissingPluginException {
      // Fall back to desktop_multi_window visibility check below.
    } catch (e) {
      debugPrint('Failed to query native macOS sub-window visibility: $e');
    }
    final windowId = kWindowId;
    if (windowId == null) return null;
    try {
      final wc = WindowController.fromWindowId(windowId);
      final hidden = await wc.isHidden();
      final minimized = await wc.isMinimized();
      return (visible: !hidden && !minimized, isKey: false);
    } catch (e) {
      debugPrint('Fallback macOS sub-window visibility check failed: $e');
      return null;
    }
  }

  void ensureInitialized() {
    if (_initialized || !_isSupportedPlatform()) return;
    _initialized = true;
    _channel.setMethodCallHandler(_handleMethodCall);
    WidgetsBinding.instance.addObserver(this);
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    if (call.method == 'onWindowVisible') {
      final args = call.arguments;
      final isKey = args is Map && args['isKey'] == true;
      _restoreFramesIfNeeded(isKey: isKey);
    }
    return null;
  }

  void _restoreFramesIfNeeded({required bool isKey}) {
    if (!_isSupportedPlatform() || _isFramesEnabled()) return;
    _applyLifecycleState(
      isKey ? AppLifecycleState.resumed : AppLifecycleState.inactive,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_isSupportedPlatform()) return;
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      scheduleMicrotask(() => syncVisibility());
    }
  }

  Future<void> syncVisibility() {
    if (!_isSupportedPlatform()) return Future.value();
    final existing = _inFlightSync;
    if (existing != null) return existing;
    final future = () async {
      try {
        final state = await _queryVisibility();
        if (state == null || !state.visible) return;
        _restoreFramesIfNeeded(isKey: state.isKey);
      } finally {
        _inFlightSync = null;
      }
    }();
    _inFlightSync = future;
    return future;
  }

  /// Fast-path check for UI-producing callbacks (peer_info, first frame, msgBox).
  /// Returns immediately in O(1) whenever frame scheduling is already enabled.
  void ensureFramesEnabledIfVisible() {
    if (!_isSupportedPlatform() || _isFramesEnabled()) return;
    unawaited(syncVisibility());
  }

  @visibleForTesting
  Future<void> handleMethodCallForTest(MethodCall call) =>
      _handleMethodCall(call);
}
