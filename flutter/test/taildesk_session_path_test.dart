import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/tailnet/taildesk_android_network.dart';
import 'package:flutter_hbb/tailnet/taildesk_desktop_settings.dart';
import 'package:flutter_hbb/tailnet/taildesk_diagnostics_overlay.dart';
import 'package:flutter_hbb/tailnet/taildesk_remote_toolbar.dart';
import 'package:flutter_hbb/tailnet/taildesk_session_path.dart';
import 'package:flutter_hbb/tailnet/taildesk_telemetry.dart';
import 'package:flutter_hbb/tailnet/taildesk_theme.dart';
import 'package:flutter_test/flutter_test.dart';

const address = '100.82.7.4';

void main() {
  test('TaildeskTelemetry parses valid JSON and formats missing values as em-dash',
      () {
    expect(TaildeskTelemetry.tryParse(null), isNull);
    expect(TaildeskTelemetry.tryParse('   '), isNull);
    expect(TaildeskTelemetry.tryParse('{broken'), isNull);
    expect(TaildeskTelemetry.formatMs(null), '—');
    expect(TaildeskTelemetry.formatMs(3.46), '3.5 ms');
    expect(TaildeskTelemetry.formatMs(14.8), '15 ms');

    final parsed = TaildeskTelemetry.tryParse(jsonEncode({
      'profile': 'text_ultra',
      'encoder_profile': 'smart_office',
      'display': 0,
      'frame_id': 42,
      'encoder': 'VP9',
      'decoder': 'libvpx',
      'hw_encode': false,
      'hw_decode': false,
      'transport': 'tcp',
      'path': 'direct',
      'region': null,
      'path_rtt_ms': 11,
      'warming': false,
      'capture_ms': 1.2,
      'convert_ms': 0.8,
      'encode_ms': 4.1,
      'queue_ms': 0.5,
      'network_ms': 6.0,
      'decode_queue_ms': null,
      'decode_ms': 2.3,
      'render_ms': 1.1,
      'present_ms': null,
      'end_to_end_ms': 16.0,
    }));
    expect(parsed, isNotNull);
    expect(parsed!.profile, TaildeskQualityProfile.textUltra);
    expect(parsed.encoderProfile, TaildeskQualityProfile.smartOffice);
    expect(parsed.path, TaildeskNetworkPath.direct);
    expect(parsed.pathRttMs, 11);
    expect(parsed.captureMs, 1.2);
    expect(parsed.decodeQueueMs, isNull);
    expect(parsed.presentMs, isNull);
    expect(parsed.endToEndMs, 16.0);
    expect(TaildeskQualityProfile.fromValue(''),
        TaildeskQualityProfile.smartOffice);
  });

  test('TaildeskSessionPathController consumes path snapshots and telemetry cleanly',
      () async {
    String? pathJson = jsonEncode({
      'path': 'derp',
      'region': 'tok',
      'path_rtt_ms': 82,
      'warming': false,
    });
    final controller = TaildeskSessionPathController(
      peerAddress: address,
      readPath: () async => pathJson,
    );

    await controller.refresh();
    expect(controller.path, TaildeskPath.relay);
    expect(controller.region, 'tok');
    expect(controller.label, '中继(tok) 82ms');

    controller.updateFromTelemetry(TaildeskTelemetry.fromJson({
      'path': 'peer_relay',
      'region': 'hkg',
      'path_rtt_ms': 29,
      'warming': false,
    }));
    expect(controller.path, TaildeskPath.peerRelay);
    expect(controller.label, '节点中继(hkg) 29ms');

    controller.updateFromTelemetry(TaildeskTelemetry.fromJson({
      'path': 'direct',
      'path_rtt_ms': 9,
      'warming': false,
    }));
    expect(controller.path, TaildeskPath.direct);
    expect(controller.label, '直连 9ms');
    controller.dispose();
  });

  test('triggerRebind coalesces warmup calls and refreshes path snapshot',
      () async {
    final gate = Completer<void>();
    final calls = <String>[];
    String pathJson = jsonEncode({
      'path': 'derp',
      'region': 'tok',
      'warming': false,
    });
    final controller = TaildeskSessionPathController(
      peerAddress: address,
      readPath: () async {
        calls.add('readPath');
        return pathJson;
      },
      triggerWarmup: () {
        calls.add('warmup');
        return gate.future;
      },
    );

    await controller.refresh();
    expect(controller.canRetryDirect, isTrue);

    final first = controller.triggerRebind();
    expect(controller.rebindInProgress, isTrue);
    final second = controller.triggerRebind();
    expect(identical(first, second), isTrue);

    pathJson = jsonEncode({
      'path': 'direct',
      'path_rtt_ms': 7,
      'warming': false,
    });
    gate.complete();
    await Future.wait([first, second]);

    expect(calls, ['readPath', 'warmup', 'readPath']);
    expect(controller.rebindInProgress, isFalse);
    expect(controller.path, TaildeskPath.direct);
    expect(controller.label, '直连 7ms');
    await controller.finish();
    controller.dispose();
  });

  testWidgets('TaildeskDiagnosticsOverlay renders real T0-T9 values and em-dash nulls',
      (tester) async {
    final controller = TaildeskSessionPathController(peerAddress: address);
    controller.updateFromTelemetry(const TaildeskTelemetry(
      profile: TaildeskQualityProfile.textUltra,
      encoder: 'VP9',
      decoder: 'MediaCodec',
      hwEncode: false,
      hwDecode: true,
      transport: 'tcp',
      path: TaildeskNetworkPath.direct,
      pathRttMs: 11,
      captureMs: 1.4,
      encodeMs: 4.0,
      endToEndMs: 18.0,
    ));

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaildeskDiagnosticsOverlay(
          fps: '60',
          speed: '2.1 MB/s',
          chroma: '4:4:4',
          pathController: controller,
          telemetry: const TaildeskTelemetry(
            profile: TaildeskQualityProfile.textUltra,
            encoder: 'VP9',
            decoder: 'MediaCodec',
            hwEncode: false,
            hwDecode: true,
            transport: 'tcp',
            path: TaildeskNetworkPath.direct,
            pathRttMs: 11,
            captureMs: 1.4,
            encodeMs: 4.0,
            endToEndMs: 18.0,
          ),
        ),
      ),
    ));

    expect(find.text('TailDesk 3.0'), findsOneWidget);
    expect(find.text('文字极清'), findsOneWidget);
    expect(find.text('直连 11ms'), findsOneWidget);
    expect(find.text('VP9 SW · 4:4:4'), findsOneWidget);
    expect(find.text('MediaCodec HW'), findsOneWidget);
    expect(find.text('1.4 ms'), findsOneWidget);
    expect(find.text('18 ms'), findsOneWidget);
    expect(find.text('—'), findsWidgets);
    controller.dispose();
  });

  test('TaildeskPresentTracker correlates painted frame_id/FrameTiming and filters invalid samples',
      () {
    expect(kTaildeskFrameKey, 'taildesk-frame');
    final tracker = TaildeskPresentTracker();
    final t0 = DateTime(2026, 12, 14, 0, 0, 0);
    expect(tracker.recordFrameTiming(rasterMs: 2.5, now: t0), isNull);

    tracker.markFrameSubmitted(101, readyWallUs: 10000);
    // Must not emit before markFramePainted().
    expect(
      tracker.recordFrameTiming(
        rasterMs: 2.0,
        rasterFinishWallUs: 12000,
        now: t0,
      ),
      isNull,
    );

    tracker.markFramePainted(paintWallUs: 11000);
    // Earlier FrameTiming (finished before readyWallUs) is skipped without dropping frame 101.
    expect(
      tracker.recordFrameTiming(
        rasterMs: 1.5,
        rasterFinishWallUs: 9000,
        now: t0,
      ),
      isNull,
    );
    final first = tracker.recordFrameTiming(
      rasterMs: 3.25,
      rasterFinishWallUs: 13000,
      now: t0,
    );
    expect(first, isNotNull);
    expect(first!.frameId, 101);
    expect(first.presentMs, 3.25);
    expect(first.toJsonString(), '{"frame_id":101,"present_ms":3.25}');

    // Non-positive, duplicate, or out-of-order frame IDs are ignored.
    tracker.markFrameSubmitted(0, readyWallUs: 14000);
    tracker.markFrameSubmitted(-5, readyWallUs: 14000);
    tracker.markFrameSubmitted(101, readyWallUs: 14000);
    tracker.markFrameSubmitted(100, readyWallUs: 14000);
    tracker.markFramePainted(paintWallUs: 14500);
    expect(
      tracker.recordFrameTiming(
        rasterMs: 2.0,
        rasterFinishWallUs: 15000,
        now: t0.add(const Duration(milliseconds: 500)),
      ),
      isNull,
    );

    // Throttled within 400ms window.
    tracker.markFrameSubmitted(102, readyWallUs: 16000);
    tracker.markFramePainted(paintWallUs: 16500);
    expect(
      tracker.recordFrameTiming(
        rasterMs: 2.0,
        rasterFinishWallUs: 17000,
        now: t0.add(const Duration(milliseconds: 200)),
      ),
      isNull,
    );

    // Invalid raster durations (> 3000ms, negative, NaN) are rejected.
    tracker.markFrameSubmitted(103, readyWallUs: 18000);
    tracker.markFramePainted(paintWallUs: 18500);
    expect(
      tracker.recordFrameTiming(
        rasterMs: 3001.0,
        rasterFinishWallUs: 19000,
        now: t0.add(const Duration(milliseconds: 500)),
      ),
      isNull,
    );
    tracker.markFrameSubmitted(104, readyWallUs: 20000);
    tracker.markFramePainted(paintWallUs: 20500);
    expect(
      tracker.recordFrameTiming(
        rasterMs: -1.0,
        rasterFinishWallUs: 21000,
        now: t0.add(const Duration(milliseconds: 500)),
      ),
      isNull,
    );
    tracker.markFrameSubmitted(105, readyWallUs: 22000);
    tracker.markFramePainted(paintWallUs: 22500);
    expect(
      tracker.recordFrameTiming(
        rasterMs: double.nan,
        rasterFinishWallUs: 23000,
        now: t0.add(const Duration(milliseconds: 500)),
      ),
      isNull,
    );

    // Valid monotonic frame after throttle succeeds.
    tracker.markFrameSubmitted(106, readyWallUs: 24000);
    tracker.markFramePainted(paintWallUs: 24500);
    final nextSample = tracker.recordFrameTiming(
      rasterMs: 4.1,
      rasterFinishWallUs: 25000,
      now: t0.add(const Duration(milliseconds: 500)),
    );
    expect(nextSample?.frameId, 106);

    // reset() clears pending and monotonic state for reconnect/display switch.
    tracker.reset();
    tracker.markFrameSubmitted(1, readyWallUs: 26000);
    tracker.markFramePainted(paintWallUs: 26500);
    final resetSample = tracker.recordFrameTiming(
      rasterMs: 2.2,
      rasterFinishWallUs: 27000,
      now: t0.add(const Duration(milliseconds: 550)),
    );
    expect(resetSample?.frameId, 1);

    const supported = [
      TaildeskResolution(1280, 720),
      TaildeskResolution(1920, 1080),
      TaildeskResolution(2560, 1440),
      TaildeskResolution(3840, 2160),
    ];
    expect(
      pickBestFitResolution(
        supported,
        logicalWidth: 1280,
        logicalHeight: 720,
        dpr: 2.0,
      ),
      const TaildeskResolution(2560, 1440),
    );
  });

  testWidgets('TaildeskRemoteToolbar and TaildeskDesktopSettingsView render and emit callbacks cleanly',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var fitted = false;
    var released = false;
    bool? followChanged;
    await tester.pumpWidget(MaterialApp(
      theme: TaildeskTheme.light(),
      home: Scaffold(
        body: TaildeskRemoteToolbar(
          state: const TaildeskRemoteToolbarState(
            peerLabel: 'mac-mini',
            canChangeResolution: true,
            displays: [
              TaildeskDisplayItem(index: 0, label: '屏幕 1', active: true),
              TaildeskDisplayItem(index: 1, label: '屏幕 2', active: false),
            ],
          ),
          onSelectQuality: (_) {},
          onSwitchDisplay: (_) {},
          onSetViewStyle: (_) {},
          onFitResolution: () => fitted = true,
          onToggleFollowWindowResolution: (v) => followChanged = v,
          onToggleVirtualDisplay: (_, __) {},
          onToggleMute: () {},
          onToggleClipboard: () {},
          onReleaseModifiers: () => released = true,
          onToggleDiagnostics: () {},
          onOpenFileTransfer: () {},
          onToggleFullscreen: () {},
          onClose: () {},
        ),
      ),
    ));

    expect(find.text('mac-mini'), findsOneWidget);
    await tester.tap(find.byTooltip('释放远端修饰键'));
    expect(released, isTrue);
    await tester.tap(find.byTooltip('屏幕与分辨率'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('跟随窗口缩放自动匹配'));
    expect(followChanged, isTrue);
    await tester.tap(find.text('一键匹配当前窗口 / HiDPI 分辨率'));
    expect(fitted, isTrue);

    TaildeskQualityProfile? picked;
    await tester.pumpWidget(MaterialApp(
      theme: TaildeskTheme.dark(),
      home: Scaffold(
        body: TaildeskDesktopSettingsView(
          data: const TaildeskDesktopSettingsData(hostingEnabled: true),
          onHostingChanged: (_) {},
          onTrustOwnerChanged: (_) {},
          onSetPassword: () {},
          onStartService: () {},
          onDefaultQualityChanged: (p) => picked = p,
          onHwCodecChanged: (_) {},
          onGpuTextureRenderChanged: (_) {},
          onD3dRenderChanged: (_) {},
          onClipboardChanged: (_) {},
          onAudioChanged: (_) {},
          onKeepAwakeChanged: (_) {},
          onThemeModeChanged: (_) {},
        ),
      ),
    ));
    expect(find.text('TailDesk 3.0.0'), findsOneWidget);
    await tester.ensureVisible(find.text('文字极清'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('文字极清'));
    expect(picked, TaildeskQualityProfile.textUltra);
  });

  test('only transport failures for the current tailnet peer are retryable',
      () {
    bool retry(String text, {String id = address}) =>
        isTaildeskReconnectableError('error', 'Connection Error', text,
            peerId: id);
    for (final text in [
      'Failed to connect to $address:21118: Please try later',
      'Connection reset',
      'Reset by peer',
      'Reset by the peer',
      'Connection reset by peer (os error 54)',
      'Broken pipe',
      'forcibly closed',
      'An existing connection was forcibly closed by the remote host. (os error 10054)',
      'Operation timed out',
      'timed out',
      'Timeout',
      'unexpected EOF',
      'network is unreachable',
      'Connection aborted',
      'aborted',
      'closed',
      'Connection refused (os error 61): Please try later',
    ]) {
      expect(retry(text), isTrue, reason: text);
    }
    for (final text in [
      'Wrong Password',
      'No password access',
      'Access denied',
      'Permission denied (os error 13)',
      'Connection not allowed',
      'Privacy mode',
      'Kicked out',
      'Closed manually by the peer',
      'Closed manually by web console',
      'Connection closed by administrator',
      'Connection failed due to inactivity',
      '2FA required',
      'Reset by peer: Access denied',
      'Failed to connect to $address:21118: Wrong Password',
      'Failed to connect to 100.64.2.3:21118',
      'Failed to connect to $address:1234',
    ]) {
      expect(retry(text), isFalse, reason: text);
    }
    expect(retry('Broken pipe', id: '$address:21118'), isTrue);
    expect(retry('Broken pipe', id: '$address:21119'), isFalse);
    expect(retry('Broken pipe', id: '12345678'), isFalse);
    expect(retry('Broken pipe', id: '100.128.0.1'), isFalse);
    expect(
        isTaildeskReconnectableError('error', 'Privacy mode', 'closed',
            peerId: address),
        isFalse);
  });
}
