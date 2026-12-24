import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/services/settings_service.dart';

/// Shared, persisted display preferences for both the main [VisualizerBar] and
/// the header [MiniAnalyzer].
///
/// Every key uses one of the auxiliary prefixes preserved by
/// `ThemeAwareSettingsService` (`viz*`, `miniPane*`, `stereo*`, `spectrum*`,
/// `vu*`, `wave*`), so `ViperState.saveSettings()` never overwrites them.
class VisualizerPrefs extends ChangeNotifier {
  VisualizerPrefs._();

  static final VisualizerPrefs instance = VisualizerPrefs._();

  static const int maxVizMode = 13;
  static const int maxCompactDockTab = 10;
  static const int defaultCompactDockTab = 9; // Meter Bar (5 Studio Presets)

  static const List<String> meterBarPresets = [
    'Slate Mastering',
    'Cobalt Dual',
    'Midnight Quad',
    'Sunset Studio',
    'Crimson Ocean',
  ];

  static const List<String> modularPaneTypes = [
    'Stereometer',
    'Peak + RMS',
    'Loudness',
    'Spectrum',
    'VU Needle',
    'Oscilloscope',
    'Spectrogram',
    'Waveform',
    'Dual Waveform',
  ];

  static const List<String> paneContentOptions = [
    'Oscilloscope',
    'Spectrogram',
    'Spectrum',
    'VU',
    'Waveform',
    'Stereometer',
  ];

  static const List<String> spectrumStyles = [
    'Precision Fill',
    'Solid Bars',
    'LED Bars',
    'Smooth Line',
    'Mirror Bars',
  ];

  static const List<String> spectrumColorModes = [
    'Static HEX',
    'Frost Ice',
    'Spectrum Gradient',
    'Rainbow (20Hz-20kHz)',
    'Ultraviolet Magma',
    'Sunset Coral',
    'Ocean Ice',
    'Slate Frost',
  ];

  static const List<String> spectrumChannels = [
    'Left / Right',
    'Mid / Side',
    'Left',
    'Right',
    'Mid',
    'Side',
  ];

  static const List<String> waveChannels = [
    'Left / Right',
    'Mid / Side',
    'Left',
    'Right',
    'Mid',
    'Side',
  ];

  static const List<String> waveColorModes = [
    'Multi-Band',
    'Color Map',
    'Static',
  ];

  static const List<String> spectrogramModes = [
    'Classic',
    'Sharp',
    'Sharper',
  ];

  static const List<String> loudnessStyles = [
    'Compact Peak + Badge',
    'History Graph',
  ];

  static const List<String> vuStyles = [
    'Broadcast Level Meter',
    'Peak + RMS',
    'Peak + RMS Pill',
    'Flat Architectural VU',
    'Cream Analog VU',
    'Analog VU Needle',
    'Studio LED',
  ];

  static const List<String> vuBallisticsOptions = [
    'Aggressive',
    'Fast PPM',
    'Classic VU',
  ];

  static const List<String> vuColorThemes = [
    'Studio Cyan',
    'Frost Ice',
    'Broadcast',
    'Custom HEX',
  ];

  static const List<String> waveStyles = [
    'Dual-Lane Stereo',
    'Spectral RGB',
    'Dual-Lane Spectral',
    'Sunset Coral',
    'Crimson Neon',
    'Thermal Heat',
    '3-Band DJ RGB',
    'Neon Violet',
    'Transient Bars',
    'Static HEX',
  ];

  static const List<String> freqAnalysisStyles = [
    'Lines',
    'Area',
    'Bars',
  ];

  static const List<String> spectrogramPalettes = [
    'Magma',
    'Ultraviolet Magma',
    'Frost Ice',
    'Thermal Fire',
    'Rainbow',
    'Monochrome',
  ];

  static const List<String> stereoDisplayModes = [
    'Linear',
    'Scaled',
    'Lissajous',
  ];

  static const List<String> stereoColorModes = [
    'Multi-Band',
    'RGB',
    'Static',
  ];

  static const List<String> stereoCorrelationModes = [
    'Multi-Band',
    'Single-Band',
  ];

  static const List<String> oscStyles = [
    'Neon Glow',
    'Clean Mono',
    'Classic Studio',
    'Dual L/R',
    'Filled Ribbon',
  ];

  SettingsService? _settings;
  SettingsService get _activeSettings => _settings ??= SettingsService();
  void Function(Map<String, dynamic> prefs)? onPersistHook;
  Timer? _saveTimer;
  bool _loadStarted = false;

  void bindSettingsService(SettingsService settings) {
    _settings = settings;
  }

  @visibleForTesting
  void resetForTest({SettingsService? settings}) {
    _saveTimer?.cancel();
    _saveTimer = null;
    _settings = settings ?? SettingsService.inMemory();
    onPersistHook = null;
    _loadStarted = true;
    vizMode = 10;
    vizCompactDockTab = defaultCompactDockTab;
    vizStripDockTab = 0;
    vizStripGenre = 'EDM';
    vizMeterBarPreset = 0;
    vizMeterBarPanes = null;
    vizCollapsed = false;
    vizHeightPreset = 0;
    scrollDirection = 'Right-to-Left';
    spectrumStyle = 'Precision Fill';
    spectrumColorMode = 'Static HEX';
    spectrumColor = const Color(0xFFFFFFFF);
    spectrumDrawingMode = 2;
    spectrumFftSize = 4096;
    spectrumFftScale = 'Logarithmic';
    spectrumChannel = 'Left / Right';
    spectrumSmoothing = 0.08;
    spectrumShowPeakHud = true;
    spectrumShowPeakHold = false;
    spectrumShowSlopeLine = false;
    spectrumInlineHud = false;
    vizFreqStyle = 'Lines';
    vizFreqScale = 'Logarithmic';
    vizFreqChannel = 'L+R';
    stereoDisplayMode = 'Linear';
    stereoColorMode = 'Multi-Band';
    stereoCorrelationMode = 'Multi-Band';
    stereoStaticColor = const Color(0xFFFFFFFF);
    vuStyle = 'Broadcast Level Meter';
    vuBallistics = 'Aggressive';
    vuColorTheme = 'Studio Cyan';
    vuCustomColor = const Color(0xFF38BDF8);
    vuChannel = 'Stereo';
    vuCalDb = 0.0;
    vuShowPeakIndicator = true;
    vuShowClipIndicator = true;
    vuPeakThresholdDb = -3.0;
    vuClipThresholdDb = -0.1;
    waveStyle = 'Dual-Lane Stereo';
    waveColorMode = 'Multi-Band';
    waveStaticColor = const Color(0xFFFFFFFF);
    waveChannel = 'Left / Right';
    waveLoopMode = 'Scrolling';
    waveSpeed = 1.0;
    waveShowPeakHistory = true;
    vizSpectrogramPalette = 'Magma';
    vizSpectrogramScale = 'Logarithmic';
    vizSpectrogramOrientation = 'Horizontal';
    vizSpectrogramLoopMode = 'Scrolling';
    vizSpectrogramMode = 'Sharp';
    vizSpectrogramTilt = 2.0;
    vizSpectrogramFreqOverlay = true;
    vizSpectrogramPianoOverlay = false;
    vizLoudnessMode = 'LUFS: Momentary';
    vizLoudnessStyle = 'Compact Peak + Badge';
    vizOscStyle = 'Neon Glow';
    vizOscColor = const Color(0xFF38BDF8);
    vizOscFollowPitch = true;
    vizOscCycle = 'Multi';
    vizRecordingFolder = null;
    miniPaneContent
      ..clear()
      ..addAll(const ['Oscilloscope', 'Spectrogram', 'Spectrum', 'VU']);
    miniPaneEnabled
      ..clear()
      ..addAll(const [true, true, true, true]);
    miniPaneStyle
      ..clear()
      ..addAll(const [
        'Neon Glow',
        'Magma',
        'Solid Bars',
        'Peak + RMS',
      ]);
    notifyListeners();
  }

  // Visualizer modes:
  // 0: VU, 1: Waveform, 2: Spectrogram, 3: Spectrum, 4: Stereometer,
  // 5: Loudness, 6: Oscilloscope, 7: Freq Analysis, 8: Limiter Scope,
  // 9: Transfer Function Delta, 10: Studio 6-Panel Strip,
  // 11: 4-Band Tonal Balance (Strip sub-view), 12: Mid+Side Waveform (Strip sub-view),
  // 13: Modular Meter Bar (5 Studio Presets).
  int vizMode = 10;
  int vizCompactDockTab = defaultCompactDockTab;
  int vizStripDockTab = 0;
  String vizStripGenre = 'EDM';
  int vizMeterBarPreset = 0;
  List<String>? vizMeterBarPanes;
  bool vizCollapsed = false;
  int vizHeightPreset = 0;
  String scrollDirection = 'Right-to-Left';

  String spectrumStyle = 'Precision Fill';
  String spectrumColorMode = 'Static HEX';
  Color spectrumColor = const Color(0xFFFFFFFF);
  int spectrumDrawingMode = 2;
  int spectrumFftSize = 4096;
  String spectrumFftScale = 'Logarithmic';
  String spectrumChannel = 'Left / Right';
  double spectrumSmoothing = 0.08;
  bool spectrumShowPeakHud = true;
  bool spectrumShowPeakHold = false;
  bool spectrumShowSlopeLine = false;
  bool spectrumInlineHud = false;

  String vizFreqStyle = 'Lines';
  String vizFreqScale = 'Logarithmic';
  String vizFreqChannel = 'L+R';

  String stereoDisplayMode = 'Linear';
  String stereoColorMode = 'Multi-Band';
  String stereoCorrelationMode = 'Multi-Band';
  Color stereoStaticColor = const Color(0xFFFFFFFF);

  String vuStyle = 'Broadcast Level Meter';
  String vuBallistics = 'Aggressive';
  String vuColorTheme = 'Studio Cyan';
  Color vuCustomColor = const Color(0xFF38BDF8);
  String vuChannel = 'Stereo';
  double vuCalDb = 0.0;
  bool vuShowPeakIndicator = true;
  bool vuShowClipIndicator = true;
  double vuPeakThresholdDb = -3.0;
  double vuClipThresholdDb = -0.1;

  String waveStyle = 'Dual-Lane Stereo';
  String waveColorMode = 'Multi-Band';
  Color waveStaticColor = const Color(0xFFFFFFFF);
  String waveChannel = 'Left / Right';
  String waveLoopMode = 'Scrolling';
  double waveSpeed = 1.0;
  bool waveShowPeakHistory = true;

  String vizSpectrogramPalette = 'Magma';
  String vizSpectrogramScale = 'Logarithmic';
  String vizSpectrogramOrientation = 'Horizontal';
  String vizSpectrogramLoopMode = 'Scrolling';
  String vizSpectrogramMode = 'Sharp';
  double vizSpectrogramTilt = 2.0;
  bool vizSpectrogramFreqOverlay = true;
  bool vizSpectrogramPianoOverlay = false;

  String vizLoudnessMode = 'LUFS: Momentary';
  String vizLoudnessStyle = 'Compact Peak + Badge';

  String vizOscStyle = 'Neon Glow';
  Color vizOscColor = const Color(0xFF38BDF8);
  bool vizOscFollowPitch = true;
  String vizOscCycle = 'Multi';

  /// Null defaults to Windows Known Folder `Music\ViPER4Windows Recordings`.
  String? vizRecordingFolder;

  final List<String> miniPaneContent = [
    'Oscilloscope',
    'Spectrogram',
    'Spectrum',
    'VU',
  ];
  final List<bool> miniPaneEnabled = [true, true, true, true];
  // Per-pane styles stay isolated so changing VU never alters Spectrum.
  final List<String> miniPaneStyle = [
    'Neon Glow',
    'Magma',
    'Solid Bars',
    'Peak + RMS',
  ];

  /// Legacy compatibility alias (never used by VU or other panes).
  String get barStyle => spectrumStyle == 'LED Bars' ? 'LED' : 'Solid';

  static List<String> styleOptionsForMiniContent(String content) {
    switch (content) {
      case 'Spectrum':
      case 'Bars':
        return const ['Solid Bars', 'LED Bars', 'Precision Fill', 'Rainbow'];
      case 'VU':
        return const ['Peak + RMS', 'Studio LED', 'Classic Bar'];
      case 'Waveform':
        return const ['Thermal Heat', '3-Band DJ RGB', 'Neon Violet', 'Static HEX'];
      case 'Spectrogram':
        return spectrogramPalettes;
      case 'Stereometer':
        return stereoDisplayModes;
      case 'Oscilloscope':
      default:
        return const ['Neon Glow', 'Classic Studio', 'Filled Ribbon'];
    }
  }

  static String defaultStyleForMiniContent(String content) =>
      styleOptionsForMiniContent(content).first;

  String validMiniPaneStyle(int index) {
    final content = miniPaneContent[index];
    final options = styleOptionsForMiniContent(content);
    final current = miniPaneStyle[index];
    return options.contains(current) ? current : options.first;
  }

  Future<void> ensureLoaded() async {
    if (_loadStarted) return;
    _loadStarted = true;
    final data = await _activeSettings.load();
    if (data == null) return;
    applyPrefsMap(data);
  }

  /// Re-reads persisted visualizer preferences from settings after a Studio
  /// Backup restore and notifies listeners.
  Future<void> reloadFromSettings() async {
    _loadStarted = true;
    final data = await _activeSettings.load();
    if (data == null) return;
    applyPrefsMap(data);
    notifyListeners();
  }

  /// Hydrates visualizer preferences from a decoded settings map without disk I/O.
  void applyPrefsMap(Map<String, dynamic> data) {
    int? readInt(String k) => data[k] is num ? (data[k] as num).toInt() : null;
    double? readDouble(String k) =>
        data[k] is num ? (data[k] as num).toDouble() : null;
    String? readStr(String k) => data[k] is String ? data[k] as String : null;
    bool? readBool(String k) => data[k] is bool ? data[k] as bool : null;
    Color? readColor(String k) {
      final v = readInt(k);
      return v != null ? Color(0xFF000000 | v) : null;
    }

    String? migrateStyle(String? raw, List<String> valid) {
      if (raw == null) return null;
      if (valid.contains(raw)) return raw;
      if (raw.endsWith(' Fill') && valid.contains('Precision Fill')) {
        return 'Precision Fill';
      }
      if (raw.endsWith(' Ice') && valid.contains('Frost Ice')) {
        return 'Frost Ice';
      }
      if (raw.endsWith(' Gradient') && valid.contains('Spectrum Gradient')) {
        return 'Spectrum Gradient';
      }
      if (raw.endsWith('Studio Meter') &&
          valid.contains('Broadcast Level Meter')) {
        return 'Broadcast Level Meter';
      }
      if (raw.endsWith('Peak+RMS') && valid.contains('Peak + RMS')) {
        return 'Peak + RMS';
      }
      if (raw.endsWith('Analog VU') && valid.contains('Cream Analog VU')) {
        return 'Cream Analog VU';
      }
      if (raw.endsWith(' Cyan') && valid.contains('Studio Cyan')) {
        return 'Studio Cyan';
      }
      if (raw.endsWith(' Green') && valid.contains('Broadcast')) {
        return 'Broadcast';
      }
      if (raw.endsWith(' Stereo') && valid.contains('Dual-Lane Stereo')) {
        return 'Dual-Lane Stereo';
      }
      if (raw.endsWith(' Heat') && valid.contains('Thermal Heat')) {
        return 'Thermal Heat';
      }
      if (raw.endsWith(' Magma') && valid.contains('Magma')) {
        return 'Magma';
      }
      if (raw.endsWith(' Glow') && valid.contains('Neon Glow')) {
        return 'Neon Glow';
      }
      return null;
    }

    int? readLegacyKeyInt(bool Function(String k) match) {
      for (final entry in data.entries) {
        if (match(entry.key) && entry.value is num) {
          return (entry.value as num).toInt();
        }
      }
      return null;
    }

    String? readLegacyKeyStr(bool Function(String k) match) {
      for (final entry in data.entries) {
        if (match(entry.key) && entry.value is String) {
          return entry.value as String;
        }
      }
      return null;
    }

    final m = readInt('vizMode');
    if (m != null && m >= 0 && m <= maxVizMode) vizMode = m;
    final compactTab =
        readInt('vizCompactDockTab') ?? readInt('vizMiniDockTab');
    if (compactTab != null && compactTab >= 0 && compactTab <= maxCompactDockTab) {
      vizCompactDockTab = compactTab;
    }
    final mbPreset = readInt('vizMeterBarPreset');
    if (mbPreset != null && mbPreset >= 0 && mbPreset < meterBarPresets.length) {
      vizMeterBarPreset = mbPreset;
    }
    final rawPanes = data['vizMeterBarPanes'];
    if (rawPanes is List) {
      final cleaned = rawPanes
          .whereType<String>()
          .where(modularPaneTypes.contains)
          .take(5)
          .toList();
      vizMeterBarPanes = cleaned.length >= 2 ? cleaned : null;
    } else if (data.containsKey('vizMeterBarPanes')) {
      vizMeterBarPanes = null;
    }
    final stripTab =
        readInt('vizStripDockTab') ??
        readLegacyKeyInt(
          (k) =>
              k.startsWith('viz') &&
              k.endsWith('DockTab') &&
              k != 'vizCompactDockTab' &&
              k != 'vizMiniDockTab',
        );
    if (stripTab != null && stripTab >= 0 && stripTab <= 5) {
      vizStripDockTab = stripTab;
    }
    final genre =
        readStr('vizStripGenre') ??
        readLegacyKeyStr(
          (k) =>
              k.startsWith('viz') &&
              k.endsWith('Genre') &&
              k != 'vizStripGenre',
        );
    if (genre != null &&
        const ['EDM', 'Pop', 'Rock', 'Hip-Hop', 'Classical', 'Studio']
            .contains(genre)) {
      vizStripGenre = genre;
    }
    final collapsed = readBool('vizCollapsed');
    if (collapsed != null) vizCollapsed = collapsed;
    final hPreset = readInt('vizHeightPreset');
    if (hPreset != null) vizHeightPreset = hPreset.clamp(0, 2);
    final dir = readStr('vizScrollDirection');
    if (dir == 'Left-to-Right' || dir == 'Right-to-Left') {
      scrollDirection = dir!;
    }

    final sStyle = migrateStyle(readStr('spectrumStyle'), spectrumStyles);
    if (sStyle != null) {
      spectrumStyle = sStyle;
    } else if (readStr('vizBarStyle') == 'LED') {
      spectrumStyle = 'LED Bars';
    }
    final sColMode =
        migrateStyle(readStr('spectrumColorMode'), spectrumColorModes);
    if (sColMode != null) {
      spectrumColorMode = sColMode;
    }
    spectrumColor = readColor('spectrumColor') ?? spectrumColor;
    final sDraw = readInt('spectrumDrawingMode');
    if (sDraw != null && sDraw >= 0 && sDraw <= 2) spectrumDrawingMode = sDraw;
    final sFft = readInt('spectrumFftSize');
    if (sFft != null &&
        const [1024, 2048, 4096, 8192, 16384, 32768, 65536].contains(sFft)) {
      spectrumFftSize = sFft;
    }
    final sScale = readStr('spectrumFftScale');
    if (sScale != null && const ['Logarithmic', 'Mel', 'Linear'].contains(sScale)) {
      spectrumFftScale = sScale;
    }
    final sChRaw = readStr('spectrumChannel');
    if (sChRaw == 'Stereo') {
      spectrumChannel = 'Left / Right';
    } else if (sChRaw != null && spectrumChannels.contains(sChRaw)) {
      spectrumChannel = sChRaw;
    }
    final sSmooth = readDouble('spectrumSmoothing');
    if (sSmooth != null) spectrumSmoothing = sSmooth.clamp(0.0, 0.92);
    spectrumShowPeakHud =
        readBool('spectrumShowPeakHud') ?? spectrumShowPeakHud;
    spectrumShowPeakHold =
        readBool('spectrumShowPeakHold') ?? spectrumShowPeakHold;
    spectrumShowSlopeLine =
        readBool('spectrumShowSlopeLine') ?? spectrumShowSlopeLine;
    spectrumInlineHud =
        readBool('spectrumInlineHud') ?? spectrumInlineHud;

    final stDisp = readStr('stereoDisplayMode');
    if (stDisp != null && stereoDisplayModes.contains(stDisp)) {
      stereoDisplayMode = stDisp;
    }
    final stCol = readStr('stereoColorMode');
    if (stCol != null && stereoColorModes.contains(stCol)) {
      stereoColorMode = stCol;
    }
    final stCorr = readStr('stereoCorrelationMode');
    if (stCorr != null && stereoCorrelationModes.contains(stCorr)) {
      stereoCorrelationMode = stCorr;
    }
    stereoStaticColor = readColor('stereoStaticColor') ?? stereoStaticColor;

    final vStyle = migrateStyle(readStr('vuStyle'), vuStyles);
    if (vStyle != null) vuStyle = vStyle;
    final vBall = readStr('vuBallistics');
    if (vBall != null && vuBallisticsOptions.contains(vBall)) {
      vuBallistics = vBall;
    }
    final faStyle = readStr('vizFreqStyle');
    if (faStyle != null && freqAnalysisStyles.contains(faStyle)) {
      vizFreqStyle = faStyle;
    }
    final faScale = readStr('vizFreqScale');
    if (faScale == 'Logarithmic' || faScale == 'Linear') {
      vizFreqScale = faScale!;
    }
    final faCh = readStr('vizFreqChannel');
    if (faCh != null &&
        const ['L+R', 'Left', 'Right', 'Mid', 'Side'].contains(faCh)) {
      vizFreqChannel = faCh;
    }
    final vTheme = migrateStyle(readStr('vuColorTheme'), vuColorThemes);
    if (vTheme != null) vuColorTheme = vTheme;
    vuCustomColor = readColor('vuCustomColor') ?? vuCustomColor;
    final vCh = readStr('vuChannel');
    if (vCh != null &&
        const ['Stereo', 'Left', 'Right', 'Mid', 'Side'].contains(vCh)) {
      vuChannel = vCh;
    }
    final vCal = readDouble('vuCalDb');
    if (vCal != null) vuCalDb = vCal.clamp(-20.0, 20.0);
    vuShowPeakIndicator = readBool('vuShowPeakIndicator') ?? vuShowPeakIndicator;
    vuShowClipIndicator = readBool('vuShowClipIndicator') ?? vuShowClipIndicator;
    final vPkThr = readDouble('vuPeakThresholdDb');
    if (vPkThr != null) vuPeakThresholdDb = vPkThr.clamp(-24.0, 0.0);
    final vClThr = readDouble('vuClipThresholdDb');
    if (vClThr != null) vuClipThresholdDb = vClThr.clamp(-6.0, 0.0);

    final wStyle = migrateStyle(readStr('waveStyle'), waveStyles);
    if (wStyle != null) waveStyle = wStyle;
    final wColMode = readStr('waveColorMode');
    if (wColMode != null && waveColorModes.contains(wColMode)) {
      waveColorMode = wColMode;
    }
    waveStaticColor = readColor('waveStaticColor') ?? waveStaticColor;
    final wChRaw = readStr('waveChannel');
    if (wChRaw == 'Stereo') {
      waveChannel = 'Left / Right';
    } else if (wChRaw != null && waveChannels.contains(wChRaw)) {
      waveChannel = wChRaw;
    }
    final wLoop = readStr('waveLoopMode');
    if (wLoop == 'Scrolling' || wLoop == 'Static') waveLoopMode = wLoop!;
    final wSpeed = readDouble('waveSpeed');
    if (wSpeed != null) waveSpeed = wSpeed.clamp(0.25, 3.0);
    waveShowPeakHistory = readBool('waveShowPeakHistory') ?? waveShowPeakHistory;

    final spPal =
        migrateStyle(readStr('vizSpectrogramPalette'), spectrogramPalettes);
    if (spPal != null) {
      vizSpectrogramPalette = spPal;
    }
    final spScale = readStr('vizSpectrogramScale');
    if (spScale != null &&
        const ['Logarithmic', 'Mel', 'Linear'].contains(spScale)) {
      vizSpectrogramScale = spScale;
    }
    final spOrient = readStr('vizSpectrogramOrientation');
    if (spOrient == 'Horizontal' || spOrient == 'Vertical') {
      vizSpectrogramOrientation = spOrient!;
    }
    final spLoop = readStr('vizSpectrogramLoopMode');
    if (spLoop == 'Scrolling' || spLoop == 'Static') {
      vizSpectrogramLoopMode = spLoop!;
    }
    final spMode = readStr('vizSpectrogramMode');
    if (spMode != null && spectrogramModes.contains(spMode)) {
      vizSpectrogramMode = spMode;
    }
    final spTilt = readDouble('vizSpectrogramTilt');
    if (spTilt != null) vizSpectrogramTilt = spTilt.clamp(-6.0, 6.0);
    vizSpectrogramFreqOverlay =
        readBool('vizSpectrogramFreqOverlay') ?? vizSpectrogramFreqOverlay;
    vizSpectrogramPianoOverlay =
        readBool('vizSpectrogramPianoOverlay') ?? vizSpectrogramPianoOverlay;

    final lMode = readStr('vizLoudnessMode');
    if (lMode != null &&
        const [
          'LUFS: Momentary',
          'LUFS: Short-Term',
          'RMS: Fast',
          'RMS: Slow',
        ].contains(lMode)) {
      vizLoudnessMode = lMode;
    }
    final lStyle = readStr('vizLoudnessStyle');
    if (lStyle != null && loudnessStyles.contains(lStyle)) {
      vizLoudnessStyle = lStyle;
    }

    final oStyle = migrateStyle(readStr('vizOscStyle'), oscStyles);
    if (oStyle != null) vizOscStyle = oStyle;
    vizOscColor = readColor('vizOscColor') ?? vizOscColor;
    vizOscFollowPitch = readBool('vizOscFollowPitch') ?? vizOscFollowPitch;
    final oCycle = readStr('vizOscCycle');
    if (oCycle == 'Single' || oCycle == 'Multi') vizOscCycle = oCycle!;

    if (data.containsKey('vizRecordingFolder')) {
      final rf = readStr('vizRecordingFolder');
      vizRecordingFolder = (rf != null && rf.trim().isNotEmpty) ? rf.trim() : null;
    }

    for (int i = 0; i < miniPaneContent.length; i++) {
      var content = readStr('miniPane${i}Content');
      if (content == 'Bars') content = 'Spectrum'; // seamless legacy migration
      if (content != null && paneContentOptions.contains(content)) {
        miniPaneContent[i] = content;
      }
      final enabled = readBool('miniPane${i}Enabled');
      if (enabled != null) miniPaneEnabled[i] = enabled;
      final validOpts = styleOptionsForMiniContent(miniPaneContent[i]);
      final style = migrateStyle(readStr('miniPane${i}Style'), validOpts);
      if (style != null) {
        miniPaneStyle[i] = style;
      } else {
        miniPaneStyle[i] = validOpts.first;
      }
    }

    final canonical = toPrefsMap();
    _settings?.syncCanonicalAuxKeys(canonical);
    onPersistHook?.call(canonical);
    notifyListeners();
  }

  void update(VoidCallback mutate) {
    mutate();
    notifyListeners();
    _scheduleSave();
  }

  void setMiniPaneContent(int index, String value) {
    final normalized = value == 'Bars' ? 'Spectrum' : value;
    if (miniPaneContent[index] == normalized) return;
    miniPaneContent[index] = normalized;
    final opts = styleOptionsForMiniContent(normalized);
    if (!opts.contains(miniPaneStyle[index])) {
      miniPaneStyle[index] = opts.first;
    }
    notifyListeners();
    _scheduleSave();
  }

  void setMiniPaneStyle(int index, String style) {
    if (miniPaneStyle[index] == style) return;
    miniPaneStyle[index] = style;
    notifyListeners();
    _scheduleSave();
  }

  void setMiniPaneEnabled(int index, bool value) {
    if (miniPaneEnabled[index] == value) return;
    miniPaneEnabled[index] = value;
    notifyListeners();
    _scheduleSave();
  }

  Map<String, dynamic> toPrefsMap() {
    final map = <String, dynamic>{
      'vizMode': vizMode.clamp(0, maxVizMode),
      'vizCompactDockTab': vizCompactDockTab.clamp(0, maxCompactDockTab),
      'vizStripDockTab': vizStripDockTab.clamp(0, 5),
      'vizMeterBarPreset': vizMeterBarPreset.clamp(0, meterBarPresets.length - 1),
      'vizMeterBarPanes': vizMeterBarPanes != null
          ? List<String>.of(vizMeterBarPanes!)
          : null,
      'vizCollapsed': vizCollapsed,
      'vizHeightPreset': vizHeightPreset.clamp(0, 2),
      'vizScrollDirection': scrollDirection,
      'spectrumStyle': spectrumStyle,
      'spectrumColorMode': spectrumColorMode,
      'spectrumColor': spectrumColor.toARGB32(),
      'spectrumDrawingMode': spectrumDrawingMode,
      'spectrumFftSize': spectrumFftSize,
      'spectrumFftScale': spectrumFftScale,
      'spectrumChannel': spectrumChannel,
      'spectrumSmoothing': spectrumSmoothing,
      'spectrumShowPeakHud': spectrumShowPeakHud,
      'spectrumShowPeakHold': spectrumShowPeakHold,
      'spectrumShowSlopeLine': spectrumShowSlopeLine,
      'spectrumInlineHud': spectrumInlineHud,
      'stereoDisplayMode': stereoDisplayMode,
      'stereoColorMode': stereoColorMode,
      'stereoCorrelationMode': stereoCorrelationMode,
      'stereoStaticColor': stereoStaticColor.toARGB32(),
      'vuStyle': vuStyle,
      'vuBallistics': vuBallistics,
      'vuColorTheme': vuColorTheme,
      'vizFreqStyle': vizFreqStyle,
      'vizFreqScale': vizFreqScale,
      'vizFreqChannel': vizFreqChannel,
      'vuCustomColor': vuCustomColor.toARGB32(),
      'vuChannel': vuChannel,
      'vuCalDb': vuCalDb,
      'vuShowPeakIndicator': vuShowPeakIndicator,
      'vuShowClipIndicator': vuShowClipIndicator,
      'vuPeakThresholdDb': vuPeakThresholdDb,
      'vuClipThresholdDb': vuClipThresholdDb,
      'waveStyle': waveStyle,
      'waveColorMode': waveColorMode,
      'waveStaticColor': waveStaticColor.toARGB32(),
      'waveChannel': waveChannel,
      'waveLoopMode': waveLoopMode,
      'waveSpeed': waveSpeed,
      'waveShowPeakHistory': waveShowPeakHistory,
      'vizSpectrogramPalette': vizSpectrogramPalette,
      'vizSpectrogramScale': vizSpectrogramScale,
      'vizSpectrogramOrientation': vizSpectrogramOrientation,
      'vizSpectrogramLoopMode': vizSpectrogramLoopMode,
      'vizSpectrogramMode': vizSpectrogramMode,
      'vizSpectrogramTilt': vizSpectrogramTilt,
      'vizSpectrogramFreqOverlay': vizSpectrogramFreqOverlay,
      'vizSpectrogramPianoOverlay': vizSpectrogramPianoOverlay,
      'vizLoudnessMode': vizLoudnessMode,
      'vizLoudnessStyle': vizLoudnessStyle,
      'vizOscStyle': vizOscStyle,
      'vizOscColor': vizOscColor.toARGB32(),
      'vizOscFollowPitch': vizOscFollowPitch,
      'vizOscCycle': vizOscCycle,
      'vizRecordingFolder': vizRecordingFolder,
      'vizStripGenre': vizStripGenre,
    };
    for (int i = 0; i < miniPaneContent.length; i++) {
      map['miniPane${i}Content'] = miniPaneContent[i];
      map['miniPane${i}Enabled'] = miniPaneEnabled[i];
      map['miniPane${i}Style'] = miniPaneStyle[i];
    }
    return map;
  }

  void _scheduleSave() {
    onPersistHook?.call(toPrefsMap());
    if (_activeSettings.isInMemory) {
      _activeSettings.patchSync(toPrefsMap());
      return;
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 450), _persist);
  }

  Future<void> _persist() async {
    final map = toPrefsMap();
    onPersistHook?.call(map);
    await _activeSettings.patch(map);
  }
}

// Shared DSP / Visual Color & Music-Theory Utilities

class VizMath {
  static const List<String> _noteNames = [
    'C',
    'C#',
    'D',
    'D#',
    'E',
    'F',
    'F#',
    'G',
    'G#',
    'A',
    'A#',
    'B',
  ];

  /// Convert linear magnitude to dBFS, floored safely at -96 dB.
  static double ampToDb(double amp, {double floorDb = -96.0}) {
    if (!amp.isFinite || amp <= 1e-5) return floorDb;
    final db = 20.0 * math.log(amp) / math.ln10;
    return db < floorDb ? floorDb : db;
  }

  /// Synchronized 20 Hz -> 20 kHz rainbow spectrum hue (Tasks #11 & #12).
  /// `t` MUST be normalized strictly in `[0.0, 1.0]` across the full visible
  /// frequency range, so bars and curves match 100% and never wrap at 100 Hz
  /// or emit stray pink artifacts.
  static Color spectrumRainbowColor(double t, {double saturation = 0.88, double lightness = 0.58}) {
    final norm = t.clamp(0.0, 1.0);
    // Red (0°) -> Orange -> Yellow -> Green -> Cyan -> Blue -> Indigo/Violet (295°)
    final hue = (norm * 295.0).clamp(0.0, 359.9);
    return HSLColor.fromAHSL(1.0, hue, saturation, lightness).toColor();
  }

  /// Structured pitch decomposition (`note`, `octave`, signed `cents` in `-50..+50`).
  static ({String note, int octave, int cents})? freqToPitch(double freqHz) {
    if (!freqHz.isFinite || freqHz < 16.0 || freqHz > 22000.0) return null;
    final midiExact = 69.0 + 12.0 * (math.log(freqHz / 440.0) / math.ln2);
    final midi = midiExact.round();
    final cents = ((midiExact - midi) * 100.0).round().clamp(-50, 50);
    final note = _noteNames[((midi % 12) + 12) % 12];
    final octave = (midi ~/ 12) - 1;
    return (note: note, octave: octave, cents: cents);
  }

  /// Convert frequency in Hz to nearest musical pitch + cent deviation
  /// (`A4 +2¢`, or `A4 +2 Cents` when [verboseCents] is true).
  static String freqToNote(double freqHz, {bool verboseCents = false}) {
    final p = freqToPitch(freqHz);
    if (p == null) return '--';
    final suffix = verboseCents ? ' Cents' : '¢';
    final centsStr = p.cents == 0
        ? (verboseCents ? '0 Cents' : '±0¢')
        : (p.cents > 0 ? '+${p.cents}$suffix' : '${p.cents}$suffix');
    return '${p.note}${p.octave} $centsStr';
  }

  /// Format Hz compactly (`48 Hz`, `440 Hz`, `2.45 kHz`, `14.2 kHz`).
  static String formatFreq(double hz) {
    if (!hz.isFinite || hz <= 0) return '-- Hz';
    if (hz >= 10000.0) return '${(hz / 1000.0).toStringAsFixed(1)} kHz';
    if (hz >= 1000.0) return '${(hz / 1000.0).toStringAsFixed(2)} kHz';
    return '${hz.round()} Hz';
  }

  /// Honest FFT-resolution-aware Hz formatting for inline HUD readouts so coarse
  /// bin widths (e.g. 4096 FFT @ 192 kHz = 46.9 Hz/bin) never show fake `.01 Hz` jitter.
  static String formatAdaptiveFreq(double hz, {double binWidthHz = 11.72}) {
    if (!hz.isFinite || hz <= 0) return '--Hz';
    if (hz >= 10000.0) return '${(hz / 1000.0).toStringAsFixed(1)}kHz';
    if (hz >= 1000.0) return '${(hz / 1000.0).toStringAsFixed(2)}kHz';
    if (binWidthHz <= 2.5) return '${hz.toStringAsFixed(2)}Hz';
    if (binWidthHz <= 6.0) return '${hz.toStringAsFixed(1)}Hz';
    return '${hz.round()}Hz';
  }

  static final Map<String, List<Color>> _specColorLutCache = {};
  static final Map<String, Uint8List> _specRgbaLutCache = {};

  /// Zero-allocation 256-entry precomputed Color LUT for a spectrogram palette.
  static List<Color> spectrogramColorLut(String palette) {
    return _specColorLutCache.putIfAbsent(
      palette,
      () => List<Color>.generate(
        256,
        (i) => spectrogramColor(i / 255.0, palette),
        growable: false,
      ),
    );
  }

  /// Endian-safe 256×4 (`1024` bytes) RGBA8888 LUT for `ui.decodeImageFromPixels`.
  static Uint8List spectrogramRgbaBytesLut(String palette) {
    return _specRgbaLutCache.putIfAbsent(palette, () {
      final lut = spectrogramColorLut(palette);
      final out = Uint8List(256 * 4);
      for (int i = 0; i < 256; i++) {
        final c = lut[i];
        final o = i * 4;
        out[o] = (c.r * 255.0).round().clamp(0, 255);
        out[o + 1] = (c.g * 255.0).round().clamp(0, 255);
        out[o + 2] = (c.b * 255.0).round().clamp(0, 255);
        out[o + 3] = 255;
      }
      return out;
    });
  }

  /// Calibrated spectrogram color palettes.
  static Color spectrogramColor(double normIntensity, String palette) {
    final x = normIntensity.isFinite ? normIntensity.clamp(0.0, 1.0) : 0.0;
    switch (palette) {
      case 'Ultraviolet Magma':
        // Deep indigo-black (#0C061D) -> rich violet (#460456) -> electric magenta (#E80191) -> fiery red-orange (#FF4518)
        if (x <= 0.01) return const Color(0xFF0C061D);
        if (x >= 1.0) return const Color(0xFFFF4518);
        if (x < 0.25) {
          return Color.lerp(const Color(0xFF0C061D), const Color(0xFF2C0A41), x / 0.25)!;
        }
        if (x < 0.52) {
          return Color.lerp(const Color(0xFF2C0A41), const Color(0xFF8B0876), (x - 0.25) / 0.27)!;
        }
        if (x < 0.80) {
          return Color.lerp(const Color(0xFF8B0876), const Color(0xFFE80191), (x - 0.52) / 0.28)!;
        }
        return Color.lerp(const Color(0xFFE80191), const Color(0xFFFF4518), (x - 0.80) / 0.20)!;

      case 'Frost Ice':
        if (x <= 0.01) return const Color(0xFF070A12);
        if (x >= 1.0) return const Color(0xFFF4FBFF);
        if (x < 0.35) {
          return Color.lerp(const Color(0xFF070A12), const Color(0xFF15385A), x / 0.35)!;
        }
        if (x < 0.70) {
          return Color.lerp(const Color(0xFF15385A), const Color(0xFF6EC1E4), (x - 0.35) / 0.35)!;
        }
        return Color.lerp(const Color(0xFF6EC1E4), const Color(0xFFF4FBFF), (x - 0.70) / 0.30)!;

      case 'Thermal Fire':
        if (x <= 0.01) return const Color(0xFF090608);
        if (x >= 1.0) return const Color(0xFFFFF6C2);
        if (x < 0.35) {
          return Color.lerp(const Color(0xFF090608), const Color(0xFF8C1414), x / 0.35)!;
        }
        if (x < 0.72) {
          return Color.lerp(const Color(0xFF8C1414), const Color(0xFFFF7A00), (x - 0.35) / 0.37)!;
        }
        return Color.lerp(const Color(0xFFFF7A00), const Color(0xFFFFF6C2), (x - 0.72) / 0.28)!;

      case 'Rainbow':
        if (x <= 0.01) return const Color(0xFF08090C);
        final hue = ((1.0 - x) * 260.0).clamp(0.0, 359.9);
        return HSLColor.fromAHSL(1.0, hue, 0.90, 0.12 + x * 0.56).toColor();

      case 'Monochrome':
        final v = (x * 255.0).round().clamp(10, 255);
        return Color.fromARGB(255, v, v, v);

      case 'Magma':
      default:
        // Calibrated thermal gradient (deep obsidian -> plum -> magenta -> amber -> cream)
        if (x <= 0.01) return const Color(0xFF0A0614);
        if (x >= 1.0) return const Color(0xFFFFF7D6);
        if (x < 0.22) {
          return Color.lerp(const Color(0xFF0A0614), const Color(0xFF2E0B5C), x / 0.22)!;
        }
        if (x < 0.48) {
          return Color.lerp(const Color(0xFF2E0B5C), const Color(0xFFA21B6B), (x - 0.22) / 0.26)!;
        }
        if (x < 0.76) {
          return Color.lerp(const Color(0xFFA21B6B), const Color(0xFFF97316), (x - 0.48) / 0.28)!;
        }
        return Color.lerp(const Color(0xFFF97316), const Color(0xFFFFF7D6), (x - 0.76) / 0.24)!;
    }
  }
}
