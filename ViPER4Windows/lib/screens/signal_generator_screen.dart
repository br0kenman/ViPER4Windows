import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/glass_card.dart';
import 'package:viper4windows/widgets/labeled_slider.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/visualizer_painters.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

class _GenModeInfo {
  final int mode;
  final String name;
  final String desc;

  const _GenModeInfo(this.mode, this.name, this.desc);
}

/// Built-in Reference Signal & Acoustic Test Generator Studio.
/// Drives the C++ APO `SignalGenerator` directly at the front of the DSP chain
/// and plots the live Transfer Function Delta Δ (Wet - Dry) below.
class SignalGeneratorScreen extends StatefulWidget {
  const SignalGeneratorScreen({super.key});

  @override
  State<SignalGeneratorScreen> createState() => _SignalGeneratorScreenState();
}

class _SignalGeneratorScreenState extends State<SignalGeneratorScreen> {
  static const List<_GenModeInfo> _modes = [
    _GenModeInfo(0, 'OFF', 'Generator muted: normal system audio'),
    _GenModeInfo(1, 'Pink Noise', '-3 dB/oct calibration & EQ curve testing'),
    _GenModeInfo(2, 'White Noise', 'Flat spectrum broadband impulse/driver check'),
    _GenModeInfo(3, 'Pure Sine', 'Precision single-frequency tone (20 Hz to 20 kHz)'),
    _GenModeInfo(4, 'Log Sweep', '6s continuous 20 Hz to 20 kHz frequency sweep'),
    _GenModeInfo(5, 'Polarity & L/R', '4s cycle: Left, Right, In-Phase, Out-of-Phase'),
    _GenModeInfo(6, 'Sub Resonance', '8s slow 20 Hz to 160 Hz bass/ear-cup resonance finder'),
  ];

  static const List<double> _quickFreqs = [
    30,
    40,
    60,
    100,
    250,
    440,
    1000,
    4000,
    10000,
    16000,
  ];

  final List<double> _smoothPre = List.filled(128, 0.0);
  final List<double> _smoothPost = List.filled(128, 0.0);
  SharedStats? _lastStats;
  bool _lastActive = false;
  Offset? _hoverPos;

  void _ingest(SharedStats stats, bool active) {
    if (identical(stats, _lastStats) && active == _lastActive) return;
    _lastStats = stats;
    _lastActive = active;
    if (!active) {
      _smoothPre.fillRange(0, 128, 0.0);
      _smoothPost.fillRange(0, 128, 0.0);
      return;
    }
    final pre = stats.preFxBands;
    final post = stats.visualizerBands;
    for (int i = 0; i < 128; i++) {
      final rawP = i < pre.length ? pre[i] : 0.0;
      final rawW = i < post.length ? post[i] : 0.0;
      final p = (rawP.isFinite && rawP > 0.0) ? rawP : 0.0;
      final w = (rawW.isFinite && rawW > 0.0) ? rawW : 0.0;
      _smoothPre[i] = p >= _smoothPre[i] ? p : _smoothPre[i] * 0.88 + p * 0.12;
      _smoothPost[i] = w >= _smoothPost[i] ? w : _smoothPost[i] * 0.88 + w * 0.12;
    }
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final state = context.watch<ViperState>();
    final mode = state.signalGenMode;
    final isRunning = mode != 0;
    final tickerActive = TickerMode.valuesOf(context).enabled;

    Widget buildScope(SharedStats stats) {
      final active = state.effectiveMasterEnabled && state.apoProcessing;
      final sr = state.apoSampleRate >= 8000
          ? state.apoSampleRate.toDouble()
          : 48000.0;
      _ingest(stats, active);
      return MouseRegion(
        onHover: (e) => setState(() => _hoverPos = e.localPosition),
        onExit: (_) => setState(() => _hoverPos = null),
        child: CustomPaint(
          painter: DeltaTransferPainter(
            preBands: _smoothPre,
            postBands: _smoothPost,
            sampleRate: sr,
            hoverPos: _hoverPos,
          ),
          size: Size.infinite,
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final textScale = (MediaQuery.textScalerOf(context).scale(14.0) / 14.0)
            .clamp(1.0, 2.5);
        final compactHeight = constraints.maxHeight < 560.0 * textScale;
        final scopeWidget = Container(
          decoration: BoxDecoration(
            color: AppColors.meterWell,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(color: AppColors.hairline),
          ),
          clipBehavior: Clip.antiAlias,
          child: tickerActive
              ? ValueListenableBuilder<SharedStats>(
                  valueListenable: state.statsNotifier,
                  builder: (_, stats, _) => buildScope(stats),
                )
              : buildScope(state.statsNotifier.value),
        );

        final headerAndControls = <Widget>[
          Row(
            children: [
              Expanded(
                child: Text(
                  'Injects sample-accurate test signals at DSP input (hard-capped <= -3 dBFS for hearing & speaker safety)',
                  style: TextStyle(fontSize: 11.5, color: AppColors.subtitleText),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                style: ButtonStyle(
                  backgroundColor: WidgetStateProperty.all(
                    isRunning
                        ? AppColors.danger
                        : AppColors.recessedSurface,
                  ),
                  foregroundColor: WidgetStateProperty.all(
                    isRunning ? const Color(0xFF140707) : AppColors.disabledText,
                  ),
                ),
                onPressed: isRunning
                    ? () => state.setSignalGenerator(mode: 0)
                    : null,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isRunning ? FluentIcons.stop_solid : FluentIcons.pause,
                      size: 10,
                    ),
                    const SizedBox(width: 6),
                    LockedTextWidth(
                      sizerSamples: const ['STOP GEN', 'STANDBY'],
                      style: const TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                      child: Text(
                        isRunning ? 'STOP GEN' : 'STANDBY',
                        maxLines: 1,
                        softWrap: false,
                        style: const TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // 7 Mode Selector Grid
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final m in _modes)
                Builder(
                  builder: (_) {
                    final selected = mode == m.mode;
                    final toneColor = m.mode == 0
                        ? AppColors.subtitleText
                        : AppColors.accent;
                    return StudioPressable(
                      semanticLabel: 'Signal generator mode ${m.name}',
                      selected: selected,
                      borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                      onPressed: () => state.setSignalGenerator(mode: m.mode),
                      builder: (context, hovered, pressed, focused) {
                        return AnimatedContainer(
                          duration: const Duration(milliseconds: 120),
                          width: 184,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: selected
                                ? toneColor.withValues(alpha: 0.16)
                                : (hovered
                                      ? AppColors.surfaceHover
                                      : AppColors.cardBackground),
                            borderRadius: BorderRadius.circular(2.5),
                            border: Border.all(
                              color: focused
                                  ? AppColors.accent
                                  : (selected
                                        ? toneColor
                                        : (hovered
                                              ? AppColors.hairlineHover
                                              : AppColors.hairline)),
                              width: 1.0,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: selected
                                          ? (m.mode == 0
                                                ? AppColors.subtitleText
                                                : AppColors.accent)
                                          : AppColors.disabledText,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      m.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: selected
                                            ? AppColors.enabledText
                                            : AppColors.subtitleText,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 3),
                              Text(
                                m.desc,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10,
                                  color: AppColors.subtitleText,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
            ],
          ),
          const SizedBox(height: 12),
          // Parameters + Live Generator Readout (60 fps stats scoped strictly to active sweep/sine readout pill)
          GlassCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    Builder(
                      builder: (_) {
                        Widget buildPill(SharedStats stats) {
                          final rawHz =
                              (stats.signalGenCurrentHz.isFinite &&
                                  stats.signalGenCurrentHz > 1.0)
                              ? stats.signalGenCurrentHz
                              : state.signalGenFreqHz;
                          final hz = isRunning ? rawHz : 0.0;
                          final note = hz > 16.0
                              ? VizMath.freqToNote(hz)
                              : '--';
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.recessedSurface,
                              borderRadius: BorderRadius.circular(2.5),
                              border: Border.all(
                                color: isRunning
                                    ? AppColors.accent
                                    : AppColors.hairline,
                              ),
                            ),
                            child: LockedTextWidth(
                              sizerSamples: const [
                                'STANDBY  •  Select signal',
                                '19.99 kHz  (D#10 -49¢)  •  -48.0 dBFS',
                                'WHITE NOISE  •  -48.0 dBFS',
                              ],
                              alignment: Alignment.centerLeft,
                              style: const TextStyle(
                                fontFamily: 'Consolas',
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                              child: Text(
                                isRunning
                                    ? (mode == 1
                                          ? 'PINK NOISE  •  ${state.signalGenLevelDb.toStringAsFixed(1)} dBFS'
                                          : (mode == 2
                                                ? 'WHITE NOISE  •  ${state.signalGenLevelDb.toStringAsFixed(1)} dBFS'
                                                : '${VizMath.formatFreq(hz)}  ($note)  •  ${state.signalGenLevelDb.toStringAsFixed(1)} dBFS'))
                                    : 'STANDBY  •  Select signal',
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontFamily: 'Consolas',
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                  color: isRunning
                                      ? AppColors.accentText
                                      : AppColors.disabledText,
                                ),
                              ),
                            ),
                          );
                        }

                        if (!(tickerActive && isRunning && mode >= 3)) {
                          return buildPill(state.statsNotifier.value);
                        }
                        return ValueListenableBuilder<SharedStats>(
                          valueListenable: state.statsNotifier,
                          builder: (_, stats, _) => buildPill(stats),
                        );
                      },
                    ),
                    ToggleSwitch(
                      checked: state.signalGenReplaceAudio,
                      content: LockedTextWidth(
                        sizerSamples: const [
                          'Replace Host Audio',
                          'Mix with Host Audio',
                        ],
                        alignment: Alignment.centerLeft,
                        style: const TextStyle(fontSize: 11.5),
                        child: Text(
                          state.signalGenReplaceAudio
                              ? 'Replace Host Audio'
                              : 'Mix with Host Audio',
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppColors.subtitleText,
                          ),
                        ),
                      ),
                      onChanged: (v) =>
                          state.setSignalGenerator(replaceAudio: v),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                LabeledSlider(
                  label: 'Output Level',
                  value: state.signalGenLevelDb.clamp(-48.0, -3.0),
                  min: -48.0,
                  max: -3.0,
                  decimals: 1,
                  unit: 'dBFS',
                  valueWidth: 118.0,
                  valueFormatter: (v) => '${v.toStringAsFixed(1)} dBFS',
                  onChanged: (v) => state.setSignalGenerator(levelDb: v),
                ),
                // Log-mapped Pure Sine frequency slider (20 Hz..20 kHz)
                LabeledSlider(
                  label: 'Sine Frequency',
                  value: (math.log(state.signalGenFreqHz.clamp(20.0, 20000.0)) /
                      math.ln10),
                  min: math.log(20.0) / math.ln10,
                  max: math.log(20000.0) / math.ln10,
                  decimals: 1,
                  unit: 'Hz',
                  valueWidth: 118.0,
                  valueFormatter: (logV) {
                    final f = math.pow(10.0, logV).toDouble();
                    return '${VizMath.formatFreq(f)} (${VizMath.freqToNote(f)})';
                  },
                  onChanged: (logV) => state.setSignalGenerator(
                    freqHz: math.pow(10.0, logV).toDouble(),
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: [
                    for (final hz in _quickFreqs)
                      Builder(
                        builder: (_) {
                          final activeHz = (state.signalGenFreqHz - hz).abs() < 1.5;
                          return StudioPressable(
                            semanticLabel: 'Set sine frequency ${VizMath.formatFreq(hz)}',
                            selected: activeHz,
                            borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                            onPressed: () => state.setSignalGenerator(
                              mode: mode == 0 ? 3 : mode,
                              freqHz: hz,
                            ),
                            builder: (context, hovered, pressed, focused) {
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: activeHz
                                      ? AppColors.accent.withValues(alpha: 0.22)
                                      : (hovered
                                            ? AppColors.surfaceHover
                                            : AppColors.recessedSurface),
                                  borderRadius: BorderRadius.circular(2.5),
                                  border: Border.all(
                                    color: focused || activeHz
                                        ? AppColors.accent
                                        : (hovered
                                              ? AppColors.hairlineHover
                                              : AppColors.hairline),
                                  ),
                                ),
                                child: Text(
                                  VizMath.formatFreq(hz),
                                  style: TextStyle(
                                    fontFamily: 'Consolas',
                                    fontSize: 10,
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
              ],
            ),
          ),
          const SizedBox(height: 12),
        ];

        if (compactHeight) {
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ...headerAndControls,
                SizedBox(height: 190, child: scopeWidget),
              ],
            ),
          );
        }

        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ...headerAndControls,
              Expanded(child: scopeWidget),
            ],
          ),
        );
      },
    );
  }
}
