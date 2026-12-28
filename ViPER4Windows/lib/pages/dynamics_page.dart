import 'dart:math';
import 'package:file_picker/file_picker.dart';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';

import 'package:viper4windows/models/dynamic_system_preset.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/widgets/effect_card.dart';
import 'package:viper4windows/widgets/labeled_slider.dart';
import 'package:viper4windows/widgets/rack_grid.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/utils/db_format.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/widgets/searchable_picker.dart';
import 'package:viper4windows/widgets/file_analysis_panels.dart';
import 'package:viper4windows/screens/ddc_toolbox_screen.dart';
import 'package:viper4windows/screens/convolver_studio_screen.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/utils/folder_launcher.dart';

class DynamicsPage extends StatefulWidget {
  final VoidCallback? onOpenDdcToolbox;
  final VoidCallback? onOpenConvolverStudio;

  const DynamicsPage({
    super.key,
    this.onOpenDdcToolbox,
    this.onOpenConvolverStudio,
  });

  @override
  State<DynamicsPage> createState() => _DynamicsPageState();
}

class _DynamicsPageState extends State<DynamicsPage> {
  final TextEditingController _dsPresetNameController = TextEditingController();
  int _selectedDsPreset = 0;
  int _mbcSelectedBand = 0;

  @override
  void initState() {
    super.initState();
    // Start from the persisted builtin device instead of always builtin 0.
    // (The selected user preset name is not persisted, so only builtins can
    // be restored here.)
    final device = context.read<ViperState>().active.dynamicSystem.device;
    if (device > 0 && device < DsDevices.builtins.length) {
      _selectedDsPreset = device;
    }
  }

  @override
  void dispose() {
    _dsPresetNameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final state = context.watch<ViperState>();
    final l = S.of(context)!;

    final s = state.active;
    final activeCount = state.masterEnabled
        ? [
            s.dynamicSystem.enabled,
            s.fet.enabled,
            s.mbc.enabled,
            s.agc.enabled,
            s.lufs.enabled,
            s.ddc.enabled,
            s.convolver.enabled,
            s.speakerCorrection.enabled,
          ].where((e) => e).length
        : 0;

    return ScaffoldPage.scrollable(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        StudioPageHeader(
          title: 'Dynamics & IR',
          subtitle:
              'FET and 5-band dynamics, LUFS loudness normalization, ViPER-DDC and FFT convolver',
          activeModuleCount: activeCount,
        ),
        ResponsiveRackGrid(
          children: [
            _buildDynamicSystem(state, l),
            _buildFetCompressor(state, l),
            _buildMbc(state, l),
            _buildPlaybackGain(state, l),
            _buildLufs(state, l),
            _buildSpeakerOptimization(state, l),
            _buildDdc(context, state, l),
            _buildConvolver(context, state, l),
          ],
        ),
      ],
    );
  }

  Widget _buildDynamicSystem(ViperState state, S l) {
    final userPresets = state.dsPresetFiles;
    final items = <ComboBoxItem<int>>[
      ...List.generate(
        DsDevices.builtins.length,
        (i) => ComboBoxItem<int>(
          value: i,
          child: Text(
            DsDevices.builtins[i].nameOf(l),
            style: const TextStyle(fontSize: 12),
          ),
        ),
      ),
      ...List.generate(userPresets.length, (i) {
        return ComboBoxItem<int>(
          value: 1000 + i,
          child: Text(
            userPresets[i],
            style: TextStyle(fontSize: 12, color: AppColors.accentText),
          ),
        );
      }),
    ];

    // Guard against a stale selection: a user preset can be deleted/renamed
    // elsewhere, leaving _selectedDsPreset pointing at a value that is no
    // longer in the item list: fall back to the persisted builtin device.
    final int device = state.active.dynamicSystem.device;
    final int selectedPreset = items.any((it) => it.value == _selectedDsPreset)
        ? _selectedDsPreset
        : (device >= 0 && device < DsDevices.builtins.length ? device : 0);

    return EffectCard(
      title: l.dynamicSystem,
      masterEnabled: state.masterEnabled,
      enabled: state.active.dynamicSystem.enabled,
      onToggle: (v) => state.update((s) => s.dynamicSystem.enabled = v),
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
                  value: selectedPreset,
                  items: items,
                  onChanged: (v) {
                    if (v == null) return;
                    if (v >= 1000) {
                      final idx = v - 1000;
                      if (idx < userPresets.length) {
                        state.loadDsPreset(userPresets[idx]);
                        setState(() => _selectedDsPreset = v);
                      }
                    } else {
                      state.setDynamicSystemDevice(v);
                      setState(() => _selectedDsPreset = v);
                    }
                  },
                  isExpanded: true,
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                icon: const Icon(FluentIcons.save, size: 14),
                onPressed: () => _showDsSaveDialog(context, state, l),
              ),
              const SizedBox(width: 4),
              Tooltip(
                message: selectedPreset >= 1000
                    ? 'Delete user preset'
                    : 'Built-in presets cannot be deleted',
                child: IconButton(
                  icon: Icon(
                    FluentIcons.delete,
                    size: 14,
                    color: selectedPreset >= 1000
                        ? Colors.red
                        : AppColors.disabledText,
                  ),
                  onPressed: selectedPreset >= 1000
                      ? () {
                          final idx = selectedPreset - 1000;
                          if (idx < userPresets.length) {
                            state.deleteDsPreset(userPresets[idx]);
                            setState(() => _selectedDsPreset = 0);
                          }
                        }
                      : null,
                ),
              ),
            ],
          ),
          LabeledSlider(
            label: l.strength,
            value: state.active.dynamicSystem.strength.toDouble(),
            min: 0,
            max: 100,
            divisions: 100,
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) =>
                state.update((s) => s.dynamicSystem.strength = v.round()),
          ),
          LabeledSlider(
            label: l.xLowFreq,
            value: state.active.dynamicSystem.xLow.toDouble(),
            min: 0,
            max: 2400,
            divisions: 480,
            valueFormatter: (v) => '${v.round()} Hz',
            onChanged: (v) =>
                state.update((s) => s.dynamicSystem.xLow = v.round()),
          ),
          LabeledSlider(
            label: l.xHighFreq,
            value: state.active.dynamicSystem.xHigh.toDouble(),
            min: 0,
            max: 12000,
            divisions: 2400,
            valueFormatter: (v) => '${v.round()} Hz',
            onChanged: (v) =>
                state.update((s) => s.dynamicSystem.xHigh = v.round()),
          ),
          LabeledSlider(
            label: l.yLowFreq,
            value: state.active.dynamicSystem.yLow.toDouble(),
            min: 0,
            max: 200,
            divisions: 200,
            valueFormatter: (v) => '${v.round()} Hz',
            onChanged: (v) =>
                state.update((s) => s.dynamicSystem.yLow = v.round()),
          ),
          LabeledSlider(
            label: l.yHighFreq,
            value: state.active.dynamicSystem.yHigh.toDouble(),
            min: 0,
            max: 300,
            divisions: 60,
            valueFormatter: (v) => '${v.round()} Hz',
            onChanged: (v) =>
                state.update((s) => s.dynamicSystem.yHigh = v.round()),
          ),
          LabeledSlider(
            label: l.sideGainLow,
            value: state.active.dynamicSystem.sideGainLow.toDouble(),
            min: 0,
            max: 100,
            divisions: 100,
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) =>
                state.update((s) => s.dynamicSystem.sideGainLow = v.round()),
          ),
          LabeledSlider(
            label: l.sideGainHigh,
            value: state.active.dynamicSystem.sideGainHigh.toDouble(),
            min: 0,
            max: 100,
            divisions: 100,
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) =>
                state.update((s) => s.dynamicSystem.sideGainHigh = v.round()),
          ),
        ],
      ),
    );
  }

  Widget _buildFetCompressor(ViperState state, S l) {
    return EffectCard(
      title: l.fetCompressor,
      masterEnabled: state.masterEnabled,
      enabled: state.active.fet.enabled,
      onToggle: (v) => state.update((s) => s.fet.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          LabeledSlider(
            label: l.threshold,
            value: state.active.fet.threshold.toDouble(),
            min: -48,
            max: 0,
            divisions: 48,
            unit: 'dB',
            valueFormatter: (v) => '${v.round()} dB',
            onChanged: (v) => state.update((s) => s.fet.threshold = v.round()),
          ),
          LabeledSlider(
            label: l.ratio,
            value: state.active.fet.ratio.toDouble(),
            min: 0,
            max: 200,
            decimals: 1,
            toDisplay: (raw) => raw / 100.0,
            fromDisplay: (disp) => disp * 100.0,
            valueFormatter: (v) => (v / 100).toStringAsFixed(1),
            onChanged: (v) => state.update((s) => s.fet.ratio = v.round()),
          ),
          _buildAutoToggle(
            l.autoKnee,
            state.active.fet.autoKnee,
            (v) => state.update((s) => s.fet.autoKnee = v),
          ),
          LabeledSlider(
            label: l.knee,
            value: state.active.fet.knee.toDouble(),
            min: 0,
            max: 12,
            divisions: 12,
            unit: 'dB',
            valueFormatter: (v) => '${v.round()} dB',
            enabled: !state.active.fet.autoKnee,
            onChanged: (v) => state.update((s) => s.fet.knee = v.round()),
          ),
          LabeledSlider(
            label: l.kneeMulti,
            value: state.active.fet.kneeMulti.toDouble(),
            min: 0,
            max: 400,
            decimals: 1,
            unit: 'x',
            toDisplay: (raw) => raw / 100.0,
            fromDisplay: (disp) => disp * 100.0,
            valueFormatter: (v) => '${(v / 100).toStringAsFixed(1)}x',
            onChanged: (v) => state.update((s) => s.fet.kneeMulti = v.round()),
          ),
          _buildAutoToggle(
            l.autoGain,
            state.active.fet.autoGain,
            (v) => state.update((s) => s.fet.autoGain = v),
          ),
          LabeledSlider(
            label: l.gain,
            value: state.active.fet.gain.toDouble(),
            min: 0,
            max: 24,
            divisions: 24,
            valueFormatter: (v) => '${v.round()} dB',
            enabled: !state.active.fet.autoGain,
            onChanged: (v) => state.update((s) => s.fet.gain = v.round()),
          ),
          _buildAutoToggle(
            l.autoAttack,
            state.active.fet.autoAttack,
            (v) => state.update((s) => s.fet.autoAttack = v),
          ),
          LabeledSlider(
            label: l.attack,
            value: state.active.fet.attack.toDouble(),
            min: 1,
            max: 100,
            valueFormatter: (v) => '${v.round()} ms',
            enabled: !state.active.fet.autoAttack,
            onChanged: (v) => state.update((s) => s.fet.attack = v.round()),
          ),
          LabeledSlider(
            label: l.maxAttack,
            value: state.active.fet.maxAttack.toDouble(),
            min: 1,
            max: 100,
            valueFormatter: (v) => '${v.round()} ms',
            onChanged: (v) => state.update((s) => s.fet.maxAttack = v.round()),
          ),
          _buildAutoToggle(
            l.autoRelease,
            state.active.fet.autoRelease,
            (v) => state.update((s) => s.fet.autoRelease = v),
          ),
          LabeledSlider(
            label: l.release,
            value: state.active.fet.release.toDouble(),
            min: 5,
            max: 500,
            valueFormatter: (v) => '${v.round()} ms',
            enabled: !state.active.fet.autoRelease,
            onChanged: (v) => state.update((s) => s.fet.release = v.round()),
          ),
          LabeledSlider(
            label: l.maxRelease,
            value: state.active.fet.maxRelease.toDouble(),
            min: 5,
            max: 500,
            valueFormatter: (v) => '${v.round()} ms',
            onChanged: (v) => state.update((s) => s.fet.maxRelease = v.round()),
          ),
          LabeledSlider(
            label: l.crest,
            value: state.active.fet.crest.toDouble(),
            min: 5,
            max: 300,
            valueFormatter: (v) => '${v.round()} ms',
            onChanged: (v) => state.update((s) => s.fet.crest = v.round()),
          ),
          LabeledSlider(
            label: l.adapt,
            value: state.active.fet.adapt.toDouble(),
            min: 0,
            max: 200,
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) => state.update((s) => s.fet.adapt = v.round()),
          ),
          _buildAutoToggle(
            l.noClip,
            state.active.fet.noClip,
            (v) => state.update((s) => s.fet.noClip = v),
          ),
        ],
      ),
    );
  }

  static const _mbcBandNames = ['Sub', 'Low', 'Mid', 'Pres', 'Air'];

  Widget _buildMbc(ViperState state, S l) {
    final band = _mbcSelectedBand;
    return EffectCard(
      title: l.multibandCompressor,
      masterEnabled: state.masterEnabled,
      enabled: state.active.mbc.enabled,
      onToggle: (v) => state.update((s) => s.mbc.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: List.generate(5, (i) {
              final selected = i == band;
              return SizedBox(
                width: 58,
                child: ToggleButton(
                  checked: selected,
                  onChanged: (_) => setState(() => _mbcSelectedBand = i),
                  style: ToggleButtonThemeData(
                    checkedButtonStyle: ButtonStyle(
                      backgroundColor: WidgetStateProperty.all(
                        AppColors.accent,
                      ),
                      foregroundColor: WidgetStateProperty.all(
                        AppColors.onAccent,
                      ),
                      shape: WidgetStateProperty.all(
                        RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(4),
                          side: BorderSide(color: AppColors.accent, width: 1),
                        ),
                      ),
                    ),
                    uncheckedButtonStyle: ButtonStyle(
                      backgroundColor: WidgetStateProperty.all(
                        AppColors.cardBorder.withValues(alpha: 0.3),
                      ),
                      foregroundColor: WidgetStateProperty.all(
                        AppColors.subtitleText,
                      ),
                      shape: WidgetStateProperty.all(
                        RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(4),
                          side: BorderSide(
                            color: AppColors.cardBorder,
                            width: 1,
                          ),
                        ),
                      ),
                    ),
                  ),
                  child: Text(
                    _mbcBandNames[i],
                    style: const TextStyle(fontSize: 11),
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 4),
          Builder(
            builder: (_) {
              final lowFreq = band == 0
                  ? 20
                  : state.active.mbc.crossovers[band - 1];
              final highFreq = band < 4
                  ? state.active.mbc.crossovers[band]
                  : 20000;
              return Text(
                '$lowFreq - ${band < 4 ? "$highFreq" : "20000+"} Hz',
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 11,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: AppColors.subtitleText,
                ),
              );
            },
          ),
          const SizedBox(height: 8),
          _buildAutoToggle(
            l.bandEnabled,
            state.active.mbc.bandEnables[band],
            (v) => state.update((s) => s.mbc.bandEnables[band] = v),
          ),
          LabeledSlider(
            label: l.threshold,
            value: state.active.mbc.thresholds[band].toDouble(),
            min: -48,
            max: 0,
            divisions: 48,
            valueFormatter: (v) => '${v.round()} dB',
            onChanged: (v) =>
                state.update((s) => s.mbc.thresholds[band] = v.round()),
          ),
          LabeledSlider(
            label: l.ratio,
            value: state.active.mbc.ratios[band].toDouble(),
            min: 0,
            max: 200,
            decimals: 1,
            toDisplay: (raw) => raw / 100.0,
            fromDisplay: (disp) => disp * 100.0,
            valueFormatter: (v) => (v / 100).toStringAsFixed(1),
            onChanged: (v) =>
                state.update((s) => s.mbc.ratios[band] = v.round()),
          ),
          _buildAutoToggle(
            l.autoKnee,
            state.active.mbc.autoKnees[band],
            (v) => state.update((s) => s.mbc.autoKnees[band] = v),
          ),
          LabeledSlider(
            label: l.knee,
            value: state.active.mbc.knees[band].toDouble(),
            min: 0,
            max: 12,
            divisions: 12,
            valueFormatter: (v) => '${v.round()} dB',
            enabled: !state.active.mbc.autoKnees[band],
            onChanged: (v) =>
                state.update((s) => s.mbc.knees[band] = v.round()),
          ),
          _buildAutoToggle(
            l.autoGain,
            state.active.mbc.autoGains[band],
            (v) => state.update((s) => s.mbc.autoGains[band] = v),
          ),
          LabeledSlider(
            label: l.gain,
            value: state.active.mbc.gains[band].toDouble(),
            min: 0,
            max: 24,
            divisions: 24,
            valueFormatter: (v) => '${v.round()} dB',
            enabled: !state.active.mbc.autoGains[band],
            onChanged: (v) =>
                state.update((s) => s.mbc.gains[band] = v.round()),
          ),
          _buildAutoToggle(
            l.autoAttack,
            state.active.mbc.autoAttacks[band],
            (v) => state.update((s) => s.mbc.autoAttacks[band] = v),
          ),
          LabeledSlider(
            label: l.attack,
            value: state.active.mbc.attacks[band].toDouble(),
            min: 1,
            max: 100,
            valueFormatter: (v) => '${v.round()} ms',
            enabled: !state.active.mbc.autoAttacks[band],
            onChanged: (v) =>
                state.update((s) => s.mbc.attacks[band] = v.round()),
          ),
          _buildAutoToggle(
            l.autoRelease,
            state.active.mbc.autoReleases[band],
            (v) => state.update((s) => s.mbc.autoReleases[band] = v),
          ),
          LabeledSlider(
            label: l.release,
            value: state.active.mbc.releases[band].toDouble(),
            min: 5,
            max: 500,
            valueFormatter: (v) => '${v.round()} ms',
            enabled: !state.active.mbc.autoReleases[band],
            onChanged: (v) =>
                state.update((s) => s.mbc.releases[band] = v.round()),
          ),
          LabeledSlider(
            label: l.kneeMulti,
            value: state.active.mbc.kneeMultis[band].toDouble(),
            min: 0,
            max: 400,
            decimals: 1,
            unit: 'x',
            toDisplay: (raw) => raw / 100.0,
            fromDisplay: (disp) => disp * 100.0,
            valueFormatter: (v) => '${(v / 100).toStringAsFixed(1)}x',
            onChanged: (v) =>
                state.update((s) => s.mbc.kneeMultis[band] = v.round()),
          ),
          LabeledSlider(
            label: l.maxAttack,
            value: state.active.mbc.maxAttacks[band].toDouble(),
            min: 1,
            max: 100,
            valueFormatter: (v) => '${v.round()} ms',
            onChanged: (v) =>
                state.update((s) => s.mbc.maxAttacks[band] = v.round()),
          ),
          LabeledSlider(
            label: l.maxRelease,
            value: state.active.mbc.maxReleases[band].toDouble(),
            min: 5,
            max: 500,
            valueFormatter: (v) => '${v.round()} ms',
            onChanged: (v) =>
                state.update((s) => s.mbc.maxReleases[band] = v.round()),
          ),
          LabeledSlider(
            label: l.crest,
            value: state.active.mbc.crests[band].toDouble(),
            min: 5,
            max: 300,
            valueFormatter: (v) => '${v.round()} ms',
            onChanged: (v) =>
                state.update((s) => s.mbc.crests[band] = v.round()),
          ),
          LabeledSlider(
            label: l.adapt,
            value: state.active.mbc.adapts[band].toDouble(),
            min: 0,
            max: 200,
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) =>
                state.update((s) => s.mbc.adapts[band] = v.round()),
          ),
          _buildAutoToggle(
            l.noClip,
            state.active.mbc.noClips[band],
            (v) => state.update((s) => s.mbc.noClips[band] = v),
          ),
          LabeledSlider(
            label: l.crossover,
            value: band < 4
                ? state.active.mbc.crossovers[band].toDouble()
                : 20000.0,
            min: 20,
            max: 20000,
            divisions: 3996,
            enabled: band < 4,
            valueFormatter: (v) => band < 4 ? '${v.round()} Hz' : '20k+ Hz',
            onChanged: (v) {
              if (band < 4) {
                state.update((s) => s.mbc.crossovers[band] = v.round());
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _buildPlaybackGain(ViperState state, S l) {
    return EffectCard(
      title: l.playbackGainControl,
      masterEnabled: state.masterEnabled,
      enabled: state.active.agc.enabled,
      onToggle: (v) => state.update((s) => s.agc.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          LabeledSlider(
            label: l.strength,
            value: state.active.agc.strength.toDouble(),
            min: 50,
            max: 300,
            decimals: 1,
            unit: 'x',
            toDisplay: (raw) => raw / 100.0,
            fromDisplay: (disp) => disp * 100.0,
            valueFormatter: (v) => '${(v / 100).toStringAsFixed(1)}x',
            onChanged: (v) => state.update((s) => s.agc.strength = v.round()),
          ),
          LabeledSlider(
            label: l.maxGain,
            value: state.active.agc.maxGain.toDouble(),
            min: 100,
            max: 1000,
            decimals: 1,
            unit: 'x',
            toDisplay: (raw) => raw / 100.0,
            fromDisplay: (disp) => disp * 100.0,
            valueFormatter: (v) => '${(v / 100).toStringAsFixed(1)}x',
            onChanged: (v) => state.update((s) => s.agc.maxGain = v.round()),
          ),
          LabeledSlider(
            label: l.outputThreshold,
            value: state.active.agc.outputThreshold.toDouble(),
            min: 30,
            max: 100,
            decimals: 1,
            unit: 'dB',
            toDisplay: (pct) => pct > 0 ? 20.0 * log(pct / 100.0) / ln10 : -10.5,
            fromDisplay: (db) => 100.0 * pow(10.0, db / 20.0),
            valueFormatter: (v) {
              final pct = v.round();
              final dB = pct > 0 ? 20.0 * log(pct / 100.0) / ln10 : -99.9;
              return '${dB.toStringAsFixed(1)} dB';
            },
            onChanged: (v) =>
                state.update((s) => s.agc.outputThreshold = v.round()),
          ),
        ],
      ),
    );
  }

  Widget _buildLufs(ViperState state, S l) {
    return EffectCard(
      title: l.lufsTargeting,
      masterEnabled: state.masterEnabled,
      enabled: state.active.lufs.enabled,
      onToggle: (v) => state.update((s) => s.lufs.enabled = v),
      child: Column(
        children: [
          const SizedBox(height: 8),
          LabeledSlider(
            label: l.target,
            value: state.active.lufs.target.toDouble(),
            min: 80,
            max: 240,
            decimals: 1,
            unit: 'LUFS',
            toDisplay: (raw) => raw / -10.0,
            fromDisplay: (disp) => disp * -10.0,
            valueFormatter: (v) => '${(v / -10.0).toStringAsFixed(1)} LUFS',
            onChanged: (v) => state.update((s) => s.lufs.target = v.round()),
          ),
          LabeledSlider(
            label: l.maxGain,
            value: state.active.lufs.maxGain.toDouble(),
            min: 0,
            max: 120,
            decimals: 1,
            unit: 'dB',
            toDisplay: (raw) => raw / 10.0,
            fromDisplay: (disp) => disp * 10.0,
            valueFormatter: (v) => '${(v / 10.0).toStringAsFixed(1)} dB',
            onChanged: (v) => state.update((s) => s.lufs.maxGain = v.round()),
          ),
          LabeledSlider(
            label: l.speed,
            value: state.active.lufs.speed.toDouble(),
            min: 0,
            max: 2,
            divisions: 2,
            editable: false,
            valueFormatter: (v) => [
              l.speedSlow,
              l.speedMedium,
              l.speedFast,
            ][v.round().clamp(0, 2)],
            onChanged: (v) => state.update((s) => s.lufs.speed = v.round()),
          ),
        ],
      ),
    );
  }

  Widget _buildDdc(BuildContext context, ViperState state, S l) {
    final hasFile = state.active.ddc.device.isNotEmpty;
    return EffectCard(
      title: l.viperDdc,
      subtitle: hasFile ? state.active.ddc.device : 'Headphone phase & frequency correction',
      masterEnabled: state.masterEnabled,
      enabled: state.active.ddc.enabled,
      onToggle: (v) => state.setDdcEnabled(v),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          Row(
            children: [
              SizedBox(
                width: 104,
                child: Text(
                  l.file,
                  style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
                ),
              ),
              Expanded(
                child: SearchableFileSelector(
                  title: l.viperDdc,
                  selectedItem: state.active.ddc.device,
                  items: state.ddcFiles,
                  emptyLabel: l.none,
                  isLoading: state.isLoadingFileLists,
                  onSelected: (name) => state.setDdcDevice(name),
                  onSelectBuiltInDdc: (entry) => state.applyBuiltInDdc(entry),
                  onOpenFolder: state.fileManager.isInMemory
                      ? null
                      : () => FolderLauncher.openDirectory(
                            state.fileManager.directoryPath(ProfileFileType.ddc),
                          ),
                ),
              ),
            ],
          ),
          if (state.active.ddc.enabled && !hasFile)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Select a .vdc profile or pick one from the built-in Headphone DB to apply correction.',
                style: TextStyle(fontSize: 11, color: AppColors.warning),
              ),
            ),
          if (state.lastBulkError != null &&
              state.lastBulkErrorType == ProfileFileType.ddc &&
              !(hasFile && !state.fileManager.isInMemory))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                state.lastBulkError!,
                style: TextStyle(fontSize: 11, color: AppColors.danger),
              ),
            ),
          if (hasFile && !state.fileManager.isInMemory)
            DdcInlineAnalysisPanel(
              filePath: state.fileManager.filePath(
                state.active.ddc.device,
                ProfileFileType.ddc,
              ),
              activeSampleRate: state.apoSampleRate > 0 ? state.apoSampleRate : 48000,
              errorMessage: (state.lastBulkError != null &&
                      state.lastBulkErrorType == ProfileFileType.ddc)
                  ? state.lastBulkError
                  : null,
            ),
          const SizedBox(height: 10),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              Button(
                key: const ValueKey('ddc_card_open_folder_btn'),
                onPressed: state.fileManager.isInMemory
                    ? null
                    : () => FolderLauncher.openDirectory(
                          state.fileManager.directoryPath(ProfileFileType.ddc),
                        ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(FluentIcons.folder_open, size: 12),
                    SizedBox(width: 6),
                    Text('Folder'),
                  ],
                ),
              ),
              Button(
                onPressed: () {
                  if (widget.onOpenDdcToolbox != null) {
                    widget.onOpenDdcToolbox!();
                    return;
                  }
                  final initialPath = hasFile
                      ? state.fileManager.filePath(
                          state.active.ddc.device,
                          ProfileFileType.ddc,
                        )
                      : null;
                  Navigator.of(context).push(
                    FluentPageRoute(
                      builder: (_) => ScaffoldPage(
                        header: PageHeader(
                          title: const Text('DDCToolbox Studio'),
                          leading: Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: IconButton(
                              icon: const Icon(FluentIcons.back, size: 14),
                              onPressed: () => Navigator.of(context).pop(),
                            ),
                          ),
                        ),
                        content: DdcToolboxScreen(initialVdcPath: initialPath),
                      ),
                    ),
                  );
                },
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(FluentIcons.equalizer, size: 12),
                    SizedBox(width: 6),
                    Text('DDCToolbox'),
                  ],
                ),
              ),
              FilledButton(
                onPressed: () async {
                  try {
                    final result = await FilePicker.pickFiles(
                      dialogTitle: l.importDdcProfile,
                      type: FileType.custom,
                      allowedExtensions: ['vdc'],
                      allowMultiple: true,
                    );
                    if (result != null) {
                      final paths = result.files
                          .map((f) => f.path)
                          .whereType<String>()
                          .toList();
                      if (paths.isNotEmpty) {
                        state.importDdcFiles(paths);
                      }
                    }
                  } catch (e) {
                    if (!context.mounted) return;
                    displayInfoBar(
                      context,
                      builder: (_, close) => InfoBar(
                        title: const Text('DDC import failed'),
                        content: Text('$e'),
                        severity: InfoBarSeverity.error,
                        action: IconButton(
                          icon: const Icon(FluentIcons.clear),
                          onPressed: close,
                        ),
                      ),
                    );
                  }
                },
                child: Text(l.importBtn),
              ),
              Button(
                onPressed: !hasFile
                    ? null
                    : () => state.deleteDdc(state.active.ddc.device),
                child: Text(l.delete),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildConvolver(BuildContext context, ViperState state, S l) {
    final hasKernel = state.active.convolver.kernel.isNotEmpty;
    final meta = state.convolverMeta;
    final String? metaSummary = (hasKernel && meta != null)
        ? '${meta.channels == 4 ? "4ch True Stereo" : meta.channels == 2 ? "2ch Stereo" : "1ch Mono"}  •  ${meta.sampleRate} Hz  •  ${meta.durationMs.toStringAsFixed(1)} ms${meta.resampled ? " (Resampled)" : ""}'
        : null;

    return EffectCard(
      title: l.convolver,
      subtitle: metaSummary ??
          (hasKernel ? state.active.convolver.kernel : 'Impulse Response FFT Convolution'),
      masterEnabled: state.masterEnabled,
      enabled: state.active.convolver.enabled,
      onToggle: (v) => state.setConvolverEnabled(v),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          Row(
            children: [
              SizedBox(
                width: 104,
                child: Text(
                  l.file,
                  style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
                ),
              ),
              Expanded(
                child: SearchableFileSelector(
                  title: l.convolver,
                  selectedItem: state.active.convolver.kernel,
                  items: state.kernelFiles,
                  emptyLabel: l.none,
                  isLoading: state.isLoadingFileLists,
                  onSelected: (name) => state.setConvolverKernel(name),
                  onOpenFolder: state.fileManager.isInMemory
                      ? null
                      : () => FolderLauncher.openDirectory(
                            state.fileManager.directoryPath(
                              ProfileFileType.kernel,
                            ),
                          ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          LabeledSlider(
            label: l.crossChannel,
            value: state.active.convolver.crossChannel.toDouble(),
            min: 0,
            max: 100,
            divisions: 100,
            valueFormatter: (v) => '${v.round()}%',
            onChanged: (v) =>
                state.update((s) => s.convolver.crossChannel = v.round()),
          ),
          LabeledSlider(
            label: 'Output Gain',
            value: state.active.convolver.gainDb.clamp(-24.0, 12.0),
            min: -24.0,
            max: 12.0,
            divisions: 360,
            decimals: 1,
            unit: 'dB',
            valueFormatter: (v) =>
                formatSignedDb(v),
            onChanged: (v) => state.setConvolverGainDb(v),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              SizedBox(
                width: 104,
                child: Text(
                  'IR Optimize',
                  style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
                ),
              ),
              Expanded(
                child: ComboBox<int>(
                  value: state.active.convolver.irOptMode.clamp(0, 2),
                  isExpanded: true,
                  items: const [
                    ComboBoxItem<int>(
                      value: 0,
                      child: Text('Original (Bit-Exact)'),
                    ),
                    ComboBoxItem<int>(
                      value: 1,
                      child: Text('Auto-Trim Leading/Trailing Silence'),
                    ),
                    ComboBoxItem<int>(
                      value: 2,
                      child: Text('Auto-Trim + Energy Normalize (JDSP)'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) state.setConvolverIrOptMode(v);
                  },
                ),
              ),
            ],
          ),
          if (state.active.convolver.enabled && !hasKernel)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Select a .wav or .irs impulse response file to activate convolution.',
                style: TextStyle(fontSize: 11, color: AppColors.warning),
              ),
            ),
          if (state.lastBulkError != null &&
              state.lastBulkErrorType == ProfileFileType.kernel &&
              !(hasKernel && !state.fileManager.isInMemory))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                state.lastBulkError!,
                style: TextStyle(fontSize: 11, color: AppColors.danger),
              ),
            ),
          if (hasKernel && !state.fileManager.isInMemory)
            ConvolverInlineAnalysisPanel(
              filePath: state.fileManager.filePath(
                state.active.convolver.kernel,
                ProfileFileType.kernel,
              ),
              fallbackSampleRate: state.apoSampleRate > 0 ? state.apoSampleRate : 48000,
              errorMessage: (state.lastBulkError != null &&
                      state.lastBulkErrorType == ProfileFileType.kernel)
                  ? state.lastBulkError
                  : null,
            ),
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              Button(
                key: const ValueKey('convolver_card_open_folder_btn'),
                onPressed: state.fileManager.isInMemory
                    ? null
                    : () => FolderLauncher.openDirectory(
                          state.fileManager.directoryPath(
                            ProfileFileType.kernel,
                          ),
                        ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(FluentIcons.folder_open, size: 12),
                    SizedBox(width: 6),
                    Text('Folder'),
                  ],
                ),
              ),
              Button(
                onPressed: () {
                  if (widget.onOpenConvolverStudio != null) {
                    widget.onOpenConvolverStudio!();
                    return;
                  }
                  final initialPath = hasKernel
                      ? state.fileManager.filePath(
                          state.active.convolver.kernel,
                          ProfileFileType.kernel,
                        )
                      : null;
                  Navigator.of(context).push(
                    FluentPageRoute(
                      builder: (_) => ScaffoldPage(
                        header: PageHeader(
                          title: const Text('Convolver IR Studio'),
                          leading: Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: IconButton(
                              icon: const Icon(FluentIcons.back, size: 14),
                              onPressed: () => Navigator.of(context).pop(),
                            ),
                          ),
                        ),
                        content: ConvolverStudioScreen(initialIrPath: initialPath),
                      ),
                    ),
                  );
                },
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(FluentIcons.music_note, size: 12),
                    SizedBox(width: 6),
                    Text('IR Studio'),
                  ],
                ),
              ),
              FilledButton(
                onPressed: () async {
                  try {
                    final result = await FilePicker.pickFiles(
                      dialogTitle: l.importConvolverKernel,
                      type: FileType.custom,
                      allowedExtensions: ['wav', 'irs'],
                      allowMultiple: true,
                    );
                    if (result != null) {
                      final paths = result.files
                          .map((f) => f.path)
                          .whereType<String>()
                          .toList();
                      if (paths.isNotEmpty) {
                        state.importKernelFiles(paths);
                      }
                    }
                  } catch (e) {
                    if (!context.mounted) return;
                    displayInfoBar(
                      context,
                      builder: (_, close) => InfoBar(
                        title: const Text('Convolver import failed'),
                        content: Text('$e'),
                        severity: InfoBarSeverity.error,
                        action: IconButton(
                          icon: const Icon(FluentIcons.clear),
                          onPressed: close,
                        ),
                      ),
                    );
                  }
                },
                child: Text(l.importBtn),
              ),
              Button(
                onPressed: !hasKernel
                    ? null
                    : () => state.deleteKernel(state.active.convolver.kernel),
                child: Text(l.delete),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSpeakerOptimization(ViperState state, S l) {
    return EffectCard(
      title: l.speakerOptimization,
      subtitle:
          'Fixed acoustic voicing curve for compact speakers (applies in both Headphone and Speaker profiles)',
      toggleKey: const ValueKey('effect_card_toggle_speaker_optimization'),
      masterEnabled: state.masterEnabled,
      enabled: state.active.speakerCorrection.enabled,
      collapsible: false,
      onToggle: (v) => state.update((s) => s.speakerCorrection.enabled = v),
    );
  }

  void _showDsSaveDialog(BuildContext context, ViperState state, S l) {
    _dsPresetNameController.clear();
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        return ContentDialog(
          constraints: const BoxConstraints(maxWidth: 300, maxHeight: 200),
          title: Text(l.saveDsPreset),
          content: TextBox(
            controller: _dsPresetNameController,
            placeholder: l.presetName,
            autofocus: true,
          ),
          actions: [
            Button(child: Text(l.cancel), onPressed: () => Navigator.pop(ctx)),
            FilledButton(
              child: Text(l.save),
              onPressed: () {
                final name = _dsPresetNameController.text.trim();
                if (name.isEmpty) return;
                state.saveDsPreset(name);
                Navigator.pop(ctx);
                final idx = state.dsPresetFiles.indexOf(name);
                if (idx >= 0) {
                  setState(() => _selectedDsPreset = 1000 + idx);
                }
              },
            ),
          ],
        );
      },
    );
  }

  Widget _buildAutoToggle(
    String label,
    bool value,
    ValueChanged<bool> onChanged,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          const SizedBox(width: 104),
          Checkbox(checked: value, onChanged: (v) => onChanged(v ?? false)),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
          ),
        ],
      ),
    );
  }
}
