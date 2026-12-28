import 'dart:async';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/process_info.dart';
import 'package:viper4windows/widgets/studio_strip_dock.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';

/// Unified 14-destination navigation topology for ViPER4Windows Pro Audio Studio.
enum StudioNavItem {
  // DSP RACK
  equalizer,
  dynamics,
  tone,
  spatial,
  liveprog,
  output,

  // STUDIO TOOLS
  presets,
  autoEq,
  ddcToolbox,
  convolverStudio,
  signalChain,
  signalGen,

  // SYSTEM
  devices,
  driver;

  /// Heavy full-canvas Studio Tools auto-hide the right MasterMeterBridge and
  /// bottom VisualizerBar so complex graphs never crowd or overflow at 800x600.
  bool get isStudioTool => switch (this) {
    StudioNavItem.autoEq ||
    StudioNavItem.ddcToolbox ||
    StudioNavItem.convolverStudio ||
    StudioNavItem.signalChain ||
    StudioNavItem.signalGen => true,
    _ => false,
  };

  String get title => switch (this) {
    StudioNavItem.equalizer => 'Equalizer',
    StudioNavItem.dynamics => 'Dynamics & IR',
    StudioNavItem.tone => 'Tone & Bass',
    StudioNavItem.spatial => 'Spatial',
    StudioNavItem.liveprog => 'Liveprog DSP',
    StudioNavItem.output => 'Output & Themes',
    StudioNavItem.presets => 'Presets',
    StudioNavItem.autoEq => 'AutoEQ Studio',
    StudioNavItem.ddcToolbox => 'DDCToolbox',
    StudioNavItem.convolverStudio => 'Convolver IR',
    StudioNavItem.signalChain => 'Signal Chain',
    StudioNavItem.signalGen => 'Signal Gen',
    StudioNavItem.devices => 'Devices',
    StudioNavItem.driver => 'Driver Status',
  };

  IconData get icon => switch (this) {
    StudioNavItem.equalizer => FluentIcons.equalizer,
    StudioNavItem.dynamics => FluentIcons.processing,
    StudioNavItem.tone => FluentIcons.music_note,
    StudioNavItem.spatial => FluentIcons.globe,
    StudioNavItem.liveprog => FluentIcons.code,
    StudioNavItem.output => FluentIcons.volume3,
    StudioNavItem.presets => FluentIcons.save,
    StudioNavItem.autoEq => FluentIcons.headset,
    StudioNavItem.ddcToolbox => FluentIcons.developer_tools,
    StudioNavItem.convolverStudio => FluentIcons.music_in_collection,
    StudioNavItem.signalChain => FluentIcons.flow,
    StudioNavItem.signalGen => FluentIcons.diagnostic,
    StudioNavItem.devices => FluentIcons.speakers,
    StudioNavItem.driver => FluentIcons.shield,
  };

  bool hasActiveFx(ViperState state) {
    final s = state.active;
    if (!state.masterEnabled && this != StudioNavItem.signalGen) return false;
    return switch (this) {
      StudioNavItem.equalizer =>
        s.eq.enabled || s.dynamicEq.enabled || s.arbEq.enabled,
      StudioNavItem.dynamics =>
        s.dynamicSystem.enabled ||
            s.fet.enabled ||
            s.mbc.enabled ||
            s.agc.enabled ||
            s.lufs.enabled ||
            s.ddc.enabled ||
            s.convolver.enabled ||
            s.speakerCorrection.enabled,
      StudioNavItem.tone =>
        s.fletcherMunson.enabled ||
            s.bass.enabled ||
            s.bassMono.enabled ||
            s.psychoBass.enabled ||
            s.clarity.enabled ||
            s.vse.enabled ||
            s.tube.enabled ||
            s.analog.enabled,
      StudioNavItem.spatial =>
        s.fieldSurround.enabled ||
            s.diffSurround.enabled ||
            s.vhe.enabled ||
            s.reverb.enabled ||
            s.stereoImager.enabled ||
            s.stereoImager.bassMonoEnabled ||
            s.bs2b.enabled ||
            s.cure.enabled,
      StudioNavItem.liveprog => s.liveprog.enabled,
      StudioNavItem.output =>
        s.out.volume != 100 ||
            s.out.channelPan != 0 ||
            s.out.limiter < 100 ||
            s.out.truePeakLimiter,
      StudioNavItem.signalGen => state.signalGenMode != 0,
      _ => false,
    };
  }
}

/// Persistent 196px (expanded) / 52px (compact rail) Pro-Audio Studio sidebar
/// with per-module active FX LEDs, a 1-click Theme Quick-Switch Flyout,
/// separate Pop-Out Compact Meter and Studio Strip Dock triggers, and telemetry.
class StudioSidebar extends StatefulWidget {
  final StudioNavItem selected;
  final bool collapsed;
  final ValueChanged<StudioNavItem> onSelect;
  final VoidCallback onPopOutDock;
  final VoidCallback? onPopOutStripDock;
  final VoidCallback onOpenAllThemes;

  const StudioSidebar({
    super.key,
    required this.selected,
    required this.collapsed,
    required this.onSelect,
    required this.onPopOutDock,
    this.onPopOutStripDock,
    required this.onOpenAllThemes,
  });

  @override
  State<StudioSidebar> createState() => _StudioSidebarState();
}

class _StudioSidebarState extends State<StudioSidebar> {
  final FlyoutController _themeFlyout = FlyoutController();

  static const List<StudioNavItem> _dspRackItems = [
    StudioNavItem.equalizer,
    StudioNavItem.dynamics,
    StudioNavItem.tone,
    StudioNavItem.spatial,
    StudioNavItem.liveprog,
    StudioNavItem.output,
  ];

  static const List<StudioNavItem> _studioToolItems = [
    StudioNavItem.presets,
    StudioNavItem.autoEq,
    StudioNavItem.ddcToolbox,
    StudioNavItem.convolverStudio,
    StudioNavItem.signalChain,
    StudioNavItem.signalGen,
  ];

  static const List<StudioNavItem> _systemItems = [
    StudioNavItem.devices,
    StudioNavItem.driver,
  ];

  @override
  void dispose() {
    _themeFlyout.dispose();
    super.dispose();
  }

  void _openThemeQuickSwitch() {
    if (_themeFlyout.isOpen) {
      _themeFlyout.close();
      return;
    }

    _themeFlyout.showFlyout<void>(
      barrierColor: Colors.transparent,
      placementMode: FlyoutPlacementMode.topLeft,
      builder: (ctx) => Container(
        width: 236,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: AppColors.panelBackground,
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: AppColors.hairlineHover),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
              child: Text(
                'CONSOLE SKIN (${ViperTheme.themes.length})',
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 9.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.7,
                  color: AppColors.subtitleText,
                ),
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 340),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final cat in ViperThemeCategory.values) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(6, 6, 6, 3),
                        child: Text(
                          cat.sectionLabel,
                          style: TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 8.2,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.6,
                            color: AppColors.disabledText,
                          ),
                        ),
                      ),
                      for (final theme in ViperTheme.themes.where((t) => t.category == cat))
                        _buildThemeRow(ctx, theme),
                    ],
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Container(height: 1, color: AppColors.divider),
            ),
            StudioPressable(
              onPressed: () {
                Navigator.of(ctx).pop();
                widget.onOpenAllThemes();
              },
              semanticLabel: 'Open All Themes in Output',
              focusBorderRadius: BorderRadius.circular(2.5),
              builder: (_, hovered, _, _) => Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: hovered
                      ? AppColors.surfaceElevated
                      : AppColors.recessedSurface,
                  borderRadius: BorderRadius.circular(2.5),
                  border: Border.all(
                    color: hovered ? AppColors.hairlineHover : AppColors.hairline,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      FluentIcons.color,
                      size: 11,
                      color: AppColors.accentText,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        'All ${ViperTheme.themes.length} Themes (Output)',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.enabledText,
                        ),
                      ),
                    ),
                    Icon(
                      FluentIcons.chevron_right,
                      size: 9,
                      color: AppColors.subtitleText,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildThemeRow(BuildContext flyoutCtx, ViperTheme theme) {
    final active = ThemeController.instance.current.id == theme.id;
    return StudioPressable(
      onPressed: () {
        ThemeController.instance.setTheme(theme.id);
        Navigator.of(flyoutCtx).pop();
      },
      semanticLabel: 'Select theme ${theme.name}',
      semanticSelected: active,
      focusBorderRadius: BorderRadius.circular(2),
      builder: (_, hovered, _, _) => Container(
        margin: const EdgeInsets.only(bottom: 2),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: active
              ? AppColors.accent.withValues(alpha: 0.14)
              : (hovered ? AppColors.surfaceElevated : Colors.transparent),
          borderRadius: BorderRadius.circular(2),
          border: Border.all(
            color: active
                ? AppColors.accent.withValues(alpha: 0.5)
                : Colors.transparent,
            width: 0.8,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 11,
              height: 11,
              decoration: BoxDecoration(
                color: theme.accent,
                borderRadius: BorderRadius.circular(2),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.35),
                  width: 0.8,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                theme.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: active ? AppColors.enabledText : AppColors.subtitleText,
                ),
              ),
            ),
            Text(
              theme.isStudio ? 'STUDIO' : 'OLED',
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 8.5,
                fontWeight: FontWeight.w700,
                color: active ? AppColors.accentText : AppColors.subtitleText,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final state = context.watch<ViperState>();
    final collapsed = widget.collapsed;
    final currentTheme = ThemeController.instance.current;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
      width: collapsed ? 52.0 : 196.0,
      decoration: BoxDecoration(
        color: AppColors.panelBackground,
        border: Border(right: BorderSide(color: AppColors.hairline)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final showCompact = collapsed || constraints.maxWidth < 156.0;
          return Column(
            children: [
              // Scrollable 14-item navigation list (never overflows even at 418px height)
              Expanded(
                child: SingleChildScrollView(
                  padding: EdgeInsets.symmetric(
                    horizontal: showCompact ? 5 : 8,
                    vertical: 8,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _sectionHeader('DSP RACK', showCompact),
                      for (final item in _dspRackItems)
                        _buildNavItem(item, state, showCompact),
                      const SizedBox(height: 8),
                      _sectionHeader('STUDIO TOOLS', showCompact),
                      for (final item in _studioToolItems)
                        _buildNavItem(item, state, showCompact),
                      const SizedBox(height: 8),
                      _sectionHeader('SYSTEM', showCompact),
                      for (final item in _systemItems)
                        _buildNavItem(item, state, showCompact),
                    ],
                  ),
                ),
              ),

              // Pinned compact utility & telemetry footer (strictly bounded height)
              Container(
                padding: EdgeInsets.all(showCompact ? 5 : 8),
                decoration: BoxDecoration(
                  color: AppColors.recessedSurface,
                  border: Border(top: BorderSide(color: AppColors.divider)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FlyoutTarget(
                      controller: _themeFlyout,
                      child: StudioPressable(
                        key: const ValueKey('sidebar_theme_switch'),
                        onPressed: _openThemeQuickSwitch,
                        tooltip:
                            'Theme: ${currentTheme.name}. Click for instant switch',
                        semanticLabel: 'Switch Console Theme (${currentTheme.name})',
                        focusBorderRadius: BorderRadius.circular(2.5),
                        builder: (_, hovered, _, _) => Container(
                          constraints: const BoxConstraints(minHeight: 26),
                          padding: EdgeInsets.symmetric(
                            horizontal: showCompact ? 0 : 7,
                            vertical: 3,
                          ),
                          alignment: showCompact ? Alignment.center : null,
                          decoration: BoxDecoration(
                            color: hovered
                                ? AppColors.surfaceElevated
                                : AppColors.cardBackground,
                            borderRadius: BorderRadius.circular(2.5),
                            border: Border.all(
                              color: hovered
                                  ? AppColors.hairlineHover
                                  : AppColors.hairline,
                            ),
                          ),
                          child: showCompact
                              ? Container(
                                  width: 12,
                                  height: 12,
                                  decoration: BoxDecoration(
                                    color: currentTheme.accent,
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                )
                              : Row(
                                  children: [
                                    Container(
                                      width: 10,
                                      height: 10,
                                      decoration: BoxDecoration(
                                        color: currentTheme.accent,
                                        borderRadius: BorderRadius.circular(2),
                                      ),
                                    ),
                                    const SizedBox(width: 7),
                                    Expanded(
                                      child: Text(
                                        currentTheme.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                          color: AppColors.enabledText,
                                        ),
                                      ),
                                    ),
                                    Icon(
                                      FluentIcons.chevron_up_small,
                                      size: 9,
                                      color: AppColors.subtitleText,
                                    ),
                                  ],
                                ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 5),

                    StudioPressable(
                      key: const ValueKey('sidebar_compact_dock'),
                      onPressed: widget.onPopOutDock,
                      tooltip: 'Pop-Out Always-on-Top Compact Meter Dock',
                      semanticLabel: 'Pop-Out Compact Meter Dock',
                      focusBorderRadius: BorderRadius.circular(2.5),
                      builder: (_, hovered, _, _) => Container(
                        constraints: const BoxConstraints(minHeight: 26),
                        padding: EdgeInsets.symmetric(
                          horizontal: showCompact ? 0 : 7,
                          vertical: 3,
                        ),
                        alignment: showCompact ? Alignment.center : null,
                        decoration: BoxDecoration(
                          color: hovered
                              ? AppColors.surfaceElevated
                              : AppColors.cardBackground,
                          borderRadius: BorderRadius.circular(2.5),
                          border: Border.all(
                            color: hovered
                                ? AppColors.hairlineHover
                                : AppColors.hairline,
                          ),
                        ),
                        child: showCompact
                            ? Icon(
                                FluentIcons.mini_expand,
                                size: 11.5,
                                color: AppColors.subtitleText,
                              )
                            : Row(
                                children: [
                                  Icon(
                                    FluentIcons.mini_expand,
                                    size: 11,
                                    color: AppColors.subtitleText,
                                  ),
                                  const SizedBox(width: 7),
                                  Expanded(
                                    child: Text(
                                      'Compact Meter Dock',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w500,
                                        color: hovered
                                            ? AppColors.enabledText
                                            : AppColors.subtitleText,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ),
                    if (widget.onPopOutStripDock != null) ...[
                      const SizedBox(height: 5),
                      StudioPressable(
                        key: const ValueKey('sidebar_strip_dock'),
                        onPressed: widget.onPopOutStripDock,
                        tooltip: 'Pop-Out Always-on-Top Studio Strip Dock',
                        semanticLabel: 'Pop-Out Studio Strip Dock',
                        focusBorderRadius: BorderRadius.circular(2.5),
                        builder: (_, hovered, _, _) => Container(
                          constraints: const BoxConstraints(minHeight: 26),
                          padding: EdgeInsets.symmetric(
                            horizontal: showCompact ? 0 : 7,
                            vertical: 3,
                          ),
                          alignment: showCompact ? Alignment.center : null,
                          decoration: BoxDecoration(
                            color: hovered
                                ? AppColors.surfaceElevated
                                : AppColors.cardBackground,
                            borderRadius: BorderRadius.circular(2.5),
                            border: Border.all(
                              color: hovered
                                  ? AppColors.hairlineHover
                                  : AppColors.hairline,
                            ),
                          ),
                          child: showCompact
                              ? const StudioRadialEmblem(size: 12)
                              : Row(
                                  children: [
                                    const StudioRadialEmblem(size: 11),
                                    const SizedBox(width: 7),
                                    Expanded(
                                      child: Text(
                                        'Studio Strip Dock',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w500,
                                          color: hovered
                                              ? AppColors.enabledText
                                              : AppColors.subtitleText,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 5),

                    // Live compact CPU / RAM / DSP / FX telemetry card
                    SidebarTelemetryCard(collapsed: showCompact),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _sectionHeader(String label, bool collapsed) {
    if (collapsed) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6),
        child: Container(height: 1, color: AppColors.divider),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 2, 6, 4),
      child: Text(
        label,
        style: TextStyle(
          fontFamily: 'Consolas',
          fontSize: 9,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.9,
          color: AppColors.subtitleText,
        ),
      ),
    );
  }

  Widget _buildNavItem(StudioNavItem item, ViperState state, bool collapsed) {
    final isSelected = widget.selected == item;
    final activeFx = item.hasActiveFx(state);

    final tile = HoverButton(
      onPressed: () => widget.onSelect(item),
      builder: (context, states) {
        final hovered = states.isHovered;
        return Container(
          height: 29,
          margin: const EdgeInsets.only(bottom: 2),
          padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 8),
          decoration: BoxDecoration(
            color: isSelected
                ? AppColors.surfaceElevated
                : (hovered
                    ? AppColors.cardBackground
                    : Colors.transparent),
            borderRadius: BorderRadius.circular(2),
            border: Border.all(
              color: isSelected ? AppColors.hairlineHover : Colors.transparent,
              width: 0.8,
            ),
          ),
          child: collapsed
              ? Stack(
                  alignment: Alignment.center,
                  children: [
                    if (isSelected)
                      Positioned(
                        left: 0,
                        top: 5,
                        bottom: 5,
                        child: Container(
                          width: 2.5,
                          decoration: BoxDecoration(
                            color: AppColors.accent,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    Icon(
                      item.icon,
                      size: 13.5,
                      color: isSelected
                          ? AppColors.accent
                          : (hovered
                              ? AppColors.enabledText
                              : AppColors.subtitleText),
                    ),
                    if (activeFx)
                      Positioned(
                        right: 6,
                        top: 6,
                        child: Container(
                          width: 5,
                          height: 5,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: item == StudioNavItem.signalGen
                                ? AppColors.danger
                                : AppColors.meterGreen,
                          ),
                        ),
                      ),
                  ],
                )
              : Row(
                  children: [
                    Container(
                      width: 2.5,
                      height: 15,
                      decoration: BoxDecoration(
                        color: isSelected
                            ? AppColors.accent
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 7),
                    Icon(
                      item.icon,
                      size: 12.5,
                      color: isSelected
                          ? AppColors.accent
                          : (hovered
                              ? AppColors.enabledText
                              : AppColors.subtitleText),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: isSelected
                              ? AppColors.enabledText
                              : (hovered
                                  ? AppColors.enabledText
                                      .withValues(alpha: 0.9)
                                  : AppColors.subtitleText),
                        ),
                      ),
                    ),
                    if (activeFx)
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: item == StudioNavItem.signalGen
                              ? AppColors.danger
                              : AppColors.meterGreen,
                        ),
                      ),
                  ],
                ),
        );
      },
    );

    if (collapsed) {
      return Tooltip(message: item.title, child: tile);
    }
    return tile;
  }
}

/// Compact two-row (196px) or icon+LED (52px) live process & APO DSP telemetry footer.
class SidebarTelemetryCard extends StatefulWidget {
  final bool collapsed;

  const SidebarTelemetryCard({super.key, required this.collapsed});

  @override
  State<SidebarTelemetryCard> createState() => _SidebarTelemetryCardState();
}

class _SidebarTelemetryCardState extends State<SidebarTelemetryCard> {
  double _cpuPct = 0.0;
  double _memMb = 0.0;
  double _dspPct = 0.0;
  double _dspAccum = 0.0;
  int _dspCount = 0;
  Timer? _timer;
  late final ViperState _viper;

  @override
  void initState() {
    super.initState();
    ProcessInfo.getProcessCpuPercent();
    _memMb = ProcessInfo.getProcessMemoryMb();
    _viper = context.read<ViperState>();
    _viper.statsNotifier.addListener(_onStats);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
  }

  void _onStats() {
    if (!_viper.uiVisible || !_viper.masterEnabled) return;
    final stats = _viper.statsNotifier.value;
    final sr =
        _viper.apoSampleRate > 0 ? _viper.apoSampleRate.toDouble() : 48000.0;
    final blockUs = stats.blockFrames > 0
        ? stats.blockFrames / sr * 1e6
        : 10000.0;
    _dspAccum += (stats.cpuMicroseconds / blockUs * 100.0).clamp(0.0, 100.0);
    _dspCount++;
  }

  void _poll() {
    if (!_viper.uiVisible) return;
    final cpu = ProcessInfo.getProcessCpuPercent();
    final ram = ProcessInfo.getProcessMemoryMb();
    final dspAvg = _dspCount > 0 ? (_dspAccum / _dspCount) : 0.0;
    _dspAccum = 0.0;
    _dspCount = 0;
    if (!mounted) return;
    setState(() {
      _cpuPct = cpu;
      _memMb = ram;
      _dspPct = _viper.masterEnabled ? dspAvg : 0.0;
    });
  }

  @override
  void dispose() {
    _viper.statsNotifier.removeListener(_onStats);
    _timer?.cancel();
    super.dispose();
  }

  static int countActiveFx(ViperState state) {
    if (!state.masterEnabled) return 0;
    final s = state.active;
    return [
      s.agc.enabled,
      s.fet.enabled,
      s.ddc.enabled,
      s.vse.enabled,
      s.eq.enabled,
      s.arbEq.enabled,
      s.convolver.enabled,
      s.fieldSurround.enabled,
      s.diffSurround.enabled,
      s.vhe.enabled,
      s.reverb.enabled,
      s.dynamicSystem.enabled,
      s.tube.enabled,
      s.bass.enabled,
      s.bassMono.enabled,
      s.clarity.enabled,
      s.cure.enabled,
      s.bs2b.enabled,
      s.analog.enabled,
      s.speakerCorrection.enabled,
      s.mbc.enabled,
      s.dynamicEq.enabled,
      s.stereoImager.enabled,
      s.stereoImager.bassMonoEnabled,
      s.lufs.enabled,
      s.fletcherMunson.enabled,
      s.psychoBass.enabled,
      s.liveprog.enabled,
    ].where((e) => e).length;
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<ViperState>();
    final fxCount = countActiveFx(state);
    final memStr = _memMb > 0 ? '${_memMb.toStringAsFixed(0)}M' : '--M';
    final dev = state.currentDeviceName.isNotEmpty
        ? state.currentDeviceName
        : 'Default Output';
    final tip =
        'CPU ${_cpuPct.toStringAsFixed(1)}%  |  RAM ${_memMb.toStringAsFixed(0)} MB  |  DSP ${_dspPct.toStringAsFixed(2)}%  |  $fxCount FX  |  $dev';

    if (widget.collapsed) {
      return Tooltip(
        message: tip,
        child: Container(
          height: 26,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.meterWell,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(color: AppColors.hairline),
          ),
          child: Text(
            '$fxCount',
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: fxCount > 0 ? AppColors.accentText : AppColors.subtitleText,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      );
    }

    return Tooltip(
      message: tip,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
        decoration: BoxDecoration(
          color: AppColors.meterWell,
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(color: AppColors.hairline),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Flexible(
                  child: Text(
                    'CPU ${_cpuPct.toStringAsFixed(1)}%',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 9.2,
                      fontWeight: FontWeight.w600,
                      color: AppColors.enabledText,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            memStr,
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 9.2,
                              color: AppColors.subtitleText,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                          const SizedBox(width: 6),
                          LockedTextWidth(
                            sizerSamples: const ['99 FX'],
                            alignment: Alignment.centerRight,
                            style: const TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 9.2,
                              fontWeight: FontWeight.w700,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                            child: Text(
                              '$fxCount FX',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontFamily: 'Consolas',
                                fontSize: 9.2,
                                fontWeight: FontWeight.w700,
                                color: fxCount > 0
                                    ? AppColors.accentText
                                    : AppColors.subtitleText,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: state.apoProcessing
                        ? AppColors.meterGreen
                        : AppColors.disabledText,
                  ),
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    dev,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 9.5,
                      color: AppColors.subtitleText,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
