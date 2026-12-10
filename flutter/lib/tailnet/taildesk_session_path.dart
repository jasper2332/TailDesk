import 'dart:async';

import 'package:flutter/foundation.dart';

import 'tailscale_status.dart';

enum TaildeskPath { unknown, direct, relay }

class TaildeskSessionPathController extends ChangeNotifier {
  final String peerAddress;
  final Future<TailnetStatus> Function() load;
  final Future<bool> Function() rebind;
  final Future<TailnetPingResult> Function(String) ping;
  final Future<String?> Function() getImageQuality;
  final Future<void> Function(String) setImageQuality;

  TaildeskSessionPathController({
    required this.peerAddress,
    required this.getImageQuality,
    required this.setImageQuality,
    this.load = TailnetStatus.load,
    this.rebind = TailnetStatus.rebind,
    this.ping = TailnetStatus.pingPeer,
  });

  TaildeskPath _path = TaildeskPath.unknown;
  TaildeskPath get path => _path;
  String _region = '';
  String get label => switch (_path) {
        TaildeskPath.direct => '直连',
        TaildeskPath.relay => '中继($_region)',
        TaildeskPath.unknown => '未知',
      };
  bool _rebinding = false;
  bool get rebindInProgress => _rebinding;

  Timer? _timer;
  Future<void>? _pending;
  Future<void>? _adjusting;
  bool _stopped = false;
  int _relaySamples = 0;
  String? _originalQuality;
  bool _manualQuality = false;

  void start() {
    if (_stopped || _timer != null) return;
    _timer = Timer.periodic(const Duration(seconds: 8), (_) => refresh());
    unawaited(refresh());
  }

  Future<void> refresh() => _refresh(countRelay: true);

  Future<void> _refresh({required bool countRelay}) {
    if (_stopped) return Future.value();
    return _pending ??= _sample(countRelay).whenComplete(() => _pending = null);
  }

  Future<void> _sample(bool countRelay) async {
    TailnetDevice? peer;
    try {
      final status = await load();
      if (status.connected) {
        for (final device in status.peers) {
          // An idle node can advertise its home DERP without using it.
          if (device.address == peerAddress &&
              device.online &&
              device.active != false) {
            peer = device;
            break;
          }
        }
      }
    } catch (e) {
      debugPrint('TailDesk path query failed: $e');
    }
    if (_stopped) return;
    final next = peer?.isDirect == true
        ? TaildeskPath.direct
        : peer != null && peer.relay.isNotEmpty
            ? TaildeskPath.relay
            : TaildeskPath.unknown;
    final region = next == TaildeskPath.relay ? peer!.relay : '';
    if (_path != next || _region != region) {
      _path = next;
      _region = region;
      notifyListeners();
    }

    if (_stopped) return;
    _adjusting = _adjustQuality(next, countRelay);
    try {
      await _adjusting;
    } catch (e) {
      debugPrint('TailDesk quality adjustment failed: $e');
    } finally {
      _adjusting = null;
    }
  }

  Future<void> _adjustQuality(TaildeskPath next, bool countRelay) async {
    if (next != TaildeskPath.relay) {
      _relaySamples = 0;
      if (next == TaildeskPath.direct) {
        await _restoreQuality();
        _manualQuality = false;
      }
      return;
    }
    if (countRelay && _relaySamples < 2) _relaySamples++;
    if (_relaySamples < 2 || _manualQuality) return;
    final current = await getImageQuality();
    if (_stopped || _manualQuality || current == null) return;
    if (_originalQuality != null) {
      if (current != 'balanced') userSelectedQuality();
    } else if (current == 'best' || current == 'custom') {
      _originalQuality = current;
      try {
        await setImageQuality('balanced');
      } catch (_) {
        _originalQuality = null;
        rethrow;
      }
    }
  }

  void userSelectedQuality() {
    _originalQuality = null;
    if (_path != TaildeskPath.direct) _manualQuality = true;
  }

  Future<void> _restoreQuality() async {
    final original = _originalQuality;
    if (original == null) return;
    final current = await getImageQuality();
    if (_originalQuality != original || current == null) return;
    if (current == 'balanced') await setImageQuality(original);
    _originalQuality = null;
  }

  Future<void> triggerRebind() async {
    if (_stopped || _rebinding || _path != TaildeskPath.relay) return;
    _rebinding = true;
    notifyListeners();
    try {
      await rebind();
    } catch (e) {
      debugPrint('TailDesk rebind failed: $e');
    }
    try {
      if (!_stopped) await ping(peerAddress);
    } catch (e) {
      debugPrint('TailDesk path recovery failed: $e');
    } finally {
      // An earlier status request can still describe the path before rebind.
      await _pending;
      if (!_stopped) await _refresh(countRelay: false);
      _rebinding = false;
      if (!_stopped) notifyListeners();
    }
  }

  // The existing session setter also saves the per-peer preference. Restore
  // before closing the Rust session, including when the tab closes on DERP.
  Future<void> finish() async {
    _stopped = true;
    _timer?.cancel();
    try {
      await _adjusting;
      await _restoreQuality();
    } catch (e) {
      debugPrint('TailDesk quality restore failed: $e');
    }
  }

  @override
  void dispose() {
    _originalQuality = null;
    _stopped = true;
    _timer?.cancel();
    super.dispose();
  }
}
