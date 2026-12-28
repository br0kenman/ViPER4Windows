import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/widgets/visualizer_painters.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

/// Zero-allocation [Listenable] trigger for driving [CustomPainter] repaints
/// from outside a [ChangeNotifier] subclass without triggering protected-member lints.
class RepaintSignal extends ChangeNotifier {
  void ping() => notifyListeners();
}

/// Single-flight GPU-backed 128-bin x 256-row spectrogram texture controller.
///
/// Maintains a preallocated 32 KB normalized intensity buffer (`128 x 256`) and
/// a reusable 128 KB RGBA8888 upload buffer so switching any of the 14 Color Maps
/// re-colorizes existing history in-place without blanking the plot. Supports
/// both `Scrolling` (waterfall shift) and `Static` (cyclic sweep cursor) modes,
/// deterministically disposing superseded textures to guarantee zero Skia leaks.
class SpectrogramTextureController {
  static const int widthBins = 128;
  static const int heightRows = 256;
  static const int _rowBytes = widthBins * 4;

  final Uint8List _intensity = Uint8List(widthBins * heightRows);
  final Uint8List _pixels = Uint8List(widthBins * heightRows * 4);
  final Uint8List _uploadPixels = Uint8List(widthBins * heightRows * 4);
  final Float32List _modeScratch = Float32List(widthBins);

  ui.Image? _image;
  String _palette = 'Ultraviolet Magma';
  bool _uploadInFlight = false;
  bool _dirty = false;
  bool _disposed = false;
  int _generation = 0;
  int _sweepRow = 0;
  int _pushedFrames = 0;
  int _lastPushMs = 0;
  double _avgFrameDtSec = 0.0167;
  VoidCallback? onImageReady;

  SpectrogramTextureController({this.onImageReady}) {
    _fillBackground();
  }

  ui.Image? get image => _image;
  bool get isDisposed => _disposed;
  bool get uploadInFlight => _uploadInFlight;
  int get sweepRow => _sweepRow;
  double get sweepFraction => (_sweepRow / heightRows).clamp(0.0, 1.0);
  int get pushedFrames => _pushedFrames;
  double get avgFrameDtSec => _avgFrameDtSec;

  void _fillBackground() {
    _intensity.fillRange(0, _intensity.length, 0);
    final lut = VizMath.spectrogramRgbaBytesLut(_palette);
    final r = lut[0];
    final g = lut[1];
    final b = lut[2];
    for (int i = 0; i < _pixels.length; i += 4) {
      _pixels[i] = r;
      _pixels[i + 1] = g;
      _pixels[i + 2] = b;
      _pixels[i + 3] = 255;
    }
  }

  void _recolorizeAll() {
    final lut = VizMath.spectrogramRgbaBytesLut(_palette);
    final total = widthBins * heightRows;
    for (int i = 0; i < total; i++) {
      final lo = _intensity[i] * 4;
      final dst = i * 4;
      _pixels[dst] = lut[lo];
      _pixels[dst + 1] = lut[lo + 1];
      _pixels[dst + 2] = lut[lo + 2];
      _pixels[dst + 3] = 255;
    }
  }

  void setPalette(String palette) {
    final normalized = palette == 'Ultraviolet' ? 'Ultraviolet Magma' : palette;
    if (_palette == normalized) return;
    _palette = normalized;
    if (_disposed) return;
    if (_pushedFrames == 0) {
      _fillBackground();
      return;
    }
    _recolorizeAll();
    _scheduleUpload();
  }

  static void _disposeImageDeferred(ui.Image? img) {
    if (img == null) return;
    try {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        try {
          img.dispose();
        } catch (_) {}
      });
    } catch (_) {
      try {
        img.dispose();
      } catch (_) {}
    }
  }

  void clear() {
    if (_disposed) return;
    _generation++;
    _sweepRow = 0;
    _pushedFrames = 0;
    _lastPushMs = 0;
    _fillBackground();
    final old = _image;
    _image = null;
    _disposeImageDeferred(old);
    _dirty = false;
  }

  /// Pushes one 128-band FFT frame. In `Scrolling` mode, shifts rows upward
  /// and writes the newest slice at the bottom row; in `Static` mode, advances
  /// a cyclic sweep cursor row by row.
  void pushBands(
    List<double> bands, {
    double tiltDbPerOct = 2.5,
    String scale = 'Logarithmic',
    String mode = 'Sharp',
    String loopMode = 'Scrolling',
    double sampleRate = 48000.0,
  }) {
    if (_disposed || bands.isEmpty) return;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (_lastPushMs > 0) {
      final dt = ((nowMs - _lastPushMs) / 1000.0).clamp(0.004, 0.10);
      _avgFrameDtSec = _avgFrameDtSec * 0.90 + dt * 0.10;
    }
    _lastPushMs = nowMs;

    int targetRow;
    if (loopMode == 'Static') {
      targetRow = _sweepRow % heightRows;
      _sweepRow = (_sweepRow + 1) % heightRows;
    } else {
      // Shift intensity & RGBA rows [1..heightRows-1] up to [0..heightRows-2]
      _intensity.setRange(
        0,
        (heightRows - 1) * widthBins,
        _intensity,
        widthBins,
      );
      _pixels.setRange(0, (heightRows - 1) * _rowBytes, _pixels, _rowBytes);
      targetRow = heightRows - 1;
    }

    SpectrogramPainter.applySpectrogramMode(bands, _modeScratch, mode);
    final double nyquist =
        math.min(20000.0, (sampleRate >= 8000 ? sampleRate : 48000.0) * 0.5);
    final remap = SpectrogramPainter.scaleRemapLut(scale, widthBins, nyquist);
    final lut = VizMath.spectrogramRgbaBytesLut(_palette);
    final int intRowOffset = targetRow * widthBins;
    final int pixRowOffset = targetRow * _rowBytes;

    for (int x = 0; x < widthBins; x++) {
      final double v0 = _modeScratch[remap.i0[x]];
      final double v1 = _modeScratch[remap.i1[x]];
      final double raw = v0 + (v1 - v0) * remap.frac[x];
      final double amp = (raw.isFinite && raw > 0.0) ? raw : 0.0;
      final double db = VizMath.ampToDb(amp, floorDb: -68.0) +
          (remap.oct[x] - 3.5) * tiltDbPerOct * 0.55;
      final int lutIdx = (((db + 64.0) / 64.0).clamp(0.0, 1.0) * 255.0)
          .round()
          .clamp(0, 255);
      _intensity[intRowOffset + x] = lutIdx;
      final int lo = lutIdx * 4;
      final int dst = pixRowOffset + x * 4;
      _pixels[dst] = lut[lo];
      _pixels[dst + 1] = lut[lo + 1];
      _pixels[dst + 2] = lut[lo + 2];
      _pixels[dst + 3] = 255;
    }

    _pushedFrames++;
    _scheduleUpload();
  }

  void _scheduleUpload() {
    if (_disposed) return;
    if (_uploadInFlight) {
      _dirty = true;
      return;
    }
    _uploadInFlight = true;
    _dirty = false;
    final int gen = _generation;
    _uploadPixels.setAll(0, _pixels);
    ui.decodeImageFromPixels(
      _uploadPixels,
      widthBins,
      heightRows,
      ui.PixelFormat.rgba8888,
      (ui.Image decoded) {
        _uploadInFlight = false;
        if (_disposed || gen != _generation) {
          decoded.dispose();
          if (!_disposed && _dirty) {
            _scheduleUpload();
          }
          return;
        }
        final old = _image;
        _image = decoded;
        _disposeImageDeferred(old);
        onImageReady?.call();
        if (_dirty) {
          _scheduleUpload();
        }
      },
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    onImageReady = null;
    final old = _image;
    _image = null;
    _disposeImageDeferred(old);
  }
}

/// Visual preset descriptor for one multi-panel horizontal strip configuration.
class ModularPresetSpec {
  final String name;
  final String shortLabel;
  final Color background;
  final Color dividerColor;
  final List<String> panes;
  final List<int> flexWeights;
  final String stereoDisplayMode;
  final String stereoColorMode;
  final Color stereoStaticColor;
  final String spectrumColorMode;
  final Color spectrumStaticColor;
  final bool spectrumSlopeLine;
  final bool spectrumInlineHud;
  final bool spectrumPeakVeil;
  final String waveStyle;
  final String spectrogramPalette;
  final Color peakPillColor;
  final Color peakWellColor;
  final bool peakShowLufs;
  final Color oscColor;

  const ModularPresetSpec({
    required this.name,
    required this.shortLabel,
    required this.background,
    required this.dividerColor,
    required this.panes,
    required this.flexWeights,
    required this.stereoDisplayMode,
    required this.stereoColorMode,
    required this.stereoStaticColor,
    required this.spectrumColorMode,
    required this.spectrumStaticColor,
    required this.spectrumSlopeLine,
    required this.spectrumInlineHud,
    required this.spectrumPeakVeil,
    required this.waveStyle,
    required this.spectrogramPalette,
    required this.peakPillColor,
    required this.peakWellColor,
    required this.peakShowLufs,
    required this.oscColor,
  });

  static const List<ModularPresetSpec> presets = [
    // 0: Slate Mastering (5-Panel Strip, #2B2E37 slate)
    ModularPresetSpec(
      name: 'Slate Mastering',
      shortLabel: 'Slate',
      background: Color(0xFF2B2E37),
      dividerColor: Color(0xFF3A3F4B),
      panes: ['Stereometer', 'Peak + RMS', 'Spectrum', 'VU Needle', 'Oscilloscope'],
      flexWeights: [15, 13, 38, 19, 15],
      stereoDisplayMode: 'Linear',
      stereoColorMode: 'Static',
      stereoStaticColor: Color(0xFFABBDD9),
      spectrumColorMode: 'Slate Frost',
      spectrumStaticColor: Color(0xFFAFBED0),
      spectrumSlopeLine: false,
      spectrumInlineHud: false,
      spectrumPeakVeil: false,
      waveStyle: 'Spectral RGB',
      spectrogramPalette: 'Ultraviolet Magma',
      peakPillColor: Color(0xFFB2BFD2),
      peakWellColor: Color(0xFF222731),
      peakShowLufs: true,
      oscColor: Color(0xFFB2BFD0),
    ),
    // 1: Cobalt Dual (2-Panel Strip, matte dark slate chassis)
    ModularPresetSpec(
      name: 'Cobalt Dual',
      shortLabel: 'Cobalt',
      background: Color(0xFF0D1117),
      dividerColor: Color(0xFF242B38),
      panes: ['Spectrogram', 'Waveform'],
      flexWeights: [44, 56],
      stereoDisplayMode: 'Scaled',
      stereoColorMode: 'Multi-Band',
      stereoStaticColor: Color(0xFF7DD3FC),
      spectrumColorMode: 'Frost Ice',
      spectrumStaticColor: Color(0xFF7DD3FC),
      spectrumSlopeLine: false,
      spectrumInlineHud: false,
      spectrumPeakVeil: false,
      waveStyle: 'Spectral RGB',
      spectrogramPalette: 'Frost Ice',
      peakPillColor: Color(0xFF7DD3FC),
      peakWellColor: Color(0xFF141B26),
      peakShowLufs: false,
      oscColor: Color(0xFF7DD3FC),
    ),
    // 2: Midnight Quad (4-Panel Strip, pure #000000 black)
    ModularPresetSpec(
      name: 'Midnight Quad',
      shortLabel: 'Midnight',
      background: Color(0xFF000000),
      dividerColor: Color(0xFF1F222A),
      panes: ['Dual Waveform', 'Stereometer', 'Oscilloscope', 'Spectrum'],
      flexWeights: [37, 19, 11, 33],
      stereoDisplayMode: 'Scaled',
      stereoColorMode: 'Multi-Band',
      stereoStaticColor: Color(0xFFACBBDB),
      spectrumColorMode: 'Slate Frost',
      spectrumStaticColor: Color(0xFFACBBDB),
      spectrumSlopeLine: false,
      spectrumInlineHud: false,
      spectrumPeakVeil: false,
      waveStyle: 'Dual-Lane Spectral',
      spectrogramPalette: 'Ultraviolet Magma',
      peakPillColor: Color(0xFFB2BFD2),
      peakWellColor: Color(0xFF141720),
      peakShowLufs: false,
      oscColor: Color(0xFFB1C3DB),
    ),
    // 3: Sunset Studio (3-Panel Strip, #1B1722 warm charcoal)
    ModularPresetSpec(
      name: 'Sunset Studio',
      shortLabel: 'Sunset',
      background: Color(0xFF1B1722),
      dividerColor: Color(0xFF2D2736),
      panes: ['Waveform', 'Peak + RMS', 'Spectrum'],
      flexWeights: [43, 12, 45],
      stereoDisplayMode: 'Lissajous',
      stereoColorMode: 'Static',
      stereoStaticColor: Color(0xFFF59375),
      spectrumColorMode: 'Sunset Coral',
      spectrumStaticColor: Color(0xFFF59375),
      spectrumSlopeLine: false,
      spectrumInlineHud: true,
      spectrumPeakVeil: true,
      waveStyle: 'Sunset Coral',
      spectrogramPalette: 'Thermal Fire',
      peakPillColor: Color(0xFF2AA6B8),
      peakWellColor: Color(0xFF0B2330),
      peakShowLufs: false,
      oscColor: Color(0xFFF59375),
    ),
    // 4: Crimson Ocean (4-Panel Strip, pure #000000 black)
    ModularPresetSpec(
      name: 'Crimson Ocean',
      shortLabel: 'Crimson',
      background: Color(0xFF000000),
      dividerColor: Color(0xFF1D2028),
      panes: ['Waveform', 'Spectrum', 'Stereometer', 'Peak + RMS'],
      flexWeights: [42, 36, 11, 11],
      stereoDisplayMode: 'Lissajous',
      stereoColorMode: 'Static',
      stereoStaticColor: Color(0xFFD6E2F0),
      spectrumColorMode: 'Ocean Ice',
      spectrumStaticColor: Color(0xFF0A6282),
      spectrumSlopeLine: false,
      spectrumInlineHud: true,
      spectrumPeakVeil: true,
      waveStyle: 'Crimson Neon',
      spectrogramPalette: 'Frost Ice',
      peakPillColor: Color(0xFFB2BFD2),
      peakWellColor: Color(0xFF151922),
      peakShowLufs: false,
      oscColor: Color(0xFFB2BFD2),
    ),
  ];

  static ModularPresetSpec byIndex(int index) =>
      presets[index.clamp(0, presets.length - 1)];
}

/// Unconditionally stable sub-stepped VU needle spring-damper solver shared
/// across [ModularMeterBar], [VisualizerBar], and [CompactMeterDockShell].
/// Sub-steps at <= 6 ms so even aggressive EDM springs never diverge under
/// 100 ms window-drag stalls or headless test pumps.
abstract final class VuBallisticsSolver {
  static ({double omega, double zeta, double drive}) resolveDrive({
    required String ballistics,
    required double peak,
    required double rms,
    required double vu,
  }) {
    if (ballistics == 'Classic VU') {
      return (
        omega: 13.5,
        zeta: 0.86,
        drive: vu > 0.0 ? vu : rms,
      );
    }
    if (ballistics == 'Fast PPM') {
      return (
        omega: 18.0,
        zeta: 0.82,
        drive: rms > 0.0 ? rms : peak,
      );
    }
    // Aggressive (snappy EDM transient punch)
    return (
      omega: 24.0,
      zeta: 0.78,
      drive: peak * 0.78 + rms * 0.22,
    );
  }

  static ({double db, double vel}) step({
    required double currentDb,
    required double currentVel,
    required double targetDb,
    required double omega,
    required double zeta,
    required double dt,
  }) {
    double pos = currentDb.isFinite ? currentDb.clamp(-20.0, 3.0) : -20.0;
    double vel = currentVel.isFinite ? currentVel.clamp(-260.0, 260.0) : 0.0;
    final double tgt = targetDb.isFinite ? targetDb.clamp(-20.0, 3.0) : -20.0;
    final double totalDt = dt.isFinite ? dt.clamp(0.001, 0.12) : 0.016;
    const double maxSubDt = 0.006;
    final int steps = (totalDt / maxSubDt).ceil().clamp(1, 20);
    final double subDt = totalDt / steps;
    final double k = omega * omega;
    final double c = 2.0 * zeta * omega;

    for (int s = 0; s < steps; s++) {
      final double acc = k * (tgt - pos) - c * vel;
      vel = (vel + acc * subDt).clamp(-260.0, 260.0);
      pos += vel * subDt;
      if (pos < -20.0) {
        pos = -20.0;
        if (vel < 0.0) vel = 0.0;
      } else if (pos > 3.0) {
        pos = 3.0;
        if (vel > 0.0) vel = 0.0;
      }
    }
    return (db: pos, vel: vel);
  }
}

/// Shared allocation-lean 60fps metering state machine gated by active panes.
///
/// Reused by [ModularMeterBar], [VisualizerBar], and [CompactMeterDockShell] so
/// waveform timestamps, AES-17 RMS +3, VU LRmax ballistics, and Display Trim
/// behave identically across every meter host.
class MeterIngestController {
  final Stopwatch _clock = Stopwatch()..start();
  static const int maxWaveSlices = 360;
  static const int maxSpecFallbackRows = 96;
  static const int maxStereoTrail = 4;

  final Float32List smoothBands = Float32List(128);
  final Float32List smoothSecondary = Float32List(128);
  final Float32List smoothPeaks = Float32List(128);
  Float32List oscBufL = Float32List(0);
  Float32List oscBufR = Float32List(0);

  final List<WaveSlice> waveHistory = [];
  final List<Float32List> specFallbackHistory = [];
  final List<StereoTrailFrame> stereoTrail = [];

  double peakL = 0.0;
  double peakR = 0.0;
  double rmsL = 0.0;
  double rmsR = 0.0;
  double holdL = 0.0;
  double holdR = 0.0;
  double needleDbL = -20.0;
  double needleDbR = -20.0;
  double needleDbMid = -20.0;
  double needleDbSide = -20.0;
  double _vuVelL = 0.0;
  double _vuVelR = 0.0;
  double _vuVelMid = 0.0;
  double _vuVelSide = 0.0;
  double lufsDb = -70.0;
  double momentaryLufs = -70.0;
  double shortTermLufs = -70.0;
  double _rmsFastPower = 0.0;
  double _rmsSlowPower = 0.0;
  double loudnessCurrentDb = -70.0;
  final List<double> loudnessHistory = [];
  bool clipL = false;
  bool clipR = false;
  bool peakWarnL = false;
  bool peakWarnR = false;

  // Waveform trailing peak-history envelopes (Off / Fast / Slow)
  double _waveHistL = 0.0;
  double _waveHistR = 0.0;
  double _waveHistMid = 0.0;
  double _waveHistSide = 0.0;

  // Pitch / Peak HUD tracker (exact half-bin center (i + 0.5) / 128.0 + 15 Hz text throttle)
  double peakFreqHz = 0.0;
  double peakDb = -96.0;
  double peakNormX = 0.0;
  String peakNote = '--';
  String inlineHudText = '';
  bool hasActivePeak = false;
  int _lastHudTextMs = 0;

  SharedStats? _lastStats;
  bool _lastActive = false;
  int _lastMs = 0;
  int frameSeq = 0;

  static double _safePos(double v) => (v.isFinite && v > 0.0) ? v : 0.0;
  static double _safeSample(double v) => v.isFinite ? v.clamp(-1.0, 1.0) : 0.0;

  static List<double> _sanitizeList(List<double> src, double gain) {
    if (src.isEmpty) return const <double>[];
    final out = Float32List(src.length);
    for (int i = 0; i < src.length; i++) {
      out[i] = _safeSample(src[i] * gain);
    }
    return out;
  }

  /// Derives a perceptual pink-weighted spectral color from a 128-band spectrum.
  static Color _colorFrom128Bands(List<double> bands, double peakAmp) {
    if (bands.length < 128) {
      return const Color(0xFF3673F1);
    }
    double eL = 0.0, eM = 0.0, eH = 0.0;
    for (int i = 0; i < 42; i++) {
      final v = _safePos(bands[i]);
      eL += v * v;
    }
    for (int i = 42; i < 88; i++) {
      final v = _safePos(bands[i]);
      eM += v * v;
    }
    for (int i = 88; i < 128; i++) {
      final v = _safePos(bands[i]);
      eH += v * v;
    }
    return WaveformPainter.spectralRgbFromBands(
      math.sqrt(eL / 42.0),
      math.sqrt(eM / 46.0),
      math.sqrt(eH / 40.0),
      peakAmp,
    );
  }

  /// Selects the calibrated needle deflection in dB for the active VU channel.
  double needleDbForChannel(String channel) {
    switch (channel) {
      case 'Left':
        return needleDbL;
      case 'Right':
        return needleDbR;
      case 'Mid':
        return needleDbMid;
      case 'Side':
        return needleDbSide;
      case 'LRmax':
        return math.max(needleDbL, needleDbR);
      case 'Stereo':
      default:
        return (needleDbL + needleDbR) * 0.5;
    }
  }

  void resetAll() {
    smoothBands.fillRange(0, 128, 0.0);
    smoothSecondary.fillRange(0, 128, 0.0);
    smoothPeaks.fillRange(0, 128, 0.0);
    oscBufL = Float32List(0);
    oscBufR = Float32List(0);
    waveHistory.clear();
    specFallbackHistory.clear();
    stereoTrail.clear();
    peakL = 0.0;
    peakR = 0.0;
    rmsL = 0.0;
    rmsR = 0.0;
    holdL = 0.0;
    holdR = 0.0;
    needleDbL = -20.0;
    needleDbR = -20.0;
    needleDbMid = -20.0;
    needleDbSide = -20.0;
    _vuVelL = 0.0;
    _vuVelR = 0.0;
    _vuVelMid = 0.0;
    _vuVelSide = 0.0;
    lufsDb = -70.0;
    momentaryLufs = -70.0;
    shortTermLufs = -70.0;
    _rmsFastPower = 0.0;
    _rmsSlowPower = 0.0;
    loudnessCurrentDb = -70.0;
    loudnessHistory.clear();
    clipL = false;
    clipR = false;
    peakWarnL = false;
    peakWarnR = false;
    _waveHistL = 0.0;
    _waveHistR = 0.0;
    _waveHistMid = 0.0;
    _waveHistSide = 0.0;
    peakFreqHz = 0.0;
    peakDb = -96.0;
    peakNormX = 0.0;
    peakNote = '--';
    inlineHudText = '';
    hasActivePeak = false;
    frameSeq++;
  }

  void ingest({
    required SharedStats stats,
    required bool active,
    required Set<String> activePanes,
    required VisualizerPrefs prefs,
    required ModularPresetSpec preset,
    required double sampleRate,
    required SpectrogramTextureController? specTex,
    bool paused = false,
    int? nowMsOverride,
  }) {
    if (identical(stats, _lastStats) && active == _lastActive) return;
    _lastStats = stats;
    _lastActive = active;

    final int nowMs = nowMsOverride ?? _clock.elapsedMilliseconds;
    final double dt = _lastMs == 0
        ? 0.016
        : ((nowMs - _lastMs) / 1000.0).clamp(0.004, 0.10);
    _lastMs = nowMs;

    if (!active) {
      resetAll();
      specTex?.clear();
      return;
    }
    if (paused) return;

    frameSeq++;

    // Display Trim applies ONLY to visual metering (never alters APO audio DSP).
    final double trimDb = prefs.vizDisplayTrimDb.clamp(-12.0, 12.0);
    final double trimGain =
        trimDb.abs() < 0.001 ? 1.0 : math.pow(10.0, trimDb / 20.0).toDouble();

    final bool needSpec = activePanes.contains('Spectrum') ||
        activePanes.contains('Spectrogram');
    final bool needWave = activePanes.contains('Waveform') ||
        activePanes.contains('Dual Waveform');
    final bool needStereo = activePanes.contains('Stereometer');
    final bool needPeakVu = activePanes.contains('Peak + RMS') ||
        activePanes.contains('Loudness') ||
        activePanes.contains('VU Needle');
    final bool needOsc = activePanes.contains('Oscilloscope');

    // Spectrum & Spectrogram FFT smoothing
    if (needSpec) {
      final List<double> bandsMain;
      final List<double> bandsSec;
      switch (prefs.spectrumChannel) {
        case 'Mid / Side':
          bandsMain = stats.visualizerBandsMid.length >= 128
              ? stats.visualizerBandsMid
              : stats.visualizerBands;
          bandsSec = stats.visualizerBandsSide.length >= 128
              ? stats.visualizerBandsSide
              : stats.visualizerBandsR;
        case 'Left':
          bandsMain = stats.visualizerBandsL.length >= 128
              ? stats.visualizerBandsL
              : stats.visualizerBands;
          bandsSec = const <double>[];
        case 'Right':
          bandsMain = stats.visualizerBandsR.length >= 128
              ? stats.visualizerBandsR
              : stats.visualizerBands;
          bandsSec = const <double>[];
        case 'Mid':
          bandsMain = stats.visualizerBandsMid.length >= 128
              ? stats.visualizerBandsMid
              : stats.visualizerBands;
          bandsSec = const <double>[];
        case 'Side':
          bandsMain = stats.visualizerBandsSide.length >= 128
              ? stats.visualizerBandsSide
              : stats.visualizerBands;
          bandsSec = const <double>[];
        case 'Left / Right':
        default:
          bandsMain = stats.visualizerBands;
          bandsSec = stats.visualizerBandsSide.length >= 128
              ? stats.visualizerBandsSide
              : stats.visualizerBandsR;
      }

      final bandsPeak = stats.visualizerPeaks;
      final double sm = prefs.spectrumSmoothing.clamp(0.0, 0.95);
      // Fast EDM-grade release (132 dB/s at 0% smoothing down to ~16 dB/s at 95%)
      // and instantaneous 1.0 attack at low smoothing so kicks/vocals snap immediately!
      final double relDbPerSec = 132.0 * (1.0 - sm * 0.88);
      final double relFactor =
          math.pow(10.0, -(relDbPerSec * dt) / 20.0).toDouble();
      final double atkBlend = sm <= 0.12
          ? 1.0
          : (1.0 - sm * 0.65).clamp(0.18, 1.0);
      final double peakRel = math.pow(10.0, -(28.0 * dt) / 20.0).toDouble();

      double maxBand = 0.0;
      int maxIdx = 0;

      for (int i = 0; i < 128; i++) {
        final raw = (i < bandsMain.length ? _safePos(bandsMain[i]) : 0.0) *
            trimGain;
        final cur = smoothBands[i];
        final next = raw >= cur
            ? (cur + (raw - cur) * atkBlend)
            : math.max(raw, cur * relFactor);
        smoothBands[i] = next < 1e-5 ? 0.0 : next;

        final pkRaw =
            (i < bandsPeak.length ? _safePos(bandsPeak[i]) * trimGain : raw);
        final pkCur = smoothPeaks[i];
        final pkNext =
            pkRaw >= pkCur ? pkRaw : math.max(pkRaw, pkCur * peakRel);
        smoothPeaks[i] = pkNext < 1e-5 ? 0.0 : pkNext;

        if (preset.spectrumPeakVeil) {
          smoothSecondary[i] = math.max(smoothPeaks[i], smoothBands[i]);
        } else if (bandsSec.isNotEmpty) {
          final secRaw =
              (i < bandsSec.length ? _safePos(bandsSec[i]) : 0.0) * trimGain;
          final secCur = smoothSecondary[i];
          final secNext = secRaw >= secCur
              ? (secCur + (secRaw - secCur) * atkBlend)
              : math.max(secRaw, secCur * relFactor);
          smoothSecondary[i] = secNext < 1e-5 ? 0.0 : secNext;
        } else {
          smoothSecondary[i] = 0.0;
        }

        if (smoothBands[i] > maxBand) {
          maxBand = smoothBands[i];
          maxIdx = i;
        }
      }

      // Exact half-bin center pitch estimation matching Visualizer.cpp (i + 0.5) / 128.0
      if (maxBand > 1e-4) {
        double interpIdx = maxIdx.toDouble();
        if (maxIdx > 0 && maxIdx < 127) {
          final double yL = VizMath.ampToDb(smoothBands[maxIdx - 1]);
          final double yC = VizMath.ampToDb(smoothBands[maxIdx]);
          final double yR = VizMath.ampToDb(smoothBands[maxIdx + 1]);
          final double denom = (yL - 2.0 * yC + yR);
          if (denom.abs() > 1e-6) {
            interpIdx += (0.5 * (yL - yR) / denom).clamp(-0.5, 0.5);
          }
        }
        final double sr = sampleRate >= 8000 ? sampleRate : 48000.0;
        final double nyquist = math.min(20000.0, sr * 0.5);
        final double normLog = ((interpIdx + 0.5) / 128.0).clamp(0.0, 1.0);
        final double hz = 20.0 * math.pow(nyquist / 20.0, normLog).toDouble();
        final double db = VizMath.ampToDb(maxBand, floorDb: -96.0);

        peakFreqHz = hz;
        peakDb = db;
        peakNormX =
            SpectrumPainter.freqToNormX(hz, prefs.spectrumFftScale, nyquist);
        hasActivePeak = db > -64.0;

        if (nowMs - _lastHudTextMs >= 65 || inlineHudText.isEmpty) {
          _lastHudTextMs = nowMs;
          peakNote = VizMath.freqToNote(hz);
          final double binW = sr / math.max(1024, prefs.spectrumFftSize);
          final String hzStr = VizMath.formatAdaptiveFreq(hz, binWidthHz: binW);
          inlineHudText =
              '${db.toStringAsFixed(2)}dB | $hzStr | ${VizMath.freqToNote(hz, verboseCents: true)}';
        }
      } else {
        hasActivePeak = false;
      }

      if (activePanes.contains('Spectrogram')) {
        specTex?.pushBands(
          smoothBands,
          tiltDbPerOct: prefs.vizSpectrogramTilt,
          scale: prefs.vizSpectrogramScale,
          mode: prefs.vizSpectrogramMode,
          loopMode: prefs.vizSpectrogramLoopMode,
          sampleRate: sampleRate,
        );
        // Once the single-flight GPU texture is live, skip CPU fallback row
        // allocations (128 floats + O(N) list shift per frame).
        if (specTex?.image == null) {
          final row = Float32List(128);
          SpectrogramPainter.applySpectrogramMode(
            smoothBands,
            row,
            prefs.vizSpectrogramMode,
          );
          specFallbackHistory.add(row);
          if (specFallbackHistory.length > maxSpecFallbackRows) {
            specFallbackHistory.removeAt(0);
          }
        } else if (specFallbackHistory.isNotEmpty) {
          specFallbackHistory.clear();
        }
      }
    }

    // Peak / RMS / LUFS / AES-17 RMS +3 / Calibrated VU Needle physics
    if (needPeakVu) {
      peakL = (_safePos(stats.outputPeakL) * trimGain).clamp(0.0, 4.0);
      peakR = (_safePos(stats.outputPeakR) * trimGain).clamp(0.0, 4.0);
      rmsL = (_safePos(stats.outputRmsL) * trimGain).clamp(0.0, 4.0);
      rmsR = (_safePos(stats.outputRmsR) * trimGain).clamp(0.0, 4.0);
      final double pkDbL = VizMath.ampToDb(peakL, floorDb: -96.0) + prefs.vuCalDb;
      final double pkDbR = VizMath.ampToDb(peakR, floorDb: -96.0) + prefs.vuCalDb;
      clipL = pkDbL >= prefs.vuClipThresholdDb;
      clipR = pkDbR >= prefs.vuClipThresholdDb;
      peakWarnL = pkDbL >= prefs.vuPeakThresholdDb;
      peakWarnR = pkDbR >= prefs.vuPeakThresholdDb;

      final double holdDecay = math.pow(10.0, -(18.0 * dt) / 20.0).toDouble();
      holdL = peakL >= holdL ? peakL : math.max(peakL, holdL * holdDecay);
      holdR = peakR >= holdR ? peakR : math.max(peakR, holdR * holdDecay);

      final double stLufsRaw =
          stats.lufsShortTerm.isFinite ? stats.lufsShortTerm : -70.0;
      final double mLufsRaw =
          stats.lufsMomentary.isFinite ? stats.lufsMomentary : -70.0;
      shortTermLufs = stLufsRaw > -69.5 ? (stLufsRaw + trimDb).clamp(-70.0, 12.0) : -70.0;
      momentaryLufs = mLufsRaw > -69.5 ? (mLufsRaw + trimDb).clamp(-70.0, 12.0) : -70.0;
      lufsDb = shortTermLufs > -68.5 ? shortTermLufs : momentaryLufs;

      // True linear power-domain RMS integration (0.3s Fast, 1.0s Slow)
      final double instPower = (rmsL * rmsL + rmsR * rmsR) * 0.5;
      final double alphaFast = (1.0 - math.exp(-dt / 0.30)).clamp(0.01, 1.0);
      final double alphaSlow = (1.0 - math.exp(-dt / 1.00)).clamp(0.005, 1.0);
      _rmsFastPower += (instPower - _rmsFastPower) * alphaFast;
      _rmsSlowPower += (instPower - _rmsSlowPower) * alphaSlow;
      final double rmsFastDb = _rmsFastPower > 1e-10
          ? (10.0 * math.log(_rmsFastPower) / math.ln10)
          : -70.0;
      final double rmsSlowDb = _rmsSlowPower > 1e-10
          ? (10.0 * math.log(_rmsSlowPower) / math.ln10)
          : -70.0;
      // AES-17 standard: +3.0103 dB offset so a 0 dBFS sine reads 0.0 dB RMS
      loudnessCurrentDb = switch (prefs.vizLoudnessMode) {
        'LUFS: Short-Term' => shortTermLufs,
        'RMS: Fast' => rmsFastDb,
        'RMS: Slow' => rmsSlowDb,
        'RMS +3: Fast' =>
          rmsFastDb > -69.5 ? (rmsFastDb + 3.0103).clamp(-70.0, 12.0) : -70.0,
        'RMS +3: Slow' =>
          rmsSlowDb > -69.5 ? (rmsSlowDb + 3.0103).clamp(-70.0, 12.0) : -70.0,
        _ => momentaryLufs,
      };
      loudnessHistory.add(loudnessCurrentDb);
      if (loudnessHistory.length > 96) {
        loudnessHistory.removeAt(0);
      }

      // Calibrated VU spring-damper honoring prefs.vuBallistics
      // (Aggressive / Fast PPM / Classic VU) with unconditionally stable sub-stepping.
      final double vuAmpL = _safePos(stats.outputVuL) * trimGain;
      final double vuAmpR = _safePos(stats.outputVuR) * trimGain;
      final double corr =
          stats.corrOverall.isFinite ? stats.corrOverall.clamp(-1.0, 1.0) : 0.0;

      final dL = VuBallisticsSolver.resolveDrive(
        ballistics: prefs.vuBallistics,
        peak: peakL,
        rms: rmsL,
        vu: vuAmpL,
      );
      final dR = VuBallisticsSolver.resolveDrive(
        ballistics: prefs.vuBallistics,
        peak: peakR,
        rms: rmsR,
        vu: vuAmpR,
      );
      final double driveAvg = (dL.drive + dR.drive) * 0.5;
      final double driveMid =
          driveAvg * math.sqrt(((1.0 + corr) * 0.5).clamp(0.0, 1.0));
      final double driveSide =
          driveAvg * math.sqrt(((1.0 - corr) * 0.5).clamp(0.0, 1.0));

      final double targetL =
          (VizMath.ampToDb(dL.drive, floorDb: -48.0) + 14.0 + prefs.vuCalDb)
              .clamp(-20.0, 3.0);
      final double targetR =
          (VizMath.ampToDb(dR.drive, floorDb: -48.0) + 14.0 + prefs.vuCalDb)
              .clamp(-20.0, 3.0);
      final double targetMid =
          (VizMath.ampToDb(driveMid, floorDb: -48.0) + 14.0 + prefs.vuCalDb)
              .clamp(-20.0, 3.0);
      final double targetSide =
          (VizMath.ampToDb(driveSide, floorDb: -48.0) + 14.0 + prefs.vuCalDb)
              .clamp(-20.0, 3.0);

      final resL = VuBallisticsSolver.step(
        currentDb: needleDbL,
        currentVel: _vuVelL,
        targetDb: targetL,
        omega: dL.omega,
        zeta: dL.zeta,
        dt: dt,
      );
      final resR = VuBallisticsSolver.step(
        currentDb: needleDbR,
        currentVel: _vuVelR,
        targetDb: targetR,
        omega: dR.omega,
        zeta: dR.zeta,
        dt: dt,
      );
      final resMid = VuBallisticsSolver.step(
        currentDb: needleDbMid,
        currentVel: _vuVelMid,
        targetDb: targetMid,
        omega: dL.omega,
        zeta: dL.zeta,
        dt: dt,
      );
      final resSide = VuBallisticsSolver.step(
        currentDb: needleDbSide,
        currentVel: _vuVelSide,
        targetDb: targetSide,
        omega: dL.omega,
        zeta: dL.zeta,
        dt: dt,
      );
      needleDbL = resL.db;
      _vuVelL = resL.vel;
      needleDbR = resR.db;
      _vuVelR = resR.vel;
      needleDbMid = resMid.db;
      _vuVelMid = resMid.vel;
      needleDbSide = resSide.db;
      _vuVelSide = resSide.vel;
    }

    // 60fps Scrolling Waveform & True Correlation-Weighted Mid/Side Dual-Lane
    if (needWave) {
      final baseSlice = WaveSlice.fromStats(
        stats,
        trimGain: trimGain,
        timestampMs: nowMs,
      );
      Color? midCol = baseSlice.midColor;
      Color? sideCol = baseSlice.sideColor;
      if (activePanes.contains('Dual Waveform') ||
          prefs.waveChannel1 == 'Mid' ||
          prefs.waveChannel2 == 'Side') {
        midCol = _colorFrom128Bands(stats.visualizerBandsMid, baseSlice.midPeak);
        sideCol = Color.lerp(
          const Color(0xFF3673F1),
          _colorFrom128Bands(stats.visualizerBandsSide, baseSlice.sidePeak),
          0.45,
        );
      }

      // Trailing peak-history silhouette (Off / Fast / Slow)
      final double histDecay = switch (prefs.waveHistoryMode) {
        'Fast' => math.pow(10.0, -(20.0 * dt) / 20.0).toDouble(),
        'Slow' => math.pow(10.0, -(6.0 * dt) / 20.0).toDouble(),
        _ => 0.0,
      };
      if (histDecay > 0.0) {
        _waveHistL = math.max(baseSlice.peakL, _waveHistL * histDecay);
        _waveHistR = math.max(baseSlice.peakR, _waveHistR * histDecay);
        _waveHistMid = math.max(baseSlice.midPeak, _waveHistMid * histDecay);
        _waveHistSide = math.max(baseSlice.sidePeak, _waveHistSide * histDecay);
      } else {
        _waveHistL = baseSlice.peakL;
        _waveHistR = baseSlice.peakR;
        _waveHistMid = baseSlice.midPeak;
        _waveHistSide = baseSlice.sidePeak;
      }

      waveHistory.add(
        WaveSlice(
          peakL: baseSlice.peakL,
          peakR: baseSlice.peakR,
          rmsL: baseSlice.rmsL,
          rmsR: baseSlice.rmsR,
          eLow: baseSlice.eLow,
          eMid: baseSlice.eMid,
          eHigh: baseSlice.eHigh,
          midPeak: baseSlice.midPeak,
          sidePeak: baseSlice.sidePeak,
          midRms: baseSlice.midRms,
          sideRms: baseSlice.sideRms,
          midColor: midCol,
          sideColor: sideCol,
          timestampMs: nowMs,
          histPeakL: _waveHistL,
          histPeakR: _waveHistR,
          histMid: _waveHistMid,
          histSide: _waveHistSide,
        ),
      );
      if (waveHistory.length > maxWaveSlices) {
        waveHistory.removeAt(0);
      }
    }

    // Stereometer 4-frame phosphor trail (NaN-sanitized + Display Trim)
    if (needStereo) {
      stereoTrail.add(
        StereoTrailFrame(
          fullL: _sanitizeList(stats.stereoL, trimGain),
          fullR: _sanitizeList(stats.stereoR, trimGain),
          lowL: _sanitizeList(stats.stereoLowL, trimGain),
          lowR: _sanitizeList(stats.stereoLowR, trimGain),
          midL: _sanitizeList(stats.stereoMidL, trimGain),
          midR: _sanitizeList(stats.stereoMidR, trimGain),
          highL: _sanitizeList(stats.stereoHighL, trimGain),
          highR: _sanitizeList(stats.stereoHighR, trimGain),
          eLow: _safePos(stats.energyLow),
          eMid: _safePos(stats.energyMid),
          eHigh: _safePos(stats.energyHigh),
        ),
      );
      if (stereoTrail.length > maxStereoTrail) {
        stereoTrail.removeAt(0);
      }
    }

    // Pitch-triggered Oscilloscope samples (reused Float32List)
    if (needOsc) {
      final rawL = stats.waveformL.isNotEmpty ? stats.waveformL : stats.stereoL;
      final rawR = stats.waveformR.isNotEmpty ? stats.waveformR : stats.stereoR;
      if (oscBufL.length != rawL.length) oscBufL = Float32List(rawL.length);
      if (oscBufR.length != rawR.length) oscBufR = Float32List(rawR.length);
      for (int i = 0; i < rawL.length; i++) {
        oscBufL[i] = _safeSample(rawL[i] * trimGain);
      }
      for (int i = 0; i < rawR.length; i++) {
        oscBufR[i] = _safeSample(rawR[i] * trimGain);
      }
    }
  }
}
