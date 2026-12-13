import 'dart:convert';

const kTaildeskQualityOption = 'taildesk-quality';
const kTaildeskReleaseModifiersKey = 'taildesk-release-modifiers';
const kTaildeskWarmupKey = 'taildesk-warmup';
const kTaildeskPathKey = 'taildesk-path';
const kTaildeskFrameKey = 'taildesk-frame';
const kTaildeskPresentKey = 'taildesk-present';
const kTaildeskFitDisplayKey = 'taildesk-fit-display';

enum TaildeskQualityProfile {
  smartOffice(
    value: 'smart_office',
    label: '智能办公',
    description: '自动硬编 · 静止约 180ms 提质',
  ),
  textUltra(
    value: 'text_ultra',
    label: '文字极清',
    description: 'VP9 + 4:4:4 · 文字锐利',
  ),
  smooth(
    value: 'smooth',
    label: '流畅优先',
    description: '低积压 · 优先高帧率',
  );

  final String value;
  final String label;
  final String description;

  const TaildeskQualityProfile({
    required this.value,
    required this.label,
    required this.description,
  });

  static TaildeskQualityProfile fromValue(String? raw) {
    final normalized = raw?.trim() ?? '';
    for (final profile in values) {
      if (profile.value == normalized) return profile;
    }
    return TaildeskQualityProfile.smartOffice;
  }
}

enum TaildeskNetworkPath { unknown, direct, derp, peerRelay }

TaildeskNetworkPath parseTaildeskNetworkPath(String? raw) {
  switch (raw?.trim()) {
    case 'direct':
      return TaildeskNetworkPath.direct;
    case 'derp':
      return TaildeskNetworkPath.derp;
    case 'peer_relay':
      return TaildeskNetworkPath.peerRelay;
    default:
      return TaildeskNetworkPath.unknown;
  }
}

String formatTaildeskPathLabel(
  TaildeskNetworkPath path, {
  String? region,
  double? rttMs,
  bool warming = false,
}) {
  final hasRegion = region != null && region.trim().isNotEmpty;
  final cleanRegion = hasRegion ? region.trim() : '';
  if (warming && path == TaildeskNetworkPath.unknown) {
    return '探测直连中…';
  }
  final String base;
  switch (path) {
    case TaildeskNetworkPath.direct:
      base = '直连';
      break;
    case TaildeskNetworkPath.derp:
      base = hasRegion ? '中继($cleanRegion)' : '中继';
      break;
    case TaildeskNetworkPath.peerRelay:
      base = hasRegion ? '节点中继($cleanRegion)' : '节点中继';
      break;
    case TaildeskNetworkPath.unknown:
      return '未知';
  }
  if (warming) {
    return '$base · 尝试直连中';
  }
  if (rttMs != null) {
    return '$base ${rttMs.round()}ms';
  }
  return base;
}

class TaildeskPathSnapshot {
  final TaildeskNetworkPath path;
  final String? region;
  final double? pathRttMs;
  final bool warming;
  final String? transport;

  const TaildeskPathSnapshot({
    this.path = TaildeskNetworkPath.unknown,
    this.region,
    this.pathRttMs,
    this.warming = false,
    this.transport,
  });

  factory TaildeskPathSnapshot.fromJson(Map<String, dynamic> json) {
    return TaildeskPathSnapshot(
      path: parseTaildeskNetworkPath(_asString(json['path'])),
      region: _asString(json['region']),
      pathRttMs: _asDouble(json['path_rtt_ms']),
      warming: json['warming'] == true,
      transport: _asString(json['transport']),
    );
  }

  static TaildeskPathSnapshot? tryParse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return TaildeskPathSnapshot.fromJson(decoded);
      }
      if (decoded is Map) {
        return TaildeskPathSnapshot.fromJson(
            Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return null;
  }
}

class TaildeskTelemetry {
  final TaildeskQualityProfile profile;
  final TaildeskQualityProfile? encoderProfile;
  final int? display;
  final int? frameId;
  final String? encoder;
  final String? decoder;
  final bool? hwEncode;
  final bool? hwDecode;
  final String? transport;
  final TaildeskNetworkPath path;
  final String? region;
  final double? pathRttMs;
  final bool warming;
  final double? captureMs;
  final double? convertMs;
  final double? encodeMs;
  final double? queueMs;
  final double? networkMs;
  final double? decodeQueueMs;
  final double? decodeMs;
  final double? renderMs;
  final double? presentMs;
  final double? endToEndMs;

  const TaildeskTelemetry({
    this.profile = TaildeskQualityProfile.smartOffice,
    this.encoderProfile,
    this.display,
    this.frameId,
    this.encoder,
    this.decoder,
    this.hwEncode,
    this.hwDecode,
    this.transport,
    this.path = TaildeskNetworkPath.unknown,
    this.region,
    this.pathRttMs,
    this.warming = false,
    this.captureMs,
    this.convertMs,
    this.encodeMs,
    this.queueMs,
    this.networkMs,
    this.decodeQueueMs,
    this.decodeMs,
    this.renderMs,
    this.presentMs,
    this.endToEndMs,
  });

  factory TaildeskTelemetry.fromJson(Map<String, dynamic> json) {
    final encProfileRaw = _asString(json['encoder_profile']);
    return TaildeskTelemetry(
      profile: TaildeskQualityProfile.fromValue(_asString(json['profile'])),
      encoderProfile: encProfileRaw == null
          ? null
          : TaildeskQualityProfile.fromValue(encProfileRaw),
      display: _asInt(json['display']),
      frameId: _asInt(json['frame_id']),
      encoder: _asString(json['encoder']),
      decoder: _asString(json['decoder']),
      hwEncode: _asBool(json['hw_encode']),
      hwDecode: _asBool(json['hw_decode']),
      transport: _asString(json['transport']),
      path: parseTaildeskNetworkPath(_asString(json['path'])),
      region: _asString(json['region']),
      pathRttMs: _asDouble(json['path_rtt_ms']),
      warming: json['warming'] == true,
      captureMs: _asDouble(json['capture_ms']),
      convertMs: _asDouble(json['convert_ms']),
      encodeMs: _asDouble(json['encode_ms']),
      queueMs: _asDouble(json['queue_ms']),
      networkMs: _asDouble(json['network_ms']),
      decodeQueueMs: _asDouble(json['decode_queue_ms']),
      decodeMs: _asDouble(json['decode_ms']),
      renderMs: _asDouble(json['render_ms']),
      presentMs: _asDouble(json['present_ms']),
      endToEndMs: _asDouble(json['end_to_end_ms']),
    );
  }

  static TaildeskTelemetry? tryParse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return TaildeskTelemetry.fromJson(decoded);
      }
      if (decoded is Map) {
        return TaildeskTelemetry.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return null;
  }

  TaildeskPathSnapshot get pathSnapshot => TaildeskPathSnapshot(
        path: path,
        region: region,
        pathRttMs: pathRttMs,
        warming: warming,
        transport: transport,
      );

  static String formatMs(double? ms) {
    if (ms == null) return '—';
    return '${ms.toStringAsFixed(ms < 10 ? 1 : 0)} ms';
  }
}

class TaildeskPresentSample {
  final int frameId;
  final double presentMs;

  const TaildeskPresentSample({
    required this.frameId,
    required this.presentMs,
  });

  String toJsonString() => jsonEncode({
        'frame_id': frameId,
        'present_ms': double.parse(presentMs.toStringAsFixed(3)),
      });
}

class TaildeskPresentTracker {
  int? _submittedFrameId;
  int? _submittedReadyWallUs;
  int? _paintedFrameId;
  int? _paintedReadyWallUs;
  int? _paintedWallUs;
  int _lastReportedFrameId = 0;
  DateTime? _lastEmittedAt;

  void reset() {
    _submittedFrameId = null;
    _submittedReadyWallUs = null;
    _paintedFrameId = null;
    _paintedReadyWallUs = null;
    _paintedWallUs = null;
    _lastReportedFrameId = 0;
    _lastEmittedAt = null;
  }

  void markFrameSubmitted(int? frameId, {int? readyWallUs}) {
    if (frameId == null || frameId <= 0 || frameId <= _lastReportedFrameId) {
      return;
    }
    _submittedFrameId = frameId;
    _submittedReadyWallUs = readyWallUs;
  }

  void markFramePainted({int? paintWallUs}) {
    if (_submittedFrameId == null) return;
    _paintedFrameId = _submittedFrameId;
    _paintedReadyWallUs = _submittedReadyWallUs;
    _paintedWallUs = paintWallUs;
    _submittedFrameId = null;
    _submittedReadyWallUs = null;
  }

  TaildeskPresentSample? recordFrameTiming({
    required double rasterMs,
    int? rasterFinishWallUs,
    DateTime? now,
    Duration throttle = const Duration(milliseconds: 400),
  }) {
    if (_paintedFrameId == null || _paintedFrameId! <= 0) {
      return null;
    }
    if (rasterFinishWallUs != null &&
        _paintedReadyWallUs != null &&
        rasterFinishWallUs < _paintedReadyWallUs!) {
      return null;
    }
    final frameId = _paintedFrameId!;
    final paintedAtUs = _paintedWallUs;
    _paintedFrameId = null;
    _paintedReadyWallUs = null;
    _paintedWallUs = null;

    if (rasterFinishWallUs != null &&
        paintedAtUs != null &&
        (rasterFinishWallUs - paintedAtUs).abs() > 3000000) {
      return null;
    }
    if (!rasterMs.isFinite || rasterMs < 0 || rasterMs > 3000.0) {
      return null;
    }
    if (frameId <= _lastReportedFrameId) {
      return null;
    }
    final current = now ?? DateTime.now();
    if (_lastEmittedAt != null &&
        current.difference(_lastEmittedAt!) < throttle) {
      return null;
    }
    _lastEmittedAt = current;
    _lastReportedFrameId = frameId;
    return TaildeskPresentSample(
      frameId: frameId,
      presentMs: rasterMs,
    );
  }
}

class TaildeskResolution {
  final int width;
  final int height;

  const TaildeskResolution(this.width, this.height);

  double get aspectRatio => height == 0 ? 0 : width / height;
  int get pixels => width * height;

  @override
  bool operator ==(Object other) =>
      other is TaildeskResolution && width == other.width && height == other.height;

  @override
  int get hashCode => Object.hash(width, height);
}

TaildeskResolution? pickBestFitResolution(
  List<TaildeskResolution> supported, {
  required double logicalWidth,
  required double logicalHeight,
  required double dpr,
}) {
  final valid = supported.where((r) => r.width > 0 && r.height > 0).toList();
  if (valid.isEmpty || logicalWidth <= 0 || logicalHeight <= 0 || dpr <= 0) {
    return null;
  }
  final targetW = (logicalWidth * dpr).round();
  final targetH = (logicalHeight * dpr).round();
  final targetAspect = targetW / targetH;
  final targetPixels = targetW * targetH;

  TaildeskResolution? best;
  double bestScore = double.infinity;

  for (final r in valid) {
    final aspectDiff = (r.aspectRatio - targetAspect).abs();
    final overscan = (r.width > targetW || r.height > targetH) ? 1.0 : 0.0;
    final sizeDiff = (r.pixels - targetPixels).abs() / targetPixels;
    final score = aspectDiff * 10.0 + overscan * 0.4 + sizeDiff;
    if (score < bestScore) {
      bestScore = score;
      best = r;
    }
  }
  return best;
}

String? _asString(dynamic value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int? _asInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

double? _asDouble(dynamic value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim());
  return null;
}

bool? _asBool(dynamic value) {
  if (value is bool) return value;
  return null;
}
