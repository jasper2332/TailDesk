import 'package:flutter/material.dart';

import 'taildesk_remote_toolbar.dart';
import 'taildesk_telemetry.dart';

class TaildeskAndroidFloatingOrb extends StatefulWidget {
  final VoidCallback onTap;

  const TaildeskAndroidFloatingOrb({super.key, required this.onTap});

  @override
  State<TaildeskAndroidFloatingOrb> createState() =>
      _TaildeskAndroidFloatingOrbState();
}

class _TaildeskAndroidFloatingOrbState
    extends State<TaildeskAndroidFloatingOrb> {
  bool _dockRight = true;
  double _topFraction = 0.28;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final safeHeight = (size.height - 80).clamp(100.0, 2000.0);
    final top = 32 + _topFraction.clamp(0.0, 1.0) * safeHeight;
    const orbSize = 46.0;

    return Positioned(
      top: top,
      left: _dockRight ? null : 10,
      right: _dockRight ? 10 : null,
      child: GestureDetector(
        onPanStart: (_) => setState(() => _dragging = true),
        onPanUpdate: (details) {
          setState(() {
            _topFraction =
                ((top + details.delta.dy - 32) / safeHeight).clamp(0.0, 1.0);
            _dockRight = details.globalPosition.dx >= size.width / 2;
          });
        },
        onPanEnd: (_) => setState(() => _dragging = false),
        onTap: widget.onTap,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 180),
          opacity: _dragging ? 0.95 : 0.72,
          child: Container(
            width: orbSize,
            height: orbSize,
            decoration: BoxDecoration(
              color: const Color(0xDC0F172A),
              shape: BoxShape.circle,
              border: Border.all(
                color: const Color(0xFF38BDF8).withOpacity(0.55),
                width: 1.4,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.35),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: const Icon(
              Icons.tune,
              color: Colors.white,
              size: 21,
            ),
          ),
        ),
      ),
    );
  }
}

class TaildeskAndroidControlSheet extends StatelessWidget {
  final TaildeskQualityProfile profile;
  final bool touchMode;
  final String viewStyle;
  final List<TaildeskDisplayItem> displays;
  final bool canChangeResolution;
  final bool showKeyBar;
  final bool showDiagnostics;
  final bool muted;
  final ValueChanged<TaildeskQualityProfile> onSelectQuality;
  final ValueChanged<bool> onTouchModeChanged;
  final ValueChanged<String> onViewStyleChanged;
  final ValueChanged<int> onSwitchDisplay;
  final VoidCallback onFitResolution;
  final VoidCallback onToggleKeyBar;
  final VoidCallback onOpenKeyboard;
  final VoidCallback onToggleDiagnostics;
  final VoidCallback onToggleMute;
  final VoidCallback onReleaseModifiers;
  final VoidCallback onDisconnect;

  const TaildeskAndroidControlSheet({
    super.key,
    required this.profile,
    required this.touchMode,
    required this.viewStyle,
    this.displays = const [],
    this.canChangeResolution = false,
    this.showKeyBar = false,
    this.showDiagnostics = false,
    this.muted = false,
    required this.onSelectQuality,
    required this.onTouchModeChanged,
    required this.onViewStyleChanged,
    required this.onSwitchDisplay,
    required this.onFitResolution,
    required this.onToggleKeyBar,
    required this.onOpenKeyboard,
    required this.onToggleDiagnostics,
    required this.onToggleMute,
    required this.onReleaseModifiers,
    required this.onDisconnect,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Text(
                    'TailDesk 控制台',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: onDisconnect,
                    icon: Icon(Icons.close, color: scheme.error, size: 18),
                    label: Text('断开', style: TextStyle(color: scheme.error)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text('画质模式',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              SegmentedButton<TaildeskQualityProfile>(
                showSelectedIcon: false,
                segments: TaildeskQualityProfile.values
                    .map((p) => ButtonSegment<TaildeskQualityProfile>(
                          value: p,
                          label: Text(p.label, style: const TextStyle(fontSize: 12)),
                        ))
                    .toList(),
                selected: {profile},
                onSelectionChanged: (s) {
                  if (s.isNotEmpty) onSelectQuality(s.first);
                },
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('操控方式',
                            style: TextStyle(
                                fontSize: 12, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 6),
                        SegmentedButton<bool>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(value: false, label: Text('触控板')),
                            ButtonSegment(value: true, label: Text('直触')),
                          ],
                          selected: {touchMode},
                          onSelectionChanged: (s) {
                            if (s.isNotEmpty) onTouchModeChanged(s.first);
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('画面比例',
                            style: TextStyle(
                                fontSize: 12, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 6),
                        SegmentedButton<String>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(value: 'adaptive', label: Text('适应')),
                            ButtonSegment(value: 'original', label: Text('1:1')),
                          ],
                          selected: {viewStyle == 'original' ? 'original' : 'adaptive'},
                          onSelectionChanged: (s) {
                            if (s.isNotEmpty) onViewStyleChanged(s.first);
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (displays.length > 1 || canChangeResolution) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final d in displays)
                      ChoiceChip(
                        label: Text(d.label),
                        selected: d.active,
                        onSelected: (_) => onSwitchDisplay(d.index),
                      ),
                    if (canChangeResolution)
                      ActionChip(
                        avatar: const Icon(Icons.aspect_ratio, size: 16),
                        label: const Text('匹配屏幕分辨率'),
                        onPressed: onFitResolution,
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _SheetActionChip(
                    icon: Icons.keyboard_outlined,
                    label: '软键盘',
                    onTap: onOpenKeyboard,
                  ),
                  _SheetActionChip(
                    icon: Icons.smart_button_outlined,
                    label: showKeyBar ? '隐藏快捷键条' : 'Win/Mac 快捷键条',
                    active: showKeyBar,
                    onTap: onToggleKeyBar,
                  ),
                  _SheetActionChip(
                    icon: Icons.speed,
                    label: showDiagnostics ? '隐藏诊断 T0–T9' : '性能诊断 T0–T9',
                    active: showDiagnostics,
                    onTap: onToggleDiagnostics,
                  ),
                  _SheetActionChip(
                    icon: muted
                        ? Icons.volume_off_outlined
                        : Icons.volume_up_outlined,
                    label: muted ? '已静音' : '声音开启',
                    active: !muted,
                    onTap: onToggleMute,
                  ),
                  _SheetActionChip(
                    icon: Icons.keyboard_hide_outlined,
                    label: '一键松键',
                    onTap: onReleaseModifiers,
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

class _SheetActionChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _SheetActionChip({
    required this.icon,
    required this.label,
    this.active = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      avatar: Icon(icon, size: 16),
      backgroundColor: active
          ? Theme.of(context).colorScheme.primaryContainer
          : null,
      label: Text(label, style: const TextStyle(fontSize: 12.5)),
      onPressed: onTap,
    );
  }
}

class TaildeskAndroidKeyBar extends StatelessWidget {
  final bool isMacPeer;
  final bool ctrl;
  final bool alt;
  final bool shift;
  final bool command;
  final ValueChanged<bool> onCtrlChanged;
  final ValueChanged<bool> onAltChanged;
  final ValueChanged<bool> onShiftChanged;
  final ValueChanged<bool> onCommandChanged;
  final ValueChanged<String> onSendKey;
  final VoidCallback onCopy;
  final VoidCallback onPaste;
  final VoidCallback onUndo;
  final VoidCallback onReleaseAll;
  final VoidCallback onClose;

  const TaildeskAndroidKeyBar({
    super.key,
    required this.isMacPeer,
    required this.ctrl,
    required this.alt,
    required this.shift,
    required this.command,
    required this.onCtrlChanged,
    required this.onAltChanged,
    required this.onShiftChanged,
    required this.onCommandChanged,
    required this.onSendKey,
    required this.onCopy,
    required this.onPaste,
    required this.onUndo,
    required this.onReleaseAll,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xE00F172A),
          border: Border(top: BorderSide(color: Colors.white.withOpacity(0.14))),
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _keyBtn('Ctrl', active: ctrl, onTap: () => onCtrlChanged(!ctrl)),
                _keyBtn(isMacPeer ? 'Opt' : 'Alt',
                    active: alt, onTap: () => onAltChanged(!alt)),
                _keyBtn('Shift',
                    active: shift, onTap: () => onShiftChanged(!shift)),
                _keyBtn(isMacPeer ? 'Cmd' : 'Win',
                    active: command, onTap: () => onCommandChanged(!command)),
                _sep(),
                _keyBtn('Esc', onTap: () => onSendKey('VK_ESCAPE')),
                _keyBtn('Tab', onTap: () => onSendKey('VK_TAB')),
                _keyBtn(isMacPeer ? 'Cmd+C' : 'Ctrl+C', onTap: onCopy),
                _keyBtn(isMacPeer ? 'Cmd+V' : 'Ctrl+V', onTap: onPaste),
                _keyBtn(isMacPeer ? 'Cmd+Z' : 'Ctrl+Z', onTap: onUndo),
                _sep(),
                _keyBtn('←', onTap: () => onSendKey('VK_LEFT')),
                _keyBtn('↑', onTap: () => onSendKey('VK_UP')),
                _keyBtn('↓', onTap: () => onSendKey('VK_DOWN')),
                _keyBtn('→', onTap: () => onSendKey('VK_RIGHT')),
                _sep(),
                _keyBtn('松键', onTap: onReleaseAll),
                _keyBtn('收起', onTap: onClose),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _keyBtn(String label, {bool active = false, required VoidCallback onTap}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: active
                ? const Color(0xFF2563EB)
                : Colors.white.withOpacity(0.10),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  Widget _sep() => Container(
        width: 1,
        height: 18,
        margin: const EdgeInsets.symmetric(horizontal: 4),
        color: Colors.white.withOpacity(0.16),
      );
}
