import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/utils/autoeq_app_engine.dart';
import 'package:viper4windows/utils/ddc_math.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/studio_slider.dart';

/// Native `https://autoeq.app/` Target Shaping, Sound Profiles, and 22-App Equalizer
/// Exporter Console embedded inside AutoEQ Studio.
///
/// Design invariants:
/// - Zero `ToggleSwitch` widgets (uses `Checkbox` and crisp console buttons only).
/// - Never runs heavy IIR optimizers on slider `onChanged` (live graph preview runs
///   in <2 ms; parametric/fixed-band solver executes only on explicit Optimize click).
class AutoEqAppPanel extends StatefulWidget {
  final AutoEqAppParams params;
  final AutoEqAppEqApp selectedApp;
  final AutoEqAppProcessResult? processed;
  final AutoEqAppOptimizationResult? optimization;
  final List<AutoEqAppSoundProfile> soundProfiles;
  final String selectedSoundProfileName;
  final ValueChanged<AutoEqAppParams> onParamsChanged;
  final ValueChanged<AutoEqAppEqApp> onAppChanged;
  final VoidCallback onOptimize;
  final VoidCallback onCopyExport;
  final VoidCallback onSaveExport;
  final ValueChanged<String> onSelectSoundProfile;
  final ValueChanged<String> onSaveSoundProfile;
  final ValueChanged<String> onDeleteSoundProfile;
  final List<DdcParametricFilterSpec>? customParametricSpecs;
  final ValueChanged<List<DdcParametricFilterSpec>>? onCustomParametricSpecsChanged;
  final AutoEqAppConvolutionOptions convolutionOptions;
  final ValueChanged<AutoEqAppConvolutionOptions>? onConvolutionOptionsChanged;

  const AutoEqAppPanel({
    super.key,
    required this.params,
    required this.selectedApp,
    required this.processed,
    required this.optimization,
    required this.soundProfiles,
    required this.selectedSoundProfileName,
    required this.onParamsChanged,
    required this.onAppChanged,
    required this.onOptimize,
    required this.onCopyExport,
    required this.onSaveExport,
    required this.onSelectSoundProfile,
    required this.onSaveSoundProfile,
    required this.onDeleteSoundProfile,
    this.customParametricSpecs,
    this.onCustomParametricSpecsChanged,
    this.convolutionOptions = const AutoEqAppConvolutionOptions(),
    this.onConvolutionOptionsChanged,
  });

  @override
  State<AutoEqAppPanel> createState() => _AutoEqAppPanelState();
}

class _AutoEqAppPanelState extends State<AutoEqAppPanel> {
  bool _showAdvanced = false;
  final TextEditingController _sigCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _syncSignatureBox(widget.params.soundSignature);
  }

  @override
  void didUpdateWidget(covariant AutoEqAppPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedSoundProfileName != widget.selectedSoundProfileName ||
        !identical(oldWidget.params.soundSignature, widget.params.soundSignature)) {
      _syncSignatureBox(widget.params.soundSignature);
    }
  }

  void _syncSignatureBox(List<({double freqHz, double db})> pts) {
    if (pts.isEmpty) {
      if (_sigCtrl.text.isNotEmpty) _sigCtrl.clear();
      return;
    }
    final buf = StringBuffer('frequency,raw\n');
    for (final p in pts) {
      buf.writeln('${p.freqHz.toStringAsFixed(1)},${p.db.toStringAsFixed(2)}');
    }
    final nextText = buf.toString().trim();
    if (_sigCtrl.text != nextText) {
      _sigCtrl.text = nextText;
    }
  }

  @override
  void dispose() {
    _sigCtrl.dispose();
    super.dispose();
  }

  void _applySignatureCsv() {
    final parsed = DdcCodec.parseFrequencyResponseCsv(_sigCtrl.text);
    widget.onParamsChanged(widget.params.copyWith(soundSignature: parsed));
  }

  void _useCurrentErrorAsSignature() {
    final proc = widget.processed;
    if (proc == null || proc.freqsHz.isEmpty) return;
    // Sample 24 points across the current smoothed error curve
    final step = (proc.freqsHz.length / 24).ceil().clamp(1, proc.freqsHz.length);
    final pts = <({double freqHz, double db})>[];
    final buf = StringBuffer('frequency,raw\n');
    for (int i = 0; i < proc.freqsHz.length; i += step) {
      final f = proc.freqsHz[i];
      final e = proc.errorSmoothedDb[i];
      pts.add((freqHz: f, db: e));
      buf.writeln('${f.toStringAsFixed(1)},${e.toStringAsFixed(2)}');
    }
    _sigCtrl.text = buf.toString().trim();
    widget.onParamsChanged(widget.params.copyWith(soundSignature: pts));
  }

  Future<void> _promptSaveProfile() async {
    final ctrl = TextEditingController();
    try {
      final name = await showDialog<String>(
        context: context,
        barrierDismissible: true,
        builder: (ctx) => ContentDialog(
          title: const Text('Save AutoEq.app Sound Profile'),
          content: InfoLabel(
            label: 'Profile Name',
            child: TextBox(
              key: const ValueKey('autoeq_profile_name_input'),
              controller: ctrl,
              placeholder: 'e.g. Warm Bass +3dB',
              autofocus: true,
              onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
            ),
          ),
          actions: [
            Button(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('autoeq_profile_save_confirm'),
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (name != null && name.isNotEmpty) {
        widget.onSaveSoundProfile(name);
      }
    } finally {
      ctrl.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.params;
    final proc = widget.processed;
    final opt = widget.optimization;

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Sound Profiles bar
          Wrap(
            spacing: 5,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'PROFILES:',
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.subtitleText,
                ),
              ),
              _profileChip('Default', widget.selectedSoundProfileName == 'Default', null),
              for (final prof in widget.soundProfiles)
                _profileChip(
                  prof.name,
                  widget.selectedSoundProfileName == prof.name,
                  () => widget.onDeleteSoundProfile(prof.name),
                ),
              Button(
                key: const ValueKey('autoeq_add_profile_btn'),
                onPressed: _promptSaveProfile,
                child: const Text('+ Save', style: TextStyle(fontSize: 10.5)),
              ),
            ],
          ),
          const SizedBox(height: 8),

          // Official Target selector + Harman Preference Score
          Row(
            children: [
              Text(
                'Target',
                style: TextStyle(fontSize: 11, color: AppColors.subtitleText),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ComboBox<String>(
                  key: const ValueKey('autoeq_app_target_combo'),
                  isExpanded: true,
                  value: AutoEqAppTargetLibrary.targetNames.contains(p.targetName)
                      ? p.targetName
                      : AutoEqAppTargetLibrary.targetNames.first,
                  items: AutoEqAppTargetLibrary.targets
                      .map((t) => ComboBoxItem<String>(
                            value: t.label,
                            child: Text(
                              '${t.label} (+${t.defaultBassBoostGain.toStringAsFixed(1)} dB bass)',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 11),
                            ),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v == null) return;
                    final def = AutoEqAppTargetLibrary.byLabel(v);
                    widget.onParamsChanged(p.copyWith(
                      targetName: def.label,
                      bassBoostGain: def.hasBakedBass ? 0.0 : def.defaultBassBoostGain,
                      bassBoostFc: def.defaultBassBoostFc,
                      bassBoostQ: def.defaultBassBoostQ,
                    ));
                  },
                ),
              ),
              if (proc?.rawPreferenceScore != null && proc?.equalizedPreferenceScore != null) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppColors.recessedSurface,
                    borderRadius: BorderRadius.circular(2.5),
                    border: Border.all(color: AppColors.hairline),
                  ),
                  child: Text(
                    'Score ${proc!.rawPreferenceScore!.round()} to ${proc.equalizedPreferenceScore!.round()}',
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: AppColors.success,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),

          // Primary AutoEq.app Target Shaping sliders
          _sliderRow(
            'Bass Boost',
            p.bassBoostGain,
            -12.0,
            20.0,
            '${p.bassBoostGain >= 0 ? "+" : ""}${p.bassBoostGain.toStringAsFixed(1)} dB',
            (v) => widget.onParamsChanged(p.copyWith(bassBoostGain: (v * 2).round() / 2.0)),
            center: true,
          ),
          _sliderRow(
            'Treble Boost',
            p.trebleBoostGain,
            -15.0,
            15.0,
            '${p.trebleBoostGain >= 0 ? "+" : ""}${p.trebleBoostGain.toStringAsFixed(1)} dB',
            (v) => widget.onParamsChanged(p.copyWith(trebleBoostGain: (v * 2).round() / 2.0)),
            center: true,
          ),
          LayoutBuilder(
            builder: (_, c) {
              final maxGainWidget = _sliderRow(
                'Max Gain',
                p.maxGain,
                0.0,
                36.0,
                '${p.maxGain.toStringAsFixed(1)} dB',
                (v) => widget.onParamsChanged(p.copyWith(maxGain: v.roundToDouble())),
                labelWidth: c.maxWidth >= 430 ? 64 : 82,
                readoutWidth: c.maxWidth >= 430 ? 50 : 62,
              );
              final preampWidget = _sliderRow(
                'Preamp ±',
                p.preampOffset,
                -12.0,
                6.0,
                '${p.preampOffset >= 0 ? "+" : ""}${p.preampOffset.toStringAsFixed(1)} dB',
                (v) => widget.onParamsChanged(p.copyWith(preampOffset: (v * 2).round() / 2.0)),
                center: true,
                sliderKey: const ValueKey('autoeq_app_preamp_slider'),
                labelWidth: c.maxWidth >= 430 ? 64 : 82,
                readoutWidth: c.maxWidth >= 430 ? 52 : 62,
              );
              if (c.maxWidth >= 430) {
                return Row(
                  children: [
                    Expanded(child: maxGainWidget),
                    const SizedBox(width: 10),
                    Expanded(child: preampWidget),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [maxGainWidget, preampWidget],
              );
            },
          ),

          // Collapsible Advanced controls
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Checkbox(
              key: const ValueKey('autoeq_app_advanced_chk'),
              checked: _showAdvanced,
              content: Text(
                'Show Advanced Target, Limiter & Sound Signature',
                style: TextStyle(fontSize: 11, color: AppColors.subtitleText),
              ),
              onChanged: (v) => setState(() => _showAdvanced = v ?? false),
            ),
          ),
          if (_showAdvanced) ...[
            _sliderRow(
              'Bass Freq',
              p.bassBoostFc,
              40.0,
              200.0,
              '${p.bassBoostFc.round()} Hz',
              (v) => widget.onParamsChanged(p.copyWith(bassBoostFc: (v / 5).round() * 5.0)),
            ),
            _sliderRow(
              'Bass Q',
              p.bassBoostQ,
              0.3,
              0.8,
              p.bassBoostQ.toStringAsFixed(2),
              (v) => widget.onParamsChanged(p.copyWith(bassBoostQ: (v * 20).round() / 20.0)),
            ),
            _sliderRow(
              'Treble Freq',
              p.trebleBoostFc,
              1000.0,
              20000.0,
              '${p.trebleBoostFc.round()} Hz',
              (v) => widget.onParamsChanged(p.copyWith(trebleBoostFc: (v / 500).round() * 500.0)),
            ),
            _sliderRow(
              'Treble Q',
              p.trebleBoostQ,
              0.3,
              0.8,
              p.trebleBoostQ.toStringAsFixed(2),
              (v) => widget.onParamsChanged(p.copyWith(trebleBoostQ: (v * 20).round() / 20.0)),
            ),
            _sliderRow(
              'Tilt',
              p.tilt,
              -1.5,
              1.5,
              '${p.tilt >= 0 ? "+" : ""}${p.tilt.toStringAsFixed(2)} dB/o',
              (v) => widget.onParamsChanged(p.copyWith(tilt: (v * 20).round() / 20.0)),
              center: true,
            ),
            _sliderRow(
              'Max Slope',
              p.maxSlope,
              6.0,
              36.0,
              '${p.maxSlope.round()} dB/o',
              (v) => widget.onParamsChanged(p.copyWith(maxSlope: (v / 3).round() * 3.0)),
            ),
            _sliderRow(
              'Smoothing',
              p.windowSize,
              0.0,
              1.0,
              '${p.windowSize.toStringAsFixed(2)} oct',
              (v) => widget.onParamsChanged(p.copyWith(windowSize: (v * 20).round() / 20.0)),
            ),
            _sliderRow(
              'Treble Smooth',
              p.trebleWindowSize,
              0.0,
              3.0,
              '${p.trebleWindowSize.toStringAsFixed(2)} oct',
              (v) => widget.onParamsChanged(p.copyWith(trebleWindowSize: (v * 10).round() / 10.0)),
            ),
            _sliderRow(
              'Treble Gain K',
              p.trebleGainK,
              0.0,
              1.0,
              p.trebleGainK.toStringAsFixed(2),
              (v) => widget.onParamsChanged(p.copyWith(trebleGainK: (v * 20).round() / 20.0)),
            ),
            _sliderRow(
              'Trans Low',
              p.trebleFLower,
              1000.0,
              18000.0,
              '${p.trebleFLower.round()} Hz',
              (v) => widget.onParamsChanged(p.copyWith(trebleFLower: (v / 100).round() * 100.0)),
            ),
            _sliderRow(
              'Trans High',
              p.trebleFUpper,
              1200.0,
              20000.0,
              '${p.trebleFUpper.round()} Hz',
              (v) => widget.onParamsChanged(p.copyWith(trebleFUpper: (v / 100).round() * 100.0)),
            ),
            const SizedBox(height: 6),
            Text(
              'Sound Signature CSV (freq,dB added to target)',
              style: TextStyle(fontSize: 10.5, color: AppColors.subtitleText),
            ),
            const SizedBox(height: 4),
            SizedBox(
              height: 62,
              child: TextBox(
                controller: _sigCtrl,
                maxLines: null,
                expands: true,
                placeholder: '20, 1.5\n100, 0.5\n1000, 0.0\n8000, -1.5',
                style: const TextStyle(fontFamily: 'Consolas', fontSize: 10.5),
              ),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 5,
              runSpacing: 4,
              children: [
                Button(
                  onPressed: _applySignatureCsv,
                  child: const Text('Apply CSV', style: TextStyle(fontSize: 10.5)),
                ),
                Button(
                  onPressed: _useCurrentErrorAsSignature,
                  child: const Text('Use Current Error', style: TextStyle(fontSize: 10.5)),
                ),
                Button(
                  onPressed: () {
                    _sigCtrl.clear();
                    widget.onParamsChanged(p.copyWith(soundSignature: const []));
                  },
                  child: const Text('Clear Sig', style: TextStyle(fontSize: 10.5)),
                ),
              ],
            ),
            const SizedBox(height: 4),
            _sliderRow(
              'Sig Smooth',
              p.soundSignatureSmoothingWindowSize,
              0.0,
              2.0,
              '${p.soundSignatureSmoothingWindowSize.toStringAsFixed(2)} oct',
              (v) => widget.onParamsChanged(
                p.copyWith(soundSignatureSmoothingWindowSize: (v * 10).round() / 10.0),
              ),
            ),
          ],

          const SizedBox(height: 8),
          Container(height: 1, color: AppColors.hairline),
          const SizedBox(height: 8),

          // Equalizer App selector & Optimizer / Exporter
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 220,
                child: ComboBox<AutoEqAppEqApp>(
                  key: const ValueKey('autoeq_app_eq_selector'),
                  isExpanded: true,
                  value: widget.selectedApp,
                  items: AutoEqAppEqApp.values
                      .map((a) => ComboBoxItem<AutoEqAppEqApp>(
                            value: a,
                            child: Text(
                              a.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 11),
                            ),
                          ))
                      .toList(),
                  onChanged: (a) {
                    if (a != null) widget.onAppChanged(a);
                  },
                ),
              ),
              SizedBox(
                width: 96,
                child: ComboBox<int>(
                  isExpanded: true,
                  value: const [44100, 48000, 96000, 192000].contains(p.fs)
                      ? p.fs
                      : 48000,
                  items: const [44100, 48000, 96000, 192000]
                      .map((sr) => ComboBoxItem<int>(
                            value: sr,
                            child: Text(
                              '${(sr / 1000).toStringAsFixed(sr == 44100 ? 1 : 0)}k',
                              style: const TextStyle(fontFamily: 'Consolas', fontSize: 10.5),
                            ),
                          ))
                      .toList(),
                  onChanged: (sr) {
                    if (sr != null) widget.onParamsChanged(p.copyWith(fs: sr));
                  },
                ),
              ),
              FilledButton(
                key: const ValueKey('autoeq_app_optimize_btn'),
                onPressed: widget.onOptimize,
                child: const Text('Optimize EQ', style: TextStyle(fontSize: 11)),
              ),
              Button(
                key: const ValueKey('autoeq_app_copy_export_btn'),
                onPressed: opt == null ? null : widget.onCopyExport,
                child: const Text('Copy Export', style: TextStyle(fontSize: 11)),
              ),
              Button(
                key: const ValueKey('autoeq_app_save_export_btn'),
                onPressed: opt == null ? null : widget.onSaveExport,
                child: const Text('Save File...', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            widget.selectedApp.instructions,
            style: TextStyle(fontSize: 10.5, color: AppColors.subtitleText),
          ),
          if (widget.selectedApp == AutoEqAppEqApp.convolutionWav) ...[
            const SizedBox(height: 8),
            _buildConvolutionOptionsBar(),
          ],
          if (widget.selectedApp == AutoEqAppEqApp.customParametric) ...[
            const SizedBox(height: 8),
            _buildCustomParametricBuilder(),
          ],
          if (opt != null) ...[
            const SizedBox(height: 6),
            Text(
              '${opt.app.label} • ${opt.filters.isEmpty ? "127-band / FIR" : "${opt.filters.length} bands"} • '
              'Preamp ${opt.preampDb.toStringAsFixed(1)} dB'
              '${opt.rmseDb > 0 ? " • RMSE ${opt.rmseDb.toStringAsFixed(2)} dB" : ""}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: AppColors.accentText,
              ),
            ),
            const SizedBox(height: 4),
            Container(
              height: 112,
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: AppColors.recessedSurface,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: AppColors.hairline),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  opt.exportText,
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 10,
                    color: AppColors.enabledText,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _profileChip(String name, bool active, VoidCallback? onDelete) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: active ? AppColors.accent.withValues(alpha: 0.20) : AppColors.recessedSurface,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: active ? AppColors.accent : AppColors.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          StudioPressable(
            semanticLabel: 'Select sound profile $name',
            selected: active,
            onPressed: () => widget.onSelectSoundProfile(name),
            builder: (context, hovered, pressed, focused) => Text(
              name,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 10,
                fontWeight: FontWeight.w600,
                decoration: focused ? TextDecoration.underline : null,
                color: active || hovered
                    ? AppColors.enabledText
                    : AppColors.subtitleText,
              ),
            ),
          ),
          if (onDelete != null) ...[
            const SizedBox(width: 4),
            StudioPressable(
              semanticLabel: 'Delete sound profile $name',
              onPressed: onDelete,
              builder: (context, hovered, pressed, focused) => Icon(
                FluentIcons.chrome_close,
                size: 8,
                color: hovered ? AppColors.enabledText : AppColors.subtitleText,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildConvolutionOptionsBar() {
    final conv = widget.convolutionOptions;
    void emit(AutoEqAppConvolutionOptions next) {
      widget.onConvolutionOptionsChanged?.call(next);
    }

    Widget segBtn({
      required Key key,
      required String label,
      required bool active,
      required VoidCallback onTap,
    }) {
      return StudioPressable(
        key: key,
        semanticLabel: label,
        selected: active,
        borderRadius: const BorderRadius.all(Radius.circular(2.5)),
        onPressed: onTap,
        builder: (context, hovered, pressed, focused) {
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: active
                  ? AppColors.accent.withValues(alpha: 0.22)
                  : (hovered ? AppColors.surfaceHover : AppColors.recessedSurface),
              borderRadius: BorderRadius.circular(2.5),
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

    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppColors.recessedSurface,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            'FIR WAV:',
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: AppColors.subtitleText,
            ),
          ),
          segBtn(
            key: const ValueKey('autoeq_conv_minphase'),
            label: 'Min-Phase',
            active: conv.minimumPhase,
            onTap: () => emit(conv.copyWith(minimumPhase: true)),
          ),
          segBtn(
            key: const ValueKey('autoeq_conv_linphase'),
            label: 'Linear-Phase',
            active: !conv.minimumPhase,
            onTap: () => emit(conv.copyWith(minimumPhase: false)),
          ),
          segBtn(
            key: const ValueKey('autoeq_conv_32bit'),
            label: '32-bit Float',
            active: conv.bitDepth == 32,
            onTap: () => emit(conv.copyWith(bitDepth: 32)),
          ),
          segBtn(
            key: const ValueKey('autoeq_conv_16bit'),
            label: '16-bit PCM',
            active: conv.bitDepth == 16,
            onTap: () => emit(conv.copyWith(bitDepth: 16)),
          ),
          SizedBox(
            width: 112,
            child: ComboBox<int>(
              key: const ValueKey('autoeq_conv_taps'),
              isExpanded: true,
              value: conv.taps,
              items: const [4096, 8192, 16384, 32768]
                  .map(
                    (t) => ComboBoxItem<int>(
                      value: t,
                      child: Text(
                        '$t taps',
                        style: const TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 10,
                        ),
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (t) {
                if (t != null) emit(conv.copyWith(taps: t));
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _editCustomSpecDialog(
    int idx,
    List<DdcParametricFilterSpec> current,
  ) async {
    final s = current[idx];
    final minFcCtrl = TextEditingController(text: s.minFc.toStringAsFixed(0));
    final maxFcCtrl = TextEditingController(text: s.maxFc.toStringAsFixed(0));
    final minQCtrl = TextEditingController(text: s.minQ.toStringAsFixed(2));
    final maxQCtrl = TextEditingController(text: s.maxQ.toStringAsFixed(2));
    final minGCtrl = TextEditingController(text: s.minGain.toStringAsFixed(1));
    final maxGCtrl = TextEditingController(text: s.maxGain.toStringAsFixed(1));
    try {
      final ok = await showDialog<bool>(
        context: context,
        barrierDismissible: true,
        builder: (ctx) => ContentDialog(
          title: Text('Filter Slot #${idx + 1} Constraints (${s.type.shortCode})'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: InfoLabel(
                      label: 'Min Fc (Hz)',
                      child: TextBox(controller: minFcCtrl),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: InfoLabel(
                      label: 'Max Fc (Hz)',
                      child: TextBox(controller: maxFcCtrl),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: InfoLabel(
                      label: 'Min Q',
                      child: TextBox(controller: minQCtrl),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: InfoLabel(
                      label: 'Max Q',
                      child: TextBox(controller: maxQCtrl),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: InfoLabel(
                      label: 'Min Gain (dB)',
                      child: TextBox(controller: minGCtrl),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: InfoLabel(
                      label: 'Max Gain (dB)',
                      child: TextBox(controller: maxGCtrl),
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            Button(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Apply Bounds'),
            ),
          ],
        ),
      );
      if (!mounted || ok != true) return;
      double parseOr(String raw, double fb) {
        final v = double.tryParse(raw.trim().replaceAll(',', '.'));
        return (v != null && v.isFinite) ? v : fb;
      }

      var loFc = parseOr(minFcCtrl.text, s.minFc).clamp(20.0, 19900.0);
      var hiFc = parseOr(maxFcCtrl.text, s.maxFc).clamp(20.0, 20000.0);
      if (hiFc < loFc) {
        final tmp = loFc;
        loFc = hiFc;
        hiFc = tmp;
      }
      var loQ = parseOr(minQCtrl.text, s.minQ).clamp(0.1, 16.0);
      var hiQ = parseOr(maxQCtrl.text, s.maxQ).clamp(0.1, 16.0);
      if (hiQ < loQ) {
        final tmp = loQ;
        loQ = hiQ;
        hiQ = tmp;
      }
      var loG = parseOr(minGCtrl.text, s.minGain).clamp(-24.0, 24.0);
      var hiG = parseOr(maxGCtrl.text, s.maxGain).clamp(-24.0, 24.0);
      if (hiG < loG) {
        final tmp = loG;
        loG = hiG;
        hiG = tmp;
      }
      final next = List<DdcParametricFilterSpec>.of(current);
      next[idx] = DdcParametricFilterSpec(
        type: s.type,
        minFc: loFc,
        maxFc: hiFc,
        minQ: loQ,
        maxQ: hiQ,
        minGain: loG,
        maxGain: hiG,
      );
      widget.onCustomParametricSpecsChanged?.call(next);
    } finally {
      minFcCtrl.dispose();
      maxFcCtrl.dispose();
      minQCtrl.dispose();
      maxQCtrl.dispose();
      minGCtrl.dispose();
      maxGCtrl.dispose();
    }
  }

  Widget _buildCustomParametricBuilder() {
    final specs = widget.customParametricSpecs ??
        AutoEqAppEngine.defaultCustomParametricSpecs();
    void emit(List<DdcParametricFilterSpec> next) {
      widget.onCustomParametricSpecsChanged?.call(next);
    }

    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppColors.recessedSurface,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 4,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'CUSTOM PEQ SLOTS (${specs.length})',
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: AppColors.accentText,
                ),
              ),
              Wrap(
                spacing: 5,
                children: [
                  Button(
                    key: const ValueKey('autoeq_custom_peq_add'),
                    onPressed: specs.length >= 20
                        ? null
                        : () {
                            final next = List<DdcParametricFilterSpec>.of(specs)
                              ..add(
                                const DdcParametricFilterSpec(
                                  type: DdcFilterType.peaking,
                                  minFc: 20.0,
                                  maxFc: 10000.0,
                                  minQ: 0.1825,
                                  maxQ: 6.0,
                                  minGain: -20.0,
                                  maxGain: 20.0,
                                ),
                              );
                            emit(next);
                          },
                    child: const Text('+ Add Slot', style: TextStyle(fontSize: 10)),
                  ),
                  Button(
                    onPressed: () => emit(AutoEqAppEngine.defaultCustomParametricSpecs()),
                    child: const Text('Reset', style: TextStyle(fontSize: 10)),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (int i = 0; i < specs.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: [
                  SizedBox(
                    width: 22,
                    child: Text(
                      '#${i + 1}',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 9.5,
                        color: AppColors.subtitleText,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 72,
                    child: ComboBox<DdcFilterType>(
                      isExpanded: true,
                      value: specs[i].type,
                      items: const [
                        DdcFilterType.lowShelf,
                        DdcFilterType.peaking,
                        DdcFilterType.highShelf,
                      ]
                          .map(
                            (t) => ComboBoxItem<DdcFilterType>(
                              value: t,
                              child: Text(
                                t.shortCode,
                                style: const TextStyle(
                                  fontFamily: 'Consolas',
                                  fontSize: 10,
                                ),
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (t) {
                        if (t == null) return;
                        final next = List<DdcParametricFilterSpec>.of(specs);
                        final s = next[i];
                        next[i] = DdcParametricFilterSpec(
                          type: t,
                          minFc: s.minFc,
                          maxFc: s.maxFc,
                          minQ: s.minQ,
                          maxQ: s.maxQ,
                          minGain: s.minGain,
                          maxGain: s.maxGain,
                        );
                        emit(next);
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Fc ${specs[i].minFc.round()}–${specs[i].maxFc.round()} • Q ${specs[i].minQ.toStringAsFixed(1)}–${specs[i].maxQ.toStringAsFixed(1)} • ${specs[i].minGain.round()}..${specs[i].maxGain.round()}dB',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 9.5,
                        color: AppColors.enabledText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Button(
                    onPressed: () => _editCustomSpecDialog(i, specs),
                    child: const Text('Bounds', style: TextStyle(fontSize: 9.5)),
                  ),
                  const SizedBox(width: 2),
                  IconButton(
                    icon: const Icon(FluentIcons.chrome_close, size: 9),
                    onPressed: specs.length <= 1
                        ? null
                        : () {
                            final next = List<DdcParametricFilterSpec>.of(specs)
                              ..removeAt(i);
                            emit(next);
                          },
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _sliderRow(
    String label,
    double value,
    double min,
    double max,
    String readout,
    ValueChanged<double> onChanged, {
    bool center = false,
    Key? sliderKey,
    double labelWidth = 82,
    double readoutWidth = 62,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Row(
        children: [
          SizedBox(
            width: labelWidth,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.5, color: AppColors.subtitleText),
            ),
          ),
          Expanded(
            child: StudioSlider(
              key: sliderKey,
              value: value.clamp(min, max),
              min: min,
              max: max,
              showCenterTick: center,
              onChanged: onChanged,
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: readoutWidth,
            child: Text(
              readout,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 10,
                color: AppColors.enabledText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
