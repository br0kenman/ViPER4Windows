import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:material_ui/material_ui.dart'
    show
        Material,
        MaterialType,
        ReorderableDragStartListener,
        ReorderableListView;
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/utils/db_format.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/ddc_math.dart';
import 'package:viper4windows/widgets/glass_card.dart';
import 'package:viper4windows/widgets/graphic_eq_curve.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/studio_text_cache.dart';

class _StageMeta {
  final int id;
  final String name;
  final String subtitle;
  final IconData icon;

  const _StageMeta({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.icon,
  });
}

/// Configurable 8-Stage DSP Signal-Chain Router (EqualizerAPO Rack + Horizontal Device Strip).
/// Allows live drag-and-drop reordering of the C++ APO DSP macro stages with
/// per-stage real-time dBFS peak level metering (`SharedStats.stagePeakDb[8]`)
/// and an EqualizerAPO-style combined transfer-function Analysis Panel.
class SignalChainScreen extends StatefulWidget {
  const SignalChainScreen({super.key});

  @override
  State<SignalChainScreen> createState() => _SignalChainScreenState();
}

class _SignalChainScreenState extends State<SignalChainScreen> {
  bool _horizontalStripMode =
      false; // false = EqualizerAPO vertical rack, true = horizontal device chain
  bool _showAnalysisPanel = true;

  static const List<_StageMeta> _stages = [
    _StageMeta(
      id: 0,
      name: 'EQ & Frequency Correction',
      subtitle:
          'ViPER-DDC • Spectrum Extension • Parametric EQ (M/S & Linear/Natural Phase) • Arbitrary EQ • Dynamic EQ',
      icon: FluentIcons.equalizer,
    ),
    _StageMeta(
      id: 1,
      name: 'Spatial & Stereo Imaging',
      subtitle:
          'Field Surround • Stereo Imager • Bass Mono (LR4) • Diff Surround • Cure+ • BS2B Crossfeed',
      icon: FluentIcons.globe,
    ),
    _StageMeta(
      id: 2,
      name: 'Dynamics & Compression',
      subtitle: 'Playback Gain (AGC) • Multiband Compressor • FET Compressor',
      icon: FluentIcons.slider_thumb,
    ),
    _StageMeta(
      id: 3,
      name: 'Tone, Bass & Harmonics',
      subtitle:
          'Dynamic System • Tube Simulator • PsychoBass • ViPER Bass / Mono • Clarity • AnalogX',
      icon: FluentIcons.music_in_collection,
    ),
    _StageMeta(
      id: 4,
      name: 'Reverb & Speaker Acoustics',
      subtitle: 'Studio Reverberation • Speaker Correction',
      icon: FluentIcons.speakers,
    ),
    _StageMeta(
      id: 5,
      name: 'Loudness & Equal-Loudness Contour',
      subtitle:
          'ITU-R BS.1770 LUFS Targeting • ISO 226 Fletcher-Munson Adaptive Contour',
      icon: FluentIcons.volume3,
    ),
    _StageMeta(
      id: 6,
      name: 'Liveprog EEL2 Script VM',
      subtitle: 'User-compiled real-time EEL2 DSP script processor',
      icon: FluentIcons.code,
    ),
    _StageMeta(
      id: 7,
      name: 'Output Gain & Stereo Pan',
      subtitle: 'Master Output Gain Trim & L/R Balance Pan',
      icon: FluentIcons.volume2,
    ),
  ];

  static const List<({String name, List<int> order})> _presets = [
    (name: 'Classic ViPER', order: [0, 1, 2, 3, 4, 5, 6, 7]),
    (name: 'Mastering Order', order: [0, 2, 3, 1, 4, 5, 6, 7]),
    (name: 'Dynamics Before EQ', order: [2, 0, 3, 1, 4, 5, 6, 7]),
    (name: 'Spatial First', order: [1, 0, 2, 3, 4, 5, 6, 7]),
    (name: 'Liveprog Pre-EQ', order: [6, 0, 2, 3, 1, 4, 5, 7]),
  ];

  List<String> _activeEffectsInStage(ModeState s, int stageId) {
    final active = <String>[];
    switch (stageId) {
      case 0:
        if (s.ddc.enabled) active.add('DDC');
        if (s.vse.enabled) active.add('VSE');
        if (s.eq.enabled) active.add('PEQ');
        if (s.arbEq.enabled) active.add('ArbEQ');
        if (s.dynamicEq.enabled) active.add('DynEQ');
        break;
      case 1:
        if (s.fieldSurround.enabled) active.add('FieldSurround');
        if (s.stereoImager.enabled) active.add('Imager');
        if (s.stereoImager.bassMonoEnabled) active.add('BassMono');
        if (s.diffSurround.enabled) active.add('DiffSurround');
        if (s.cure.enabled) active.add('Cure+');
        if (s.bs2b.enabled) active.add('BS2B');
        break;
      case 2:
        if (s.agc.enabled) active.add('AGC');
        if (s.mbc.enabled) active.add('MBC');
        if (s.fet.enabled) active.add('FET');
        break;
      case 3:
        if (s.dynamicSystem.enabled) active.add('DynSys');
        if (s.tube.enabled) active.add('Tube');
        if (s.psychoBass.enabled) active.add('PsychoBass');
        if (s.bass.enabled) active.add('Bass');
        if (s.bassMono.enabled) active.add('BassMonoFX');
        if (s.clarity.enabled) active.add('Clarity');
        if (s.analog.enabled) active.add('AnalogX');
        break;
      case 4:
        if (s.reverb.enabled) active.add('Reverb');
        if (s.speakerCorrection.enabled) active.add('SpeakerCorr');
        break;
      case 5:
        if (s.lufs.enabled) active.add('LUFS');
        if (s.fletcherMunson.enabled) active.add('ISO-226');
        break;
      case 6:
        if (s.liveprog.enabled) active.add('EEL2');
        break;
      case 7:
        if (s.out.volume != 100) active.add('Gain');
        if (s.out.channelPan != 0) active.add('Pan');
        break;
    }
    return active;
  }

  bool _sameOrder(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _moveStage(ViperState state, int from, int to) {
    final next = List<int>.from(state.active.dspChainOrder);
    if (from < 0 || from >= next.length || to < 0 || to >= next.length) return;
    final item = next.removeAt(from);
    next.insert(to, item);
    state.update((s) => s.dspChainOrder = next);
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final state = context.watch<ViperState>();
    final tickerActive = TickerMode.valuesOf(context).enabled;
    final order = state.active.dspChainOrder.length == 8
        ? state.active.dspChainOrder
        : const [0, 1, 2, 3, 4, 5, 6, 7];

    // Compute combined EqualizerAPO transfer-function response OUTSIDE 60fps stats builder
    // AND skip 96-point biquad sweep while offstage in _pageCache!
    final sr = state.apoSampleRate >= 8000
        ? state.apoSampleRate.toDouble()
        : 48000.0;
    final analysis = (tickerActive && _showAnalysisPanel)
        ? _computeCombinedEqAnalysis(state.active, sr)
        : (freqs: const <double>[], db: const <double>[], peakGainDb: 0.0);

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Reorder macro DSP stages via drag-and-drop or keyboard arrows',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: AppColors.subtitleText,
                ),
              ),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _modeToggleBtn(
                    key: const ValueKey('chain_view_apo'),
                    label: 'APO Rack',
                    active: !_horizontalStripMode,
                    onTap: () => setState(() => _horizontalStripMode = false),
                  ),
                  _modeToggleBtn(
                    key: const ValueKey('chain_view_horizontal'),
                    label: 'Horizontal Strip',
                    active: _horizontalStripMode,
                    onTap: () => setState(() => _horizontalStripMode = true),
                  ),
                  _modeToggleBtn(
                    key: const ValueKey('chain_analysis_toggle'),
                    label: 'Analysis',
                    active: _showAnalysisPanel,
                    onTap: () => setState(
                      () => _showAnalysisPanel = !_showAnalysisPanel,
                    ),
                  ),
                  Button(
                    onPressed: () => state.update(
                      (s) => s.dspChainOrder = [0, 1, 2, 3, 4, 5, 6, 7],
                    ),
                    child: const Text('Reset', style: TextStyle(fontSize: 11)),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Routing Presets + Fixed Input/Output Architecture Strip
          GlassCard(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'ROUTING PRESETS',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.6,
                        color: AppColors.subtitleText,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final preset in _presets)
                            Builder(
                              builder: (_) {
                                final isCurrent = _sameOrder(order, preset.order);
                                return StudioPressable(
                                  semanticLabel: 'Routing preset ${preset.name}',
                                  selected: isCurrent,
                                  borderRadius: const BorderRadius.all(
                                    Radius.circular(2.5),
                                  ),
                                  onPressed: () => state.update(
                                    (s) => s.dspChainOrder = List<int>.from(
                                      preset.order,
                                    ),
                                  ),
                                  builder: (context, hovered, pressed, focused) {
                                    return Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 9,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isCurrent
                                            ? AppColors.accent.withValues(
                                                alpha: 0.22,
                                              )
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
                                        ),
                                      ),
                                      child: Text(
                                        preset.name,
                                        style: TextStyle(
                                          fontFamily: 'Consolas',
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                          color: AppColors.enabledText,
                                        ),
                                      ),
                                    );
                                  },
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _endpointPill(
                      'INPUT',
                      'Signal Gen • Convolver • VHE',
                      AppColors.accentText,
                    ),
                    Icon(
                      FluentIcons.forward,
                      size: 11,
                      color: AppColors.disabledText,
                    ),
                    Text(
                      '8 Reorderable Stages (Live Peak Meters)',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 10,
                        color: AppColors.subtitleText,
                      ),
                    ),
                    Icon(
                      FluentIcons.forward,
                      size: 11,
                      color: AppColors.disabledText,
                    ),
                    _endpointPill(
                      'OUTPUT',
                      '4× ISP Limiter • Dither • Monitor',
                      AppColors.success,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          // Reorderable 8-Stage Rack (EqualizerAPO vertical numbered spines OR horizontal device strip)
          // Note: 60 fps stats live ONLY inside each stage's tiny peak-meter widget so
          // ReorderableListView never rebuilds at 60 fps during drag-reorder!
          Expanded(
            child: _horizontalStripMode
                ? _buildHorizontalDeviceStrip(
                    state,
                    order,
                    tickerActive: tickerActive,
                  )
                : Material(
                    type: MaterialType.transparency,
                    child: ReorderableListView.builder(
                      buildDefaultDragHandles: false,
                      itemCount: order.length,
                      onReorderItem: (oldIndex, newIndex) {
                        _moveStage(state, oldIndex, newIndex);
                      },
                      itemBuilder: (ctx, slotIdx) {
                        final stageId = order[slotIdx].clamp(0, 7);
                        final meta = _stages[stageId];
                        final activeFx = _activeEffectsInStage(
                          state.active,
                          stageId,
                        );
                        return _buildStageCard(
                          key: ValueKey('stage_$stageId'),
                          state: state,
                          stageId: stageId,
                          slotIdx: slotIdx,
                          meta: meta,
                          activeFx: activeFx,
                          tickerActive: tickerActive,
                          onMoveUp: slotIdx > 0
                              ? () => _moveStage(state, slotIdx, slotIdx - 1)
                              : null,
                          onMoveDown: slotIdx < order.length - 1
                              ? () => _moveStage(state, slotIdx, slotIdx + 1)
                              : null,
                        );
                      },
                    ),
                  ),
          ),
          // EqualizerAPO Bottom Docked Analysis Panel (Peak Gain, Latency, Sample Rate, CPU, Transfer Curve)
          if (_showAnalysisPanel) ...[
            const SizedBox(height: 8),
            _buildApoAnalysisPanel(
              state,
              analysis,
              sr,
              tickerActive: tickerActive,
            ),
          ],
        ],
      ),
    );
  }

  Widget _modeToggleBtn({
    Key? key,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return StudioPressable(
      key: key,
      semanticLabel: label,
      selected: active,
      borderRadius: const BorderRadius.all(Radius.circular(2.0)),
      onPressed: onTap,
      builder: (context, hovered, pressed, focused) {
        return Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active
                ? AppColors.accent.withValues(alpha: 0.22)
                : (hovered ? AppColors.surfaceHover : AppColors.recessedSurface),
            borderRadius: BorderRadius.circular(2),
            border: Border.all(
              color: focused || active
                  ? AppColors.accent
                  : (hovered ? AppColors.hairlineHover : AppColors.hairline),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: active ? AppColors.enabledText : AppColors.subtitleText,
            ),
          ),
        );
      },
    );
  }

  ({List<double> freqs, List<double> db, double peakGainDb})
  _computeCombinedEqAnalysis(ModeState s, double fs) {
    final freqs = DdcAnalysisResult.logFreqGrid(
      points: 96,
      fMin: 20.0,
      fMax: 20000.0,
    );
    final total = List<double>.filled(freqs.length, 0.0);
    final peqScale =
        (s.eq.gainScalePct / 100.0) * (s.eq.invertCurve ? -1.0 : 1.0);
    if (s.eq.enabled) {
      final nodes = [
        for (final b in s.eq.peqBands)
          if (b.enabled)
            StudioEqNode(
              frequency: b.frequency,
              gain: b.gain.clamp(-24.0, 24.0),
              q: b.q,
              filterType: StudioEqNode.fromPeqTypeIndex(b.typeIndex),
              slope: b.slope,
              isTilt: b.typeIndex == 8,
            ),
      ];
      for (int i = 0; i < freqs.length; i++) {
        double g = 0.0;
        for (final n in nodes) {
          g += n.magnitudeDbAt(freqs[i], fs) * peqScale;
        }
        total[i] += g;
      }
    }
    if (s.arbEq.enabled && s.arbEq.kernel.trim().isNotEmpty) {
      final pts = DdcCodec.parseFrequencyResponseCsv(s.arbEq.kernel);
      if (pts.length >= 2) {
        for (int i = 0; i < freqs.length; i++) {
          final f = freqs[i];
          if (f <= pts.first.freqHz) {
            total[i] += pts.first.db;
          } else if (f >= pts.last.freqHz) {
            total[i] += pts.last.db;
          } else {
            int lo = 0, hi = pts.length - 1;
            while (hi - lo > 1) {
              final mid = (lo + hi) >> 1;
              if (pts[mid].freqHz <= f) {
                lo = mid;
              } else {
                hi = mid;
              }
            }
            final t =
                (math.log(f) - math.log(pts[lo].freqHz)) /
                math.max(
                  1e-9,
                  math.log(pts[hi].freqHz) - math.log(pts[lo].freqHz),
                );
            total[i] += pts[lo].db + t * (pts[hi].db - pts[lo].db);
          }
        }
      }
    }
    double peak = 0.0;
    for (final v in total) {
      if (v > peak) peak = v;
    }
    return (freqs: freqs, db: total, peakGainDb: peak);
  }

  Widget _buildHorizontalDeviceStrip(
    ViperState state,
    List<int> order, {
    required bool tickerActive,
  }) {
    final live = state.effectiveMasterEnabled && state.apoProcessing;
    return Container(
      key: const ValueKey('horizontal_device_strip'),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppColors.recessedSurface,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: AppColors.hairline),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (int slotIdx = 0; slotIdx < order.length; slotIdx++) ...[
              Builder(
                builder: (_) {
                  final stageId = order[slotIdx].clamp(0, 7);
                  final meta = _stages[stageId];
                  final activeFx = _activeEffectsInStage(state.active, stageId);
                  final active = activeFx.isNotEmpty;
                  Widget buildPeakText(SharedStats stats) {
                    final rawPeak = (live && stageId < stats.stagePeakDb.length)
                        ? stats.stagePeakDb[stageId]
                        : -96.0;
                    final peakDb = rawPeak.isFinite ? rawPeak : -96.0;
                    return Text(
                      peakDb <= -90.0
                          ? '-∞ dBFS'
                          : '${peakDb.toStringAsFixed(1)} dB',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        color: AppColors.subtitleText,
                      ),
                    );
                  }

                  Widget buildVertMeter(SharedStats stats) {
                    final rawPeak = (live && stageId < stats.stagePeakDb.length)
                        ? stats.stagePeakDb[stageId]
                        : -96.0;
                    final peakDb = rawPeak.isFinite ? rawPeak : -96.0;
                    final norm = ((peakDb + 60.0) / 60.0).clamp(0.0, 1.0);
                    return Container(
                      width: 8,
                      decoration: BoxDecoration(
                        color: AppColors.meterWell,
                        borderRadius: BorderRadius.circular(1.5),
                        border: Border.all(color: AppColors.hairline),
                      ),
                      alignment: Alignment.bottomCenter,
                      child: FractionallySizedBox(
                        heightFactor: norm,
                        widthFactor: 1.0,
                        child: Container(
                          color: peakDb > -1.0
                              ? AppColors.danger
                              : (peakDb > -6.0
                                    ? AppColors.warning
                                    : AppColors.meterGreen),
                        ),
                      ),
                    );
                  }

                  return Container(
                    width: 158,
                    margin: const EdgeInsets.only(right: 6),
                    decoration: BoxDecoration(
                      color: AppColors.cardBackground,
                      borderRadius: BorderRadius.circular(2.5),
                      border: Border.all(
                        color: active
                            ? AppColors.accent.withValues(alpha: 0.65)
                            : AppColors.hairline,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Horizontal Device Header Strip with activator dot & reorder controls
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 5,
                          ),
                          color: AppColors.surfaceElevated,
                          child: Row(
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: active
                                      ? AppColors.accent
                                      : AppColors.recessedSurface,
                                  border: Border.all(color: AppColors.hairline),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '0${slotIdx + 1} ${meta.name.split(' ').first}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontFamily: 'Consolas',
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    color: AppColors.enabledText,
                                  ),
                                ),
                              ),
                              if (slotIdx > 0)
                                StudioPressable(
                                  semanticLabel: 'Move ${meta.name} left',
                                  onPressed: () =>
                                      _moveStage(state, slotIdx, slotIdx - 1),
                                  builder: (c, h, p, f) => Icon(
                                    FluentIcons.chevron_left,
                                    size: 9,
                                    color: h
                                        ? AppColors.enabledText
                                        : AppColors.subtitleText,
                                  ),
                                ),
                              const SizedBox(width: 3),
                              if (slotIdx < order.length - 1)
                                StudioPressable(
                                  semanticLabel: 'Move ${meta.name} right',
                                  onPressed: () =>
                                      _moveStage(state, slotIdx, slotIdx + 1),
                                  builder: (c, h, p, f) => Icon(
                                    FluentIcons.chevron_right,
                                    size: 9,
                                    color: h
                                        ? AppColors.enabledText
                                        : AppColors.subtitleText,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(
                                  child: SingleChildScrollView(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          meta.name,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                            color: AppColors.enabledText,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Wrap(
                                          spacing: 4,
                                          runSpacing: 4,
                                          children: activeFx.isEmpty
                                              ? [
                                                  Text(
                                                    'BYPASSED',
                                                    style: TextStyle(
                                                      fontFamily: 'Consolas',
                                                      fontSize: 8.5,
                                                      color: AppColors
                                                          .disabledText,
                                                    ),
                                                  ),
                                                ]
                                              : [
                                                  for (final fx in activeFx)
                                                    Container(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            horizontal: 4,
                                                            vertical: 1,
                                                          ),
                                                      decoration: BoxDecoration(
                                                        color: AppColors.accent
                                                            .withValues(
                                                              alpha: 0.16,
                                                            ),
                                                        borderRadius:
                                                            BorderRadius.circular(
                                                              1.5,
                                                            ),
                                                        border: Border.all(
                                                          color: AppColors.accent
                                                              .withValues(
                                                                alpha: 0.55,
                                                              ),
                                                          width: 0.7,
                                                        ),
                                                      ),
                                                      child: Text(
                                                        fx,
                                                        style: TextStyle(
                                                          fontFamily:
                                                              'Consolas',
                                                          fontSize: 8.5,
                                                          fontWeight:
                                                              FontWeight.w700,
                                                          color: AppColors.accentText,
                                                        ),
                                                      ),
                                                    ),
                                                ],
                                        ),
                                        const SizedBox(height: 4),
                                        tickerActive
                                            ? ValueListenableBuilder<
                                                SharedStats
                                              >(
                                                valueListenable:
                                                    state.statsNotifier,
                                                builder: (_, st, _) =>
                                                    buildPeakText(st),
                                              )
                                            : buildPeakText(
                                                state.statsNotifier.value,
                                              ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                // Vertical Output Peak Meter per device
                                tickerActive
                                    ? ValueListenableBuilder<SharedStats>(
                                        valueListenable: state.statsNotifier,
                                        builder: (_, st, _) =>
                                            buildVertMeter(st),
                                      )
                                    : buildVertMeter(state.statsNotifier.value),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
              if (slotIdx < order.length - 1)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Icon(
                      FluentIcons.forward,
                      size: 10,
                      color: AppColors.disabledText,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildApoAnalysisPanel(
    ViperState state,
    ({List<double> freqs, List<double> db, double peakGainDb}) analysis,
    double sr, {
    bool tickerActive = true,
  }) {
    final latencyMs = state.active.eq.enabled && state.active.eq.phaseMode == 2
        ? (512.0 / sr * 1000.0)
        : (state.active.arbEq.enabled ? (4096.0 / sr * 1000.0) : 0.0);
    Widget buildProps(SharedStats stats) {
      final blockUs = stats.blockFrames > 0
          ? stats.blockFrames / sr * 1e6
          : 10000.0;
      final cpuPct = state.effectiveMasterEnabled
          ? (stats.cpuMicroseconds / blockUs * 100.0).clamp(0.0, 100.0)
          : 0.0;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            'ANALYSIS PANEL',
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 8.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.5,
              color: AppColors.accentText,
            ),
          ),
          _propRow(
            'Peak:',
            formatSignedDb(analysis.peakGainDb),
          ),
          _propRow('Latency:', '${latencyMs.toStringAsFixed(1)} ms'),
          _propRow('Rate:', '${(sr / 1000.0).toStringAsFixed(1)} kHz'),
          _propRow('CPU:', '${cpuPct.toStringAsFixed(2)}%'),
        ],
      );
    }

    return Container(
      key: const ValueKey('apo_analysis_panel'),
      height: 92,
      decoration: BoxDecoration(
        color: AppColors.cardBackground,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Left EqualizerAPO Estimated Properties readout
          Container(
            width: 158,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              color: AppColors.panelBackground,
              border: Border(right: BorderSide(color: AppColors.divider)),
            ),
            child: tickerActive
                ? ValueListenableBuilder<SharedStats>(
                    valueListenable: state.statsNotifier,
                    builder: (_, stats, _) => buildProps(stats),
                  )
                : buildProps(state.statsNotifier.value),
          ),
          // Right EqualizerAPO Live Combined Transfer-Function Curve
          Expanded(
            child: Container(
              color: AppColors.crtBg,
              padding: const EdgeInsets.fromLTRB(4, 4, 6, 4),
              child: CustomPaint(
                painter: _ApoTransferCurvePainter(
                  freqs: analysis.freqs,
                  db: analysis.db,
                  gridColor: AppColors.crtGrid,
                  curveColor: AppColors.accent,
                  textColor: AppColors.disabledText,
                ),
                size: Size.infinite,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _propRow(String k, String v) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Flexible(
        child: Text(
          k,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 9.0, color: AppColors.subtitleText),
        ),
      ),
      const SizedBox(width: 4),
      Flexible(
        child: Text(
          v,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.right,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.0,
            fontWeight: FontWeight.w700,
            color: AppColors.enabledText,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    ],
  );

  Widget _endpointPill(String tag, String desc, Color col) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: col.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: col.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            tag,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 9.5,
              fontWeight: FontWeight.w800,
              color: col,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            desc,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 9.5,
              color: AppColors.subtitleText,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStageCard({
    required Key key,
    required ViperState state,
    required int stageId,
    required int slotIdx,
    required _StageMeta meta,
    required List<String> activeFx,
    required bool tickerActive,
    required VoidCallback? onMoveUp,
    required VoidCallback? onMoveDown,
  }) {
    final live = state.effectiveMasterEnabled && state.apoProcessing;
    Widget buildStagePeakMeter(SharedStats stats) {
      final rawPeak = (live && stageId < stats.stagePeakDb.length)
          ? stats.stagePeakDb[stageId]
          : -96.0;
      final safePeak = rawPeak.isFinite ? rawPeak : -96.0;
      final norm = ((safePeak + 60.0) / 60.0).clamp(0.0, 1.0);
      final hot = safePeak > -1.0;
      final warm = safePeak > -6.0;
      final meterColor = hot
          ? AppColors.danger
          : (warm ? AppColors.warning : AppColors.success);
      return SizedBox(
        width: 118,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              safePeak <= -90.0
                  ? '-∞ dBFS'
                  : '${safePeak.toStringAsFixed(1)} dBFS',
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: safePeak <= -90.0 ? AppColors.disabledText : meterColor,
              ),
            ),
            const SizedBox(height: 4),
            Container(
              height: 7,
              width: 118,
              decoration: BoxDecoration(
                color: AppColors.meterWell,
                borderRadius: BorderRadius.circular(3),
                border: Border.all(color: AppColors.hairline),
              ),
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: norm,
                child: Container(
                  decoration: BoxDecoration(
                    color: meterColor,
                    borderRadius: BorderRadius.circular(2.5),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      key: key,
      margin: const EdgeInsets.only(bottom: 7),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: AppColors.cardBackground,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(
          color: activeFx.isNotEmpty
              ? AppColors.accent.withValues(alpha: 0.48)
              : AppColors.hairline,
        ),
      ),
      child: Row(
        children: [
          ReorderableDragStartListener(
            index: slotIdx,
            child: MouseRegion(
              cursor: SystemMouseCursors.grab,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                decoration: BoxDecoration(
                  color: AppColors.recessedSurface,
                  borderRadius: BorderRadius.circular(2.5),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      FluentIcons.gripper_dots_vertical,
                      size: 12,
                      color: AppColors.subtitleText,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '0${slotIdx + 1}',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: activeFx.isNotEmpty
                            ? AppColors.accentText
                            : AppColors.subtitleText,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Icon(
            meta.icon,
            size: 15,
            color: activeFx.isNotEmpty
                ? AppColors.accentText
                : AppColors.subtitleText,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 3,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      meta.name,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.enabledText,
                      ),
                    ),
                    if (activeFx.isEmpty)
                      Text(
                        'BYPASSED',
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 9,
                          color: AppColors.disabledText,
                        ),
                      )
                    else
                      for (final fx in activeFx)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.accent.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(2.0),
                            border: Border.all(
                              color: AppColors.accent.withValues(alpha: 0.55),
                              width: 0.7,
                            ),
                          ),
                          child: Text(
                            fx,
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              color: AppColors.accentText,
                            ),
                          ),
                        ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  meta.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: AppColors.subtitleText,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          // Live Per-Stage Gain-Staging Peak Meter (isolated 60 fps subtree)
          tickerActive
              ? ValueListenableBuilder<SharedStats>(
                  valueListenable: state.statsNotifier,
                  builder: (_, stats, _) => buildStagePeakMeter(stats),
                )
              : buildStagePeakMeter(state.statsNotifier.value),
          const SizedBox(width: 8),
          IconButton(
            icon: Icon(
              FluentIcons.chevron_up,
              size: 11,
              color: onMoveUp != null
                  ? AppColors.enabledText
                  : AppColors.disabledText,
            ),
            onPressed: onMoveUp,
          ),
          IconButton(
            icon: Icon(
              FluentIcons.chevron_down,
              size: 11,
              color: onMoveDown != null
                  ? AppColors.enabledText
                  : AppColors.disabledText,
            ),
            onPressed: onMoveDown,
          ),
        ],
      ),
    );
  }
}

class _ApoTransferCurvePainter extends CustomPainter {
  final List<double> freqs;
  final List<double> db;
  final Color gridColor;
  final Color curveColor;
  final Color textColor;

  const _ApoTransferCurvePainter({
    required this.freqs,
    required this.db,
    required this.gridColor,
    required this.curveColor,
    required this.textColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 30 || size.height < 20 || freqs.length < 2) return;
    const padL = 24.0;
    const padB = 13.0;
    final plotW = size.width - padL - 4.0;
    final plotH = size.height - padB - 4.0;
    if (plotW <= 4 || plotH <= 4) return;

    final logMin = math.log(20.0);
    final logMax = math.log(20000.0);
    double xOf(double f) =>
        padL +
        ((math.log(f.clamp(20.0, 20000.0)) - logMin) / (logMax - logMin)) *
            plotW;
    double yOf(double g) =>
        4.0 + ((20.0 - g.clamp(-20.0, 20.0)) / 40.0) * plotH;

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 0.7;
    final lblStyle = TextStyle(
      fontFamily: 'Consolas',
      fontSize: 7.5,
      color: textColor,
    );

    for (final g in const [-20.0, -10.0, 0.0, 10.0, 20.0]) {
      final y = yOf(g);
      canvas.drawLine(
        Offset(padL, y),
        Offset(padL + plotW, y),
        g == 0.0
            ? (Paint()
                ..color = Colors.white.withValues(alpha: 0.25)
                ..strokeWidth = 0.9)
            : gridPaint,
      );
      if (g == -20.0 || g == 0.0 || g == 20.0) {
        final tp = StudioTextCache.get('${g.round()}', lblStyle);
        tp.paint(canvas, Offset(padL - tp.width - 3, y - tp.height * 0.5));
      }
    }

    for (final (f, lbl) in const [
      (50.0, '50'),
      (100.0, '100'),
      (500.0, '500'),
      (1000.0, '1k'),
      (5000.0, '5k'),
      (10000.0, '10k'),
      (20000.0, '20k'),
    ]) {
      final x = xOf(f);
      canvas.drawLine(Offset(x, 4.0), Offset(x, 4.0 + plotH), gridPaint);
      final tp = StudioTextCache.get(lbl, lblStyle);
      tp.paint(
        canvas,
        Offset(
          (x - tp.width * 0.5).clamp(padL, size.width - tp.width),
          4.0 + plotH + 1,
        ),
      );
    }

    final path = Path();
    for (int i = 0; i < freqs.length && i < db.length; i++) {
      final x = xOf(freqs[i]);
      final y = yOf(db[i].isFinite ? db[i] : 0.0);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = curveColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );
  }

  @override
  bool shouldRepaint(covariant _ApoTransferCurvePainter old) =>
      old.freqs != freqs ||
      old.db != db ||
      old.gridColor != gridColor ||
      old.curveColor != curveColor ||
      old.textColor != textColor;
}
