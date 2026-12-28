import 'dart:async';
import 'dart:math' show exp, log, ln10, max, min, pow, sqrt;
import 'dart:typed_data';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/services/studio_meter_native_service.dart';
import 'package:viper4windows/services/win32_monitor_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/studio_strip_dock.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/meter_hover_overlay.dart';
import 'package:viper4windows/widgets/mini_analyzer.dart';
import 'package:viper4windows/widgets/modular_meter_bar.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/visualizer_painters.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';
import 'package:viper4windows/widgets/visualizer_settings_drawer.dart';
import 'package:window_manager/window_manager.dart';

/// Distinct always-on-top pop-out monitoring dock styles.
///
/// Kept strictly separated so Compact Meter Dock stays dedicated to individual
/// classic/4-pane scopes while Studio Strip Dock delivers the pure-black
/// 6-panel horizontal mastering strip.
enum PopOutDockMode {
  compactMeters,
  studioStrip;

  String get label => switch (this) {
    PopOutDockMode.compactMeters => 'Compact Meter Dock',
    PopOutDockMode.studioStrip => 'Studio Strip Dock',
  };

  /// Default pop-out window dimensions.
  /// Studio Strip opens at `960×156` (>= 820px) so all 6 panels render immediately.
  Size get defaultSize => switch (this) {
    PopOutDockMode.compactMeters => const Size(780, 148),
    PopOutDockMode.studioStrip => const Size(960, 156),
  };

  Size get minSize => switch (this) {
    PopOutDockMode.compactMeters => const Size(480, 118),
    PopOutDockMode.studioStrip => const Size(520, 118),
  };
}

/// Shared frameless draggable top control bar for both Pop-Out Docks.
///
/// Scales cleanly for 100%–150% Windows DPI with 0.0px layout stability on
/// `HOLD`/`DRY`, `A`/`B`, and live readouts via [LockedTextWidth].
class _DockHeaderBar extends StatelessWidget {
  final Widget brandWidget;
  final List<String> tabs;
  final int activeTab;
  final ValueChanged<int> onSelectTab;
  final Widget? trailingWidget;
  final Key switchButtonKey;
  final String switchTooltip;
  final Future<void> Function()? onSwitchDock;
  final Future<void> Function() onExpandStudio;
  final Future<void> Function()? onMinimizeToTray;
  final VoidCallback? onOpenQuickSettings;
  final bool settingsActive;
  final VoidCallback? onOpenReposition;
  final FlyoutController? repositionFlyout;
  final Color backgroundColor;
  final Color borderColor;
  final Color accentColor;

  const _DockHeaderBar({
    required this.brandWidget,
    required this.tabs,
    required this.activeTab,
    required this.onSelectTab,
    this.trailingWidget,
    required this.switchButtonKey,
    required this.switchTooltip,
    required this.onSwitchDock,
    required this.onExpandStudio,
    required this.onMinimizeToTray,
    this.onOpenQuickSettings,
    this.settingsActive = false,
    this.onOpenReposition,
    this.repositionFlyout,
    required this.backgroundColor,
    required this.borderColor,
    required this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final state = context.watch<ViperState>();
    final native = StudioMeterNativeService.instance;
    final prefs = VisualizerPrefs.instance;
    final textScaler = MediaQuery.textScalerOf(context);
    final textScale = (textScaler.scale(14.0) / 14.0).clamp(1.0, 2.5);
    final btnH = max(19.0, textScaler.scale(11.0) + 8.0);
    final barH = max(28.0, btnH + 9.0);

    return ListenableBuilder(
      listenable: native,
      builder: (context, _) {
        return Container(
          height: barH,
          decoration: BoxDecoration(
            color: backgroundColor,
            border: Border(bottom: BorderSide(color: borderColor)),
          ),
          child: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  key: const ValueKey('dock_drag_handle'),
                  behavior: HitTestBehavior.translucent,
                  onPanStart: (_) => unawaited(windowManager.startDragging()),
                  onDoubleTap: () => unawaited(onExpandStudio()),
                  child: const SizedBox.expand(),
                ),
              ),
              LayoutBuilder(
                builder: (context, constraints) {
                  final effW = constraints.maxWidth / textScale;
                  final showTrailing = trailingWidget != null && effW >= 580.0;
                  final showPause = effW >= 460.0;
                  final showReposition =
                      onOpenReposition != null &&
                      repositionFlyout != null &&
                      effW >= 990.0;
                  final showQuickGear =
                      onOpenQuickSettings != null && effW >= 400.0;
                  final compactBrand = effW < 490.0;

                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    child: Row(
                      children: [
                        StudioPressable(
                          onPressed: () =>
                              state.masterEnabled = !state.masterEnabled,
                          tooltip: state.masterEnabled
                              ? 'Master DSP ON. Click to bypass'
                              : 'Master DSP OFF. Click to enable',
                          semanticLabel: state.masterEnabled
                              ? 'Master DSP ON'
                              : 'Master DSP OFF',
                          semanticToggled: state.masterEnabled,
                          focusBorderRadius: BorderRadius.circular(2.5),
                          builder: (_, _, _, _) => compactBrand
                              ? SizedBox(
                                  width: 20,
                                  height: btnH,
                                  child: Center(
                                    child: Container(
                                      width: 9,
                                      height: 9,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: state.masterEnabled
                                            ? accentColor
                                            : AppColors.disabledText,
                                      ),
                                    ),
                                  ),
                                )
                              : brandWidget,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: ScrollConfiguration(
                              behavior: ScrollConfiguration.of(
                                context,
                              ).copyWith(scrollbars: false),
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _dockBtn(
                                      height: btnH,
                                      label: state.abActiveIsB ? 'B' : 'A',
                                      sizerSamples: const ['A', 'B'],
                                      active: true,
                                      color: state.abActiveIsB
                                          ? AppColors.accentSoft
                                          : accentColor,
                                      borderColor: borderColor,
                                      semanticLabel:
                                          'Compare Slot ${state.abActiveIsB ? "B" : "A"}',
                                      onTap: () => state.switchAbSlot(
                                        state.abActiveIsB ? 0 : 1,
                                      ),
                                    ),
                                    const SizedBox(width: 2),
                                    StudioHoldButton(
                                      active: state.tempBypass,
                                      onHoldChanged: state.setTempBypass,
                                      tooltip: 'Hold to audition dry audio',
                                      semanticLabel: 'Hold Dry bypass',
                                      focusBorderRadius:
                                          BorderRadius.circular(2.5),
                                      builder: (_, hovered, _) => Container(
                                        height: btnH,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 4,
                                        ),
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: state.tempBypass
                                              ? AppColors.warning
                                                    .withValues(alpha: 0.22)
                                              : (hovered
                                                    ? Colors.white
                                                          .withValues(alpha: 0.08)
                                                    : Colors.transparent),
                                          borderRadius:
                                              BorderRadius.circular(2.5),
                                          border: Border.all(
                                            color: state.tempBypass
                                                ? AppColors.warning
                                                      .withValues(alpha: 0.72)
                                                : borderColor,
                                            width: 0.8,
                                          ),
                                        ),
                                        child: LockedTextWidth(
                                          sizerSamples: const ['HOLD', 'DRY'],
                                          style: const TextStyle(
                                            fontFamily: 'Consolas',
                                            fontSize: 9.0,
                                            fontWeight: FontWeight.w700,
                                          ),
                                          child: Text(
                                            state.tempBypass ? 'DRY' : 'HOLD',
                                            maxLines: 1,
                                            softWrap: false,
                                            style: TextStyle(
                                              fontFamily: 'Consolas',
                                              fontSize: 9.0,
                                              fontWeight: FontWeight.w700,
                                              color: state.tempBypass
                                                  ? Colors.white
                                                  : AppColors.subtitleText,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 2),
                                    _dockBtn(
                                      height: btnH,
                                      label: 'M',
                                      active: state.monitorMode == 1,
                                      color: AppColors.warning,
                                      borderColor: borderColor,
                                      semanticLabel: 'Mono Monitor',
                                      onTap: () => state.setMonitorMode(
                                        state.monitorMode == 1 ? 0 : 1,
                                      ),
                                    ),
                                    const SizedBox(width: 2),
                                    _dockBtn(
                                      height: btnH,
                                      label: 'DIM',
                                      active: state.monitorMode == 7,
                                      color: accentColor,
                                      borderColor: borderColor,
                                      semanticLabel: 'DIM -12 dB Monitor',
                                      onTap: () => state.setMonitorMode(
                                        state.monitorMode == 7 ? 0 : 7,
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Container(
                                      width: 1,
                                      height: 14,
                                      color: borderColor,
                                    ),
                                    const SizedBox(width: 4),
                                    for (int i = 0; i < tabs.length; i++) ...[
                                      _dockBtn(
                                        height: btnH,
                                        label: tabs[i],
                                        active: activeTab == i,
                                        color: Colors.white,
                                        borderColor: borderColor,
                                        semanticLabel: '${tabs[i]} scope tab',
                                        onTap: () => onSelectTab(i),
                                      ),
                                      if (i + 1 < tabs.length)
                                        const SizedBox(width: 2),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (showTrailing) ...[
                          const SizedBox(width: 4),
                          trailingWidget!,
                        ],
                        const SizedBox(width: 3),
                        StudioPressable(
                          key: const ValueKey('dock_record_btn'),
                          onPressed: () => unawaited(
                            native.toggleRecording(
                              customFolder: prefs.vizRecordingFolder,
                            ),
                          ),
                          tooltip: native.isRecording
                              ? 'Stop Recording Audio (${native.formattedRecordingClock})'
                              : 'Begin Recording Audio (WASAPI Loopback 24-bit WAV)',
                          semanticLabel: native.isRecording
                              ? 'Stop Audio Recording'
                              : 'Start Audio Recording',
                          semanticToggled: native.isRecording,
                          focusBorderRadius: BorderRadius.circular(2.5),
                          builder: (_, hovered, _, _) => Container(
                            height: btnH,
                            width: btnH,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: native.isRecording
                                  ? const Color(
                                      0xFFEF233C,
                                    ).withValues(alpha: 0.22)
                                  : (hovered
                                        ? Colors.white.withValues(alpha: 0.08)
                                        : Colors.transparent),
                              borderRadius: BorderRadius.circular(2.5),
                              border: Border.all(
                                color: native.isRecording
                                    ? const Color(0xFFEF233C)
                                    : borderColor,
                                width: 0.8,
                              ),
                            ),
                            child: Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                shape: native.isRecording
                                    ? BoxShape.rectangle
                                    : BoxShape.circle,
                                borderRadius: native.isRecording
                                    ? BorderRadius.circular(1.5)
                                    : null,
                                color: native.isRecording
                                    ? const Color(0xFFEF233C)
                                    : const Color(0xFFE5EDF8),
                              ),
                            ),
                          ),
                        ),
                        if (showPause) ...[
                          const SizedBox(width: 2),
                          StudioPressable(
                            key: const ValueKey('dock_pause_btn'),
                            onPressed: native.toggleMetersPaused,
                            tooltip: native.metersPaused
                                ? 'Resume Live Meters'
                                : 'Pause Live Meters',
                            semanticLabel: native.metersPaused
                                ? 'Resume Live Meters'
                                : 'Pause Live Meters',
                            semanticToggled: native.metersPaused,
                            focusBorderRadius: BorderRadius.circular(2.5),
                            builder: (_, hovered, _, _) => Container(
                              height: btnH,
                              width: btnH,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: native.metersPaused
                                    ? AppColors.warning.withValues(alpha: 0.22)
                                    : (hovered
                                          ? Colors.white.withValues(alpha: 0.08)
                                          : Colors.transparent),
                                borderRadius: BorderRadius.circular(2.5),
                                border: Border.all(
                                  color: native.metersPaused
                                      ? AppColors.warning
                                      : borderColor,
                                  width: 0.8,
                                ),
                              ),
                              child: Icon(
                                native.metersPaused
                                    ? FluentIcons.play
                                    : FluentIcons.pause,
                                size: 9.5,
                                color: native.metersPaused
                                    ? AppColors.warning
                                    : AppColors.subtitleText,
                              ),
                            ),
                          ),
                        ],
                        if (showReposition) ...[
                          const SizedBox(width: 2),
                          FlyoutTarget(
                            controller: repositionFlyout!,
                            child: StudioPressable(
                              key: const ValueKey('dock_reposition_btn'),
                              onPressed: onOpenReposition,
                              tooltip: 'Reposition Dock (Top, Bottom, Display)',
                              semanticLabel: 'Reposition Dock',
                              focusBorderRadius: BorderRadius.circular(2.5),
                              builder: (_, hovered, _, _) => Container(
                                height: btnH,
                                width: btnH,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: hovered
                                      ? Colors.white.withValues(alpha: 0.08)
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(2.5),
                                  border: Border.all(
                                    color: borderColor,
                                    width: 0.8,
                                  ),
                                ),
                                child: Icon(
                                  FluentIcons.move,
                                  size: 9.5,
                                  color: hovered
                                      ? Colors.white
                                      : AppColors.subtitleText,
                                ),
                              ),
                            ),
                          ),
                        ],
                        if (showQuickGear) ...[
                          const SizedBox(width: 2),
                          StudioPressable(
                            key: const ValueKey('dock_quick_settings_btn'),
                            onPressed: onOpenQuickSettings,
                            tooltip: settingsActive
                                ? 'Close Visualizer Settings'
                                : 'Visualizer Settings',
                            semanticLabel: 'Visualizer Settings',
                            semanticToggled: settingsActive,
                            focusBorderRadius: BorderRadius.circular(2.5),
                            builder: (_, hovered, _, _) => Container(
                              height: btnH,
                              width: btnH,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: settingsActive
                                    ? accentColor.withValues(alpha: 0.24)
                                    : (hovered
                                          ? Colors.white.withValues(alpha: 0.08)
                                          : Colors.transparent),
                                borderRadius: BorderRadius.circular(2.5),
                                border: Border.all(
                                  color: settingsActive
                                      ? accentColor
                                      : borderColor,
                                  width: 0.8,
                                ),
                              ),
                              child: Icon(
                                FluentIcons.settings,
                                size: 9.5,
                                color: settingsActive || hovered
                                    ? Colors.white
                                    : AppColors.subtitleText,
                              ),
                            ),
                          ),
                        ],
                        if (onSwitchDock != null) ...[
                          const SizedBox(width: 3),
                          StudioPressable(
                            key: switchButtonKey,
                            onPressed: () => unawaited(onSwitchDock!()),
                            tooltip: switchTooltip,
                            semanticLabel: switchTooltip,
                            focusBorderRadius: BorderRadius.circular(2.5),
                            builder: (_, hovered, _, _) => Container(
                              height: btnH,
                              width: btnH,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: hovered
                                    ? Colors.white.withValues(alpha: 0.08)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(2.5),
                                border: Border.all(
                                  color: borderColor,
                                  width: 0.8,
                                ),
                              ),
                              child: Icon(
                                FluentIcons.switch_widget,
                                size: 10,
                                color: hovered
                                    ? Colors.white
                                    : AppColors.subtitleText,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(width: 3),
                        _dockBtn(
                          height: btnH,
                          label: 'EXPAND',
                          active: true,
                          color: accentColor,
                          borderColor: borderColor,
                          tooltip: 'Return to Full ViPER4Windows Studio Window',
                          semanticLabel: 'Expand to Full Studio Window',
                          onTap: () => unawaited(onExpandStudio()),
                        ),
                        const SizedBox(width: 3),
                        StudioPressable(
                          onPressed: () {
                            state.setUiVisible(false);
                            if (onMinimizeToTray != null) {
                              unawaited(onMinimizeToTray!());
                            } else {
                              unawaited(windowManager.hide());
                            }
                          },
                          tooltip: 'Hide to System Tray',
                          semanticLabel: 'Hide to System Tray',
                          focusBorderRadius: BorderRadius.circular(2.5),
                          builder: (_, hovered, _, _) => Padding(
                            padding: const EdgeInsets.all(3),
                            child: Icon(
                              FluentIcons.chrome_minimize,
                              size: 10,
                              color: hovered
                                  ? Colors.white
                                  : AppColors.subtitleText,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  static Widget buildDockToastOverlay(BuildContext context) {
    final native = StudioMeterNativeService.instance;
    final prefs = VisualizerPrefs.instance;
    return Positioned(
      left: 6,
      right: 6,
      bottom: 5,
      child: Align(
        alignment: Alignment.bottomRight,
        child: ListenableBuilder(
          listenable: native,
          builder: (_, _) {
            if (native.hasToast) {
              return Container(
                key: const ValueKey('dock_native_toast'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: native.toastIsError
                      ? const Color(0xE8451218)
                      : const Color(0xE810141D),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: native.toastIsError
                        ? const Color(0xFFEF4444)
                        : AppColors.accent.withValues(alpha: 0.72),
                    width: 0.9,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        native.toastMessage,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 9.0,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    if (native.toastHasFolderAction &&
                        !native.toastIsError) ...[
                      const SizedBox(width: 8),
                      StudioPressable(
                        onPressed: () => unawaited(
                          native.openLastRecordingFolder(
                            customFolder: prefs.vizRecordingFolder,
                          ),
                        ),
                        semanticLabel: 'Open Recordings Folder',
                        focusBorderRadius: BorderRadius.circular(2),
                        builder: (_, _, _, _) => Text(
                          'Open Folder',
                          style: TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 9.0,
                            fontWeight: FontWeight.w700,
                            color: AppColors.accentText,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(width: 6),
                    StudioPressable(
                      onPressed: native.dismissToast,
                      semanticLabel: 'Dismiss Notification',
                      focusBorderRadius: BorderRadius.circular(2),
                      builder: (_, hovered, _, _) => Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(
                          FluentIcons.clear,
                          size: 9,
                          color: hovered
                              ? Colors.white
                              : const Color(0xFFB7BECD),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }
            if (native.isRecording) {
              return Container(
                key: const ValueKey('dock_rec_clock_pill'),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xD92B0910),
                  borderRadius: BorderRadius.circular(3.5),
                  border: Border.all(color: const Color(0xFFEF233C), width: 0.8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: Color(0xFFEF233C),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'REC ${native.formattedRecordingClock}',
                      style: const TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 8.5,
                        fontWeight: FontWeight.w700,
                        fontFeatures: [FontFeature.tabularFigures()],
                        color: Color(0xFFFFD5DA),
                      ),
                    ),
                  ],
                ),
              );
            }
            return const SizedBox.shrink();
          },
        ),
      ),
    );
  }

  static Widget _dockBtn({
    required double height,
    required String label,
    List<String>? sizerSamples,
    required bool active,
    required Color color,
    required Color borderColor,
    String? tooltip,
    String? semanticLabel,
    required VoidCallback onTap,
  }) {
    final textStyle = TextStyle(
      fontFamily: 'Consolas',
      fontSize: 9.0,
      fontWeight: FontWeight.w700,
      color: active ? Colors.white : AppColors.subtitleText,
    );
    return StudioPressable(
      onPressed: onTap,
      tooltip: tooltip,
      semanticLabel: semanticLabel ?? label,
      semanticSelected: active,
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, _, _) => Container(
        height: height,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active
              ? color.withValues(alpha: 0.22)
              : (hovered
                    ? Colors.white.withValues(alpha: 0.08)
                    : Colors.transparent),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: active ? color.withValues(alpha: 0.72) : borderColor,
            width: 0.8,
          ),
        ),
        child: sizerSamples == null
            ? Text(label, maxLines: 1, softWrap: false, style: textStyle)
            : LockedTextWidth(
                sizerSamples: sizerSamples,
                style: textStyle,
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  style: textStyle,
                ),
              ),
      ),
    );
  }
}

/// Pure Always-on-Top Pop-Out **Compact Meter Dock**.
///
/// Houses ONLY dedicated modular scopes (`Spectrum`, customizable `4-Pane`
/// bar, `Waveform`, `Spectrogram`, `Stereo`, `Osc`, `VU`, `Delta Δ`, `Limiter`)
///: never mixes in the 6-panel Studio Strip.
class CompactMeterDockShell extends StatefulWidget {
  static const List<String> tabs = [
    'Spectrum',
    '4-Pane',
    'Wave',
    'Spec',
    'Stereo',
    'Osc',
    'VU',
    'Delta Δ',
    'Limiter',
    'Meter Bar',
    'Loudness',
  ];

  final Future<void> Function() onExpandStudio;
  final Future<void> Function()? onSwitchToStrip;
  final Future<void> Function()? onMinimizeToTray;
  final bool? settingsDrawerOpen;
  final Future<void> Function(bool open)? onToggleSettingsDrawer;
  final Future<void> Function()? onRepositionTop;
  final Future<void> Function()? onRepositionBottom;
  final Future<void> Function(DisplayMonitorInfo monitor)? onMoveToDisplay;

  const CompactMeterDockShell({
    super.key,
    required this.onExpandStudio,
    this.onSwitchToStrip,
    this.onMinimizeToTray,
    this.settingsDrawerOpen,
    this.onToggleSettingsDrawer,
    this.onRepositionTop,
    this.onRepositionBottom,
    this.onMoveToDisplay,
  });

  @override
  State<CompactMeterDockShell> createState() => _CompactMeterDockShellState();
}

/// Shared Reposition popover helper used by both Pop-Out Docks (anchored to
/// monitor `rcWork`, zero Windows AppBar desktop lock).
void _showDockRepositionFlyout(
  BuildContext context,
  FlyoutController controller, {
  Future<void> Function()? onRepositionTop,
  Future<void> Function()? onRepositionBottom,
  Future<void> Function(DisplayMonitorInfo monitor)? onMoveToDisplay,
}) {
  final dpr = View.of(context).devicePixelRatio;
  final monitors = Win32MonitorService.enumerateMonitors(fallbackDpr: dpr);
  final viewportH = MediaQuery.sizeOf(context).height;
  final maxH = max(84.0, viewportH - 34.0);
  controller.showFlyout<void>(
    barrierColor: Colors.transparent,
    placementMode: FlyoutPlacementMode.bottomRight,
    builder: (ctx) => FlyoutContent(
      padding: const EdgeInsets.all(6),
      constraints: BoxConstraints(maxWidth: 230, maxHeight: maxH),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _repositionItem(
              key: const ValueKey('reposition_top_btn'),
              label: 'Position at Top',
              onTap: () {
                Navigator.of(ctx).pop();
                if (onRepositionTop != null) unawaited(onRepositionTop());
              },
            ),
            const SizedBox(height: 3),
            _repositionItem(
              key: const ValueKey('reposition_bottom_btn'),
              label: 'Position at Bottom',
              onTap: () {
                Navigator.of(ctx).pop();
                if (onRepositionBottom != null) unawaited(onRepositionBottom());
              },
            ),
            if (monitors.isNotEmpty) ...[
              const SizedBox(height: 5),
              Container(height: 1, color: AppColors.divider),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 4, bottom: 3),
                child: Text(
                  'Move To Display',
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 9.0,
                    fontWeight: FontWeight.w700,
                    color: AppColors.subtitleText,
                  ),
                ),
              ),
              for (final mon in monitors) ...[
                _repositionItem(
                  key: ValueKey('reposition_display_${mon.index}'),
                  label: mon.label,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    if (onMoveToDisplay != null) {
                      unawaited(onMoveToDisplay(mon));
                    }
                  },
                ),
                const SizedBox(height: 2),
              ],
            ],
          ],
        ),
      ),
    ),
  );
}

Widget _repositionItem({
  Key? key,
  required String label,
  required VoidCallback onTap,
}) {
  return StudioPressable(
    key: key,
    onPressed: onTap,
    semanticLabel: label,
    focusBorderRadius: BorderRadius.circular(2.5),
    builder: (_, hovered, _, focused) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      decoration: BoxDecoration(
        color: hovered
            ? AppColors.accent.withValues(alpha: 0.18)
            : AppColors.recessedSurface,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(
          color: focused || hovered ? AppColors.accent : AppColors.hairline,
          width: 0.8,
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontFamily: 'Consolas',
          fontSize: 9.5,
          fontWeight: FontWeight.w600,
          color: AppColors.enabledText,
        ),
      ),
    ),
  );
}

class _CompactMeterDockShellState extends State<CompactMeterDockShell> {
  static const int _maxWaveSlices = 360;
  static const int _maxSpectrogramHistory = 140;
  static const int _maxLimiterSlices = 150;

  final List<double> _smoothBands = List.filled(128, 0.0);
  final List<double> _smoothSecondaryBands = List.filled(128, 0.0);
  final List<double> _smoothPreBands = List.filled(128, 0.0);
  final List<double> _smoothPeaks = List.filled(128, 0.0);
  final List<WaveSlice> _waveHistory = [];
  int _waveSweepIdx = 0;
  final List<List<double>> _spectrogramHistory = [];
  int _spectrogramSweepIdx = 0;
  final List<StereoTrailFrame> _stereoTrail = [];
  final List<LimiterSlice> _limiterHistory = [];
  final List<double> _loudnessHistory = [];
  double _rmsFastPower = 0.0;
  double _rmsSlowPower = 0.0;
  Float32List _oscBufL = Float32List(0);
  Float32List _oscBufR = Float32List(0);
  final FlyoutController _repositionFlyout = FlyoutController();
  final FlyoutController _footerRepositionFlyout = FlyoutController();
  bool _localDrawerOpen = false;
  final Stopwatch _clock = Stopwatch()..start();
  SharedStats? _lastStats;
  bool _lastActive = false;
  int _lastTab = -1;
  int _lastMs = 0;
  double _holdL = 0.0;
  double _holdR = 0.0;
  double _vuNeedleL = -20.0;
  double _vuNeedleR = -20.0;
  double _vuVelL = 0.0;
  double _vuVelR = 0.0;

  bool get _drawerOpen => widget.settingsDrawerOpen ?? _localDrawerOpen;

  void _setDrawerOpen(bool open) {
    if (widget.onToggleSettingsDrawer != null) {
      unawaited(widget.onToggleSettingsDrawer!(open));
    } else if (_localDrawerOpen != open) {
      setState(() => _localDrawerOpen = open);
    }
  }

  static int _singleVizModeForCompactTab(int tab) => switch (tab) {
        0 => 3, // Spectrum
        2 => 1, // Waveform
        3 => 2, // Spectrogram
        4 => 4, // Stereometer
        5 => 6, // Oscilloscope
        6 => 0, // VU
        7 => 9, // Delta
        8 => 8, // Limiter
        10 => 5, // Loudness
        _ => 13, // Meter Bar / 4-Pane
      };

  @override
  void dispose() {
    _repositionFlyout.dispose();
    _footerRepositionFlyout.dispose();
    super.dispose();
  }

  static double _safePos(double v) => (v.isFinite && v > 0.0) ? v : 0.0;
  static double _safeSample(double v) => v.isFinite ? v.clamp(-1.0, 1.0) : 0.0;

  static List<double> _sanitizeSamples(List<double> src) {
    if (src.isEmpty) return const <double>[];
    final out = Float32List(src.length);
    for (int i = 0; i < src.length; i++) {
      out[i] = _safeSample(src[i]);
    }
    return out;
  }

  static List<double> _channelBands(SharedStats stats, String channel) {
    return switch (channel) {
      'Left' || 'Left / Right' =>
        stats.visualizerBandsL.length >= 128
            ? stats.visualizerBandsL
            : stats.visualizerBands,
      'Right' =>
        stats.visualizerBandsR.length >= 128
            ? stats.visualizerBandsR
            : stats.visualizerBands,
      'Mid' || 'Mid / Side' =>
        stats.visualizerBandsMid.length >= 128
            ? stats.visualizerBandsMid
            : stats.visualizerBands,
      'Side' =>
        stats.visualizerBandsSide.length >= 128
            ? stats.visualizerBandsSide
            : stats.visualizerBands,
      _ => stats.visualizerBands,
    };
  }

  static List<double> _secondaryChannelBands(SharedStats stats, String channel) {
    if (channel == 'Left / Right') {
      return stats.visualizerBandsR.length >= 128
          ? stats.visualizerBandsR
          : stats.visualizerBands;
    }
    return stats.visualizerBandsSide.length >= 128
        ? stats.visualizerBandsSide
        : stats.visualizerBandsR;
  }

  void _clearInactiveBuffers(int tab) {
    if (tab != 2) {
      _waveHistory.clear();
      _waveSweepIdx = 0;
    }
    if (tab != 3) {
      _spectrogramHistory.clear();
      _spectrogramSweepIdx = 0;
    }
    if (tab != 4) _stereoTrail.clear();
    if (tab != 8) _limiterHistory.clear();
    if (tab != 10) _loudnessHistory.clear();
    if (tab != 0 && tab != 3 && tab != 7) {
      _smoothBands.fillRange(0, 128, 0.0);
      _smoothSecondaryBands.fillRange(0, 128, 0.0);
      _smoothPeaks.fillRange(0, 128, 0.0);
    }
    if (tab != 7) {
      _smoothPreBands.fillRange(0, 128, 0.0);
    }
  }

  void _ingest(
    SharedStats stats,
    bool active,
    int tab,
    VisualizerPrefs prefs,
  ) {
    if (identical(stats, _lastStats) && active == _lastActive && tab == _lastTab) {
      return;
    }
    final tabChanged = tab != _lastTab;
    if (tabChanged) {
      _clearInactiveBuffers(tab);
      if (tab == 7) {
        // Avoid false +24 dB Delta spike from stale post-FX vs zeroed pre-FX
        _smoothBands.fillRange(0, 128, 0.0);
        _smoothPreBands.fillRange(0, 128, 0.0);
      }
    }
    _lastStats = stats;
    _lastActive = active;
    _lastTab = tab;
    final nowMs = _clock.elapsedMilliseconds;
    final dt = _lastMs == 0
        ? 0.016
        : ((nowMs - _lastMs) / 1000.0).clamp(0.004, 0.10);
    _lastMs = nowMs;

    if (!active) {
      _smoothBands.fillRange(0, 128, 0.0);
      _smoothSecondaryBands.fillRange(0, 128, 0.0);
      _smoothPreBands.fillRange(0, 128, 0.0);
      _smoothPeaks.fillRange(0, 128, 0.0);
      _waveHistory.clear();
      _waveSweepIdx = 0;
      _spectrogramHistory.clear();
      _spectrogramSweepIdx = 0;
      _stereoTrail.clear();
      _limiterHistory.clear();
      _loudnessHistory.clear();
      _rmsFastPower = 0.0;
      _rmsSlowPower = 0.0;
      _holdL = 0.0;
      _holdR = 0.0;
      _vuNeedleL = -20.0;
      _vuNeedleR = -20.0;
      _vuVelL = 0.0;
      _vuVelR = 0.0;
      return;
    }
    if (StudioMeterNativeService.instance.metersPaused) return;
    final double trimDb = prefs.vizDisplayTrimDb.clamp(-12.0, 12.0);
    final double trimGain =
        trimDb.abs() < 0.001 ? 1.0 : pow(10.0, trimDb / 20.0).toDouble();

    // 0: Spectrum | 3: Spectrogram | 7: Delta Δ
    if (tab == 0 || tab == 3 || tab == 7) {
      final double sm = prefs.spectrumSmoothing.clamp(0.0, 0.95);
      final double relDb = tab == 0 ? (132.0 * (1.0 - sm * 0.88)) : 120.0;
      final rel = pow(10.0, -(relDb * dt) / 20.0).toDouble();
      final bands = tab == 0
          ? _channelBands(stats, prefs.spectrumChannel)
          : stats.visualizerBands;
      final secBands = _secondaryChannelBands(stats, prefs.spectrumChannel);
      final pre = stats.preFxBands;
      // Delta transfer function (tab 7) compares Post-FX vs Pre-FX directly and
      // must remain invariant under Display Trim.
      final double bandTrim = tab == 7 ? 1.0 : trimGain;
      for (int i = 0; i < 128; i++) {
        final raw = (i < bands.length ? _safePos(bands[i]) : 0.0) * bandTrim;
        _smoothBands[i] = raw >= _smoothBands[i]
            ? raw
            : max(raw, _smoothBands[i] * rel);
        if (_smoothBands[i] < 1e-5) _smoothBands[i] = 0.0;
        _smoothPeaks[i] = _smoothBands[i] >= _smoothPeaks[i]
            ? _smoothBands[i]
            : _smoothPeaks[i] * pow(0.90, dt * 30.0).toDouble();

        if (tab == 0) {
          final rawS =
              (i < secBands.length ? _safePos(secBands[i]) : 0.0) * trimGain;
          _smoothSecondaryBands[i] = rawS >= _smoothSecondaryBands[i]
              ? rawS
              : max(rawS, _smoothSecondaryBands[i] * rel);
          if (_smoothSecondaryBands[i] < 1e-5) _smoothSecondaryBands[i] = 0.0;
        }

        if (tab == 7) {
          final rawP = i < pre.length ? _safePos(pre[i]) : 0.0;
          _smoothPreBands[i] = rawP >= _smoothPreBands[i]
              ? rawP
              : max(rawP, _smoothPreBands[i] * rel);
          if (_smoothPreBands[i] < 1e-5) _smoothPreBands[i] = 0.0;
        }
      }
      if (tab == 3) {
        final frame = Float32List(128);
        SpectrogramPainter.applySpectrogramMode(
          _smoothBands,
          frame,
          prefs.vizSpectrogramMode,
        );
        if (prefs.vizSpectrogramLoopMode == 'Static') {
          if (_spectrogramHistory.length < _maxSpectrogramHistory) {
            _spectrogramHistory.add(frame);
            _spectrogramSweepIdx = _spectrogramHistory.length - 1;
          } else {
            _spectrogramSweepIdx =
                (_spectrogramSweepIdx + 1) % _maxSpectrogramHistory;
            _spectrogramHistory[_spectrogramSweepIdx] = frame;
          }
        } else {
          _spectrogramHistory.add(frame);
          if (_spectrogramHistory.length > _maxSpectrogramHistory) {
            _spectrogramHistory.removeAt(0);
          }
          _spectrogramSweepIdx = _spectrogramHistory.length - 1;
        }
      }
    }

    // 2: Waveform (shared WaveSlice.fromStats + fixed 360-slice ring; speed zooms cleanly in painter)
    if (tab == 2) {
      final slice = WaveSlice.fromStats(
        stats,
        trimGain: trimGain,
        timestampMs: nowMs,
      );
      if (prefs.waveLoopMode == 'Static') {
        final int sweepCap = WaveformPainter.visibleSlicesForSpeed(
          _maxWaveSlices,
          prefs.waveSpeed,
        );
        if (_waveHistory.length > sweepCap) {
          _waveHistory.removeRange(sweepCap, _waveHistory.length);
        }
        while (_waveHistory.length < sweepCap) {
          _waveHistory.add(
            const WaveSlice(
              peakL: 0,
              peakR: 0,
              rmsL: 0,
              rmsR: 0,
              eLow: 0,
              eMid: 0,
              eHigh: 0,
            ),
          );
        }
        _waveSweepIdx = _waveSweepIdx % sweepCap;
        _waveHistory[_waveSweepIdx] = slice;
        _waveSweepIdx = (_waveSweepIdx + 1) % sweepCap;
      } else {
        _waveHistory.add(slice);
        while (_waveHistory.length > _maxWaveSlices) {
          _waveHistory.removeAt(0);
        }
      }
    }

    // 4: Stereo
    if (tab == 4) {
      if (stats.stereoL.isNotEmpty) {
        _stereoTrail.add(
          StereoTrailFrame(
            fullL: _sanitizeSamples(stats.stereoL),
            fullR: _sanitizeSamples(stats.stereoR),
            lowL: _sanitizeSamples(stats.stereoLowL),
            lowR: _sanitizeSamples(stats.stereoLowR),
            midL: _sanitizeSamples(stats.stereoMidL),
            midR: _sanitizeSamples(stats.stereoMidR),
            highL: _sanitizeSamples(stats.stereoHighL),
            highR: _sanitizeSamples(stats.stereoHighR),
            eLow: _safePos(stats.energyLow),
            eMid: _safePos(stats.energyMid),
            eHigh: _safePos(stats.energyHigh),
          ),
        );
        while (_stereoTrail.length > 4) {
          _stereoTrail.removeAt(0);
        }
      } else if (_stereoTrail.isNotEmpty) {
        _stereoTrail.removeAt(0);
      }
    }

    // 6: VU (honors prefs.vuBallistics via shared stable VuBallisticsSolver)
    if (tab == 6) {
      final pL = _safePos(stats.outputPeakL);
      final pR = _safePos(stats.outputPeakR);
      final rmsL = _safePos(stats.outputRmsL);
      final rmsR = _safePos(stats.outputRmsR);
      final vuL = _safePos(stats.outputVuL);
      final vuR = _safePos(stats.outputVuR);
      final holdDecay = pow(10.0, -(20.0 * dt) / 20.0).toDouble();
      _holdL = pL >= _holdL ? pL : max(pL, _holdL * holdDecay);
      _holdR = pR >= _holdR ? pR : max(pR, _holdR * holdDecay);

      final dL = VuBallisticsSolver.resolveDrive(
        ballistics: prefs.vuBallistics,
        peak: pL,
        rms: rmsL,
        vu: vuL,
      );
      final dR = VuBallisticsSolver.resolveDrive(
        ballistics: prefs.vuBallistics,
        peak: pR,
        rms: rmsR,
        vu: vuR,
      );
      final targetL =
          (VizMath.ampToDb(dL.drive, floorDb: -48.0) + 14.0 + prefs.vuCalDb)
              .clamp(-20.0, 3.0);
      final targetR =
          (VizMath.ampToDb(dR.drive, floorDb: -48.0) + 14.0 + prefs.vuCalDb)
              .clamp(-20.0, 3.0);
      final resL = VuBallisticsSolver.step(
        currentDb: _vuNeedleL,
        currentVel: _vuVelL,
        targetDb: targetL,
        omega: dL.omega,
        zeta: dL.zeta,
        dt: dt,
      );
      final resR = VuBallisticsSolver.step(
        currentDb: _vuNeedleR,
        currentVel: _vuVelR,
        targetDb: targetR,
        omega: dR.omega,
        zeta: dR.zeta,
        dt: dt,
      );
      _vuNeedleL = resL.db;
      _vuVelL = resL.vel;
      _vuNeedleR = resR.db;
      _vuVelR = resR.vel;
    }

    // 8: Limiter
    if (tab == 8) {
      final inPk = max(_safePos(stats.inputPeakL), _safePos(stats.inputPeakR));
      final outPk = max(
        _safePos(stats.outputPeakL),
        _safePos(stats.outputPeakR),
      );
      final rL = _safePos(stats.outputRmsL);
      final rR = _safePos(stats.outputRmsR);
      final outRms = sqrt((rL * rL + rR * rR) * 0.5);
      final inDb = VizMath.ampToDb(inPk, floorDb: -48.0);
      final outDb = VizMath.ampToDb(outPk, floorDb: -48.0);
      final rmsDb = VizMath.ampToDb(outRms, floorDb: -48.0);
      _limiterHistory.add(
        LimiterSlice(
          inPeakDb: inDb,
          outPeakDb: outDb,
          outRmsDb: rmsDb,
          gainDeltaDb: (inPk > 1e-4 && outPk > 1e-4) ? (outDb - inDb) : 0.0,
        ),
      );
      while (_limiterHistory.length > _maxLimiterSlices) {
        _limiterHistory.removeAt(0);
      }
    }

    // 10: Loudness (true linear power-domain 0.3s Fast / 1.0s Slow RMS)
    if (tab == 10) {
      final double rL = _safePos(stats.outputRmsL) * trimGain;
      final double rR = _safePos(stats.outputRmsR) * trimGain;
      final double instPower = (rL * rL + rR * rR) * 0.5;
      final double alphaFast = (1.0 - exp(-dt / 0.30)).clamp(0.01, 1.0);
      final double alphaSlow = (1.0 - exp(-dt / 1.00)).clamp(0.005, 1.0);
      _rmsFastPower += (instPower - _rmsFastPower) * alphaFast;
      _rmsSlowPower += (instPower - _rmsSlowPower) * alphaSlow;
      final double rmsFastDb =
          _rmsFastPower > 1e-10 ? (10.0 * log(_rmsFastPower) / ln10) : -70.0;
      final double rmsSlowDb =
          _rmsSlowPower > 1e-10 ? (10.0 * log(_rmsSlowPower) / ln10) : -70.0;
      final double sLufsRaw =
          stats.lufsShortTerm.isFinite ? stats.lufsShortTerm : -70.0;
      final double mLufsRaw =
          stats.lufsMomentary.isFinite ? stats.lufsMomentary : -70.0;
      final double sLufs =
          sLufsRaw > -69.5 ? (sLufsRaw + trimDb).clamp(-70.0, 12.0) : -70.0;
      final double mLufs =
          mLufsRaw > -69.5 ? (mLufsRaw + trimDb).clamp(-70.0, 12.0) : -70.0;
      final double cur = switch (prefs.vizLoudnessMode) {
        'LUFS: Short-Term' => sLufs,
        'RMS: Fast' => rmsFastDb,
        'RMS: Slow' => rmsSlowDb,
        'RMS +3: Fast' =>
          rmsFastDb > -69.5 ? (rmsFastDb + 3.0103).clamp(-70.0, 12.0) : -70.0,
        'RMS +3: Slow' =>
          rmsSlowDb > -69.5 ? (rmsSlowDb + 3.0103).clamp(-70.0, 12.0) : -70.0,
        _ => mLufs,
      };
      _loudnessHistory.add(cur);
      if (_loudnessHistory.length > 120) {
        _loudnessHistory.removeAt(0);
      }
    }
  }

  void _cycleMeterBarPreset() {
    final prefs = VisualizerPrefs.instance;
    final next =
        (prefs.vizMeterBarPreset + 1) % ModularPresetSpec.presets.length;
    final spec = ModularPresetSpec.byIndex(next);
    prefs.applyMeterBarPresetDefaults(
      next,
      spectrogramPalette: spec.spectrogramPalette,
      stereoMode: spec.stereoDisplayMode,
      stereoColor: spec.stereoColorMode,
      stereoColorStatic: spec.stereoStaticColor,
      specColorMode: spec.spectrumColorMode,
      specColorStatic: spec.spectrumStaticColor,
      specInlineHud: spec.spectrumInlineHud,
      waveformStyle: spec.waveStyle,
      oscTraceColor: spec.oscColor,
    );
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final state = context.watch<ViperState>();
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    final textScaler = MediaQuery.textScalerOf(context);
    final textScale = (textScaler.scale(14.0) / 14.0).clamp(1.0, 2.5);
    final btnH = max(19.0, textScaler.scale(11.0) + 8.0);

    return ListenableBuilder(
      listenable: Listenable.merge([
        VisualizerPrefs.instance,
        StudioMeterNativeService.instance,
      ]),
      builder: (context, _) {
        final prefs = VisualizerPrefs.instance;
        final tab = prefs.vizCompactDockTab
            .clamp(0, CompactMeterDockShell.tabs.length - 1);
        final activePreset = ModularPresetSpec.byIndex(prefs.vizMeterBarPreset);

        return LayoutBuilder(
          builder: (context, constraints) {
            final effW = constraints.maxWidth / textScale;
            final headerShowsPreset = effW >= 580.0;
            final headerBar = _DockHeaderBar(
              brandWidget: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: state.masterEnabled
                          ? AppColors.accent
                          : AppColors.disabledText,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'COMPACT METERS',
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 9.0,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.4,
                      color: AppColors.enabledText,
                    ),
                  ),
                ],
              ),
              tabs: CompactMeterDockShell.tabs,
              activeTab: tab,
              onSelectTab: (i) {
                prefs.update(() => prefs.vizCompactDockTab = i);
              },
              trailingWidget: tab == 9
                  ? StudioPressable(
                      key: const ValueKey('compact_dock_preset_btn'),
                      onPressed: _cycleMeterBarPreset,
                      tooltip:
                          'Meter Bar Preset (${activePreset.name}). Click to cycle',
                      semanticLabel: 'Meter Bar Preset ${activePreset.name}',
                      focusBorderRadius: BorderRadius.circular(2.5),
                      builder: (_, hovered, _, _) => Container(
                        height: btnH,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: hovered
                              ? AppColors.surfaceElevated
                              : AppColors.recessedSurface,
                          borderRadius: BorderRadius.circular(2.5),
                          border: Border.all(
                            color: hovered
                                ? AppColors.hairlineHover
                                : AppColors.hairline,
                            width: 0.8,
                          ),
                        ),
                        child: LockedTextWidth(
                          sizerSamples: const ['Midnight ▾', 'Crimson ▾'],
                          style: const TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 9.0,
                            fontWeight: FontWeight.w700,
                          ),
                          child: Text(
                            '${activePreset.shortLabel} ▾',
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 9.0,
                              fontWeight: FontWeight.w700,
                              color: AppColors.accentText,
                            ),
                          ),
                        ),
                      ),
                    )
                  : (tickerEnabled
                        ? ValueListenableBuilder<SharedStats>(
                            valueListenable: state.statsNotifier,
                            builder: (_, stats, _) =>
                                _buildLufsReadout(state, stats),
                          )
                        : _buildLufsReadout(
                            state,
                            state.statsNotifier.value,
                          )),
              switchButtonKey: const ValueKey('dock_switch_to_strip'),
              switchTooltip: 'Switch to Studio Strip Dock',
              onSwitchDock: widget.onSwitchToStrip,
              onExpandStudio: widget.onExpandStudio,
              onMinimizeToTray: widget.onMinimizeToTray,
              settingsActive: _drawerOpen,
              onOpenQuickSettings: () => _setDrawerOpen(!_drawerOpen),
              repositionFlyout: _repositionFlyout,
              onOpenReposition: () => _showDockRepositionFlyout(
                context,
                _repositionFlyout,
                onRepositionTop: widget.onRepositionTop,
                onRepositionBottom: widget.onRepositionBottom,
                onMoveToDisplay: widget.onMoveToDisplay,
              ),
              backgroundColor: AppColors.panelBackground,
              borderColor: AppColors.hairline,
              accentColor: AppColors.accent,
            );

            final meterBody = Stack(
              children: [
                Positioned.fill(
                  child: tab == 9
                      ? ModularMeterBar(
                          showPresetChip: !headerShowsPreset,
                          settingsOpen: _drawerOpen,
                        )
                      : (tab == 1
                            ? const Padding(
                                padding: EdgeInsets.all(4),
                                child: MiniAnalyzer(expandPanes: true),
                              )
                            : RepaintBoundary(
                                child: tickerEnabled
                                    ? ValueListenableBuilder<SharedStats>(
                                        valueListenable: state.statsNotifier,
                                        builder: (_, stats, _) => _buildScope(
                                          state,
                                          prefs,
                                          stats,
                                          tab,
                                        ),
                                      )
                                    : _buildScope(
                                        state,
                                        prefs,
                                        state.statsNotifier.value,
                                        tab,
                                      ),
                              )),
                ),
                _DockHeaderBar.buildDockToastOverlay(context),
              ],
            );

            final double bodyH = max(56.0, constraints.maxHeight - 32.0);
            return Container(
              decoration: BoxDecoration(
                color: tab == 9 ? activePreset.background : AppColors.meterWell,
                border: Border.all(
                  color: AppColors.accent.withValues(alpha: 0.45),
                ),
              ),
              child: Column(
                children: [
                  headerBar,
                  if (_drawerOpen)
                    Expanded(
                      child: Column(
                        children: [
                          SizedBox(
                            height: min(116.0, max(50.0, bodyH * 0.36)),
                            child: meterBody,
                          ),
                          Expanded(
                            child: VisualizerSettingsDrawer(
                              modularMode: tab == 9,
                              singleVizMode: _singleVizModeForCompactTab(tab),
                              onClose: () => _setDrawerOpen(false),
                              trailingFooterAction: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  FlyoutTarget(
                                    controller: _footerRepositionFlyout,
                                    child: StudioPressable(
                                      key: const ValueKey(
                                        'drawer_reposition_btn',
                                      ),
                                      onPressed: () => _showDockRepositionFlyout(
                                        context,
                                        _footerRepositionFlyout,
                                        onRepositionTop: widget.onRepositionTop,
                                        onRepositionBottom:
                                            widget.onRepositionBottom,
                                        onMoveToDisplay: widget.onMoveToDisplay,
                                      ),
                                      semanticLabel: 'Reposition Dock',
                                      focusBorderRadius:
                                          BorderRadius.circular(2.5),
                                      builder: (_, hovered, _, _) => Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 3.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: hovered
                                              ? AppColors.surfaceHover
                                              : AppColors.surfaceElevated,
                                          borderRadius:
                                              BorderRadius.circular(2.5),
                                          border: Border.all(
                                            color: AppColors.hairline,
                                            width: 0.8,
                                          ),
                                        ),
                                        child: Text(
                                          'Reposition ▾',
                                          style: TextStyle(
                                            fontFamily: 'Consolas',
                                            fontSize: 9.2,
                                            color: AppColors.enabledText,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  StudioPressable(
                                    onPressed: () => unawaited(
                                      StudioMeterNativeService.instance
                                          .openLastRecordingFolder(
                                        customFolder: prefs.vizRecordingFolder,
                                      ),
                                    ),
                                    semanticLabel: 'Open Recordings Folder',
                                    focusBorderRadius:
                                        BorderRadius.circular(2.5),
                                    builder: (_, hovered, _, _) => Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 3.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: hovered
                                            ? AppColors.surfaceHover
                                            : AppColors.surfaceElevated,
                                        borderRadius:
                                            BorderRadius.circular(2.5),
                                        border: Border.all(
                                          color: AppColors.hairline,
                                          width: 0.8,
                                        ),
                                      ),
                                      child: Text(
                                        'Recordings',
                                        style: TextStyle(
                                          fontFamily: 'Consolas',
                                          fontSize: 9.2,
                                          color: AppColors.subtitleText,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    Expanded(child: meterBody),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildLufsReadout(ViperState state, SharedStats stats) {
    final live = state.effectiveMasterEnabled && state.apoProcessing;
    final rawLufs = live && stats.lufsMomentary.isFinite
        ? stats.lufsMomentary.clamp(-70.0, 12.0)
        : -70.0;
    return LockedTextWidth(
      sizerSamples: const ['-70.0 LUFS', '-∞ LUFS'],
      alignment: Alignment.centerRight,
      style: const TextStyle(
        fontFamily: 'Consolas',
        fontSize: 9.5,
        fontWeight: FontWeight.w700,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
      child: Text(
        '${rawLufs <= -69.5 ? "-∞" : rawLufs.toStringAsFixed(1)} LUFS',
        maxLines: 1,
        softWrap: false,
        style: TextStyle(
          fontFamily: 'Consolas',
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          fontFeatures: const [FontFeature.tabularFigures()],
          color: AppColors.subtitleText,
        ),
      ),
    );
  }

  Widget _buildScope(
    ViperState state,
    VisualizerPrefs prefs,
    SharedStats stats,
    int tab,
  ) {
    final active = state.effectiveMasterEnabled && state.apoProcessing;
    final sr = state.apoSampleRate >= 8000
        ? state.apoSampleRate.toDouble()
        : 48000.0;
    final limFrac = (state.active.out.limiter / 100.0).clamp(0.01, 1.0);
    final ceilDb = 20.0 * log(limFrac) / ln10;
    final leftToRight = prefs.scrollDirection == 'Left-to-Right';
    _ingest(stats, active, tab, prefs);

    switch (tab) {
      case 2:
        final waveStyle = prefs.waveStyle == 'Dual-Lane Stereo'
            ? 'Dual-Lane Spectral'
            : prefs.waveStyle;
        return MeterHoverOverlay(
          kind: MeterHoverKind.waveform,
          compact: true,
          waveHistory: _waveHistory,
          maxWaveSlices: _maxWaveSlices,
          waveSpeed: prefs.waveSpeed,
          leftToRight: leftToRight,
          dualLaneWave: prefs.waveChannel2 != 'Off' &&
              waveStyle == 'Dual-Lane Spectral',
          child: CustomPaint(
            painter: WaveformPainter(
              history: _waveHistory,
              maxSlices: _maxWaveSlices,
              style: waveStyle,
              colorMode: prefs.waveColorMode,
              staticColor: prefs.waveStaticColor,
              channel: prefs.waveChannel,
              channel1: prefs.waveChannel1,
              channel2: prefs.waveChannel2,
              loopMode: prefs.waveLoopMode,
              sweepIndex: _waveSweepIdx,
              showPeakHistory: prefs.waveShowPeakHistory,
              leftToRight: leftToRight,
              colorMap: prefs.vizColorMap,
              historyMode: prefs.waveHistoryMode,
              speed: prefs.waveSpeed,
            ),
            size: Size.infinite,
          ),
        );
      case 3:
        return MeterHoverOverlay(
          kind: MeterHoverKind.spectrogram,
          compact: true,
          fftScale: prefs.vizSpectrogramScale,
          sampleRate: sr,
          fftSize: prefs.spectrumFftSize,
          spectrogramOrientation: prefs.vizSpectrogramOrientation,
          spectrogramSpeed: prefs.vizSpectrogramSpeed,
          spectrogramMaxRows: _maxSpectrogramHistory,
          spectrogramShowFreqOverlay: prefs.vizSpectrogramFreqOverlay,
          spectrogramShowPianoOverlay: prefs.vizSpectrogramPianoOverlay,
          leftToRight: leftToRight,
          child: CustomPaint(
            painter: SpectrogramPainter(
              history: _spectrogramHistory,
              maxHistory: _maxSpectrogramHistory,
              palette: prefs.vizColorMap,
              scale: prefs.vizSpectrogramScale,
              mode: prefs.vizSpectrogramMode,
              orientation: prefs.vizSpectrogramOrientation,
              loopMode: prefs.vizSpectrogramLoopMode,
              sweepIndex: _spectrogramSweepIdx,
              leftToRight: leftToRight,
              tiltDbPerOct: prefs.vizSpectrogramTilt,
              showFreqOverlay: prefs.vizSpectrogramFreqOverlay,
              showPianoOverlay: prefs.vizSpectrogramPianoOverlay,
              sampleRate: sr,
              fade: prefs.vizSpectrogramFade,
              speed: prefs.vizSpectrogramSpeed,
            ),
            size: Size.infinite,
          ),
        );
      case 4:
        return CustomPaint(
          painter: StereometerPainter(
            trail: _stereoTrail,
            displayMode: prefs.stereoDisplayMode,
            colorMode: prefs.stereoColorMode,
            correlationMode: prefs.stereoCorrelationMode,
            staticColor: prefs.stereoStaticColor,
            corrOverall: active && stats.corrOverall.isFinite
                ? stats.corrOverall
                : 0.0,
            corrLow: active && stats.corrLow.isFinite ? stats.corrLow : 0.0,
            corrMid: active && stats.corrMid.isFinite ? stats.corrMid : 0.0,
            corrHigh: active && stats.corrHigh.isFinite ? stats.corrHigh : 0.0,
            showCorrelation: prefs.stereoCorrelationMode != 'Off',
            pointSize: prefs.stereoPointSize,
            normalize: prefs.stereoNormalize,
            showGuides: prefs.stereoShowGuides,
          ),
          size: Size.infinite,
        );
      case 5:
        final rawL = active
            ? (stats.waveformL.isNotEmpty ? stats.waveformL : stats.stereoL)
            : const <double>[];
        final rawR = active
            ? (stats.waveformR.isNotEmpty ? stats.waveformR : stats.stereoR)
            : const <double>[];
        if (_oscBufL.length != rawL.length) _oscBufL = Float32List(rawL.length);
        if (_oscBufR.length != rawR.length) _oscBufR = Float32List(rawR.length);
        for (int i = 0; i < rawL.length; i++) {
          _oscBufL[i] = _safeSample(rawL[i]);
        }
        for (int i = 0; i < rawR.length; i++) {
          _oscBufR[i] = _safeSample(rawR[i]);
        }
        return CustomPaint(
          painter: OscilloscopePainter(
            waveL: _oscBufL,
            waveR: _oscBufR,
            style: prefs.vizOscStyle,
            color: prefs.vizOscColor,
            followPitch: prefs.vizOscFollowPitch,
            cycleMode: prefs.vizOscCycle,
          ),
          size: Size.infinite,
        );
      case 6:
        // Use Peak + RMS vertical bar style by default inside Compact Meter Dock
        final vuStyle = prefs.vuStyle == 'Broadcast Level Meter'
            ? 'Peak + RMS'
            : prefs.vuStyle;
        final pkL = active ? _safePos(stats.outputPeakL) : 0.0;
        final pkR = active ? _safePos(stats.outputPeakR) : 0.0;
        final double pkDbL = VizMath.ampToDb(pkL, floorDb: -96.0) + prefs.vuCalDb;
        final double pkDbR = VizMath.ampToDb(pkR, floorDb: -96.0) + prefs.vuCalDb;
        final double stLufs = stats.lufsShortTerm.isFinite ? stats.lufsShortTerm : -70.0;
        final double mLufs = stats.lufsMomentary.isFinite ? stats.lufsMomentary : -70.0;
        return CustomPaint(
          painter: VuMeterPainter(
            style: vuStyle,
            dialStyle: prefs.vuDialStyle,
            colorTheme: prefs.vuColorTheme,
            customColor: prefs.vuCustomColor,
            channel: prefs.vuChannel,
            calDb: prefs.vuCalDb,
            peakL: pkL,
            peakR: pkR,
            rmsL: active ? _safePos(stats.outputRmsL) : 0.0,
            rmsR: active ? _safePos(stats.outputRmsR) : 0.0,
            peakHoldL: _holdL,
            peakHoldR: _holdR,
            needleDbL: _vuNeedleL,
            needleDbR: _vuNeedleR,
            clipL: pkDbL >= prefs.vuClipThresholdDb,
            clipR: pkDbR >= prefs.vuClipThresholdDb,
            peakWarnL: pkDbL >= prefs.vuPeakThresholdDb,
            peakWarnR: pkDbR >= prefs.vuPeakThresholdDb,
            showPeakIndicator: prefs.vuShowPeakIndicator,
            showClipIndicator: prefs.vuShowClipIndicator,
            lufsDb: active ? (stLufs > -68.5 ? stLufs : mLufs) : -70.0,
          ),
          size: Size.infinite,
        );
      case 7:
        return CustomPaint(
          painter: DeltaTransferPainter(
            preBands: _smoothPreBands,
            postBands: _smoothBands,
            sampleRate: sr,
          ),
          size: Size.infinite,
        );
      case 8:
        return CustomPaint(
          painter: LimiterScopePainter(
            history: _limiterHistory,
            maxSlices: _maxLimiterSlices,
            ceilingDb: ceilDb,
            leftToRight: leftToRight,
            accentColor: AppColors.accent,
          ),
          size: Size.infinite,
        );
      case 10:
        final curLoud = _loudnessHistory.isEmpty ? -70.0 : _loudnessHistory.last;
        final pkL = active ? _safePos(stats.outputPeakL) : 0.0;
        final pkR = active ? _safePos(stats.outputPeakR) : 0.0;
        return CustomPaint(
          painter: LoudnessPainter(
            historyDb: _loudnessHistory,
            maxHistory: 120,
            currentValue: curLoud,
            shortTermLufs: active && stats.lufsShortTerm.isFinite
                ? stats.lufsShortTerm
                : -70.0,
            momentaryLufs: active && stats.lufsMomentary.isFinite
                ? stats.lufsMomentary
                : -70.0,
            truePeakDb: VizMath.ampToDb(max(pkL, pkR), floorDb: -70.0),
            peakL: pkL,
            peakR: pkR,
            mode: prefs.vizLoudnessMode,
            style: prefs.vizLoudnessStyle,
            accentColor: AppColors.accent,
          ),
          size: Size.infinite,
        );
      case 0:
      default:
        final bool dualSpec = prefs.spectrumChannel == 'Left / Right' ||
            prefs.spectrumChannel == 'Mid / Side';
        final List<double>? targetCurve =
            (!prefs.spectrumShowTargetCurve ||
                    prefs.spectrumTargetTrack == 'None')
                ? null
                : (prefs.spectrumTargetTrack == 'Custom File'
                      ? StudioMeterNativeService.instance.targetCurve
                      : VizMath.builtInTargetCurve(prefs.spectrumTargetTrack));
        return MeterHoverOverlay(
          kind: MeterHoverKind.spectrum,
          enabled: prefs.spectrumHudMode != 'Off',
          compact: false,
          fftScale: prefs.spectrumFftScale,
          sampleRate: sr,
          fftSize: prefs.spectrumFftSize,
          spectrumMinDb: prefs.spectrumMinDb,
          spectrumMaxDb: prefs.spectrumMaxDb,
          spectrumPlotTop: 4.0,
          child: CustomPaint(
            painter: SpectrumPainter(
              bands: _smoothBands,
              peaks: _smoothPeaks,
              secondaryBands: dualSpec ? _smoothSecondaryBands : null,
              targetCurve: targetCurve,
              style: prefs.spectrumStyle,
              colorMode: prefs.spectrumColorMode,
              staticColor: prefs.spectrumColor,
              drawingMode: prefs.spectrumDrawingMode,
              fftSize: prefs.spectrumFftSize,
              fftScale: prefs.spectrumFftScale,
              showPeakHud: false,
              showPeakHold: prefs.spectrumShowPeakHold,
              sampleRate: sr,
              peakFreqHz: 0.0,
              peakDb: -96.0,
              peakNormX: 0.0,
              peakNote: '--',
              hasActivePeak: false,
              showSlopeLine: prefs.spectrumShowSlopeLine,
              tiltDbPerOct: prefs.spectrumTiltDb,
              minDb: prefs.spectrumMinDb,
              maxDb: prefs.spectrumMaxDb,
              colorMap: prefs.vizColorMap,
              freqLinesMode: prefs.spectrumFreqLinesMode,
              hudMode: prefs.spectrumHudMode,
              thresholdEnabled: prefs.spectrumThresholdEnabled,
              thresholdDb: prefs.spectrumThresholdDb,
              threshFollowsSlope: prefs.spectrumThreshFollowsSlope,
              showTargetCurve: prefs.spectrumShowTargetCurve,
              targetOffsetDb: prefs.spectrumTargetOffsetDb,
              targetSpreadDb: prefs.spectrumTargetSpreadDb,
            ),
            size: Size.infinite,
          ),
        );
    }
  }
}

/// Dedicated Always-on-Top Pop-Out **Studio Strip Dock** (pure-black `#000000`
/// 6-panel mastering strip + individual focused panel views).
class StudioStripDockShell extends StatefulWidget {
  static const List<String> tabs = [
    '6-Panel',
    'Mid+Side',
    'Tonal',
    'Spec',
    'Scope',
    'Imager',
  ];

  static const List<StudioStripPanel?> _panelForTab = [
    null,
    StudioStripPanel.midSideWave,
    StudioStripPanel.tonalBalance,
    StudioStripPanel.spectrogram,
    StudioStripPanel.shortTermWave,
    StudioStripPanel.imager,
  ];

  final Future<void> Function() onExpandStudio;
  final Future<void> Function()? onSwitchToCompact;
  final Future<void> Function()? onMinimizeToTray;
  final bool? settingsDrawerOpen;
  final Future<void> Function(bool open)? onToggleSettingsDrawer;
  final Future<void> Function()? onRepositionTop;
  final Future<void> Function()? onRepositionBottom;
  final Future<void> Function(DisplayMonitorInfo monitor)? onMoveToDisplay;

  const StudioStripDockShell({
    super.key,
    required this.onExpandStudio,
    this.onSwitchToCompact,
    this.onMinimizeToTray,
    this.settingsDrawerOpen,
    this.onToggleSettingsDrawer,
    this.onRepositionTop,
    this.onRepositionBottom,
    this.onMoveToDisplay,
  });

  @override
  State<StudioStripDockShell> createState() => _StudioStripDockShellState();
}

class _StudioStripDockShellState extends State<StudioStripDockShell> {
  final FlyoutController _repositionFlyout = FlyoutController();
  final FlyoutController _footerRepositionFlyout = FlyoutController();
  bool _localDrawerOpen = false;

  bool get _drawerOpen => widget.settingsDrawerOpen ?? _localDrawerOpen;

  void _setDrawerOpen(bool open) {
    if (widget.onToggleSettingsDrawer != null) {
      unawaited(widget.onToggleSettingsDrawer!(open));
    } else if (_localDrawerOpen != open) {
      setState(() => _localDrawerOpen = open);
    }
  }

  @override
  void dispose() {
    _repositionFlyout.dispose();
    _footerRepositionFlyout.dispose();
    super.dispose();
  }

  void _cycleGenre() {
    final prefs = VisualizerPrefs.instance;
    final list = StudioTonalGenre.presets;
    final curIdx = list.indexWhere((g) => g.name == prefs.vizStripGenre);
    final next = list[(curIdx + 1) % list.length];
    prefs.update(() => prefs.vizStripGenre = next.name);
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final masterOn = context.select<ViperState, bool>((v) => v.masterEnabled);
    final textScaler = MediaQuery.textScalerOf(context);
    final textScale = (textScaler.scale(14.0) / 14.0).clamp(1.0, 2.5);
    final btnH = max(19.0, textScaler.scale(11.0) + 8.0);

    return ListenableBuilder(
      listenable: Listenable.merge([
        VisualizerPrefs.instance,
        StudioMeterNativeService.instance,
      ]),
      builder: (context, _) {
        final prefs = VisualizerPrefs.instance;
        final tab = prefs.vizStripDockTab.clamp(
          0,
          StudioStripDockShell.tabs.length - 1,
        );
        final genreName = StudioTonalGenre.byName(prefs.vizStripGenre).name;

        return LayoutBuilder(
          builder: (context, constraints) {
            final effW = constraints.maxWidth / textScale;
            // Suppress duplicate in-panel genre chip when header genre button is shown
            final headerShowsGenre = effW >= 580.0;
            final headerBar = _DockHeaderBar(
              brandWidget: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Opacity(
                    opacity: masterOn ? 1.0 : 0.35,
                    child: const StudioRadialEmblem(size: 12),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'STUDIO STRIP',
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 9.0,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.4,
                      color: masterOn
                          ? const Color(0xFFE5E7EB)
                          : AppColors.disabledText,
                    ),
                  ),
                ],
              ),
              tabs: StudioStripDockShell.tabs,
              activeTab: tab,
              onSelectTab: (i) {
                prefs.update(() => prefs.vizStripDockTab = i);
              },
              trailingWidget: StudioPressable(
                key: const ValueKey('strip_dock_genre_btn'),
                onPressed: _cycleGenre,
                tooltip:
                    'Tonal Balance target genre ($genreName). Click to cycle',
                semanticLabel: 'Tonal Balance target genre $genreName',
                focusBorderRadius: BorderRadius.circular(2.5),
                builder: (_, hovered, _, _) => Container(
                  height: btnH,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: hovered
                        ? const Color(0xFF1F232C)
                        : const Color(0xFF121318),
                    borderRadius: BorderRadius.circular(2.5),
                    border: Border.all(
                      color: const Color(0xFF3E4452),
                      width: 0.8,
                    ),
                  ),
                  child: LockedTextWidth(
                    sizerSamples: const ['Classical ▾', 'Hip-Hop ▾'],
                    style: const TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 9.0,
                      fontWeight: FontWeight.w700,
                    ),
                    child: Text(
                      '$genreName ▾',
                      maxLines: 1,
                      softWrap: false,
                      style: const TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 9.0,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFFD1D5DB),
                      ),
                    ),
                  ),
                ),
              ),
              switchButtonKey: const ValueKey('dock_switch_to_compact'),
              switchTooltip: 'Switch to Compact Meter Dock',
              onSwitchDock: widget.onSwitchToCompact,
              onExpandStudio: widget.onExpandStudio,
              onMinimizeToTray: widget.onMinimizeToTray,
              settingsActive: _drawerOpen,
              onOpenQuickSettings: () => _setDrawerOpen(!_drawerOpen),
              repositionFlyout: _repositionFlyout,
              onOpenReposition: () => _showDockRepositionFlyout(
                context,
                _repositionFlyout,
                onRepositionTop: widget.onRepositionTop,
                onRepositionBottom: widget.onRepositionBottom,
                onMoveToDisplay: widget.onMoveToDisplay,
              ),
              backgroundColor: const Color(0xFF08090C),
              borderColor: const Color(0xFF23262E),
              accentColor: const Color(0xFF38BDF8),
            );

            final stripBody = Stack(
              children: [
                Positioned.fill(
                  child: StudioStripMeterDock(
                    singlePanel: StudioStripDockShell._panelForTab[tab],
                    showGenreChip: !headerShowsGenre,
                  ),
                ),
                _DockHeaderBar.buildDockToastOverlay(context),
              ],
            );

            final double bodyH = max(56.0, constraints.maxHeight - 32.0);
            return Container(
              decoration: BoxDecoration(
                color: const Color(0xFF000000),
                border: Border.all(color: const Color(0xFF3E4452)),
              ),
              child: Column(
                children: [
                  headerBar,
                  if (_drawerOpen)
                    Expanded(
                      child: Column(
                        children: [
                          SizedBox(
                            height: min(116.0, max(50.0, bodyH * 0.38)),
                            child: stripBody,
                          ),
                          Expanded(
                            child: VisualizerSettingsDrawer(
                              modularMode: false,
                              singleVizMode: 10,
                              onClose: () => _setDrawerOpen(false),
                              trailingFooterAction: FlyoutTarget(
                                controller: _footerRepositionFlyout,
                                child: StudioPressable(
                                  key: const ValueKey(
                                    'strip_drawer_reposition_btn',
                                  ),
                                  onPressed: () => _showDockRepositionFlyout(
                                    context,
                                    _footerRepositionFlyout,
                                    onRepositionTop: widget.onRepositionTop,
                                    onRepositionBottom:
                                        widget.onRepositionBottom,
                                    onMoveToDisplay: widget.onMoveToDisplay,
                                  ),
                                  semanticLabel: 'Reposition Dock',
                                  focusBorderRadius:
                                      BorderRadius.circular(2.5),
                                  builder: (_, hovered, _, _) => Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 3.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: hovered
                                          ? AppColors.surfaceHover
                                          : AppColors.surfaceElevated,
                                      borderRadius:
                                          BorderRadius.circular(2.5),
                                      border: Border.all(
                                        color: AppColors.hairline,
                                        width: 0.8,
                                      ),
                                    ),
                                    child: Text(
                                      'Reposition ▾',
                                      style: TextStyle(
                                        fontFamily: 'Consolas',
                                        fontSize: 9.2,
                                        color: AppColors.enabledText,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    Expanded(child: stripBody),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
