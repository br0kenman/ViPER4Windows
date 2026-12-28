import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/db_format.dart';
import 'package:viper4windows/utils/folder_launcher.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/wired_status_card.dart';

/// Top workstation command bar with keyboard-accessible navigation, preset
/// stepping, A/B comparison, momentary HOLD DRY audition, loudness-matched
/// bypass, HP/SPK routing, Studio Data Folders, and Master DSP bypass.
class StudioHeader extends StatefulWidget {
  final bool sidebarCollapsed;
  final VoidCallback onToggleSidebar;
  final bool meterBridgeVisible;
  final VoidCallback onToggleMeterBridge;
  final VoidCallback onOpenPresets;
  final VoidCallback onOpenDriver;

  const StudioHeader({
    super.key,
    required this.sidebarCollapsed,
    required this.onToggleSidebar,
    required this.meterBridgeVisible,
    required this.onToggleMeterBridge,
    required this.onOpenPresets,
    required this.onOpenDriver,
  });

  @override
  State<StudioHeader> createState() => _StudioHeaderState();
}

class _StudioHeaderState extends State<StudioHeader> {
  final FlyoutController _foldersFlyout = FlyoutController();

  @override
  void dispose() {
    _foldersFlyout.dispose();
    super.dispose();
  }

  void _openFoldersFlyout(ViperState state) {
    final fm = state.fileManager;
    final items =
        <({String key, String label, String folder, int? count, String path})>[
          (
            key: 'folder_item_root',
            label: 'ViPER4Windows Root',
            folder: 'AppData\\ViPER4Windows',
            count: null,
            path: fm.baseDirectoryPath,
          ),
          (
            key: 'folder_item_kernel',
            label: 'Convolver IR',
            folder: 'Kernel',
            count: state.kernelFiles.length,
            path: fm.directoryPath(ProfileFileType.kernel),
          ),
          (
            key: 'folder_item_ddc',
            label: 'ViPER-DDC',
            folder: 'DDC',
            count: state.ddcFiles.length,
            path: fm.directoryPath(ProfileFileType.ddc),
          ),
          (
            key: 'folder_item_liveprog',
            label: 'Liveprog EEL2',
            folder: 'Liveprog',
            count: state.liveprogFiles.length,
            path: fm.directoryPath(ProfileFileType.liveprog),
          ),
          (
            key: 'folder_item_preset',
            label: 'Presets',
            folder: 'Preset',
            count: state.presetFiles.length,
            path: fm.directoryPath(ProfileFileType.preset),
          ),
          (
            key: 'folder_item_eqPreset',
            label: 'EQ Presets',
            folder: 'EQPreset',
            count: state.eqPresetFiles.length,
            path: fm.directoryPath(ProfileFileType.eqPreset),
          ),
          (
            key: 'folder_item_dsPreset',
            label: 'Dynamic System',
            folder: 'DynSysPreset',
            count: state.dsPresetFiles.length,
            path: fm.directoryPath(ProfileFileType.dsPreset),
          ),
        ];

    _foldersFlyout.showFlyout<void>(
      placementMode: FlyoutPlacementMode.bottomRight,
      builder: (flyoutCtx) {
        return FlyoutContent(
          padding: const EdgeInsets.all(8),
          color: AppColors.panelBackground,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(3),
            side: BorderSide(color: AppColors.hairlineHover),
          ),
          constraints: const BoxConstraints(maxWidth: 310, maxHeight: 340),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'STUDIO DATA FOLDERS',
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.7,
                          color: AppColors.accentText,
                        ),
                      ),
                      if (fm.baseDirectoryPath.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          fm.baseDirectoryPath,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 9.5,
                            color: AppColors.subtitleText,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Container(height: 1, color: AppColors.hairline),
                const SizedBox(height: 4),
                for (final item in items)
                  HoverButton(
                    key: ValueKey(item.key),
                    onPressed: item.path.isEmpty
                        ? null
                        : () {
                            Flyout.of(flyoutCtx).close();
                            FolderLauncher.openDirectory(item.path);
                          },
                    builder: (ctx, states) => Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: states.isHovered
                            ? AppColors.accent.withValues(alpha: 0.14)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(2.5),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            FluentIcons.folder_open,
                            size: 12,
                            color: item.path.isEmpty
                                ? AppColors.disabledText
                                : AppColors.accentSoft,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: item.path.isEmpty
                                        ? AppColors.disabledText
                                        : AppColors.enabledText,
                                  ),
                                ),
                                Text(
                                  item.folder,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontFamily: 'Consolas',
                                    fontSize: 9.5,
                                    color: AppColors.subtitleText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (item.count != null)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.recessedSurface,
                                borderRadius: BorderRadius.circular(2.5),
                                border: Border.all(color: AppColors.hairline),
                              ),
                              child: Text(
                                '${item.count}',
                                style: TextStyle(
                                  fontFamily: 'Consolas',
                                  fontSize: 9.5,
                                  color: AppColors.subtitleText,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final state = context.watch<ViperState>();
    final l = S.of(context)!;

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final textScale = (MediaQuery.textScalerOf(context).scale(14.0) / 14.0)
            .clamp(1.0, 2.5);
        // Normalize breakpoints by textScale so 125%-150% DPI stays intact.
        final effW = w / textScale;
        final isTight = effW < 960;
        final isCompact = effW < 1160;
        final showPipelineBadge = effW >= 1220;
        final showPipelineLivePeak = effW >= 1360;
        final barHeight = (44.0 + (textScale - 1.0) * 10.0).clamp(44.0, 58.0);

        return Container(
          height: barHeight,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: AppColors.noGradients ? AppColors.panelBackground : null,
            gradient: AppColors.noGradients
                ? null
                : LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [AppColors.surfaceElevated, AppColors.panelBackground],
                  ),
            border: Border(bottom: BorderSide(color: AppColors.hairline)),
          ),
          child: Row(
            children: [
              _headerIconBtn(
                key: const ValueKey('header_sidebar_toggle'),
                icon: widget.sidebarCollapsed
                    ? FluentIcons.open_pane
                    : FluentIcons.close_pane,
                tooltip: widget.sidebarCollapsed
                    ? 'Expand Navigation Sidebar'
                    : 'Collapse Navigation Sidebar',
                active: false,
                onTap: widget.onToggleSidebar,
              ),
              const SizedBox(width: 8),
              _buildBrandAndStatus(
                state,
                l,
                showSampleRate: !isTight && !showPipelineBadge,
              ),
              if (showPipelineBadge) ...[
                const SizedBox(width: 8),
                AudioPipelineHeaderBadge(
                  onTap: widget.onOpenDriver,
                  showLivePeak: showPipelineLivePeak,
                ),
              ],

              const SizedBox(width: 8),
              _vRule(),
              const SizedBox(width: 8),

              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _buildPresetNavigator(state, isTight, isCompact),
                        const SizedBox(width: 6),
                        _buildAbCompare(state, isTight),
                        const SizedBox(width: 6),
                        _buildHoldDry(state, isTight),
                        const SizedBox(width: 4),
                        _buildLufsMatch(state),
                      ],
                    ),
                  ),
                ),
              ),

              if (state.eqSoloBandIndex >= 0) ...[
                const SizedBox(width: 6),
                _buildFlagPill(
                  key: const ValueKey('header_eq_solo_flag'),
                  label: isTight
                      ? 'B${state.eqSoloBandIndex + 1} ×'
                      : 'SOLO B${state.eqSoloBandIndex + 1} ×',
                  color: AppColors.warning,
                  tooltip:
                      'Parametric EQ Band ${state.eqSoloBandIndex + 1} Solo active. Click to release',
                  onTap: () => state.setEqSoloBand(-1),
                ),
              ],
              if (state.signalGenMode != 0) ...[
                const SizedBox(width: 6),
                _buildFlagPill(
                  key: const ValueKey('header_sig_gen_flag'),
                  label: isTight ? 'GEN ×' : 'GEN LIVE ×',
                  color: AppColors.danger,
                  tooltip:
                      'Reference Signal Generator is running. Click to stop',
                  onTap: () => state.setSignalGenerator(mode: 0),
                ),
              ],

              const SizedBox(width: 8),
              _vRule(),
              const SizedBox(width: 8),

              _buildFxModeToggle(state, l, isCompact),
              const SizedBox(width: 6),
              FlyoutTarget(
                controller: _foldersFlyout,
                child: _headerIconBtn(
                  key: const ValueKey('header_data_folders_btn'),
                  icon: FluentIcons.folder_open,
                  tooltip:
                      'Open Studio Data Folders (Convolver, DDC, Liveprog, Presets)',
                  active: false,
                  onTap: () => _openFoldersFlyout(state),
                ),
              ),
              const SizedBox(width: 6),
              _headerIconBtn(
                key: const ValueKey('header_meter_bridge_toggle'),
                icon: FluentIcons.equalizer,
                tooltip: widget.meterBridgeVisible
                    ? 'Hide Master Meter Bridge'
                    : 'Show Master Meter Bridge',
                active: widget.meterBridgeVisible,
                onTap: widget.onToggleMeterBridge,
              ),
              const SizedBox(width: 6),
              _buildMasterPowerButton(state, l, isTight),
            ],
          ),
        );
      },
    );
  }

  Widget _buildBrandAndStatus(
    ViperState state,
    S l, {
    required bool showSampleRate,
  }) {
    final Color ledColor;
    final String statusTip;
    if (state.apoConnected && state.apoProcessing) {
      ledColor = AppColors.meterGreen;
      statusTip = l.statusApoActive(state.apoSampleRate);
    } else if (state.apoConnected) {
      ledColor = AppColors.meterAmber;
      statusTip = l.statusApoIdle;
    } else {
      ledColor = AppColors.meterRed;
      statusTip = l.statusApoNotFound;
    }

    final srLabel = state.apoSampleRate >= 1000
        ? '${(state.apoSampleRate / 1000.0).toStringAsFixed(state.apoSampleRate % 1000 == 0 ? 0 : 1)}k'
        : 'IDLE';

    return StudioPressable(
      key: const ValueKey('header_driver_trigger'),
      onPressed: widget.onOpenDriver,
      tooltip: '$statusTip. Click for Driver and APO Status',
      semanticLabel: 'ViPER APO Status $srLabel',
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, pressed, _) => Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: pressed || hovered
              ? AppColors.surfaceElevated
              : AppColors.recessedSurface,
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: hovered ? AppColors.hairlineHover : AppColors.hairline,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: ledColor,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              'ViPER',
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.7,
                color: AppColors.enabledText,
              ),
            ),
            if (showSampleRate) ...[
              const SizedBox(width: 5),
              LockedTextWidth(
                key: const ValueKey('header_driver_sr_fallback'),
                sizerSamples: const ['192.0k', 'IDLE'],
                alignment: Alignment.centerRight,
                style: const TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 9.5,
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
                child: Text(
                  srLabel,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.subtitleText,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPresetNavigator(ViperState state, bool isTight, bool isCompact) {
    final hasPresets = state.presetFiles.isNotEmpty;
    final label = state.activePresetName.isNotEmpty
        ? state.activePresetName
        : 'Default Session';
    final double nameMaxW = isTight ? 102.0 : (isCompact ? 142.0 : 196.0);

    return Container(
      height: 28,
      decoration: BoxDecoration(
        color: AppColors.recessedSurface,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _presetStepBtn(
            key: const ValueKey('header_preset_prev'),
            icon: FluentIcons.chevron_left,
            enabled: hasPresets,
            tooltip: 'Previous Preset',
            onTap: () => state.stepPreset(-1),
          ),
          Container(width: 1, height: 16, color: AppColors.divider),
          StudioPressable(
            key: const ValueKey('header_preset_label'),
            onPressed: widget.onOpenPresets,
            tooltip: 'Active Preset: $label. Click to open Preset Manager',
            semanticLabel: 'Active Preset $label',
            focusBorderRadius: BorderRadius.circular(2),
            builder: (_, hovered, _, _) => Container(
              width: nameMaxW,
              height: 26,
              alignment: Alignment.center,
              color: hovered
                  ? AppColors.surfaceElevated.withValues(alpha: 0.7)
                  : Colors.transparent,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: state.activePresetName.isNotEmpty
                      ? AppColors.enabledText
                      : AppColors.subtitleText,
                ),
              ),
            ),
          ),
          Container(width: 1, height: 16, color: AppColors.divider),
          _presetStepBtn(
            key: const ValueKey('header_preset_next'),
            icon: FluentIcons.chevron_right,
            enabled: hasPresets,
            tooltip: 'Next Preset',
            onTap: () => state.stepPreset(1),
          ),
        ],
      ),
    );
  }

  Widget _presetStepBtn({
    required Key key,
    required IconData icon,
    required bool enabled,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return StudioPressable(
      key: key,
      onPressed: enabled ? onTap : null,
      tooltip: tooltip,
      semanticLabel: tooltip,
      focusBorderRadius: BorderRadius.circular(2),
      builder: (_, hovered, _, _) => Container(
        width: 22,
        height: 26,
        alignment: Alignment.center,
        color: enabled && hovered
            ? AppColors.surfaceElevated
            : Colors.transparent,
        child: Icon(
          icon,
          size: 9.5,
          color: enabled ? AppColors.subtitleText : AppColors.disabledText,
        ),
      ),
    );
  }

  Widget _buildAbCompare(ViperState state, bool isTight) {
    final isB = state.abActiveIsB;
    return Container(
      height: 28,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: AppColors.recessedSurface,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _segChip(
            key: const ValueKey('header_ab_a'),
            label: 'A',
            active: !isB,
            activeColor: AppColors.accent,
            tooltip: 'Switch to DSP Compare Slot A',
            onTap: () => state.switchAbSlot(0),
          ),
          const SizedBox(width: 2),
          _segChip(
            key: const ValueKey('header_ab_b'),
            label: 'B',
            active: isB,
            activeColor: AppColors.accentSoft,
            tooltip: 'Switch to DSP Compare Slot B',
            onTap: () => state.switchAbSlot(1),
          ),
          if (!isTight) ...[
            const SizedBox(width: 2),
            StudioPressable(
              key: const ValueKey('header_ab_copy'),
              onPressed: state.copyActiveToOtherAbSlot,
              tooltip: isB
                  ? 'Copy Slot B settings into Slot A'
                  : 'Copy Slot A settings into Slot B',
              semanticLabel: isB ? 'Copy Slot B to Slot A' : 'Copy Slot A to Slot B',
              focusBorderRadius: BorderRadius.circular(2),
              builder: (_, hovered, pressed, _) => Container(
                height: 22,
                padding: const EdgeInsets.symmetric(horizontal: 5),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: pressed || hovered
                      ? AppColors.buttonActive
                      : AppColors.buttonNormal,
                  borderRadius: BorderRadius.circular(2),
                ),
                child: LockedTextWidth(
                  sizerSamples: const ['A→B', 'B→A'],
                  style: const TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                  ),
                  child: Text(
                    isB ? 'B→A' : 'A→B',
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      color: AppColors.subtitleText,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHoldDry(ViperState state, bool isTight) {
    final dry = state.tempBypass;
    return StudioHoldButton(
      key: const ValueKey('header_hold_dry'),
      active: dry,
      onHoldChanged: state.setTempBypass,
      tooltip: 'Press and hold to momentarily audition dry unprocessed audio',
      semanticLabel: dry ? 'Dry audio active' : 'Hold Dry bypass',
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, _) => Container(
        height: 28,
        padding: EdgeInsets.symmetric(horizontal: isTight ? 7 : 9),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: dry
              ? AppColors.warning.withValues(alpha: 0.20)
              : (hovered
                    ? AppColors.surfaceElevated
                    : AppColors.recessedSurface),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: dry
                ? AppColors.warning
                : (hovered ? AppColors.hairlineHover : AppColors.hairline),
          ),
        ),
        child: LockedTextWidth(
          sizerSamples: isTight ? const ['DRY'] : const ['HOLD DRY', 'DRY'],
          style: const TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
          ),
          child: Text(
            dry ? 'DRY' : (isTight ? 'DRY' : 'HOLD DRY'),
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              color: dry ? AppColors.warning : AppColors.subtitleText,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLufsMatch(ViperState state) {
    final on = state.loudnessMatchBypass;

    Widget buildChip(String text) {
      return StudioPressable(
        key: const ValueKey('header_lufs_match'),
        onPressed: () => state.setLoudnessMatchBypass(!on),
        semanticToggled: on,
        tooltip:
            'Loudness-Matched Bypass (matches perceived LUFS loudness during HOLD DRY)',
        semanticLabel: 'Loudness-Matched Bypass',
        focusBorderRadius: BorderRadius.circular(2.5),
        builder: (_, hovered, _, _) => Container(
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 7),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on
                ? AppColors.accent.withValues(alpha: 0.18)
                : (hovered
                      ? AppColors.surfaceElevated
                      : AppColors.recessedSurface),
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(
              color: on
                  ? AppColors.accent
                  : (hovered ? AppColors.hairlineHover : AppColors.hairline),
            ),
          ),
          child: LockedTextWidth(
            sizerSamples: const ['LUFS', 'LUFS +12.0dB'],
            style: const TextStyle(
              fontFamily: 'Consolas',
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
            child: Text(
              text,
              maxLines: 1,
              softWrap: false,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 9.5,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: on ? AppColors.accentText : AppColors.subtitleText,
              ),
            ),
          ),
        ),
      );
    }

    if (!(on && state.tempBypass)) {
      return buildChip('LUFS');
    }
    return ValueListenableBuilder<SharedStats>(
      valueListenable: state.statsNotifier,
      builder: (_, stats, _) {
        final deltaDb = stats.loudnessMatchGainDb.isFinite
            ? stats.loudnessMatchGainDb.clamp(-48.0, 48.0)
            : 0.0;
        return buildChip(
          'LUFS ${formatSignedDb(deltaDb, suffix: "dB")}',
        );
      },
    );
  }

  Widget _buildFlagPill({
    required Key key,
    required String label,
    required Color color,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return StudioPressable(
      key: key,
      onPressed: onTap,
      tooltip: tooltip,
      semanticLabel: tooltip,
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, _, _) => Container(
        constraints: const BoxConstraints(minHeight: 24),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color.withValues(alpha: hovered ? 0.28 : 0.18),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(color: color),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.5,
            fontWeight: FontWeight.w800,
            color: color,
          ),
        ),
      ),
    );
  }

  Widget _buildFxModeToggle(ViperState state, S l, bool isCompact) {
    return Container(
      height: 28,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: AppColors.recessedSurface,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _segChip(
            key: const ValueKey('header_fx_hp'),
            label: l.headphone,
            active: state.fxType == 0,
            activeColor: AppColors.accent,
            tooltip: '${l.headphone} DSP Profile',
            onTap: () => state.fxType = 0,
          ),
          const SizedBox(width: 2),
          _segChip(
            key: const ValueKey('header_fx_spk'),
            label: l.speaker,
            active: state.fxType == 1,
            activeColor: AppColors.accent,
            tooltip: '${l.speaker} DSP Profile',
            onTap: () => state.fxType = 1,
          ),
        ],
      ),
    );
  }

  Widget _buildMasterPowerButton(ViperState state, S l, bool isTight) {
    final on = state.masterEnabled;
    return StudioPressable(
      key: const ValueKey('header_master_toggle'),
      onPressed: () => state.masterEnabled = !on,
      semanticToggled: on,
      tooltip: on
          ? 'Master DSP Engine Active. Click to bypass all processing'
          : 'Master DSP Bypassed. Click to engage ViPER DSP',
      semanticLabel: on ? 'Master DSP ON' : 'Master DSP OFF',
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, pressed, _) => Container(
        constraints: const BoxConstraints(minHeight: 28),
        padding: EdgeInsets.symmetric(horizontal: isTight ? 8 : 10, vertical: 4),
        decoration: BoxDecoration(
          color: on
              ? AppColors.accent.withValues(alpha: pressed ? 0.28 : (hovered ? 0.24 : 0.18))
              : (hovered
                    ? AppColors.surfaceElevated
                    : AppColors.recessedSurface),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: on ? AppColors.accent : AppColors.hairlineHover,
            width: 1.0,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: on ? AppColors.accent : AppColors.disabledText,
              ),
            ),
            const SizedBox(width: 6),
            LockedTextWidth(
              sizerSamples: isTight
                  ? ['BYP', l.on.toUpperCase()]
                  : [
                      '${l.master.toUpperCase()} ${l.off.toUpperCase()}',
                      '${l.master.toUpperCase()} ${l.on.toUpperCase()}',
                    ],
              style: const TextStyle(
                fontFamily: 'Consolas',
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.5,
              ),
              child: Text(
                isTight
                    ? (on ? l.on.toUpperCase() : 'BYP')
                    : '${l.master.toUpperCase()} ${on ? l.on.toUpperCase() : l.off.toUpperCase()}',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.5,
                  color: on ? AppColors.enabledText : AppColors.subtitleText,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _segChip({
    required Key key,
    required String label,
    required bool active,
    required Color activeColor,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return StudioPressable(
      key: key,
      onPressed: onTap,
      tooltip: tooltip,
      semanticLabel: tooltip,
      semanticSelected: active,
      focusBorderRadius: BorderRadius.circular(2),
      builder: (_, hovered, _, _) => Container(
        constraints: const BoxConstraints(minHeight: 22),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active
              ? activeColor.withValues(alpha: 0.22)
              : (hovered
                    ? AppColors.surfaceElevated.withValues(alpha: 0.7)
                    : Colors.transparent),
          borderRadius: BorderRadius.circular(2),
          border: Border.all(
            color: active
                ? activeColor.withValues(alpha: 0.72)
                : Colors.transparent,
            width: 0.8,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
            color: active ? AppColors.enabledText : AppColors.subtitleText,
          ),
        ),
      ),
    );
  }

  Widget _headerIconBtn({
    required Key key,
    required IconData icon,
    required String tooltip,
    required bool active,
    required VoidCallback onTap,
  }) {
    return StudioPressable(
      key: key,
      onPressed: onTap,
      tooltip: tooltip,
      semanticLabel: tooltip,
      semanticToggled: active,
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, pressed, _) => Container(
        width: 28,
        height: 28,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active
              ? AppColors.accent.withValues(alpha: pressed ? 0.24 : 0.16)
              : (hovered
                    ? AppColors.surfaceElevated
                    : AppColors.recessedSurface),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: active
                ? AppColors.accent.withValues(alpha: 0.65)
                : (hovered ? AppColors.hairlineHover : AppColors.hairline),
          ),
        ),
        child: Icon(
          icon,
          size: 12.5,
          color: active ? AppColors.accentText : AppColors.subtitleText,
        ),
      ),
    );
  }

  Widget _vRule() => Container(width: 1, height: 18, color: AppColors.divider);
}
