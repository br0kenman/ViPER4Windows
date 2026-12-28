import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/services/studio_meter_native_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/meter_hover_overlay.dart';
import 'package:viper4windows/widgets/meter_ingest_controller.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/visualizer_painters.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

export 'package:viper4windows/widgets/meter_ingest_controller.dart';

/// Multi-Panel Modular Horizontal Audio Meter Bar supporting 1 to 7 live
/// audio metering modules, draggable column resize dividers, per-module
/// `< ▲ >` reorder/solo pills when Settings is open, interactive hover
/// crosshairs (`dB` & `s` / `Hz` / `Note`), and live synchronized preferences.
class ModularMeterBar extends StatefulWidget {
  final bool showPresetChip;
  final bool settingsOpen;

  const ModularMeterBar({
    super.key,
    this.showPresetChip = false,
    this.settingsOpen = false,
  });

  @override
  State<ModularMeterBar> createState() => _ModularMeterBarState();
}

class _ModularMeterBarState extends State<ModularMeterBar> {
  final VisualizerPrefs _prefs = VisualizerPrefs.instance;
  final StudioMeterNativeService _native = StudioMeterNativeService.instance;
  final MeterIngestController _ingest = MeterIngestController();
  final RepaintSignal _specTexTick = RepaintSignal();
  late final SpectrogramTextureController _specTex;
  final List<FlyoutController> _paneFlyouts = List.generate(
    7,
    (_) => FlyoutController(),
  );

  int? _soloPaneIndex;
  int? _draggingDivider;
  int? _hoveredDivider;
  Map<String, double>? _liveWeights;

  @override
  void initState() {
    super.initState();
    _specTex = SpectrogramTextureController(
      onImageReady: () {
        if (mounted) _specTexTick.ping();
      },
    );
    _prefs.addListener(_onPrefsChanged);
    _native.addListener(_onNativeChanged);
  }

  @override
  void dispose() {
    _prefs.removeListener(_onPrefsChanged);
    _native.removeListener(_onNativeChanged);
    _specTex.dispose();
    _specTexTick.dispose();
    for (final c in _paneFlyouts) {
      c.dispose();
    }
    super.dispose();
  }

  void _onNativeChanged() {
    if (mounted) setState(() {});
  }

  void _onPrefsChanged() {
    if (!mounted) return;
    _specTex.setPalette(_prefs.vizColorMap);
    _liveWeights = null;
    final panes = _resolveActivePanes();
    if (_soloPaneIndex != null && _soloPaneIndex! >= panes.length) {
      _soloPaneIndex = null;
    }
    setState(() {});
  }

  List<String> _resolveActivePanes() {
    final preset = ModularPresetSpec.byIndex(_prefs.vizMeterBarPreset);
    final custom = _prefs.vizMeterBarPanes;
    if (custom != null && custom.isNotEmpty) return custom;
    return preset.panes;
  }

  void _cyclePreset() {
    final next =
        (_prefs.vizMeterBarPreset + 1) % ModularPresetSpec.presets.length;
    final spec = ModularPresetSpec.byIndex(next);
    _soloPaneIndex = null;
    _prefs.applyMeterBarPresetDefaults(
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

  void _movePane(int index, int delta, List<String> currentPanes) {
    final target = index + delta;
    if (target < 0 || target >= currentPanes.length) return;
    final updated = List<String>.of(currentPanes);
    final item = updated.removeAt(index);
    updated.insert(target, item);
    if (_soloPaneIndex == index) {
      _soloPaneIndex = target;
    } else if (_soloPaneIndex == target) {
      _soloPaneIndex = index;
    }
    _prefs.update(() => _prefs.vizMeterBarPanes = updated);
  }

  void _toggleSolo(int index) {
    setState(() {
      _soloPaneIndex = _soloPaneIndex == index ? null : index;
    });
  }

  static double _defaultWeightForPane(
    int index,
    String paneType,
    ModularPresetSpec preset,
    bool usingDefaultPanes,
  ) {
    if (usingDefaultPanes && index < preset.flexWeights.length) {
      return preset.flexWeights[index].toDouble();
    }
    return switch (paneType) {
      'Spectrum' => 36.0,
      'Waveform' || 'Dual Waveform' => 42.0,
      'Spectrogram' => 42.0,
      'VU Needle' => 19.0,
      'Stereometer' => 15.0,
      'Peak + RMS' || 'Loudness' => 13.0,
      'Oscilloscope' => 15.0,
      _ => 20.0,
    };
  }

  List<double> _resolvedWeights(
    List<String> panes,
    ModularPresetSpec preset,
    bool usingDefaultPanes,
  ) {
    final source = _liveWeights ?? _prefs.vizMeterBarWeights;
    return List<double>.generate(panes.length, (i) {
      final saved = source[panes[i]];
      if (saved != null && saved.isFinite && saved >= 6.0) {
        return saved;
      }
      return _defaultWeightForPane(i, panes[i], preset, usingDefaultPanes);
    });
  }

  void _onDividerDragUpdate(
    int dividerIndex,
    double dx,
    double totalAvailableW,
    List<String> panes,
    ModularPresetSpec preset,
    bool usingDefaultPanes,
  ) {
    if (totalAvailableW <= 120.0 || dividerIndex < 0 || dividerIndex + 1 >= panes.length) {
      return;
    }
    final weights = _resolvedWeights(panes, preset, usingDefaultPanes);
    final double sumW = weights.fold<double>(0.0, (a, b) => a + b);
    if (sumW <= 0.0) return;

    final double minWeight = math.max(8.0, (56.0 / totalAvailableW) * sumW);
    final double deltaW = (dx / totalAvailableW) * sumW;

    double wLeft = weights[dividerIndex] + deltaW;
    double wRight = weights[dividerIndex + 1] - deltaW;
    final double pairSum = weights[dividerIndex] + weights[dividerIndex + 1];

    if (pairSum <= minWeight * 2.0) return;
    if (wLeft < minWeight) {
      wLeft = minWeight;
      wRight = pairSum - minWeight;
    } else if (wRight < minWeight) {
      wRight = minWeight;
      wLeft = pairSum - minWeight;
    }

    final nextMap = Map<String, double>.of(_liveWeights ?? _prefs.vizMeterBarWeights);
    for (int i = 0; i < panes.length; i++) {
      nextMap[panes[i]] = weights[i];
    }
    nextMap[panes[dividerIndex]] = wLeft.clamp(6.0, 200.0);
    nextMap[panes[dividerIndex + 1]] = wRight.clamp(6.0, 200.0);
    setState(() {
      _draggingDivider = dividerIndex;
      _liveWeights = nextMap;
    });
  }

  void _onDividerDragEnd() {
    final finalized = _liveWeights;
    setState(() {
      _draggingDivider = null;
      _liveWeights = null;
    });
    if (finalized != null) {
      _prefs.update(() => _prefs.vizMeterBarWeights = finalized);
    }
  }

  void _openPaneMenu(
    int slotIndex,
    List<String> currentPanes,
    ModularPresetSpec preset,
  ) {
    if (slotIndex < 0 || slotIndex >= _paneFlyouts.length) return;
    final viewportH = MediaQuery.sizeOf(context).height;
    final maxH = math.max(78.0, viewportH - 16.0);
    _paneFlyouts[slotIndex].showFlyout(
      barrierColor: Colors.transparent,
      autoModeConfiguration: FlyoutAutoConfiguration(
        preferredMode: FlyoutPlacementMode.topCenter,
      ),
      builder: (ctx) => FlyoutContent(
        padding: const EdgeInsets.all(6),
        constraints: BoxConstraints(maxWidth: 332, maxHeight: maxH),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final paneType in VisualizerPrefs.modularPaneTypes)
                    Builder(
                      builder: (_) {
                        final isCurrent = currentPanes[slotIndex] == paneType;
                        return StudioPressable(
                          semanticLabel: 'Select meter pane $paneType',
                          selected: isCurrent,
                          borderRadius:
                              const BorderRadius.all(Radius.circular(2.5)),
                          onPressed: () {
                            final updated = List<String>.of(currentPanes);
                            final targetFam =
                                VisualizerPrefs.modularPaneFamily(paneType);
                            final existingIdx = updated.indexWhere(
                              (p) =>
                                  VisualizerPrefs.modularPaneFamily(p) ==
                                  targetFam,
                            );
                            if (existingIdx >= 0 && existingIdx != slotIndex) {
                              // Swap slots instead of inserting duplicate pane keys
                              final displaced = updated[slotIndex];
                              updated[slotIndex] = paneType;
                              updated[existingIdx] = displaced;
                            } else {
                              updated[slotIndex] = paneType;
                            }
                            _prefs.update(
                              () => _prefs.vizMeterBarPanes = updated,
                            );
                            Navigator.of(ctx).pop();
                          },
                          builder: (context, hovered, pressed, focused) {
                            return Container(
                              width: 102,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: isCurrent
                                    ? AppColors.accent.withValues(alpha: 0.22)
                                    : (hovered
                                          ? AppColors.surfaceHover
                                          : AppColors.recessedSurface),
                                borderRadius: BorderRadius.circular(2.5),
                                border: Border.all(
                                  color: focused || isCurrent
                                      ? AppColors.accent
                                      : (hovered
                                            ? AppColors.hairlineHover
                                            : AppColors.hairline),
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                paneType,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: isCurrent
                                      ? FontWeight.w700
                                      : FontWeight.w400,
                                  color: isCurrent
                                      ? AppColors.accentText
                                      : AppColors.enabledText,
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                ],
              ),
              const SizedBox(height: 5),
              StudioPressable(
                semanticLabel: 'Reset panes to ${preset.name}',
                borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                onPressed: () {
                  _soloPaneIndex = null;
                  _prefs.update(() {
                    _prefs.vizMeterBarPanes = null;
                    _prefs.vizMeterBarWeights = {};
                  });
                  Navigator.of(ctx).pop();
                },
                builder: (context, hovered, pressed, focused) {
                  return Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: hovered
                          ? AppColors.surfaceHover
                          : AppColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(2.5),
                      border: Border.all(
                        color: focused
                            ? AppColors.accent
                            : (hovered
                                  ? AppColors.hairlineHover
                                  : AppColors.hairline),
                        width: 0.8,
                      ),
                    ),
                    child: Text(
                      'Reset to ${preset.name}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: AppColors.subtitleText,
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final active = context.select<ViperState, bool>(
      (v) => v.effectiveMasterEnabled && v.apoProcessing,
    );
    final sr = context.select<ViperState, int>((v) => v.apoSampleRate);
    final statsNotifier = context.read<ViperState>().statsNotifier;
    final bool tickerOn = TickerMode.valuesOf(context).enabled;

    final preset = ModularPresetSpec.byIndex(_prefs.vizMeterBarPreset);
    final List<String> allPanes = _resolveActivePanes();
    final bool usingDefaultPanes = _prefs.vizMeterBarPanes == null;
    final int? soloIdx = (_soloPaneIndex != null &&
            _soloPaneIndex! >= 0 &&
            _soloPaneIndex! < allPanes.length)
        ? _soloPaneIndex
        : null;
    final List<int> visibleIndices = soloIdx != null
        ? <int>[soloIdx]
        : List<int>.generate(allPanes.length, (i) => i);

    final Set<String> activePaneSet =
        visibleIndices.map((idx) => allPanes[idx]).toSet();
    final double sampleRate = sr >= 8000 ? sr.toDouble() : 48000.0;
    if (activePaneSet.contains('Spectrogram')) {
      _specTex.setPalette(_prefs.vizColorMap);
    } else if (_specTex.image != null) {
      _specTex.clear();
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxHeight < 28.0 || constraints.maxWidth < 60.0) {
          return Container(color: preset.background);
        }

        final weights = _resolvedWeights(allPanes, preset, usingDefaultPanes);
        final double dividerTotalW =
            math.max(0, visibleIndices.length - 1) * 5.0;
        final double availPaneW =
            math.max(60.0, constraints.maxWidth - dividerTotalW);

        Widget buildContent(SharedStats stats) {
          if (tickerOn) {
            _ingest.ingest(
              stats: stats,
              active: active,
              activePanes: activePaneSet,
              prefs: _prefs,
              preset: preset,
              sampleRate: sampleRate,
              specTex: activePaneSet.contains('Spectrogram') ? _specTex : null,
              paused: _native.metersPaused,
            );
          }

          return Container(
            color: preset.background,
            child: Stack(
              children: [
                Positioned.fill(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (int vi = 0; vi < visibleIndices.length; vi++) ...[
                        if (vi > 0)
                          _buildResizeDivider(
                            dividerIndex: visibleIndices[vi - 1],
                            dividerColor: preset.dividerColor,
                            availPaneW: availPaneW,
                            panes: allPanes,
                            preset: preset,
                            usingDefaultPanes: usingDefaultPanes,
                          ),
                        Expanded(
                          flex: math.max(
                            10,
                            (weights[visibleIndices[vi]] * 10.0).round(),
                          ),
                          child: _buildPaneSlot(
                            slotIndex: visibleIndices[vi],
                            allPanes: allPanes,
                            preset: preset,
                            stats: stats,
                            sampleRate: sampleRate,
                            isSoloed: soloIdx == visibleIndices[vi],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (widget.showPresetChip && constraints.maxHeight >= 52.0)
                  Positioned(
                    right: 5,
                    bottom: 4,
                    child: StudioPressable(
                      key: const ValueKey('modular_bar_preset_chip'),
                      onPressed: _cyclePreset,
                      tooltip:
                          'Meter Bar Preset (${preset.name}). Click to cycle',
                      semanticLabel: 'Meter Bar Preset ${preset.name}',
                      focusBorderRadius: BorderRadius.circular(2.5),
                      builder: (_, hovered, _, _) => Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: hovered
                              ? const Color(0xEE181D27)
                              : const Color(0xCC0B0D12),
                          borderRadius: BorderRadius.circular(2.5),
                          border: Border.all(
                            color: AppColors.hairlineHover,
                            width: 0.8,
                          ),
                        ),
                        child: Text(
                          '${preset.shortLabel} ▾',
                          maxLines: 1,
                          softWrap: false,
                          style: const TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 8.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFFE5EDF8),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        }

        if (!tickerOn) {
          return buildContent(statsNotifier.value);
        }
        return ValueListenableBuilder<SharedStats>(
          valueListenable: statsNotifier,
          builder: (context, stats, _) => buildContent(stats),
        );
      },
    );
  }

  Widget _buildResizeDivider({
    required int dividerIndex,
    required Color dividerColor,
    required double availPaneW,
    required List<String> panes,
    required ModularPresetSpec preset,
    required bool usingDefaultPanes,
  }) {
    final bool lit =
        _draggingDivider == dividerIndex || _hoveredDivider == dividerIndex;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _hoveredDivider = dividerIndex),
      onExit: (_) {
        if (_hoveredDivider == dividerIndex) {
          setState(() => _hoveredDivider = null);
        }
      },
      child: GestureDetector(
        key: ValueKey('modular_divider_$dividerIndex'),
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: (d) => _onDividerDragUpdate(
          dividerIndex,
          d.delta.dx,
          availPaneW,
          panes,
          preset,
          usingDefaultPanes,
        ),
        onHorizontalDragEnd: (_) => _onDividerDragEnd(),
        onHorizontalDragCancel: _onDividerDragEnd,
        onDoubleTap: () => _prefs.update(() => _prefs.vizMeterBarWeights = {}),
        child: SizedBox(
          width: 5.0,
          child: Center(
            child: Container(
              width: lit ? 2.0 : 1.0,
              color: lit ? AppColors.accent : dividerColor,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPaneSlot({
    required int slotIndex,
    required List<String> allPanes,
    required ModularPresetSpec preset,
    required SharedStats stats,
    required double sampleRate,
    required bool isSoloed,
  }) {
    final paneType = allPanes[slotIndex];
    return FlyoutTarget(
      controller: _paneFlyouts[slotIndex.clamp(0, _paneFlyouts.length - 1)],
      child: GestureDetector(
        key: ValueKey('modular_pane_$slotIndex'),
        behavior: HitTestBehavior.opaque,
        onSecondaryTap: () => _openPaneMenu(slotIndex, allPanes, preset),
        child: LayoutBuilder(
          builder: (context, paneBox) {
            final bool showReorder = widget.settingsOpen &&
                paneBox.maxWidth >= 68.0 &&
                paneBox.maxHeight >= 48.0;
            final meterWidget = RepaintBoundary(
              child: _buildPane(
                paneType: paneType,
                preset: preset,
                stats: stats,
                sampleRate: sampleRate,
              ),
            );
            if (!showReorder) return meterWidget;

            return Stack(
              fit: StackFit.expand,
              children: [
                meterWidget,
                Positioned(
                  right: 3,
                  bottom: 3,
                  child: _buildReorderPill(
                    slotIndex: slotIndex,
                    totalCount: allPanes.length,
                    isSoloed: isSoloed,
                    allPanes: allPanes,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildReorderPill({
    required int slotIndex,
    required int totalCount,
    required bool isSoloed,
    required List<String> allPanes,
  }) {
    Widget btn({
      required Key key,
      required String glyph,
      required String tip,
      required bool enabled,
      required bool active,
      required VoidCallback onTap,
    }) {
      return StudioPressable(
        key: key,
        onPressed: enabled ? onTap : null,
        tooltip: tip,
        semanticLabel: tip,
        focusBorderRadius: BorderRadius.circular(2),
        builder: (_, hovered, _, _) => Container(
          width: 17,
          height: 16,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active
                ? AppColors.accent.withValues(alpha: 0.35)
                : (enabled && hovered
                      ? const Color(0xEE232B3A)
                      : const Color(0xCC0B0E14)),
            borderRadius: BorderRadius.circular(2),
          ),
          child: Text(
            glyph,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 9.0,
              fontWeight: FontWeight.w700,
              color: !enabled
                  ? const Color(0xFF475569)
                  : (active
                        ? AppColors.accentText
                        : const Color(0xFFE2E8F0)),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(1.5),
      decoration: BoxDecoration(
        color: const Color(0xCC06080C),
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: AppColors.hairlineHover, width: 0.7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          btn(
            key: ValueKey('modular_pane_left_$slotIndex'),
            glyph: '<',
            tip: 'Move module left',
            enabled: !isSoloed && slotIndex > 0,
            active: false,
            onTap: () => _movePane(slotIndex, -1, allPanes),
          ),
          const SizedBox(width: 1),
          btn(
            key: ValueKey('modular_pane_solo_$slotIndex'),
            glyph: isSoloed ? '▼' : '▲',
            tip: isSoloed ? 'Restore all modules' : 'Expand module full width',
            enabled: totalCount > 1 || isSoloed,
            active: isSoloed,
            onTap: () => _toggleSolo(slotIndex),
          ),
          const SizedBox(width: 1),
          btn(
            key: ValueKey('modular_pane_right_$slotIndex'),
            glyph: '>',
            tip: 'Move module right',
            enabled: !isSoloed && slotIndex + 1 < totalCount,
            active: false,
            onTap: () => _movePane(slotIndex, 1, allPanes),
          ),
        ],
      ),
    );
  }

  List<double>? _effectiveTargetCurve() {
    if (!_prefs.spectrumShowTargetCurve) return null;
    if (_prefs.spectrumTargetTrack == 'None') return null;
    if (_prefs.spectrumTargetTrack == 'Custom File') {
      return _native.targetCurve;
    }
    return VizMath.builtInTargetCurve(_prefs.spectrumTargetTrack);
  }

  Widget _buildPane({
    required String paneType,
    required ModularPresetSpec preset,
    required SharedStats stats,
    required double sampleRate,
  }) {
    final bool leftToRight = _prefs.scrollDirection == 'Left-to-Right';
    switch (paneType) {
      case 'Stereometer':
        return CustomPaint(
          painter: StereometerPainter(
            trail: _ingest.stereoTrail,
            displayMode: _prefs.stereoDisplayMode,
            colorMode: _prefs.stereoColorMode,
            correlationMode: _prefs.stereoCorrelationMode,
            staticColor: _prefs.stereoStaticColor,
            corrOverall: stats.corrOverall.isFinite ? stats.corrOverall : 0.0,
            corrLow: stats.corrLow.isFinite ? stats.corrLow : 0.0,
            corrMid: stats.corrMid.isFinite ? stats.corrMid : 0.0,
            corrHigh: stats.corrHigh.isFinite ? stats.corrHigh : 0.0,
            showCorrelation: _prefs.stereoCorrelationMode != 'Off',
            compact: true,
            pointSize: _prefs.stereoPointSize,
            normalize: _prefs.stereoNormalize,
            showGuides: _prefs.stereoShowGuides,
            frameSeq: _ingest.frameSeq,
          ),
          size: Size.infinite,
        );
      case 'Peak + RMS':
        return CustomPaint(
          painter: VuMeterPainter(
            style: 'Peak + RMS Pill',
            colorTheme: 'Custom HEX',
            customColor: preset.peakPillColor,
            channel: 'Stereo',
            calDb: _prefs.vuCalDb,
            peakL: _ingest.peakL,
            peakR: _ingest.peakR,
            rmsL: _ingest.rmsL,
            rmsR: _ingest.rmsR,
            peakHoldL: _ingest.holdL,
            peakHoldR: _ingest.holdR,
            needleDbL: _ingest.needleDbL,
            needleDbR: _ingest.needleDbR,
            clipL: _ingest.clipL,
            clipR: _ingest.clipR,
            lufsDb: _ingest.loudnessCurrentDb,
            showLufsInPill:
                preset.peakShowLufs || _prefs.vizLoudnessMode.startsWith('LUFS'),
            compact: true,
            pillBgColor: preset.peakPillColor,
            wellBgColor: preset.peakWellColor,
            frameSeq: _ingest.frameSeq,
          ),
          size: Size.infinite,
        );
      case 'Loudness':
        return CustomPaint(
          painter: LoudnessPainter(
            historyDb: _ingest.loudnessHistory,
            maxHistory: 96,
            currentValue: _ingest.loudnessCurrentDb,
            shortTermLufs: _ingest.shortTermLufs,
            momentaryLufs: _ingest.momentaryLufs,
            truePeakDb: VizMath.ampToDb(
              math.max(_ingest.peakL, _ingest.peakR),
              floorDb: -70.0,
            ),
            peakL: _ingest.peakL,
            peakR: _ingest.peakR,
            mode: _prefs.vizLoudnessMode,
            style: 'Compact Peak + Badge',
            accentColor: AppColors.accent,
            compact: true,
            frameSeq: _ingest.frameSeq,
          ),
          size: Size.infinite,
        );
      case 'VU Needle':
        return CustomPaint(
          painter: VuMeterPainter(
            style: 'Flat Architectural VU',
            dialStyle: _prefs.vuDialStyle,
            colorTheme: 'Frost Ice',
            customColor: preset.peakPillColor,
            channel: _prefs.vuChannel,
            calDb: _prefs.vuCalDb,
            peakL: _ingest.peakL,
            peakR: _ingest.peakR,
            rmsL: _ingest.rmsL,
            rmsR: _ingest.rmsR,
            peakHoldL: _ingest.holdL,
            peakHoldR: _ingest.holdR,
            needleDbL: _ingest.needleDbL,
            needleDbR: _ingest.needleDbR,
            overrideNeedleDb: _ingest.needleDbForChannel(_prefs.vuChannel),
            clipL: _ingest.clipL,
            clipR: _ingest.clipR,
            peakWarnL: _ingest.peakWarnL,
            peakWarnR: _ingest.peakWarnR,
            showPeakIndicator: _prefs.vuShowPeakIndicator,
            showClipIndicator: _prefs.vuShowClipIndicator,
            singleDial: true,
            compact: true,
            frameSeq: _ingest.frameSeq,
          ),
          size: Size.infinite,
        );
      case 'Spectrum':
        final bool hudActive = _prefs.spectrumHudMode != 'Off';
        return MeterHoverOverlay(
          kind: MeterHoverKind.spectrum,
          enabled: hudActive,
          compact: true,
          fftScale: _prefs.spectrumFftScale,
          sampleRate: sampleRate,
          fftSize: _prefs.spectrumFftSize,
          spectrumMinDb: _prefs.spectrumMinDb,
          spectrumMaxDb: _prefs.spectrumMaxDb,
          child: CustomPaint(
            painter: SpectrumPainter(
              bands: _ingest.smoothBands,
              peaks: _ingest.smoothPeaks,
              secondaryBands: _ingest.smoothSecondary,
              targetCurve: _effectiveTargetCurve(),
              style: _prefs.spectrumStyle,
              colorMode: _prefs.spectrumColorMode == 'Static HEX'
                  ? preset.spectrumColorMode
                  : _prefs.spectrumColorMode,
              staticColor: preset.spectrumStaticColor,
              drawingMode: 0,
              fftSize: _prefs.spectrumFftSize,
              fftScale: _prefs.spectrumFftScale,
              showPeakHud: hudActive && _prefs.spectrumInlineHud,
              showPeakHold: _prefs.spectrumShowPeakHold,
              sampleRate: sampleRate,
              peakFreqHz: _ingest.peakFreqHz,
              peakDb: _ingest.peakDb,
              peakNormX: _ingest.peakNormX,
              peakNote: _ingest.peakNote,
              hasActivePeak: _ingest.hasActivePeak,
              compact: true,
              showSlopeLine: _prefs.spectrumShowSlopeLine,
              inlineHud: hudActive && _prefs.spectrumInlineHud,
              inlineHudText: _ingest.inlineHudText,
              tiltDbPerOct: _prefs.spectrumTiltDb,
              minDb: _prefs.spectrumMinDb,
              maxDb: _prefs.spectrumMaxDb,
              colorMap: _prefs.vizColorMap,
              freqLinesMode: _prefs.spectrumFreqLinesMode,
              hudMode: _prefs.spectrumHudMode,
              thresholdEnabled: _prefs.spectrumThresholdEnabled,
              thresholdDb: _prefs.spectrumThresholdDb,
              threshFollowsSlope: _prefs.spectrumThreshFollowsSlope,
              showTargetCurve: _prefs.spectrumShowTargetCurve,
              targetOffsetDb: _prefs.spectrumTargetOffsetDb,
              targetSpreadDb: _prefs.spectrumTargetSpreadDb,
              frameSeq: _ingest.frameSeq,
            ),
            size: Size.infinite,
          ),
        );
      case 'Spectrogram':
        return MeterHoverOverlay(
          kind: MeterHoverKind.spectrogram,
          compact: true,
          fftScale: _prefs.vizSpectrogramScale,
          sampleRate: sampleRate,
          fftSize: _prefs.spectrumFftSize,
          spectrogramOrientation: _prefs.vizSpectrogramOrientation,
          spectrogramSpeed: _prefs.vizSpectrogramSpeed,
          spectrogramMaxRows: SpectrogramTextureController.heightRows,
          spectrogramShowFreqOverlay: _prefs.vizSpectrogramFreqOverlay,
          spectrogramShowPianoOverlay: _prefs.vizSpectrogramPianoOverlay,
          leftToRight: leftToRight,
          avgFrameDtSec: _specTex.avgFrameDtSec,
          child: CustomPaint(
            painter: SpectrogramPainter(
              repaint: _specTexTick,
              history: _ingest.specFallbackHistory,
              maxHistory: MeterIngestController.maxSpecFallbackRows,
              palette: _prefs.vizColorMap,
              scale: _prefs.vizSpectrogramScale,
              mode: _prefs.vizSpectrogramMode,
              orientation: _prefs.vizSpectrogramOrientation,
              loopMode: _prefs.vizSpectrogramLoopMode,
              sweepIndex: _specTex.sweepRow,
              leftToRight: leftToRight,
              tiltDbPerOct: _prefs.vizSpectrogramTilt,
              showFreqOverlay: _prefs.vizSpectrogramFreqOverlay,
              showPianoOverlay: _prefs.vizSpectrogramPianoOverlay,
              sampleRate: sampleRate,
              waterfallImage: _specTex.image,
              getWaterfallImage: () => _specTex.image,
              verticalScrollUp: true,
              compact: true,
              fade: _prefs.vizSpectrogramFade,
              speed: _prefs.vizSpectrogramSpeed,
              sweepFraction: _specTex.sweepFraction,
              frameSeq: _ingest.frameSeq,
            ),
            size: Size.infinite,
          ),
        );
      case 'Dual Waveform':
        final bool defaultLR =
            _prefs.waveChannel1 == 'Left' && _prefs.waveChannel2 == 'Right';
        final String dualCh1 = defaultLR ? 'Mid' : _prefs.waveChannel1;
        final String dualCh2 = defaultLR
            ? 'Side'
            : (_prefs.waveChannel2 == 'Off' ? 'Side' : _prefs.waveChannel2);
        return MeterHoverOverlay(
          kind: MeterHoverKind.waveform,
          compact: true,
          waveHistory: _ingest.waveHistory,
          maxWaveSlices: MeterIngestController.maxWaveSlices,
          waveSpeed: _prefs.waveSpeed,
          leftToRight: leftToRight,
          dualLaneWave: true,
          child: CustomPaint(
            painter: WaveformPainter(
              history: _ingest.waveHistory,
              maxSlices: MeterIngestController.maxWaveSlices,
              style: 'Dual-Lane Spectral',
              colorMode: _prefs.waveColorMode,
              staticColor: preset.oscColor,
              channel: 'Mid / Side',
              channel1: dualCh1,
              channel2: dualCh2,
              loopMode: _prefs.waveLoopMode,
              showPeakHistory: _prefs.waveShowPeakHistory,
              leftToRight: leftToRight,
              compact: true,
              colorMap: _prefs.vizColorMap,
              historyMode: _prefs.waveHistoryMode,
              speed: _prefs.waveSpeed,
              frameSeq: _ingest.frameSeq,
            ),
            size: Size.infinite,
          ),
        );
      case 'Waveform':
        return MeterHoverOverlay(
          kind: MeterHoverKind.waveform,
          compact: true,
          waveHistory: _ingest.waveHistory,
          maxWaveSlices: MeterIngestController.maxWaveSlices,
          waveSpeed: _prefs.waveSpeed,
          leftToRight: leftToRight,
          dualLaneWave: false,
          child: CustomPaint(
            painter: WaveformPainter(
              history: _ingest.waveHistory,
              maxSlices: MeterIngestController.maxWaveSlices,
              style: preset.waveStyle == 'Dual-Lane Spectral'
                  ? 'Spectral RGB'
                  : preset.waveStyle,
              colorMode: _prefs.waveColorMode,
              staticColor: preset.oscColor,
              channel: _prefs.waveChannel,
              channel1: _prefs.waveChannel1,
              channel2: _prefs.waveChannel2,
              loopMode: _prefs.waveLoopMode,
              showPeakHistory: _prefs.waveShowPeakHistory,
              leftToRight: leftToRight,
              compact: true,
              colorMap: _prefs.vizColorMap,
              historyMode: _prefs.waveHistoryMode,
              speed: _prefs.waveSpeed,
              frameSeq: _ingest.frameSeq,
            ),
            size: Size.infinite,
          ),
        );
      case 'Oscilloscope':
      default:
        return CustomPaint(
          painter: OscilloscopePainter(
            waveL: _ingest.oscBufL,
            waveR: _ingest.oscBufR,
            style: 'Clean Mono',
            color: preset.oscColor,
            followPitch: _prefs.vizOscFollowPitch,
            cycleMode: _prefs.vizOscCycle,
            compact: true,
            frameSeq: _ingest.frameSeq,
          ),
          size: Size.infinite,
        );
    }
  }
}
