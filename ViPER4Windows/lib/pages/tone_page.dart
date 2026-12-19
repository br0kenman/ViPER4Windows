import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/effect_card.dart';
import 'package:viper4windows/widgets/labeled_slider.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/rack_grid.dart';

class TonePage extends StatelessWidget {
  const TonePage({super.key});

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final state = context.watch<ViperState>();
    final l = S.of(context)!;

    final s = state.active;
    final activeCount = state.masterEnabled
        ? [
            s.fletcherMunson.enabled,
            s.bass.enabled,
            s.bassMono.enabled,
            s.psychoBass.enabled,
            s.clarity.enabled,
            s.vse.enabled,
            s.tube.enabled,
            s.analog.enabled,
          ].where((e) => e).length
        : 0;

    return ScaffoldPage.scrollable(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        StudioPageHeader(
          title: l.pageTone,
          subtitle:
              'Sub-bass synthesis, psychoacoustic harmonics, clarity & analog saturation',
          activeModuleCount: activeCount,
        ),
        ResponsiveRackGrid(
          children: [
            _buildFletcherMunson(state, l),
            _buildViperBass(state, l),
            _buildViperBassMono(state, l),
            _buildPsychoBass(state, l),
            _buildViperClarity(state, l),
            _buildSpectrumExtension(state, l),
            _buildTubeSimulator(state, l),
            _buildAnalogX(state, l),
          ],
        ),
      ],
    );
  }

  Widget _buildFletcherMunson(ViperState state, S l) {
    final fm = state.active.fletcherMunson;
    final volPct = state.systemVolumePct.clamp(0, 100);
    // Exact preview matching C++ FletcherMunson.cpp ISO 226:2003 curve
    final double volNorm = volPct / 100.0;
    final double deficit = volNorm < 0.80
        ? ((0.80 - volNorm) / 0.80).clamp(0.0, 1.0)
        : 0.0;
    final double amount = (fm.strength / 100.0) * deficit;
    final double bassDb = 11.5 * amount;
    final double airDb = 4.5 * amount;
    final double midDb = -1.6 * amount;
    final bool activeComp = fm.enabled && amount > 0.01;

    return EffectCard(
      title: 'Fletcher-Munson Equal-Loudness (ISO 226)',
      subtitle: 'Auto-compensates perceived bass & air loss at low Windows system volume',
      masterEnabled: state.masterEnabled,
      enabled: fm.enabled,
      onToggle: (v) => state.update((s) => s.fletcherMunson.enabled = v),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: AppColors.recessedSurface,
              borderRadius: BorderRadius.circular(2.5),
              border: Border.all(
                color: activeComp
                    ? AppColors.accent.withValues(alpha: 0.55)
                    : AppColors.hairline,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: activeComp
                        ? AppColors.accent
                        : AppColors.disabledText,
                  ),
                ),
                const SizedBox(width: 8),
                LockedTextWidth(
                  sizerSamples: const ['WIN VOL 100%'],
                  alignment: Alignment.centerLeft,
                  style: const TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                  child: Text(
                    'WIN VOL $volPct%',
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      color: AppColors.enabledText,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    volPct >= 80
                        ? 'Reference Loudness (≥80%): 0.0 dB transparent bypass'
                        : 'Low +${bassDb.toStringAsFixed(1)} dB (78 Hz)  •  Mid ${midDb.toStringAsFixed(1)} dB (3.1 kHz)  •  Air +${airDb.toStringAsFixed(1)} dB (9.5 kHz)',
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 10,
                      color: activeComp
                          ? AppColors.accentText
                          : AppColors.subtitleText,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          LabeledSlider(
            label: 'Strength',
            value: fm.strength.toDouble().clamp(0.0, 100.0),
            min: 0,
            max: 100,
            divisions: 100,
            unit: '%',
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) =>
                state.update((s) => s.fletcherMunson.strength = v.round()),
          ),
        ],
      ),
    );
  }

  Widget _buildViperBass(ViperState state, S l) {
    final isSubwoofer = state.active.bass.mode == 2;
    return EffectCard(
      title: l.viperBass,
      masterEnabled: state.masterEnabled,
      enabled: state.active.bass.enabled,
      onToggle: (v) => state.update((s) => s.bass.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          Row(
            children: [
              SizedBox(
                width: 104,
                child: Text(
                  l.mode,
                  style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
                ),
              ),
              Expanded(
                child: ComboBox<int>(
                  value: state.active.bass.mode,
                  items: [
                    ComboBoxItem(value: 0, child: Text(l.bassNatural)),
                    ComboBoxItem(value: 1, child: Text(l.bassPureBass)),
                    ComboBoxItem(value: 2, child: Text(l.bassSubwoofer)),
                  ],
                  onChanged: (v) {
                    if (v != null) state.update((s) => s.bass.mode = v);
                  },
                  isExpanded: true,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          LabeledSlider(
            label: l.frequency,
            value: state.active.bass.frequency.toDouble(),
            min: 0,
            max: 135,
            divisions: 135,
            unit: 'Hz',
            enabled: !isSubwoofer,
            toDisplay: (raw) => raw + 15.0,
            fromDisplay: (disp) => disp - 15.0,
            valueFormatter: (v) => '${v.round() + 15} Hz',
            onChanged: (v) =>
                state.update((s) => s.bass.frequency = v.round()),
          ),
          LabeledSlider(
            label: l.gain,
            value: state.active.bass.gain.toDouble(),
            min: 50,
            max: 1000,
            decimals: 1,
            unit: 'x',
            toDisplay: (raw) => raw / 100.0,
            fromDisplay: (disp) => disp * 100.0,
            valueFormatter: (v) => '${(v / 100).toStringAsFixed(1)}x',
            onChanged: (v) => state.update((s) => s.bass.gain = v.round()),
          ),
          Row(
            children: [
              SizedBox(
                width: 104,
                child: Text(
                  l.antiPop,
                  style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
                ),
              ),
              ToggleSwitch(
                checked: state.active.bass.antiPop,
                onChanged: state.masterEnabled
                    ? (v) => state.update((s) => s.bass.antiPop = v)
                    : null,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildViperBassMono(ViperState state, S l) {
    final isSubwoofer = state.active.bassMono.mode == 2;
    return EffectCard(
      title: l.viperBassMono,
      masterEnabled: state.masterEnabled,
      enabled: state.active.bassMono.enabled,
      onToggle: (v) => state.update((s) => s.bassMono.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          Row(
            children: [
              SizedBox(
                width: 104,
                child: Text(
                  l.mode,
                  style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
                ),
              ),
              Expanded(
                child: ComboBox<int>(
                  value: state.active.bassMono.mode,
                  items: [
                    ComboBoxItem(value: 0, child: Text(l.bassNatural)),
                    ComboBoxItem(value: 1, child: Text(l.bassPureBass)),
                    ComboBoxItem(value: 2, child: Text(l.bassSubwoofer)),
                  ],
                  onChanged: (v) {
                    if (v != null) state.update((s) => s.bassMono.mode = v);
                  },
                  isExpanded: true,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          LabeledSlider(
            label: l.frequency,
            value: state.active.bassMono.frequency.toDouble(),
            min: 0,
            max: 135,
            divisions: 135,
            unit: 'Hz',
            enabled: !isSubwoofer,
            toDisplay: (raw) => raw + 15.0,
            fromDisplay: (disp) => disp - 15.0,
            valueFormatter: (v) => '${v.round() + 15} Hz',
            onChanged: (v) =>
                state.update((s) => s.bassMono.frequency = v.round()),
          ),
          LabeledSlider(
            label: l.gain,
            value: state.active.bassMono.gain.toDouble(),
            min: 50,
            max: 1000,
            decimals: 1,
            unit: 'x',
            toDisplay: (raw) => raw / 100.0,
            fromDisplay: (disp) => disp * 100.0,
            valueFormatter: (v) => '${(v / 100).toStringAsFixed(1)}x',
            onChanged: (v) => state.update((s) => s.bassMono.gain = v.round()),
          ),
          Row(
            children: [
              SizedBox(
                width: 104,
                child: Text(
                  l.antiPop,
                  style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
                ),
              ),
              ToggleSwitch(
                checked: state.active.bassMono.antiPop,
                onChanged: state.masterEnabled
                    ? (v) => state.update((s) => s.bassMono.antiPop = v)
                    : null,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPsychoBass(ViperState state, S l) {
    return EffectCard(
      title: l.psychoBass,
      masterEnabled: state.masterEnabled,
      enabled: state.active.psychoBass.enabled,
      onToggle: (v) => state.update((s) => s.psychoBass.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          LabeledSlider(
            label: l.cutoff,
            value: state.active.psychoBass.cutoff.toDouble(),
            min: 60,
            max: 150,
            unit: 'Hz',
            valueFormatter: (v) => '${v.round()} Hz',
            onChanged: (v) =>
                state.update((s) => s.psychoBass.cutoff = v.round()),
          ),
          LabeledSlider(
            label: l.intensity,
            value: state.active.psychoBass.intensity.toDouble(),
            min: 0,
            max: 100,
            divisions: 100,
            unit: '%',
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) =>
                state.update((s) => s.psychoBass.intensity = v.round()),
          ),
          LabeledSlider(
            label: l.harmonicOrder,
            value: state.active.psychoBass.harmonicOrder.toDouble(),
            min: 2,
            max: 5,
            divisions: 3,
            onChanged: (v) =>
                state.update((s) => s.psychoBass.harmonicOrder = v.round()),
          ),
          LabeledSlider(
            label: l.originalLevel,
            value: state.active.psychoBass.originalLevel.toDouble(),
            min: 0,
            max: 100,
            divisions: 100,
            unit: '%',
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) =>
                state.update((s) => s.psychoBass.originalLevel = v.round()),
          ),
        ],
      ),
    );
  }

  Widget _buildViperClarity(ViperState state, S l) {
    return EffectCard(
      title: l.viperClarity,
      masterEnabled: state.masterEnabled,
      enabled: state.active.clarity.enabled,
      onToggle: (v) => state.update((s) => s.clarity.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          Row(
            children: [
              SizedBox(
                width: 104,
                child: Text(
                  l.mode,
                  style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
                ),
              ),
              Expanded(
                child: ComboBox<int>(
                  value: state.active.clarity.mode,
                  items: [
                    ComboBoxItem(value: 0, child: Text(l.clarityNatural)),
                    ComboBoxItem(value: 1, child: Text(l.clarityOZone)),
                    ComboBoxItem(value: 2, child: Text(l.clarityXHiFi)),
                  ],
                  onChanged: (v) {
                    if (v != null) state.update((s) => s.clarity.mode = v);
                  },
                  isExpanded: true,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          LabeledSlider(
            label: l.gain,
            value: state.active.clarity.gain.toDouble(),
            min: 0,
            max: 450,
            decimals: 1,
            unit: 'x',
            toDisplay: (raw) => raw / 100.0,
            fromDisplay: (disp) => disp * 100.0,
            valueFormatter: (v) => '${(v / 100).toStringAsFixed(1)}x',
            onChanged: (v) => state.update((s) => s.clarity.gain = v.round()),
          ),
        ],
      ),
    );
  }

  Widget _buildSpectrumExtension(ViperState state, S l) {
    return EffectCard(
      title: l.spectrumExtension,
      masterEnabled: state.masterEnabled,
      enabled: state.active.vse.enabled,
      onToggle: (v) => state.update((s) => s.vse.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          LabeledSlider(
            label: l.strength,
            value: state.active.vse.strength.toDouble(),
            min: 2200,
            max: 8200,
            divisions: 1200,
            unit: 'Hz',
            valueFormatter: (v) => '${v.round()} Hz',
            onChanged: (v) => state.update((s) => s.vse.strength = v.round()),
          ),
          LabeledSlider(
            label: l.exciter,
            value: state.active.vse.exciter.toDouble(),
            min: 0,
            max: 100,
            divisions: 100,
            unit: '%',
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) => state.update((s) => s.vse.exciter = v.round()),
          ),
        ],
      ),
    );
  }

  Widget _buildTubeSimulator(ViperState state, S l) {
    return EffectCard(
      title: l.tubeSimulator,
      masterEnabled: state.masterEnabled,
      enabled: state.active.tube.enabled,
      onToggle: (v) => state.update((s) => s.tube.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          Row(
            children: [
              SizedBox(
                width: 104,
                child: Text(
                  l.mode,
                  style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
                ),
              ),
              Expanded(
                child: ComboBox<int>(
                  value: state.active.tube.model.clamp(0, 2),
                  items: const [
                    ComboBoxItem(value: 0, child: Text('12AX7')),
                    ComboBoxItem(value: 1, child: Text('12AU7')),
                    ComboBoxItem(value: 2, child: Text('6N1P')),
                  ],
                  onChanged: (v) {
                    if (v != null) state.update((s) => s.tube.model = v);
                  },
                  isExpanded: true,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          LabeledSlider(
            label: 'Drive',
            value: state.active.tube.drive.toDouble(),
            min: 0,
            max: 100,
            divisions: 100,
            unit: '%',
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) => state.update((s) => s.tube.drive = v.round()),
          ),
          LabeledSlider(
            label: l.wetDryMix,
            value: state.active.tube.mix.toDouble(),
            min: 0,
            max: 100,
            divisions: 100,
            unit: '%',
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) => state.update((s) => s.tube.mix = v.round()),
          ),
        ],
      ),
    );
  }

  Widget _buildAnalogX(ViperState state, S l) {
    return EffectCard(
      title: l.analogX,
      masterEnabled: state.masterEnabled,
      enabled: state.active.analog.enabled,
      onToggle: (v) => state.update((s) => s.analog.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          Row(
            children: [
              SizedBox(
                width: 104,
                child: Text(
                  l.mode,
                  style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
                ),
              ),
              Expanded(
                child: ComboBox<int>(
                  value: state.active.analog.mode,
                  items: [
                    ComboBoxItem(value: 0, child: Text(l.mild)),
                    ComboBoxItem(value: 1, child: Text(l.medium)),
                    ComboBoxItem(value: 2, child: Text(l.strong)),
                  ],
                  onChanged: (v) {
                    if (v != null) state.update((s) => s.analog.mode = v);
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
