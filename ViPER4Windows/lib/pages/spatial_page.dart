import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/effect_card.dart';
import 'package:viper4windows/widgets/labeled_slider.dart';
import 'package:viper4windows/widgets/rack_grid.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';

class SpatialPage extends StatelessWidget {
  const SpatialPage({super.key});

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final state = context.watch<ViperState>();
    final l = S.of(context)!;

    final s = state.active;
    final activeCount = state.masterEnabled
        ? [
            s.fieldSurround.enabled,
            s.diffSurround.enabled,
            s.vhe.enabled,
            s.reverb.enabled,
            s.stereoImager.enabled,
            s.stereoImager.bassMonoEnabled,
            s.bs2b.enabled,
            s.cure.enabled,
          ].where((e) => e).length
        : 0;

    return ScaffoldPage.scrollable(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        StudioPageHeader(
          title: l.pageSpatial,
          subtitle:
              'Soundstage width, VHE binaural room, reverberation, BS2B crossfeed & protection',
          activeModuleCount: activeCount,
        ),
        ResponsiveRackGrid(
          children: [
            _buildFieldSurround(state, l),
            _buildDiffSurround(state, l),
            _buildVhe(state, l),
            _buildReverberation(state, l),
            _buildStereoImager(state, l),
            _buildBassMono(state, l),
            _buildBs2b(state, l),
            _buildCure(state, l),
          ],
        ),
      ],
    );
  }

  Widget _buildBs2b(ViperState state, S l) {
    return _Bs2bSection(state: state, l: l);
  }

  Widget _buildFieldSurround(ViperState state, S l) {
    return EffectCard(
      title: l.fieldSurround,
      masterEnabled: state.masterEnabled,
      enabled: state.active.fieldSurround.enabled,
      onToggle: (v) => state.update((s) => s.fieldSurround.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          LabeledSlider(
            label: l.widening,
            value: state.active.fieldSurround.widening.toDouble(),
            min: 0,
            max: 8,
            divisions: 8,
            onChanged: (v) =>
                state.update((s) => s.fieldSurround.widening = v.round()),
          ),
          LabeledSlider(
            label: l.midImage,
            value: state.active.fieldSurround.midImage.toDouble(),
            min: 0,
            max: 10,
            divisions: 10,
            onChanged: (v) =>
                state.update((s) => s.fieldSurround.midImage = v.round()),
          ),
          LabeledSlider(
            label: l.depth,
            value: state.active.fieldSurround.depth.toDouble(),
            min: 0,
            max: 10,
            divisions: 10,
            onChanged: (v) =>
                state.update((s) => s.fieldSurround.depth = v.round()),
          ),
        ],
      ),
    );
  }

  Widget _buildDiffSurround(ViperState state, S l) {
    return EffectCard(
      title: l.differentialSurround,
      masterEnabled: state.masterEnabled,
      enabled: state.active.diffSurround.enabled,
      onToggle: (v) => state.update((s) => s.diffSurround.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          LabeledSlider(
            label: l.delay,
            value: state.active.diffSurround.delay.toDouble(),
            min: 1,
            max: 20,
            divisions: 19,
            unit: 'ms',
            valueFormatter: (v) => '${v.round()} ms',
            onChanged: (v) =>
                state.update((s) => s.diffSurround.delay = v.round()),
          ),
          Row(
            children: [
              SizedBox(
                width: 104,
                child: Text(
                  l.diffSurroundReverse,
                  style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
                ),
              ),
              ToggleSwitch(
                checked: state.active.diffSurround.reverse,
                onChanged: state.masterEnabled
                    ? (v) => state.update((s) => s.diffSurround.reverse = v)
                    : null,
              ),
            ],
          ),
          LabeledSlider(
            label: l.wetDryMix,
            value: state.active.diffSurround.wetDryMix.toDouble(),
            min: 0,
            max: 100,
            unit: '%',
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) =>
                state.update((s) => s.diffSurround.wetDryMix = v.round()),
          ),
          LabeledSlider(
            label: l.lpCutoff,
            value: state.active.diffSurround.lpCutoff.toDouble(),
            min: 0,
            max: 20000,
            unit: 'Hz',
            valueFormatter: (v) => v.round() == 0 ? 'Off' : '${v.round()} Hz',
            onChanged: (v) =>
                state.update((s) => s.diffSurround.lpCutoff = v.round()),
          ),
        ],
      ),
    );
  }

  Widget _buildVhe(ViperState state, S l) {
    return EffectCard(
      title: l.headphoneSurroundPlus,
      masterEnabled: state.masterEnabled,
      enabled: state.active.vhe.enabled,
      onToggle: (v) => state.update((s) => s.vhe.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          LabeledSlider(
            label: l.quality,
            value: state.active.vhe.quality.toDouble(),
            min: 0,
            max: 4,
            divisions: 4,
            onChanged: (v) => state.update((s) => s.vhe.quality = v.round()),
          ),
        ],
      ),
    );
  }

  static const List<({String name, int size, int width, int damp, int wet, int dry})>
      _reverbPresets = [
    (name: 'Studio Booth', size: 2, width: 4, damp: 7, wet: 18, dry: 85),
    (name: 'Small Room', size: 3, width: 5, damp: 6, wet: 24, dry: 80),
    (name: 'Living Room', size: 4, width: 6, damp: 5, wet: 28, dry: 78),
    (name: 'Medium Hall', size: 6, width: 8, damp: 4, wet: 35, dry: 72),
    (name: 'Concert Hall', size: 8, width: 9, damp: 3, wet: 42, dry: 68),
    (name: 'Grand Cathedral', size: 10, width: 10, damp: 2, wet: 52, dry: 60),
    (name: 'Vocal Plate', size: 5, width: 7, damp: 6, wet: 30, dry: 80),
    (name: 'Warm Chamber', size: 5, width: 6, damp: 8, wet: 32, dry: 75),
  ];

  Widget _buildReverberation(ViperState state, S l) {
    return EffectCard(
      title: l.reverberation,
      masterEnabled: state.masterEnabled,
      enabled: state.active.reverb.enabled,
      onToggle: (v) => state.update((s) => s.reverb.enabled = v),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              for (final preset in _reverbPresets)
                Builder(
                  builder: (_) {
                    final selected =
                        state.active.reverb.roomSize == preset.size &&
                        state.active.reverb.wet == preset.wet;
                    return StudioPressable(
                      semanticLabel: 'Reverb preset ${preset.name}',
                      selected: selected,
                      borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                      onPressed: () => state.update((s) {
                        s.reverb.roomSize = preset.size;
                        s.reverb.width = preset.width;
                        s.reverb.roomDampening = preset.damp;
                        s.reverb.wet = preset.wet;
                        s.reverb.dry = preset.dry;
                      }),
                      builder: (context, hovered, pressed, focused) {
                        return Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: selected
                                ? AppColors.accent.withValues(alpha: 0.20)
                                : (hovered
                                      ? AppColors.surfaceHover
                                      : AppColors.recessedSurface),
                            borderRadius: BorderRadius.circular(2.5),
                            border: Border.all(
                              color: focused || selected
                                  ? AppColors.accent
                                  : (hovered
                                        ? AppColors.hairlineHover
                                        : AppColors.hairline),
                            ),
                          ),
                          child: Text(
                            preset.name,
                            style: TextStyle(
                              fontSize: 10.5,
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
          const SizedBox(height: 8),
          LabeledSlider(
            label: l.roomSize,
            value: state.active.reverb.roomSize.toDouble(),
            min: 0,
            max: 10,
            divisions: 10,
            onChanged: (v) =>
                state.update((s) => s.reverb.roomSize = v.round()),
          ),
          LabeledSlider(
            label: l.width,
            value: state.active.reverb.width.toDouble(),
            min: 0,
            max: 10,
            divisions: 10,
            onChanged: (v) => state.update((s) => s.reverb.width = v.round()),
          ),
          LabeledSlider(
            label: l.dampening,
            value: state.active.reverb.roomDampening.toDouble(),
            min: 0,
            max: 10,
            divisions: 10,
            onChanged: (v) =>
                state.update((s) => s.reverb.roomDampening = v.round()),
          ),
          LabeledSlider(
            label: l.wetSignal,
            value: state.active.reverb.wet.toDouble(),
            min: 0,
            max: 100,
            unit: '%',
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) => state.update((s) => s.reverb.wet = v.round()),
          ),
          LabeledSlider(
            label: l.drySignal,
            value: state.active.reverb.dry.toDouble(),
            min: 0,
            max: 100,
            unit: '%',
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) => state.update((s) => s.reverb.dry = v.round()),
          ),
        ],
      ),
    );
  }

  Widget _buildStereoImager(ViperState state, S l) {
    return EffectCard(
      title: l.stereoImager,
      masterEnabled: state.masterEnabled,
      enabled: state.active.stereoImager.enabled,
      onToggle: (v) => state.update((s) => s.stereoImager.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          LabeledSlider(
            label: l.lowWidth,
            value: state.active.stereoImager.lowWidth.toDouble(),
            min: 0,
            max: 200,
            unit: '%',
            showCenterTick: true,
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) =>
                state.update((s) => s.stereoImager.lowWidth = v.round()),
          ),
          LabeledSlider(
            label: l.midWidth,
            value: state.active.stereoImager.midWidth.toDouble(),
            min: 0,
            max: 200,
            unit: '%',
            showCenterTick: true,
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) =>
                state.update((s) => s.stereoImager.midWidth = v.round()),
          ),
          LabeledSlider(
            label: l.highWidth,
            value: state.active.stereoImager.highWidth.toDouble(),
            min: 0,
            max: 200,
            unit: '%',
            showCenterTick: true,
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) =>
                state.update((s) => s.stereoImager.highWidth = v.round()),
          ),
          LabeledSlider(
            label: l.lowCrossover,
            value: state.active.stereoImager.lowCrossover.toDouble(),
            min: 80,
            max: 400,
            unit: 'Hz',
            valueFormatter: (v) => '${v.round()} Hz',
            onChanged: (v) =>
                state.update((s) => s.stereoImager.lowCrossover = v.round()),
          ),
          LabeledSlider(
            label: l.highCrossover,
            value: state.active.stereoImager.highCrossover.toDouble(),
            min: 2000,
            max: 8000,
            unit: 'Hz',
            valueFormatter: (v) => '${v.round()} Hz',
            onChanged: (v) =>
                state.update((s) => s.stereoImager.highCrossover = v.round()),
          ),
        ],
      ),
    );
  }

  Widget _buildBassMono(ViperState state, S l) {
    final imager = state.active.stereoImager;
    return EffectCard(
      title: 'Bass Mono Crossover (LR4)',
      subtitle:
          'Studio Utility: phase-coherent 24 dB/oct Linkwitz-Riley sums sub-bass < X Hz to pure mono',
      masterEnabled: state.masterEnabled,
      enabled: imager.bassMonoEnabled,
      onToggle: (v) =>
          state.update((s) => s.stereoImager.bassMonoEnabled = v),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final hz in const [60, 80, 100, 120, 160, 200])
                StudioPressable(
                  semanticLabel: 'Bass mono cutoff $hz Hz',
                  selected: imager.bassMonoCutoffHz == hz,
                  borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                  onPressed: () => state.update(
                    (s) => s.stereoImager.bassMonoCutoffHz = hz,
                  ),
                  builder: (context, hovered, pressed, focused) {
                    final sel = imager.bassMonoCutoffHz == hz;
                    return Container(
                      width: 56,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      decoration: BoxDecoration(
                        color: sel
                            ? AppColors.accent.withValues(alpha: 0.22)
                            : (hovered
                                  ? AppColors.surfaceHover
                                  : AppColors.recessedSurface),
                        borderRadius: BorderRadius.circular(2.5),
                        border: Border.all(
                          color: focused || sel
                              ? AppColors.accent
                              : (hovered
                                    ? AppColors.hairlineHover
                                    : AppColors.hairline),
                        ),
                      ),
                      child: Text(
                        '$hz Hz',
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: AppColors.enabledText,
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          LabeledSlider(
            label: 'Mono Below',
            value: imager.bassMonoCutoffHz.toDouble().clamp(40.0, 300.0),
            min: 40,
            max: 300,
            divisions: 260,
            unit: 'Hz',
            valueFormatter: (v) => '< ${v.round()} Hz',
            onChanged: (v) => state.update(
              (s) => s.stereoImager.bassMonoCutoffHz = v.round(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCure(ViperState state, S l) {
    return EffectCard(
      title: l.auditorySystemProtection,
      masterEnabled: state.masterEnabled,
      enabled: state.active.cure.enabled,
      onToggle: (v) => state.update((s) => s.cure.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          Row(
            children: [
              SizedBox(
                width: 104,
                child: Text(
                  l.preset,
                  style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
                ),
              ),
              Expanded(
                child: ComboBox<int>(
                  value: state.active.cure.strength,
                  items: [
                    ComboBoxItem(value: 0, child: Text(l.mild)),
                    ComboBoxItem(value: 1, child: Text(l.medium)),
                    ComboBoxItem(value: 2, child: Text(l.strong)),
                  ],
                  onChanged: (v) {
                    if (v != null) state.update((s) => s.cure.strength = v);
                  },
                  isExpanded: true,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// BS2B crossfeed card (JDSP4Linux / Boris Mikhaylov Bauer stereophonic-to-binaural).
/// Sliders are always directly editable; dragging any slider switches the
/// preset dropdown to Custom cleanly without locking controls.
class _Bs2bSection extends StatefulWidget {
  final ViperState state;
  final S l;

  const _Bs2bSection({required this.state, required this.l});

  @override
  State<_Bs2bSection> createState() => _Bs2bSectionState();
}

class _Bs2bSectionState extends State<_Bs2bSection> {
  static const List<({String name, int fcut, int feed})> _presets = [
    (name: 'Default (700 Hz / 4.5 dB)', fcut: 700, feed: 45),
    (name: 'Chu Moy (700 Hz / 6.0 dB)', fcut: 700, feed: 60),
    (name: 'Jan Meier (650 Hz / 9.5 dB)', fcut: 650, feed: 95),
    (name: 'Strong Binaural (700 Hz / 2.5 dB)', fcut: 700, feed: 25),
  ];

  bool _customSelected = false;

  @override
  void didUpdateWidget(covariant _Bs2bSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Reset sticky custom flag when switching HP<->SPK or loading a preset
    if (oldWidget.state.fxType != widget.state.fxType) {
      _customSelected = false;
    }
  }

  int _presetIndex(int fcut, int feed) {
    if (_customSelected) return _presets.length;
    for (int i = 0; i < _presets.length; i++) {
      if (_presets[i].fcut == fcut && _presets[i].feed == feed) return i;
    }
    return _presets.length;
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final l = widget.l;
    final bs2b = state.active.bs2b;
    final selected = _presetIndex(bs2b.fcut, bs2b.feed);

    return EffectCard(
      title: 'BS2B Crossfeed',
      subtitle: 'Bauer stereophonic-to-binaural (lower feed dB = stronger crossfeed)',
      masterEnabled: state.masterEnabled,
      enabled: bs2b.enabled,
      onToggle: (v) => state.setBs2bEnabled(v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          Row(
            children: [
              SizedBox(
                width: 104,
                child: Text(
                  l.preset,
                  style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
                ),
              ),
              Expanded(
                child: ComboBox<int>(
                  value: selected,
                  items: [
                    for (int i = 0; i < _presets.length; i++)
                      ComboBoxItem(value: i, child: Text(_presets[i].name)),
                    ComboBoxItem(
                      value: _presets.length,
                      child: const Text('Custom'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    setState(() => _customSelected = v == _presets.length);
                    if (v < _presets.length) {
                      state.setBs2bPreset(_presets[v].fcut, _presets[v].feed);
                    }
                  },
                  isExpanded: true,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          LabeledSlider(
            label: 'Cut Frequency',
            value: bs2b.fcut.toDouble(),
            min: 300,
            max: 2000,
            unit: 'Hz',
            valueFormatter: (v) => '${v.round()} Hz',
            onChanged: (v) {
              setState(() => _customSelected = true);
              state.setBs2bFcut(v.round());
            },
          ),
          LabeledSlider(
            label: 'Feed Attenuation',
            value: bs2b.feed.toDouble(),
            min: 10,
            max: 150,
            decimals: 1,
            unit: 'dB',
            toDisplay: (raw) => raw / 10.0,
            fromDisplay: (disp) => disp * 10.0,
            valueFormatter: (v) => '${(v / 10.0).toStringAsFixed(1)} dB',
            onChanged: (v) {
              setState(() => _customSelected = true);
              state.setBs2bFeed(v.round());
            },
          ),
        ],
      ),
    );
  }
}
