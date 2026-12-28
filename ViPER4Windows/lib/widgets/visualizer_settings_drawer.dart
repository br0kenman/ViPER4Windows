import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/studio_meter_native_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/meter_ingest_controller.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/studio_slider.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

/// Unified, zero-slop hardware studio Settings Drawer shared across:
/// - [VisualizerBar] (main Studio bottom console, single & modular tabs)
/// - [ModularMeterBar] (1..7 active panels)
/// - [CompactMeterDockShell] (all 11 tabs, with upward pop-out expansion)
/// - [StudioStripDockShell] (all Studio Strip sub-views)
///
/// Every control mutates [VisualizerPrefs.instance] directly so settings sync
/// live across every host and persist cleanly via `ThemeAwareSettingsService`.
class VisualizerSettingsDrawer extends StatefulWidget {
  final bool modularMode;
  final int singleVizMode;
  final VoidCallback onClose;
  final VoidCallback? onResetSizes;
  final Widget? trailingFooterAction;

  const VisualizerSettingsDrawer({
    super.key,
    required this.modularMode,
    this.singleVizMode = 13,
    required this.onClose,
    this.onResetSizes,
    this.trailingFooterAction,
  });

  @override
  State<VisualizerSettingsDrawer> createState() =>
      _VisualizerSettingsDrawerState();
}

class _VisualizerSettingsDrawerState extends State<VisualizerSettingsDrawer> {
  final VisualizerPrefs _prefs = VisualizerPrefs.instance;
  final StudioMeterNativeService _native = StudioMeterNativeService.instance;

  int _specTab = 0; // 0: Main, 1: FFT, 2: Overlay
  int _stereoTab = 0; // 0: Main, 1: Reference
  int _vuTab = 0; // 0: General, 1: Indicators
  int _spectrumTab = 0; // 0: Main, 1: Audio, 2: Reference, 3: Target
  String _hint = 'All changes sync live across Studio, Meter Bar, and Pop-Out Docks.';

  void _setHint(String text) {
    if (_hint == text || !mounted) return;
    setState(() => _hint = text);
  }

  List<String> _activeModularPanes() {
    final preset = ModularPresetSpec.byIndex(_prefs.vizMeterBarPreset);
    final custom = _prefs.vizMeterBarPanes;
    if (custom != null && custom.isNotEmpty) return custom;
    return preset.panes;
  }

  void _toggleModule(String moduleName) {
    final current = List<String>.of(_activeModularPanes());
    bool matches(String pane) {
      if (pane == moduleName) return true;
      if (moduleName == 'Waveform' && pane == 'Dual Waveform') return true;
      if (moduleName == 'Loudness' && pane == 'Peak + RMS') return true;
      return false;
    }

    final idx = current.indexWhere(matches);
    if (idx >= 0) {
      if (current.length <= 1) {
        _setHint('At least 1 active meter module is required.');
        return;
      }
      current.removeAt(idx);
      _prefs.update(() => _prefs.vizMeterBarPanes = current);
      _setHint('Hidden $moduleName module (${current.length} active).');
    } else {
      if (current.length >= 7) {
        _setHint('Maximum 7 simultaneous modules active.');
        return;
      }
      current.add(moduleName);
      _prefs.update(() => _prefs.vizMeterBarPanes = current);
      _setHint('Added $moduleName module (${current.length} active).');
    }
  }

  bool _isModuleEnabled(String moduleName, List<String> panes) {
    for (final p in panes) {
      if (p == moduleName) return true;
      if (moduleName == 'Waveform' && p == 'Dual Waveform') return true;
      if (moduleName == 'Loudness' && p == 'Peak + RMS') return true;
    }
    return false;
  }

  Future<void> _pickTargetAudioFile() async {
    if (_native.analyzingTargetCurve) return;
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['wav', 'mp3', 'flac'],
      );
      if (result == null ||
          result.files.isEmpty ||
          result.files.first.path == null) {
        return;
      }
      final ok = await _native.loadTargetCurveFromPath(result.files.first.path!);
      if (ok) {
        _prefs.update(() {
          _prefs.spectrumTargetTrack = 'Custom File';
          _prefs.spectrumShowTargetCurve = true;
        });
        _setHint('Loaded reference audio curve: ${_native.targetCurveName}');
      }
    } catch (e) {
      _setHint('Failed to open audio file: $e');
    }
  }

  void _setFftSize(BuildContext context, int size) {
    if (_prefs.spectrumFftSize == size) return;
    _prefs.update(() => _prefs.spectrumFftSize = size);
    try {
      context.read<ViperState>().pushParams();
    } catch (_) {}
    _setHint('FFT window updated to $size points.');
  }

  void _applyPreset(int index) {
    final spec = ModularPresetSpec.byIndex(index);
    _prefs.applyMeterBarPresetDefaults(
      index,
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
    _setHint('Applied Strip Preset: ${spec.name}.');
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    return AnimatedBuilder(
      animation: Listenable.merge([_prefs, _native]),
      builder: (context, _) {
        final panes = _activeModularPanes();
        return Container(
          key: const ValueKey('visualizer_settings_drawer'),
          decoration: BoxDecoration(
            color: AppColors.panelBackground,
            border: Border(
              top: BorderSide(color: AppColors.hairlineHover, width: 1.0),
            ),
          ),
          child: LayoutBuilder(
            builder: (context, drawerBox) {
              final double textScale =
                  (MediaQuery.textScalerOf(context).scale(14.0) / 14.0)
                      .clamp(1.0, 2.0);
              final double cardScale = 1.0 + (textScale - 1.0) * 0.35;
              final double maxCardW = math.max(160.0, drawerBox.maxWidth - 16.0);
              final bool pinFooter = drawerBox.maxHeight >= 110.0;
              final footerWidget = Padding(
                padding: EdgeInsets.fromLTRB(
                  pinFooter ? 8 : 0,
                  pinFooter ? 2 : 6,
                  pinFooter ? 8 : 0,
                  pinFooter ? 6 : 2,
                ),
                child: _buildFooterBar(maxCardW),
              );
              final scrollBody = SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(8, 7, 8, 4),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.modularMode) ...[
                      Builder(
                        builder: (_) {
                          final seenFam = <String>{};
                          final uniquePanes = <String>[];
                          for (final p in panes) {
                            if (seenFam.add(
                                VisualizerPrefs.modularPaneFamily(p))) {
                              uniquePanes.add(p);
                            }
                          }
                          return SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (int i = 0;
                                    i < uniquePanes.length;
                                    i++) ...[
                                  if (i > 0) const SizedBox(width: 6),
                                  _buildModularPaneCard(
                                    context,
                                    uniquePanes[i],
                                    cardScale: cardScale,
                                  ),
                                ],
                              ],
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 6),
                      _buildGlobalModularBar(panes, maxCardW, cardScale),
                    ] else ...[
                      _buildSingleVisualizerLayout(
                        context,
                        widget.singleVizMode,
                        maxCardW,
                        cardScale,
                      ),
                    ],
                    if (!pinFooter) footerWidget,
                  ],
                ),
              );
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(child: scrollBody),
                  if (pinFooter) footerWidget,
                ],
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildSingleVisualizerLayout(
    BuildContext context,
    int mode,
    double maxCardW,
    double cardScale,
  ) {
    final bool isStudioStrip = mode == 10 || mode == 11 || mode == 12;
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxCardW),
          child: _buildSingleModeCard(context, mode),
        ),
        if (!isStudioStrip) ...[
          _buildColorMapCompactCard(
            width: math.min(360.0 * cardScale, maxCardW),
          ),
          _buildTrimAndScrollCard(
            width: math.min(236.0 * cardScale, maxCardW),
          ),
        ],
      ],
    );
  }

  Widget _buildSingleModeCard(BuildContext context, int mode) {
    switch (mode) {
      case 0:
        return _buildVuCard(wide: true);
      case 1:
        return _buildWaveformCard(wide: true);
      case 2:
        return _buildSpectrogramCard(context, wide: true);
      case 3:
        return _buildSpectrumCard(context, wide: true);
      case 4:
        return _buildStereometerCard(wide: true);
      case 5:
        return _buildLoudnessCard(wide: true);
      case 6:
        return _buildOscilloscopeCard(wide: true);
      case 7:
        return _buildFreqAnalysisCard();
      case 8:
        return _buildSimpleInfoCard(
          'Limiter Scope',
          'Real-time 4x Oversampled True-Peak Limiter gain-reduction envelope and ceiling trace.',
          children: [
            _rowLabel('Scroll Direction'),
            _chipRow(
              const ['Right-to-Left', 'Left-to-Right'],
              _prefs.scrollDirection,
              (v) => _prefs.update(() => _prefs.scrollDirection = v),
            ),
          ],
        );
      case 9:
        return _buildSimpleInfoCard(
          'Transfer Delta',
          'Live Post-FX minus Pre-FX EQ and DSP frequency transfer difference (20 Hz to 20 kHz).',
          children: [
            _rowLabel('FFT Scale'),
            _chipRow(
              const ['Mel', 'Logarithmic', 'Linear'],
              _prefs.spectrumFftScale,
              (v) => _prefs.update(() => _prefs.spectrumFftScale = v),
              labelMap: const {'Logarithmic': 'Log'},
            ),
          ],
        );
      case 10:
      case 11:
      case 12:
        return _buildStudioStripCard();
      case 13:
      default:
        return _buildSpectrumCard(context, wide: true);
    }
  }

  Widget _buildModularPaneCard(
    BuildContext context,
    String paneType, {
    double cardScale = 1.0,
  }) {
    return switch (paneType) {
      'Spectrogram' => _buildSpectrogramCard(context, scale: cardScale),
      'Waveform' || 'Dual Waveform' => _buildWaveformCard(scale: cardScale),
      'Loudness' || 'Peak + RMS' => _buildLoudnessCard(scale: cardScale),
      'Stereometer' => _buildStereometerCard(scale: cardScale),
      'VU Needle' => _buildVuCard(scale: cardScale),
      'Oscilloscope' => _buildOscilloscopeCard(scale: cardScale),
      'Spectrum' || _ => _buildSpectrumCard(context, scale: cardScale),
    };
  }

  // ── 1. SPECTROGRAM CARD (Main | FFT | Overlay) ──

  Widget _buildSpectrogramCard(
    BuildContext context, {
    bool wide = false,
    double scale = 1.0,
  }) {
    return _cardShell(
      title: 'Spectrogram',
      width: (wide ? 300.0 : 244.0) * scale,
      tabs: const ['Main', 'FFT', 'Overlay'],
      activeTab: _specTab,
      onTab: (t) => setState(() => _specTab = t),
      child: _specTab == 0
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _inlineChips(
                  'Orientation',
                  const ['Horizontal', 'Vertical'],
                  _prefs.vizSpectrogramOrientation,
                  (v) {
                    _prefs.update(() => _prefs.vizSpectrogramOrientation = v);
                    _setHint('Spectrogram orientation set to $v.');
                  },
                ),
                const SizedBox(height: 5),
                _sliderRow(
                  label: 'Speed',
                  value: _prefs.vizSpectrogramSpeed,
                  min: 0.25,
                  max: 3.0,
                  readout: _prefs.vizSpectrogramSpeed.toStringAsFixed(2),
                  leadingToggle: _linkToggleButton(
                    linked: _prefs.vizSpectrogramLinkSpeed,
                    tooltip: 'Link Spectrogram and Waveform speed',
                    onTap: () => _prefs.update(() {
                      _prefs.vizSpectrogramLinkSpeed =
                          !_prefs.vizSpectrogramLinkSpeed;
                      if (_prefs.vizSpectrogramLinkSpeed) {
                        _prefs.waveSpeed = _prefs.vizSpectrogramSpeed;
                      }
                    }),
                  ),
                  onChanged: (v) => _prefs.update(() {
                    _prefs.vizSpectrogramSpeed = v;
                    if (_prefs.vizSpectrogramLinkSpeed) {
                      _prefs.waveSpeed = v;
                    }
                  }),
                ),
                const SizedBox(height: 4),
                _toggleRow(
                  'Loop',
                  _prefs.vizSpectrogramLoopMode == 'Static',
                  activeLabel: 'Static',
                  inactiveLabel: 'Scroll',
                  onChanged: (v) => _prefs.update(
                    () => _prefs.vizSpectrogramLoopMode =
                        v ? 'Static' : 'Scrolling',
                  ),
                ),
                const SizedBox(height: 4),
                _sliderRow(
                  label: 'Fade',
                  value: _prefs.vizSpectrogramFade,
                  min: 0.0,
                  max: 1.0,
                  readout: _prefs.vizSpectrogramFade.toStringAsFixed(2),
                  onChanged: (v) =>
                      _prefs.update(() => _prefs.vizSpectrogramFade = v),
                ),
              ],
            )
          : (_specTab == 1
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _rowLabel('FFT Size'),
                      _chipRow(
                        const [
                          '1024',
                          '2048',
                          '4096',
                          '8192',
                          '16384',
                          '32768',
                          '65536',
                        ],
                        '${_prefs.spectrumFftSize}',
                        (v) => _setFftSize(context, int.parse(v)),
                        labelMap: const {
                          '1024': '1K',
                          '2048': '2K',
                          '4096': '4K',
                          '8192': '8K',
                          '16384': '16K',
                          '32768': '32K',
                          '65536': '64K',
                        },
                      ),
                      const SizedBox(height: 5),
                      _inlineChips(
                        'Scale',
                        const ['Mel', 'Logarithmic', 'Linear'],
                        _prefs.vizSpectrogramScale,
                        (v) => _prefs.update(() => _prefs.vizSpectrogramScale = v),
                        labelMap: const {'Logarithmic': 'Log'},
                      ),
                      const SizedBox(height: 5),
                      _inlineChips(
                        'Mode',
                        const ['Sharper', 'Sharp', 'Classic'],
                        _prefs.vizSpectrogramMode,
                        (v) => _prefs.update(() => _prefs.vizSpectrogramMode = v),
                      ),
                      const SizedBox(height: 4),
                      _sliderRow(
                        label: 'Tilt',
                        value: _prefs.vizSpectrogramTilt,
                        min: -6.0,
                        max: 6.0,
                        readout:
                            '${_prefs.vizSpectrogramTilt >= 0 ? "+" : ""}${_prefs.vizSpectrogramTilt.toStringAsFixed(1)}dB',
                        onChanged: (v) =>
                            _prefs.update(() => _prefs.vizSpectrogramTilt = v),
                      ),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _toggleRow(
                        'Frequency Lines',
                        _prefs.vizSpectrogramFreqOverlay,
                        onChanged: (v) => _prefs.update(
                          () => _prefs.vizSpectrogramFreqOverlay = v,
                        ),
                      ),
                      const SizedBox(height: 6),
                      _toggleRow(
                        'Piano Overlay',
                        _prefs.vizSpectrogramPianoOverlay,
                        onChanged: (v) => _prefs.update(
                          () => _prefs.vizSpectrogramPianoOverlay = v,
                        ),
                      ),
                    ],
                  )),
    );
  }

  // ── 2. WAVEFORM CARD ──

  Widget _buildWaveformCard({bool wide = false, double scale = 1.0}) {
    return _cardShell(
      title: 'Waveform',
      width: (wide ? 300.0 : 240.0) * scale,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _inlineChips(
            'Ch 1',
            VisualizerPrefs.waveChannel1Options,
            _prefs.waveChannel1,
            (v) => _prefs.update(() {
              _prefs.waveChannel1 = v;
              _prefs.syncLegacyWaveChannelFromDual();
            }),
            labelMap: const {'Left': 'L', 'Right': 'R', 'Mid': 'M', 'Side': 'S'},
          ),
          const SizedBox(height: 4),
          _inlineChips(
            'Ch 2',
            VisualizerPrefs.waveChannel2Options,
            _prefs.waveChannel2,
            (v) => _prefs.update(() {
              _prefs.waveChannel2 = v;
              _prefs.syncLegacyWaveChannelFromDual();
            }),
            labelMap: const {
              'Off': 'Off',
              'Left': 'L',
              'Right': 'R',
              'Mid': 'M',
              'Side': 'S',
            },
          ),
          const SizedBox(height: 5),
          _inlineChips(
            'Color',
            VisualizerPrefs.waveColorModes,
            _prefs.waveColorMode,
            (v) => _prefs.update(() => _prefs.waveColorMode = v),
            labelMap: const {'Multi-Band': 'Band', 'Color Map': 'Map'},
          ),
          const SizedBox(height: 4),
          _inlineChips(
            'History',
            VisualizerPrefs.waveHistoryModes,
            _prefs.waveHistoryMode,
            (v) => _prefs.update(() => _prefs.waveHistoryMode = v),
          ),
          const SizedBox(height: 4),
          _sliderRow(
            label: 'Speed',
            value: _prefs.waveSpeed,
            min: 0.25,
            max: 3.0,
            readout: _prefs.waveSpeed.toStringAsFixed(2),
            leadingToggle: _linkToggleButton(
              linked: _prefs.vizSpectrogramLinkSpeed,
              tooltip: 'Link Waveform and Spectrogram speed',
              onTap: () => _prefs.update(() {
                _prefs.vizSpectrogramLinkSpeed = !_prefs.vizSpectrogramLinkSpeed;
                if (_prefs.vizSpectrogramLinkSpeed) {
                  _prefs.vizSpectrogramSpeed = _prefs.waveSpeed;
                }
              }),
            ),
            onChanged: (v) => _prefs.update(() {
              _prefs.waveSpeed = v;
              if (_prefs.vizSpectrogramLinkSpeed) {
                _prefs.vizSpectrogramSpeed = v;
              }
            }),
          ),
        ],
      ),
    );
  }

  // ── 3. LOUDNESS CARD ──

  Widget _buildLoudnessCard({bool wide = false, double scale = 1.0}) {
    return _cardShell(
      title: 'Loudness',
      width: (wide ? 280.0 : 216.0) * scale,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _rowLabel('Metering Standard'),
          Wrap(
            spacing: 3,
            runSpacing: 3,
            children: [
              for (final m in VisualizerPrefs.loudnessModes)
                _miniChip(
                  label: m,
                  active: _prefs.vizLoudnessMode == m,
                  onTap: () {
                    _prefs.update(() => _prefs.vizLoudnessMode = m);
                    _setHint('Loudness meter switched to $m.');
                  },
                ),
            ],
          ),
          if (wide) ...[
            const SizedBox(height: 6),
            _inlineChips(
              'View',
              VisualizerPrefs.loudnessStyles,
              _prefs.vizLoudnessStyle,
              (v) => _prefs.update(() => _prefs.vizLoudnessStyle = v),
              labelMap: const {
                'Compact Peak + Badge': 'Bar',
                'History Graph': 'Graph',
              },
            ),
          ],
        ],
      ),
    );
  }

  // ── 4. STEREOMETER CARD (Main | Reference) ──

  Widget _buildStereometerCard({bool wide = false, double scale = 1.0}) {
    final canonical = _prefs.canonicalStereoDisplayMode;
    return _cardShell(
      title: 'Stereometer',
      width: (wide ? 300.0 : 244.0) * scale,
      tabs: const ['Main', 'Reference'],
      activeTab: _stereoTab,
      onTab: (t) => setState(() => _stereoTab = t),
      child: _stereoTab == 0
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _rowLabel('Mode'),
                Wrap(
                  spacing: 3,
                  runSpacing: 3,
                  children: [
                    for (final m in VisualizerPrefs.stereoDisplayModes)
                      _miniChip(
                        label: m,
                        active: canonical == m,
                        onTap: () {
                          _prefs.update(() => _prefs.stereoDisplayMode = m);
                          _setHint('Stereometer mode set to $m.');
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 5),
                _inlineChips(
                  'Color',
                  VisualizerPrefs.stereoColorModes,
                  _prefs.stereoColorMode,
                  (v) => _prefs.update(() => _prefs.stereoColorMode = v),
                  labelMap: const {'Multi-Band': 'Band'},
                ),
                const SizedBox(height: 4),
                _sliderRow(
                  label: 'Point',
                  value: _prefs.stereoPointSize,
                  min: 0.0,
                  max: 3.5,
                  readout: _prefs.stereoPointSize <= 0.1
                      ? 'Auto'
                      : '${_prefs.stereoPointSize.toStringAsFixed(1)}px',
                  onChanged: (v) => _prefs.update(
                    () => _prefs.stereoPointSize = v < 0.5 ? 0.0 : v,
                  ),
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _rowLabel('Correlation'),
                _chipRow(
                  VisualizerPrefs.stereoCorrelationModes,
                  _prefs.stereoCorrelationMode,
                  (v) => _prefs.update(() => _prefs.stereoCorrelationMode = v),
                  labelMap: const {
                    'Single-Band': 'Single',
                    'Multi-Band': 'Multi',
                  },
                ),
                const SizedBox(height: 6),
                _toggleRow(
                  'Normalize',
                  _prefs.stereoNormalize,
                  onChanged: (v) =>
                      _prefs.update(() => _prefs.stereoNormalize = v),
                ),
                const SizedBox(height: 5),
                _toggleRow(
                  'Guides',
                  _prefs.stereoShowGuides,
                  onChanged: (v) =>
                      _prefs.update(() => _prefs.stereoShowGuides = v),
                ),
              ],
            ),
    );
  }

  // ── 5. VU CARD (General | Indicators) ──

  Widget _buildVuCard({bool wide = false, double scale = 1.0}) {
    return _cardShell(
      title: 'VU',
      width: (wide ? 300.0 : 242.0) * scale,
      tabs: const ['General', 'Indicators'],
      activeTab: _vuTab,
      onTab: (t) => setState(() => _vuTab = t),
      child: _vuTab == 0
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _inlineChips(
                  'Dial',
                  VisualizerPrefs.vuDialStyles,
                  _prefs.vuDialStyle,
                  (v) => _prefs.update(() => _prefs.vuDialStyle = v),
                ),
                const SizedBox(height: 5),
                _rowLabel('Channel'),
                _chipRow(
                  VisualizerPrefs.vuChannels,
                  _prefs.vuChannel,
                  (v) => _prefs.update(() => _prefs.vuChannel = v),
                  labelMap: const {'Stereo': 'ST'},
                ),
                const SizedBox(height: 5),
                _rowLabel('Ballistics'),
                Wrap(
                  spacing: 3,
                  runSpacing: 3,
                  children: [
                    for (final b in VisualizerPrefs.vuBallisticsOptions)
                      _miniChip(
                        key: ValueKey('vu_ballistics_$b'),
                        label: b,
                        active: _prefs.vuBallistics == b,
                        onTap: () =>
                            _prefs.update(() => _prefs.vuBallistics = b),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                _sliderRow(
                  label: 'Cal',
                  value: _prefs.vuCalDb,
                  min: -20.0,
                  max: 20.0,
                  readout:
                      '${_prefs.vuCalDb >= 0 ? "+" : ""}${_prefs.vuCalDb.toStringAsFixed(1)}dB',
                  onChanged: (v) => _prefs.update(() => _prefs.vuCalDb = v),
                ),
                if (wide) ...[
                  const SizedBox(height: 4),
                  _rowLabel('Meter Type'),
                  Wrap(
                    spacing: 3,
                    runSpacing: 3,
                    children: [
                      for (final s in VisualizerPrefs.vuStyles)
                        _miniChip(
                          label: s,
                          active: _prefs.vuStyle == s,
                          onTap: () => _prefs.update(() => _prefs.vuStyle = s),
                        ),
                    ],
                  ),
                ],
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _toggleRow(
                  'Peak LED',
                  _prefs.vuShowPeakIndicator,
                  onChanged: (v) =>
                      _prefs.update(() => _prefs.vuShowPeakIndicator = v),
                ),
                const SizedBox(height: 3),
                _sliderRow(
                  label: 'Peak Thr',
                  value: _prefs.vuPeakThresholdDb,
                  min: -24.0,
                  max: 0.0,
                  readout: '${_prefs.vuPeakThresholdDb.toStringAsFixed(1)}dB',
                  onChanged: (v) =>
                      _prefs.update(() => _prefs.vuPeakThresholdDb = v),
                ),
                const SizedBox(height: 5),
                _toggleRow(
                  'Clip LED',
                  _prefs.vuShowClipIndicator,
                  onChanged: (v) =>
                      _prefs.update(() => _prefs.vuShowClipIndicator = v),
                ),
                const SizedBox(height: 3),
                _sliderRow(
                  label: 'Clip Thr',
                  value: _prefs.vuClipThresholdDb,
                  min: -6.0,
                  max: 0.0,
                  readout: '${_prefs.vuClipThresholdDb.toStringAsFixed(1)}dB',
                  onChanged: (v) =>
                      _prefs.update(() => _prefs.vuClipThresholdDb = v),
                ),
              ],
            ),
    );
  }

  // ── 6. OSCILLOSCOPE CARD ──

  Widget _buildOscilloscopeCard({bool wide = false, double scale = 1.0}) {
    return _cardShell(
      title: 'Oscilloscope',
      width: (wide ? 260.0 : 196.0) * scale,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _inlineChips(
            'Lock',
            const ['Pitch', 'Free'],
            _prefs.vizOscFollowPitch ? 'Pitch' : 'Free',
            (v) => _prefs.update(() => _prefs.vizOscFollowPitch = v == 'Pitch'),
          ),
          const SizedBox(height: 5),
          _inlineChips(
            'Cycle',
            const ['Multi', 'Single'],
            _prefs.vizOscCycle,
            (v) => _prefs.update(() => _prefs.vizOscCycle = v),
          ),
          if (wide) ...[
            const SizedBox(height: 5),
            _rowLabel('Osc Style'),
            Wrap(
              spacing: 3,
              runSpacing: 3,
              children: [
                for (final s in VisualizerPrefs.oscStyles)
                  _miniChip(
                    label: s,
                    active: _prefs.vizOscStyle == s,
                    onTap: () => _prefs.update(() => _prefs.vizOscStyle = s),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // ── 7. SPECTRUM CARD (Main | Audio | Reference | Target) ──

  Widget _buildSpectrumCard(
    BuildContext context, {
    bool wide = false,
    double scale = 1.0,
  }) {
    final String activeQuickStyle = _prefs.spectrumStyle == 'Color Bars'
        ? 'Color Bars'
        : (_prefs.spectrumStyle == 'Both' ? 'Both' : 'FFT');

    return _cardShell(
      title: 'Spectrum',
      width: (wide ? 330.0 : 284.0) * scale,
      tabs: const ['Main', 'Audio', 'Reference', 'Target'],
      activeTab: _spectrumTab,
      onTab: (t) => setState(() => _spectrumTab = t),
      child: switch (_spectrumTab) {
        0 => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _inlineChips(
                'Style',
                const ['FFT', 'Color Bars', 'Both'],
                activeQuickStyle,
                (v) => _prefs.update(() {
                  if (v == 'FFT') {
                    if (_prefs.spectrumStyle == 'Color Bars' ||
                        _prefs.spectrumStyle == 'Both') {
                      _prefs.spectrumStyle = 'Precision Fill';
                    }
                  } else {
                    _prefs.spectrumStyle = v;
                  }
                }),
              ),
              const SizedBox(height: 4),
              _sliderRow(
                label: 'Smooth',
                value: _prefs.spectrumSmoothing * 100.0,
                min: 0.0,
                max: 95.0,
                readout: '${(_prefs.spectrumSmoothing * 100.0).round()}%',
                onChanged: (v) => _prefs.update(
                  () => _prefs.spectrumSmoothing = (v / 100.0).clamp(0.0, 0.95),
                ),
              ),
              const SizedBox(height: 3),
              _sliderRow(
                label: 'Tilt',
                value: _prefs.spectrumTiltDb,
                min: -6.0,
                max: 6.0,
                readout:
                    '${_prefs.spectrumTiltDb >= 0 ? "+" : ""}${_prefs.spectrumTiltDb.toStringAsFixed(1)}dB',
                onChanged: (v) =>
                    _prefs.update(() => _prefs.spectrumTiltDb = v),
              ),
              const SizedBox(height: 4),
              _rowLabel('FFT Size'),
              _buildSpectrumFftSizeRow(context),
              const SizedBox(height: 4),
              _inlineChips(
                'Scale',
                const ['Mel', 'Logarithmic', 'Linear'],
                _prefs.spectrumFftScale,
                (v) => _prefs.update(() => _prefs.spectrumFftScale = v),
                labelMap: const {'Logarithmic': 'Log'},
              ),
            ],
          ),
        1 => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _rowLabel('Channel'),
              Wrap(
                spacing: 3,
                runSpacing: 3,
                children: [
                  for (final ch in VisualizerPrefs.spectrumChannels)
                    _miniChip(
                      label: ch,
                      active: _prefs.spectrumChannel == ch,
                      onTap: () =>
                          _prefs.update(() => _prefs.spectrumChannel = ch),
                    ),
                ],
              ),
              const SizedBox(height: 5),
              _sliderRow(
                label: 'Range',
                value: _prefs.spectrumRangeDb,
                min: 30.0,
                max: 120.0,
                readout: '${_prefs.spectrumRangeDb.toStringAsFixed(1)}dB',
                onChanged: (v) =>
                    _prefs.update(() => _prefs.spectrumRangeDb = v),
              ),
              const SizedBox(height: 4),
              _sliderRow(
                label: 'Center',
                value: _prefs.spectrumCenterDb,
                min: -90.0,
                max: 0.0,
                readout: '${_prefs.spectrumCenterDb.toStringAsFixed(1)}dB',
                onChanged: (v) =>
                    _prefs.update(() => _prefs.spectrumCenterDb = v),
              ),
              const SizedBox(height: 4),
              _toggleRow(
                'Peak Hold',
                _prefs.spectrumShowPeakHold,
                onChanged: (v) =>
                    _prefs.update(() => _prefs.spectrumShowPeakHold = v),
              ),
            ],
          ),
        2 => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _inlineChips(
                'Overlay',
                VisualizerPrefs.spectrumHudModes,
                _prefs.spectrumHudMode,
                (v) => _prefs.update(() {
                  _prefs.spectrumHudMode = v;
                  _prefs.spectrumShowPeakHud = v != 'Off';
                  _prefs.spectrumInlineHud = v != 'Off';
                }),
              ),
              const SizedBox(height: 5),
              _inlineChips(
                'Freq Lines',
                VisualizerPrefs.spectrumFreqLinesModes,
                _prefs.spectrumFreqLinesMode,
                (v) => _prefs.update(() => _prefs.spectrumFreqLinesMode = v),
              ),
              const SizedBox(height: 5),
              _toggleRow(
                'Thresh Follows Slope',
                _prefs.spectrumThreshFollowsSlope,
                onChanged: (v) => _prefs.update(
                  () => _prefs.spectrumThreshFollowsSlope = v,
                ),
              ),
              const SizedBox(height: 4),
              _sliderRow(
                label: 'Threshold',
                value: _prefs.spectrumThresholdEnabled
                    ? _prefs.spectrumThresholdDb
                    : -90.0,
                min: -90.0,
                max: 0.0,
                readout: _prefs.spectrumThresholdEnabled
                    ? '${_prefs.spectrumThresholdDb.toStringAsFixed(1)}dB'
                    : 'Off',
                leadingToggle: _miniChip(
                  label: _prefs.spectrumThresholdEnabled ? 'ON' : 'OFF',
                  active: _prefs.spectrumThresholdEnabled,
                  onTap: () => _prefs.update(() {
                    _prefs.spectrumThresholdEnabled =
                        !_prefs.spectrumThresholdEnabled;
                  }),
                ),
                onChanged: (v) => _prefs.update(() {
                  if (v <= -89.5) {
                    _prefs.spectrumThresholdEnabled = false;
                  } else {
                    _prefs.spectrumThresholdEnabled = true;
                    _prefs.spectrumThresholdDb = v;
                  }
                }),
              ),
            ],
          ),
        _ => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _toggleRow(
                'Show Target Curve',
                _prefs.spectrumShowTargetCurve,
                onChanged: (v) => _prefs.update(
                  () => _prefs.spectrumShowTargetCurve = v,
                ),
              ),
              const SizedBox(height: 5),
              _rowLabel('Reference Track'),
              Wrap(
                spacing: 3,
                runSpacing: 3,
                children: [
                  for (final track in const [
                    'None',
                    'Harman 2018',
                    'Pink Noise (-3 dB/oct)',
                    'Broadcast Flat',
                  ])
                    _miniChip(
                      label: track == 'Pink Noise (-3 dB/oct)' ? 'Pink -3dB' : track,
                      active: _prefs.spectrumTargetTrack == track,
                      onTap: () => _prefs.update(() {
                        _prefs.spectrumTargetTrack = track;
                        if (track != 'None') {
                          _prefs.spectrumShowTargetCurve = true;
                        }
                      }),
                    ),
                  _miniChip(
                    key: const ValueKey('spectrum_target_load_file'),
                    label: _native.targetCurveName.isEmpty
                        ? 'Load Audio...'
                        : _native.targetCurveName,
                    active: _prefs.spectrumTargetTrack == 'Custom File' &&
                        _native.targetCurve != null,
                    onTap: _pickTargetAudioFile,
                  ),
                  if (_native.targetCurve != null)
                    _miniChip(
                      label: 'Clear',
                      active: false,
                      onTap: () {
                        _native.clearTargetCurve();
                        _prefs.update(() => _prefs.spectrumTargetTrack = 'None');
                      },
                    ),
                ],
              ),
              const SizedBox(height: 4),
              _sliderRow(
                label: 'Offset',
                value: _prefs.spectrumTargetOffsetDb,
                min: -24.0,
                max: 24.0,
                readout:
                    '${_prefs.spectrumTargetOffsetDb >= 0 ? "+" : ""}${_prefs.spectrumTargetOffsetDb.toStringAsFixed(1)}dB',
                onChanged: (v) =>
                    _prefs.update(() => _prefs.spectrumTargetOffsetDb = v),
              ),
              const SizedBox(height: 3),
              _sliderRow(
                label: 'Spread',
                value: _prefs.spectrumTargetSpreadDb,
                min: 0.0,
                max: 12.0,
                readout: '±${_prefs.spectrumTargetSpreadDb.toStringAsFixed(1)}dB',
                onChanged: (v) =>
                    _prefs.update(() => _prefs.spectrumTargetSpreadDb = v),
              ),
            ],
          ),
      },
    );
  }

  Widget _buildSpectrumFftSizeRow(BuildContext context) {
    int sr = 48000;
    try {
      final s = context.read<ViperState>().apoSampleRate;
      if (s > 0) sr = s;
    } catch (_) {}
    final bool isHiRes = sr >= 192000;
    const sizes = [1024, 2048, 4096, 8192, 16384, 32768, 65536];
    const labels = ['1K', '2K', '4K', '8K', '16K', '32K', '64K'];
    return Wrap(
      spacing: 3,
      runSpacing: 3,
      children: [
        for (int i = 0; i < sizes.length; i++)
          Builder(
            builder: (_) {
              final sz = sizes[i];
              final lbl = labels[i];
              final active = _prefs.spectrumFftSize == sz;
              final isHiResRec = isHiRes && sz == 32768;
              final binHz = sr / sz;
              final tip = isHiResRec
                  ? 'Hybrid Multi-Res FFT $lbl ($sz pts sub-bass · ${binHz.toStringAsFixed(1)} Hz/bin · ~10 ms vocals / ~20 ms kick at 60 Hz)\nRecommended for Hi-Res (>= 192 kHz).'
                  : 'Hybrid Multi-Res FFT $lbl ($sz pts sub-bass · ${binHz.toStringAsFixed(1)} Hz/bin · ~10 ms vocals / ~20 ms kick at 60 Hz)';
              return StudioPressable(
                key: ValueKey('fft_res_$lbl'),
                onPressed: () => _setFftSize(context, sz),
                tooltip: tip,
                semanticLabel: isHiResRec
                    ? 'FFT resolution $lbl ($sz points, recommended for Hi-Res)'
                    : 'FFT resolution $lbl ($sz points)',
                selected: active,
                focusBorderRadius: BorderRadius.circular(2.5),
                builder: (_, hovered, _, focused) => Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: active
                        ? AppColors.accent.withValues(alpha: 0.24)
                        : (hovered
                              ? AppColors.surfaceHover
                              : AppColors.surfaceElevated),
                    borderRadius: BorderRadius.circular(2.5),
                    border: Border.all(
                      color: focused || active
                          ? AppColors.accent
                          : (isHiResRec
                                ? AppColors.accent.withValues(alpha: 0.55)
                                : (hovered
                                      ? AppColors.hairlineHover
                                      : AppColors.hairline)),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    lbl,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 9.0,
                      fontWeight: FontWeight.w600,
                      color: active ? AppColors.accentText : AppColors.enabledText,
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _buildFreqAnalysisCard() {
    return _cardShell(
      title: 'Freq Analysis',
      width: 280,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _inlineChips(
            'Plot',
            VisualizerPrefs.freqAnalysisStyles,
            _prefs.vizFreqStyle,
            (v) => _prefs.update(() => _prefs.vizFreqStyle = v),
          ),
          const SizedBox(height: 5),
          _inlineChips(
            'Scale',
            const ['Logarithmic', 'Linear'],
            _prefs.vizFreqScale,
            (v) => _prefs.update(() => _prefs.vizFreqScale = v),
            labelMap: const {'Logarithmic': 'Log'},
          ),
          const SizedBox(height: 5),
          _inlineChips(
            'Ch',
            const ['L+R', 'Left', 'Right', 'Mid', 'Side'],
            _prefs.vizFreqChannel,
            (v) => _prefs.update(() => _prefs.vizFreqChannel = v),
          ),
        ],
      ),
    );
  }

  Widget _buildStudioStripCard() {
    return _cardShell(
      title: 'Studio Strip',
      width: 310,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _rowLabel('Tonal Balance Target'),
          Wrap(
            spacing: 3,
            runSpacing: 3,
            children: [
              for (final g in const [
                'EDM',
                'Pop',
                'Rock',
                'Hip-Hop',
                'Classical',
                'Studio',
              ])
                _miniChip(
                  label: g,
                  active: _prefs.vizStripGenre == g,
                  onTap: () => _prefs.update(() => _prefs.vizStripGenre = g),
                ),
            ],
          ),
          const SizedBox(height: 5),
          _inlineChips(
            'Scroll',
            const ['Right-to-Left', 'Left-to-Right'],
            _prefs.scrollDirection,
            (v) => _prefs.update(() => _prefs.scrollDirection = v),
            labelMap: const {
              'Right-to-Left': 'R->L',
              'Left-to-Right': 'L->R',
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSimpleInfoCard(
    String title,
    String desc, {
    List<Widget> children = const [],
  }) {
    return _cardShell(
      title: title,
      width: 270,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            desc,
            style: TextStyle(fontSize: 10, color: AppColors.subtitleText),
          ),
          if (children.isNotEmpty) ...[
            const SizedBox(height: 6),
            ...children,
          ],
        ],
      ),
    );
  }

  // ── GLOBAL BOTTOM BAR (Modules | Strip Preset | 14 Color Maps | Display Trim) ──

  Widget _buildGlobalModularBar(
    List<String> panes,
    double maxCardW,
    double cardScale,
  ) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        // 1. Enable / Disable Modules (1..7)
        _sectionBox(
          title: 'Modules (${panes.length}/7)',
          width: math.min(220.0 * cardScale, maxCardW),
          child: Wrap(
            spacing: 3,
            runSpacing: 3,
            children: [
              for (final mod in VisualizerPrefs.modularToggleModules)
                _miniChip(
                  key: ValueKey('drawer_module_toggle_$mod'),
                  label: mod == 'VU Needle' ? 'VU' : mod,
                  active: _isModuleEnabled(mod, panes),
                  onTap: () => _toggleModule(mod),
                ),
            ],
          ),
        ),
        // 2. Strip Preset (exact title 'Strip Preset' required by regression test)
        _sectionBox(
          title: 'Strip Preset',
          width: math.min(224.0 * cardScale, maxCardW),
          trailing: _prefs.vizMeterBarWeights.isNotEmpty ||
                  widget.onResetSizes != null
              ? _miniChip(
                  key: const ValueKey('drawer_reset_sizes_btn'),
                  label: 'Reset Sizes',
                  active: false,
                  onTap: () {
                    _prefs.update(() => _prefs.vizMeterBarWeights = {});
                    widget.onResetSizes?.call();
                    _setHint('Reset module widths to preset defaults.');
                  },
                )
              : null,
          child: Wrap(
            spacing: 3,
            runSpacing: 3,
            children: [
              for (int i = 0; i < ModularPresetSpec.presets.length; i++)
                _miniChip(
                  key: ValueKey('drawer_preset_$i'),
                  label: ModularPresetSpec.presets[i].shortLabel,
                  active: _prefs.vizMeterBarPreset == i &&
                      _prefs.vizMeterBarPanes == null,
                  onTap: () => _applyPreset(i),
                ),
            ],
          ),
        ),
        // 3. 14 Scientific Color Maps
        _buildColorMapCompactCard(width: math.min(410.0 * cardScale, maxCardW)),
        // 4. Display Trim (metering-only)
        _buildTrimAndScrollCard(width: math.min(236.0 * cardScale, maxCardW)),
      ],
    );
  }

  Widget _buildColorMapCompactCard({double width = 360}) {
    return _sectionBox(
      title: 'Color Map',
      width: width,
      child: Wrap(
        spacing: 3,
        runSpacing: 3,
        children: [
          for (final pal in VisualizerPrefs.spectrogramPalettes)
            _colorMapChip(pal),
        ],
      ),
    );
  }

  Widget _colorMapChip(String palette) {
    final active = _prefs.vizColorMap == palette;
    final lut = VizMath.spectrogramColorLut(palette);
    final label = palette == 'Ultraviolet Magma' ? 'Ultraviolet' : palette;
    return StudioPressable(
      key: ValueKey('drawer_colormap_$palette'),
      onPressed: () {
        _prefs.update(() => _prefs.vizColorMap = palette);
        _setHint('Color Map set to $palette.');
      },
      semanticLabel: 'Color Map $palette',
      selected: active,
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, _, focused) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2.5),
        decoration: BoxDecoration(
          color: active
              ? AppColors.accent.withValues(alpha: 0.22)
              : (hovered ? AppColors.surfaceHover : AppColors.recessedSurface),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: focused || active
                ? AppColors.accent
                : (hovered ? AppColors.hairlineHover : AppColors.hairline),
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 12,
              height: 7,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(1.5),
                gradient: LinearGradient(
                  colors: [lut[40], lut[130], lut[210], lut[252]],
                ),
              ),
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 9.0,
                fontWeight: FontWeight.w600,
                color: active ? AppColors.accentText : AppColors.enabledText,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTrimAndScrollCard({double width = 200}) {
    return _sectionBox(
      title: 'Display Trim',
      width: width,
      trailing: _prefs.vizDisplayTrimDb.abs() > 0.05
          ? _miniChip(
              label: '0.0dB',
              active: false,
              onTap: () => _prefs.update(() => _prefs.vizDisplayTrimDb = 0.0),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _sliderRow(
            label: 'Trim',
            value: _prefs.vizDisplayTrimDb,
            min: -12.0,
            max: 12.0,
            readout:
                '${_prefs.vizDisplayTrimDb >= 0 ? "+" : ""}${_prefs.vizDisplayTrimDb.toStringAsFixed(1)}dB',
            onChanged: (v) =>
                _prefs.update(() => _prefs.vizDisplayTrimDb = v),
          ),
          const SizedBox(height: 4),
          _inlineChips(
            'Dir',
            const ['Right-to-Left', 'Left-to-Right'],
            _prefs.scrollDirection,
            (v) => _prefs.update(() => _prefs.scrollDirection = v),
            labelMap: const {'Right-to-Left': 'R->L', 'Left-to-Right': 'L->R'},
          ),
        ],
      ),
    );
  }

  Widget _buildFooterBar(double maxCardW) {
    final bool tight = maxCardW < 520.0;
    final closeBtn = StudioPressable(
      key: const ValueKey('drawer_close_settings_btn'),
      onPressed: widget.onClose,
      semanticLabel: 'Close Settings',
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, pressed, focused) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3.5),
        decoration: BoxDecoration(
          color: pressed || hovered
              ? AppColors.accent.withValues(alpha: 0.24)
              : AppColors.surfaceElevated,
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: focused || hovered
                ? AppColors.accent
                : AppColors.hairlineHover,
            width: 0.8,
          ),
        ),
        child: Text(
          'Close Settings',
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.8,
            fontWeight: FontWeight.w700,
            color: AppColors.enabledText,
          ),
        ),
      ),
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.recessedSurface,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: AppColors.hairline, width: 0.8),
      ),
      child: tight
          ? Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                if (widget.trailingFooterAction != null)
                  widget.trailingFooterAction!,
                closeBtn,
              ],
            )
          : Row(
              children: [
                Expanded(
                  child: Text(
                    _hint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 9.5,
                      color: AppColors.subtitleText,
                    ),
                  ),
                ),
                if (widget.trailingFooterAction != null) ...[
                  const SizedBox(width: 8),
                  widget.trailingFooterAction!,
                ],
                const SizedBox(width: 8),
                closeBtn,
              ],
            ),
    );
  }

  // ── SHARED PRIMITIVES ──

  Widget _cardShell({
    required String title,
    required double width,
    List<String> tabs = const [],
    int activeTab = 0,
    ValueChanged<int>? onTab,
    required Widget child,
  }) {
    return Container(
      width: width,
      padding: const EdgeInsets.all(7),
      decoration: BoxDecoration(
        color: AppColors.recessedSurface,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: AppColors.hairline, width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                title,
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 10.2,
                  fontWeight: FontWeight.w700,
                  color: AppColors.accentText,
                ),
              ),
              if (tabs.isNotEmpty) ...[
                const SizedBox(width: 6),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (int i = 0; i < tabs.length; i++) ...[
                          if (i > 0) const SizedBox(width: 2),
                          _tabPill(
                            label: tabs[i],
                            active: i == activeTab,
                            onTap: () => onTab?.call(i),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 5),
          Container(height: 1, color: AppColors.divider),
          const SizedBox(height: 5),
          child,
        ],
      ),
    );
  }

  Widget _sectionBox({
    required String title,
    required double width,
    Widget? trailing,
    required Widget child,
  }) {
    return Container(
      width: width,
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: AppColors.recessedSurface,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: AppColors.hairline, width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.subtitleText,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 4),
          child,
        ],
      ),
    );
  }

  Widget _tabPill({
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return StudioPressable(
      onPressed: onTap,
      semanticLabel: label,
      selected: active,
      focusBorderRadius: BorderRadius.circular(2),
      builder: (_, hovered, _, focused) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(
          color: active
              ? AppColors.accent.withValues(alpha: 0.22)
              : (hovered ? AppColors.surfaceHover : Colors.transparent),
          borderRadius: BorderRadius.circular(2),
          border: Border(
            bottom: BorderSide(
              color: active || focused ? AppColors.accent : Colors.transparent,
              width: 1.5,
            ),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.2,
            fontWeight: FontWeight.w600,
            color: active ? AppColors.accentText : AppColors.subtitleText,
          ),
        ),
      ),
    );
  }

  Widget _rowLabel(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 3),
        child: Text(
          text,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.0,
            color: AppColors.subtitleText,
          ),
        ),
      );

  Widget _inlineChips(
    String label,
    List<String> values,
    String current,
    ValueChanged<String> onSelected, {
    Map<String, String> labelMap = const {},
  }) {
    return Row(
      children: [
        Text(
          '$label:',
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.2,
            color: AppColors.subtitleText,
          ),
        ),
        const SizedBox(width: 5),
        Expanded(
          child: Wrap(
            spacing: 3,
            runSpacing: 3,
            children: [
              for (final v in values)
                _miniChip(
                  label: labelMap[v] ?? v,
                  active: current == v,
                  onTap: () => onSelected(v),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _chipRow(
    List<String> values,
    String current,
    ValueChanged<String> onSelected, {
    Map<String, String> labelMap = const {},
  }) {
    return Wrap(
      spacing: 3,
      runSpacing: 3,
      children: [
        for (final v in values)
          _miniChip(
            label: labelMap[v] ?? v,
            active: current == v,
            onTap: () => onSelected(v),
          ),
      ],
    );
  }

  Widget _miniChip({
    Key? key,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return StudioPressable(
      key: key,
      onPressed: onTap,
      semanticLabel: label,
      selected: active,
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, _, focused) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 2.5),
        decoration: BoxDecoration(
          color: active
              ? AppColors.accent.withValues(alpha: 0.24)
              : (hovered ? AppColors.surfaceHover : AppColors.surfaceElevated),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: focused || active
                ? AppColors.accent
                : (hovered ? AppColors.hairlineHover : AppColors.hairline),
            width: 0.8,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.0,
            fontWeight: FontWeight.w600,
            color: active ? AppColors.accentText : AppColors.enabledText,
          ),
        ),
      ),
    );
  }

  Widget _toggleRow(
    String label,
    bool value, {
    String activeLabel = 'ON',
    String inactiveLabel = 'OFF',
    required ValueChanged<bool> onChanged,
  }) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 9.2,
              color: AppColors.subtitleText,
            ),
          ),
        ),
        _miniChip(
          label: value ? activeLabel : inactiveLabel,
          active: value,
          onTap: () => onChanged(!value),
        ),
      ],
    );
  }

  Widget _linkToggleButton({
    required bool linked,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return StudioPressable(
      onPressed: onTap,
      tooltip: tooltip,
      semanticLabel: tooltip,
      selected: linked,
      focusBorderRadius: BorderRadius.circular(2),
      builder: (_, hovered, _, focused) => Container(
        padding: const EdgeInsets.all(2.5),
        decoration: BoxDecoration(
          color: linked
              ? AppColors.accent.withValues(alpha: 0.22)
              : (hovered ? AppColors.surfaceHover : AppColors.surfaceElevated),
          borderRadius: BorderRadius.circular(2),
          border: Border.all(
            color: focused || linked ? AppColors.accent : AppColors.hairline,
            width: 0.8,
          ),
        ),
        child: Icon(
          FluentIcons.link,
          size: 9.5,
          color: linked ? AppColors.accentText : AppColors.subtitleText,
        ),
      ),
    );
  }

  Widget _sliderRow({
    required String label,
    required double value,
    required double min,
    required double max,
    required String readout,
    required ValueChanged<double> onChanged,
    Widget? leadingToggle,
    double? defaultValue,
  }) {
    final safeVal = value.isFinite ? value.clamp(min, max) : min;
    final bool bipolar = min < 0.0 && max > 0.0;
    final double? resolvedDefault = defaultValue ?? (bipolar ? 0.0 : null);
    final readoutStyle = TextStyle(
      fontFamily: 'Consolas',
      fontSize: 9.0,
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
      color: AppColors.enabledText,
    );
    return Row(
      children: [
        if (leadingToggle != null) ...[
          leadingToggle,
          const SizedBox(width: 4),
        ],
        SizedBox(
          width: 46,
          child: Text(
            '$label:',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 9.0,
              color: AppColors.subtitleText,
            ),
          ),
        ),
        Expanded(
          child: StudioSlider(
            value: safeVal,
            min: min,
            max: max,
            height: 20.0,
            thumbRadius: 5.5,
            showCenterTick: bipolar,
            defaultValue: resolvedDefault,
            semanticLabel: label,
            onChanged: (v) => onChanged(math.max(min, math.min(max, v))),
          ),
        ),
        const SizedBox(width: 4),
        SizedBox(
          width: 50,
          child: LockedTextWidth(
            sizerSamples: const ['-90.0dB', '+24.0dB', '120.0dB', '100%'],
            alignment: Alignment.centerRight,
            style: readoutStyle,
            child: Text(
              readout,
              maxLines: 1,
              softWrap: false,
              textAlign: TextAlign.right,
              style: readoutStyle,
            ),
          ),
        ),
      ],
    );
  }
}
