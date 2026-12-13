import 'dart:async';

import 'package:flutter/foundation.dart';

import 'taildesk_telemetry.dart';

enum TaildeskPath { unknown, direct, relay, peerRelay }

TaildeskPath _fromNetworkPath(TaildeskNetworkPath path) {
  switch (path) {
    case TaildeskNetworkPath.direct:
      return TaildeskPath.direct;
    case TaildeskNetworkPath.derp:
      return TaildeskPath.relay;
    case TaildeskNetworkPath.peerRelay:
      return TaildeskPath.peerRelay;
    case TaildeskNetworkPath.unknown:
      return TaildeskPath.unknown;
  }
}

TaildeskNetworkPath _toNetworkPath(TaildeskPath path) {
  switch (path) {
    case TaildeskPath.direct:
      return TaildeskNetworkPath.direct;
    case TaildeskPath.relay:
      return TaildeskNetworkPath.derp;
    case TaildeskPath.peerRelay:
      return TaildeskNetworkPath.peerRelay;
    case TaildeskPath.unknown:
      return TaildeskNetworkPath.unknown;
  }
}

class TaildeskSessionPathController extends ChangeNotifier {
  final String peerAddress;
  final Future<String?> Function()? readPath;
  final Future<void> Function()? triggerWarmup;

  TaildeskSessionPathController({
    required this.peerAddress,
    this.readPath,
    this.triggerWarmup,
  });

  TaildeskPath _path = TaildeskPath.unknown;
  TaildeskPath get path => _path;

  String _region = '';
  String get region => _region;

  double? _rttMs;
  double? get rttMs => _rttMs;

  bool _warming = false;
  bool get warming => _warming;

  bool _rebinding = false;
  bool get rebindInProgress => _rebinding || _warming;

  bool get canRetryDirect =>
      triggerWarmup != null &&
      (_path == TaildeskPath.relay || _path == TaildeskPath.peerRelay);

  String get label => formatTaildeskPathLabel(
        _toNetworkPath(_path),
        region: _region,
        rttMs: _rttMs,
        warming: _warming || _rebinding,
      );

  bool _stopped = false;
  Future<void>? _pendingRefresh;
  Future<void>? _pendingRebind;

  void start() {
    if (_stopped) return;
    unawaited(refresh());
  }

  Future<void> refresh() {
    if (_stopped || readPath == null) return Future.value();
    return _pendingRefresh ??=
        _sample().whenComplete(() => _pendingRefresh = null);
  }

  Future<void> _sample() async {
    try {
      final raw = await readPath!();
      if (_stopped) return;
      final snapshot = TaildeskPathSnapshot.tryParse(raw);
      if (snapshot != null) {
        _applySnapshot(snapshot);
      }
    } catch (e) {
      debugPrint('TailDesk path query failed: $e');
    }
  }

  void updateFromTelemetry(TaildeskTelemetry telemetry) {
    if (_stopped) return;
    _applySnapshot(telemetry.pathSnapshot);
  }

  void _applySnapshot(TaildeskPathSnapshot snapshot) {
    final nextPath = _fromNetworkPath(snapshot.path);
    final nextRegion =
        (nextPath == TaildeskPath.relay || nextPath == TaildeskPath.peerRelay)
            ? (snapshot.region ?? '')
            : '';
    final nextRtt = snapshot.pathRttMs;
    final nextWarming = snapshot.warming;
    if (_path == nextPath &&
        _region == nextRegion &&
        _rttMs == nextRtt &&
        _warming == nextWarming) {
      return;
    }
    _path = nextPath;
    _region = nextRegion;
    _rttMs = nextRtt;
    _warming = nextWarming;
    notifyListeners();
  }

  Future<void> triggerRebind() {
    if (_stopped || triggerWarmup == null) return Future.value();
    return _pendingRebind ??=
        _doRebind().whenComplete(() => _pendingRebind = null);
  }

  Future<void> _doRebind() async {
    if (_stopped || _rebinding) return;
    _rebinding = true;
    _warming = true;
    notifyListeners();
    try {
      await triggerWarmup!();
    } catch (e) {
      debugPrint('TailDesk warmup failed: $e');
    } finally {
      await _pendingRefresh;
      if (!_stopped) {
        await refresh();
      }
      _rebinding = false;
      if (!_stopped) {
        notifyListeners();
      }
    }
  }

  Future<void> finish() async {
    _stopped = true;
  }

  @override
  void dispose() {
    _stopped = true;
    super.dispose();
  }
}
