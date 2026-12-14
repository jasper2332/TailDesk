import 'package:flutter/material.dart';

import 'taildesk_session_path.dart';
import 'taildesk_telemetry.dart';

class TaildeskDisplayItem {
  final int index;
  final String label;
  final bool active;

  const TaildeskDisplayItem({
    required this.index,
    required this.label,
    required this.active,
  });
}

class TaildeskVirtualDisplayItem {
  final int index;
  final bool active;

  const TaildeskVirtualDisplayItem({
    required this.index,
    required this.active,
  });
}

class TaildeskRemoteToolbarState {
  final String peerLabel;
  final TaildeskQualityProfile profile;
  final String viewStyle;
  final List<TaildeskDisplayItem> displays;
  final List<TaildeskVirtualDisplayItem> virtualDisplays;
  final bool canChangeResolution;
  final bool followWindowResolution;
  final bool muted;
  final bool clipboardDisabled;
  final bool showDiagnostics;
  final bool fullscreen;
  final bool allowFileTransfer;
  final bool allowAudio;
  final bool allowClipboard;

  const TaildeskRemoteToolbarState({
    required this.peerLabel,
    this.profile = TaildeskQualityProfile.smartOffice,
    this.viewStyle = 'adaptive',
    this.displays = const [],
    this.virtualDisplays = const [],
    this.canChangeResolution = false,
    this.followWindowResolution = false,
    this.muted = false,
    this.clipboardDisabled = false,
    this.showDiagnostics = false,
    this.fullscreen = false,
    this.allowFileTransfer = true,
    this.allowAudio = true,
    this.allowClipboard = true,
  });
}

class TaildeskRemoteToolbar extends StatefulWidget {
  final TaildeskRemoteToolbarState state;
  final TaildeskSessionPathController? pathController;
  final ValueChanged<TaildeskQualityProfile> onSelectQuality;
  final ValueChanged<int> onSwitchDisplay;
  final ValueChanged<String> onSetViewStyle;
  final VoidCallback onFitResolution;
  final ValueChanged<bool>? onToggleFollowWindowResolution;
  final void Function(int index, bool active)? onToggleVirtualDisplay;
  final VoidCallback? onUnplugAllVirtualDisplays;
  final VoidCallback onToggleMute;
  final VoidCallback onToggleClipboard;
  final VoidCallback onReleaseModifiers;
  final VoidCallback onToggleDiagnostics;
  final VoidCallback onOpenFileTransfer;
  final VoidCallback onToggleFullscreen;
  final VoidCallback? onRetryDirect;
  final VoidCallback onClose;

  const TaildeskRemoteToolbar({
    super.key,
    required this.state,
    this.pathController,
    required this.onSelectQuality,
    required this.onSwitchDisplay,
    required this.onSetViewStyle,
    required this.onFitResolution,
    this.onToggleFollowWindowResolution,
    this.onToggleVirtualDisplay,
    this.onUnplugAllVirtualDisplays,
    required this.onToggleMute,
    required this.onToggleClipboard,
    required this.onReleaseModifiers,
    required this.onToggleDiagnostics,
    required this.onOpenFileTransfer,
    required this.onToggleFullscreen,
    this.onRetryDirect,
    required this.onClose,
  });

  @override
  State<TaildeskRemoteToolbar> createState() => _TaildeskRemoteToolbarState();
}

class _TaildeskRemoteToolbarState extends State<TaildeskRemoteToolbar> {
  bool _collapsed = false;
  bool _pinned = false;
  bool _displayMenuOpen = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_collapsed && !_pinned)
              _CollapsedHandle(
                onTap: () => setState(() => _collapsed = false),
              )
            else
              _buildDock(context, s),
            if (!_collapsed && _displayMenuOpen)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: _buildDisplayPopover(s),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDock(BuildContext context, TaildeskRemoteToolbarState s) {
    return Material(
      type: MaterialType.transparency,
      child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xE00F172A),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white.withOpacity(0.14)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.32),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: DefaultTextStyle(
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          decoration: TextDecoration.none,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 130),
              child: Text(
                s.peerLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
            if (widget.pathController != null) ...[
              const SizedBox(width: 6),
              ListenableBuilder(
                listenable: widget.pathController!,
                builder: (_, __) {
                  final p = widget.pathController!;
                  final color = p.rebindInProgress
                      ? const Color(0xFF06B6D4)
                      : switch (p.path) {
                          TaildeskPath.direct => const Color(0xFF22C55E),
                          TaildeskPath.peerRelay => const Color(0xFF38BDF8),
                          TaildeskPath.relay => const Color(0xFFF59E0B),
                          TaildeskPath.unknown => const Color(0xFF94A3B8),
                        };
                  return InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: p.canRetryDirect && !p.rebindInProgress
                        ? widget.onRetryDirect ?? p.triggerRebind
                        : null,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: color.withOpacity(0.16),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.circle, size: 7, color: color),
                          const SizedBox(width: 4),
                          Text(
                            p.label,
                            style: TextStyle(
                              color: color,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
            _divider(),
            PopupMenuButton<TaildeskQualityProfile>(
              tooltip: '切换画质模式',
              initialValue: s.profile,
              onSelected: widget.onSelectQuality,
              itemBuilder: (_) => TaildeskQualityProfile.values
                  .map(
                    (p) => PopupMenuItem<TaildeskQualityProfile>(
                      value: p,
                      child: Row(
                        children: [
                          Icon(
                            p == s.profile
                                ? Icons.radio_button_checked
                                : Icons.radio_button_off,
                            size: 16,
                          ),
                          const SizedBox(width: 8),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(p.label,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                              Text(p.description,
                                  style: const TextStyle(fontSize: 11)),
                            ],
                          ),
                        ],
                      ),
                    ),
                  )
                  .toList(),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.tune, size: 14, color: Color(0xFF7DD3FC)),
                    const SizedBox(width: 4),
                    Text(
                      s.profile.label,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Icon(Icons.arrow_drop_down,
                        size: 16, color: Colors.white70),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 4),
            _DockIconButton(
              icon: Icons.monitor,
              tooltip: '屏幕与分辨率',
              active: _displayMenuOpen,
              onPressed: () =>
                  setState(() => _displayMenuOpen = !_displayMenuOpen),
            ),
            if (s.allowFileTransfer)
              _DockIconButton(
                icon: Icons.folder_outlined,
                tooltip: '文件传输',
                onPressed: widget.onOpenFileTransfer,
              ),
            if (s.allowClipboard)
              _DockIconButton(
                icon: s.clipboardDisabled
                    ? Icons.content_paste_off_outlined
                    : Icons.content_paste,
                tooltip: s.clipboardDisabled ? '剪贴板已禁用' : '剪贴板同步中',
                active: !s.clipboardDisabled,
                onPressed: widget.onToggleClipboard,
              ),
            if (s.allowAudio)
              _DockIconButton(
                icon: s.muted
                    ? Icons.volume_off_outlined
                    : Icons.volume_up_outlined,
                tooltip: s.muted ? '取消静音' : '静音',
                active: s.muted,
                onPressed: widget.onToggleMute,
              ),
            _DockIconButton(
              icon: Icons.keyboard_hide_outlined,
              tooltip: '释放远端修饰键',
              onPressed: widget.onReleaseModifiers,
            ),
            _DockIconButton(
              icon: Icons.speed,
              tooltip: '性能诊断 T0–T9',
              active: s.showDiagnostics,
              onPressed: widget.onToggleDiagnostics,
            ),
            _DockIconButton(
              icon: s.fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
              tooltip: s.fullscreen ? '退出全屏' : '全屏',
              onPressed: widget.onToggleFullscreen,
            ),
            _divider(),
            _DockIconButton(
              icon: _pinned ? Icons.push_pin : Icons.push_pin_outlined,
              tooltip: _pinned ? '取消固定顶栏' : '固定顶栏',
              active: _pinned,
              onPressed: () => setState(() {
                _pinned = !_pinned;
                if (_pinned) _collapsed = false;
              }),
            ),
            if (!_pinned)
              _DockIconButton(
                icon: Icons.keyboard_arrow_up,
                tooltip: '收起控制栏',
                onPressed: () => setState(() {
                  _collapsed = true;
                  _displayMenuOpen = false;
                }),
              ),
            _DockIconButton(
              icon: Icons.close,
              tooltip: '断开远控',
              color: const Color(0xFFF87171),
              onPressed: widget.onClose,
            ),
          ],
        ),
      ),
      ),
    );
  }

  Widget _buildDisplayPopover(TaildeskRemoteToolbarState s) {
    return Material(
      type: MaterialType.transparency,
      child: Container(
      constraints: const BoxConstraints(maxWidth: 320),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xEC0F172A),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withOpacity(0.14)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.35),
            blurRadius: 16,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: DefaultTextStyle(
        style: const TextStyle(color: Colors.white, fontSize: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (s.displays.length > 1) ...[
              const Text('远端显示器',
                  style: TextStyle(color: Color(0xFF94A3B8), fontSize: 11)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: s.displays
                    .map((d) => ChoiceChip(
                          label: Text(d.label),
                          selected: d.active,
                          onSelected: (_) {
                            widget.onSwitchDisplay(d.index);
                            setState(() => _displayMenuOpen = false);
                          },
                        ))
                    .toList(),
              ),
              const SizedBox(height: 10),
            ],
            const Text('画面缩放',
                style: TextStyle(color: Color(0xFF94A3B8), fontSize: 11)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              children: [
                ChoiceChip(
                  label: const Text('适应窗口'),
                  selected: s.viewStyle != 'original',
                  onSelected: (_) => widget.onSetViewStyle('adaptive'),
                ),
                ChoiceChip(
                  label: const Text('原始比例 1:1'),
                  selected: s.viewStyle == 'original',
                  onSelected: (_) => widget.onSetViewStyle('original'),
                ),
              ],
            ),
            if (s.canChangeResolution) ...[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () {
                    widget.onFitResolution();
                    setState(() => _displayMenuOpen = false);
                  },
                  icon: const Icon(Icons.aspect_ratio, size: 16),
                  label: const Text('一键匹配当前窗口 / HiDPI 分辨率'),
                ),
              ),
              if (widget.onToggleFollowWindowResolution != null) ...[
                const SizedBox(height: 8),
                FilterChip(
                  label: const Text('跟随窗口缩放自动匹配'),
                  selected: s.followWindowResolution,
                  onSelected: widget.onToggleFollowWindowResolution,
                ),
              ],
            ],
            if (s.virtualDisplays.isNotEmpty &&
                widget.onToggleVirtualDisplay != null) ...[
              const SizedBox(height: 10),
              const Text('虚拟显示器',
                  style: TextStyle(color: Color(0xFF94A3B8), fontSize: 11)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final v in s.virtualDisplays)
                    FilterChip(
                      label: Text('虚拟屏 ${v.index}'),
                      selected: v.active,
                      onSelected: (next) =>
                          widget.onToggleVirtualDisplay!(v.index, next),
                    ),
                  if (widget.onUnplugAllVirtualDisplays != null)
                    ActionChip(
                      label: const Text('拔出全部'),
                      onPressed: widget.onUnplugAllVirtualDisplays,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
      ),
    );
  }

  Widget _divider() => Container(
        width: 1,
        height: 16,
        margin: const EdgeInsets.symmetric(horizontal: 6),
        color: Colors.white.withOpacity(0.16),
      );
}

class _CollapsedHandle extends StatelessWidget {
  final VoidCallback onTap;

  const _CollapsedHandle({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 54,
          height: 16,
          decoration: BoxDecoration(
            color: const Color(0xD80F172A),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.white.withOpacity(0.18)),
          ),
          child: const Icon(
            Icons.keyboard_arrow_down,
            size: 14,
            color: Colors.white70,
          ),
        ),
      ),
    );
  }
}

class _DockIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool active;
  final Color? color;

  const _DockIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final fg = color ?? (active ? const Color(0xFF38BDF8) : Colors.white);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: active ? Colors.white.withOpacity(0.14) : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(icon, size: 17, color: fg),
        ),
      ),
    );
  }
}
