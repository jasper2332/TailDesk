import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import 'taildesk_session_path.dart';
import 'taildesk_telemetry.dart';

class TaildeskDiagnosticsOverlay extends StatelessWidget {
  final String? speed;
  final String? fps;
  final String? delay;
  final String? targetBitrate;
  final String? codecFormat;
  final String? chroma;
  final TaildeskTelemetry? telemetry;
  final TaildeskSessionPathController? pathController;
  final VoidCallback? onRetryDirect;

  const TaildeskDiagnosticsOverlay({
    super.key,
    this.speed,
    this.fps,
    this.delay,
    this.targetBitrate,
    this.codecFormat,
    this.chroma,
    this.telemetry,
    this.pathController,
    this.onRetryDirect,
  });

  @override
  Widget build(BuildContext context) {
    final tel = telemetry;
    final profile = tel?.profile ?? TaildeskQualityProfile.smartOffice;
    final encoderName = tel?.encoder ?? _nonEmpty(codecFormat);
    final hwEncode = tel?.hwEncode;
    final hwTag = hwEncode == null ? '' : (hwEncode ? ' HW' : ' SW');
    final chromaTag = _nonEmpty(chroma);
    final encoderText = [
      if (encoderName != null) '$encoderName$hwTag' else '—',
      if (chromaTag != null) chromaTag,
    ].join(' · ');

    final decoderName = tel?.decoder;
    final hwDecode = tel?.hwDecode;
    final decHwTag = hwDecode == null ? '' : (hwDecode ? ' HW' : ' SW');
    final decoderText = decoderName != null ? '$decoderName$decHwTag' : '—';
    final encProfile = tel?.encoderProfile;
    final display = tel?.display;
    final frameId = tel?.frameId;

    final fpsText = _nonEmpty(fps) ?? '—';
    final speedText = _nonEmpty(speed);
    final bitrateText = _nonEmpty(targetBitrate);
    final rateText = speedText ?? (bitrateText != null ? '$bitrateText kb' : '—');
    final transportText = tel?.transport?.toUpperCase() ?? '—';

    return Container(
      constraints: const BoxConstraints(maxWidth: 304),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xDC0F172A),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withOpacity(0.14)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.32),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: DefaultTextStyle(
        style: const TextStyle(
          color: Color(0xFFE2E8F0),
          fontSize: 11,
          height: 1.35,
          decoration: TextDecoration.none,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Text(
                  'TailDesk 3.0',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 11.5,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 6),
                _Badge(
                  text: profile.label,
                  color: const Color(0xFF38BDF8),
                ),
                if (encProfile != null && encProfile != profile) ...[
                  const SizedBox(width: 4),
                  _Badge(
                    text: '编:${encProfile.label}',
                    color: const Color(0xFFA78BFA),
                  ),
                ],
                const Spacer(),
                _buildPathBadge(),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.05),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(child: _MiniStat(label: 'FPS', value: fpsText)),
                  Expanded(child: _MiniStat(label: '码率', value: rateText)),
                  Expanded(child: _MiniStat(label: '传输', value: transportText)),
                ],
              ),
            ),
            const SizedBox(height: 6),
            _KeyValueLine(label: '编码', value: encoderText),
            _KeyValueLine(label: '解码', value: decoderText),
            if (display != null || frameId != null)
              _KeyValueLine(
                label: '画面',
                value: [
                  if (display != null) '屏幕 #${display + 1}',
                  if (frameId != null) '帧 $frameId',
                ].join(' · '),
              ),
            Divider(height: 12, color: Colors.white.withOpacity(0.10)),
            _TimingGridRow(
              leftLabel: '采集 T0→T1',
              leftValue: TaildeskTelemetry.formatMs(tel?.captureMs),
              rightLabel: '转换 T1→T2',
              rightValue: TaildeskTelemetry.formatMs(tel?.convertMs),
            ),
            _TimingGridRow(
              leftLabel: '编码 T2→T3',
              leftValue: TaildeskTelemetry.formatMs(tel?.encodeMs),
              rightLabel: '发队 T3→T4',
              rightValue: TaildeskTelemetry.formatMs(tel?.queueMs),
            ),
            _TimingGridRow(
              leftLabel: '传输 T4→T5',
              leftValue: TaildeskTelemetry.formatMs(tel?.networkMs),
              rightLabel: '解队 T5→T6',
              rightValue: TaildeskTelemetry.formatMs(tel?.decodeQueueMs),
            ),
            _TimingGridRow(
              leftLabel: '解码 T6→T7',
              leftValue: TaildeskTelemetry.formatMs(tel?.decodeMs),
              rightLabel: '渲染 T7→T8',
              rightValue: TaildeskTelemetry.formatMs(tel?.renderMs),
            ),
            _TimingGridRow(
              leftLabel: '呈现 T8→T9',
              leftValue: TaildeskTelemetry.formatMs(tel?.presentMs),
              rightLabel: '端到端 E2E',
              rightValue: TaildeskTelemetry.formatMs(tel?.endToEndMs),
              highlightRight: tel?.endToEndMs != null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPathBadge() {
    final controller = pathController;
    if (controller != null) {
      return ListenableBuilder(
        listenable: controller,
        builder: (_, __) {
          final netPath = _toNetworkPath(controller.path);
          return _pathBadgeWithAction(
            netPath,
            label: controller.label,
            warming: controller.rebindInProgress,
            canRetry: controller.canRetryDirect && onRetryDirect != null,
          );
        },
      );
    }
    final netPath = telemetry?.path ?? TaildeskNetworkPath.unknown;
    final label = formatTaildeskPathLabel(
      netPath,
      region: telemetry?.region,
      rttMs: telemetry?.pathRttMs,
      warming: telemetry?.warming ?? false,
    );
    return _pathBadgeWithAction(
      netPath,
      label: label,
      warming: telemetry?.warming ?? false,
      canRetry: (netPath == TaildeskNetworkPath.derp ||
              netPath == TaildeskNetworkPath.peerRelay) &&
          onRetryDirect != null,
    );
  }

  Widget _pathBadgeWithAction(
    TaildeskNetworkPath path, {
    required String label,
    required bool warming,
    required bool canRetry,
  }) {
    final color = _pathColor(path, warming);
    final badge = _Badge(text: label, color: color);
    if (!canRetry || warming) return badge;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        badge,
        const SizedBox(width: 4),
        InkWell(
          onTap: onRetryDirect,
          borderRadius: BorderRadius.circular(6),
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Text(
              '打洞',
              style: TextStyle(
                color: Color(0xFF7DD3FC),
                fontSize: 10,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ],
    );
  }

  static Color _pathColor(TaildeskNetworkPath path, bool warming) {
    if (warming) return const Color(0xFF06B6D4);
    switch (path) {
      case TaildeskNetworkPath.direct:
        return const Color(0xFF22C55E);
      case TaildeskNetworkPath.peerRelay:
        return const Color(0xFF38BDF8);
      case TaildeskNetworkPath.derp:
        return const Color(0xFFF59E0B);
      case TaildeskNetworkPath.unknown:
        return const Color(0xFF94A3B8);
    }
  }

  static TaildeskNetworkPath _toNetworkPath(TaildeskPath path) {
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

  static String? _nonEmpty(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == '-') return null;
    return trimmed;
  }
}

class _Badge extends StatelessWidget {
  final String text;
  final Color color;

  const _Badge({required this.text, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(0.18),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withOpacity(0.42)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  final String label;
  final String value;

  const _MiniStat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 9.5),
        ),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _KeyValueLine extends StatelessWidget {
  final String label;
  final String value;

  const _KeyValueLine({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Row(
        children: [
          SizedBox(
            width: 34,
            child: Text(
              label,
              style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 10.5),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: const TextStyle(
                color: Color(0xFFE2E8F0),
                fontSize: 10.5,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TimingGridRow extends StatelessWidget {
  final String leftLabel;
  final String leftValue;
  final String rightLabel;
  final String rightValue;
  final bool highlightRight;

  const _TimingGridRow({
    required this.leftLabel,
    required this.leftValue,
    required this.rightLabel,
    required this.rightValue,
    this.highlightRight = false,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Row(
        children: [
          Expanded(
            child: _TimingCell(label: leftLabel, value: leftValue),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _TimingCell(
              label: rightLabel,
              value: rightValue,
              highlight: highlightRight,
            ),
          ),
        ],
      ),
    );
  }
}

class _TimingCell extends StatelessWidget {
  final String label;
  final String value;
  final bool highlight;

  const _TimingCell({
    required this.label,
    required this.value,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 10),
          ),
        ),
        Text(
          value,
          style: TextStyle(
            color: highlight ? const Color(0xFF4ADE80) : Colors.white,
            fontSize: 10.5,
            fontWeight: highlight ? FontWeight.w700 : FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}
