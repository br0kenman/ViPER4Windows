import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/services/studio_meter_native_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/visualizer_painters.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

/// Single-flight GPU-backed 128-bin vertical waterfall spectrogram texture controller.
///
/// Shifts a preallocated 32 KB `Uint8List` (`128 × 64 × 4` RGBA8888) upward in-place
/// via `setRange` (< 15 µs) and uploads at most one async `ui.decodeImageFromPixels`
/// at a time, deterministically disposing superseded textures and discarding late
/// callbacks after [dispose] to guarantee zero Skia texture leaks.
class SpectrogramTextureController {
  static const int widthBins = 128;
  static const int heightRows = 64;
  static const int _rowBytes = widthBins * 4;

  final Uint8List _pixels = Uint8List(widthBins * heightRows * 4);
  final Uint8List _uploadPixels = Uint8List(widthBins * heightRows * 4);
  ui.Image? _image;
  String _palette = 'Ultraviolet Magma';
  bool _uploadInFlight = false;
  bool _dirty = false;
  bool _disposed = false;
  int _generation = 0;
  VoidCallback? onImageReady;

  SpectrogramTextureController({this.onImageReady}) {
    _fillBackground();
  }

  ui.Image? get image => _image;
  bool get isDisposed => _disposed;
  bool get uploadInFlight => _uploadInFlight;

  void _fillBackground() {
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

  void setPalette(String palette) {
    if (_palette == palette) return;
    _palette = palette;
    clear();
  }

  void clear() {
    if (_disposed) return;
    _generation++;
    _fillBackground();
    _image?.dispose();
    _image = null;
    _dirty = false;
  }

  final Float32List _modeScratch = Float32List(widthBins);

  /// Pushes one 128-band FFT frame at the bottom row and scrolls all existing
  /// rows upward by 1 pixel (`dy < 0`, matching vertical waterfall acoustics).
  void pushBands(
    List<double> bands, {
    double tiltDbPerOct = 2.5,
    String scale = 'Logarithmic',
    String mode = 'Sharp',
    double sampleRate = 48000.0,
  }) {
    if (_disposed || bands.isEmpty) return;

    // Shift rows [1..heightRows-1] up to [0..heightRows-2] in-place (< 15 µs)
    _pixels.setRange(0, (heightRows - 1) * _rowBytes, _pixels, _rowBytes);

    SpectrogramPainter.applySpectrogramMode(bands, _modeScratch, mode);
    final double nyquist =
        math.min(20000.0, (sampleRate >= 8000 ? sampleRate : 48000.0) * 0.5);
    final remap = SpectrogramPainter.scaleRemapLut(scale, widthBins, nyquist);
    final lut = VizMath.spectrogramRgbaBytesLut(_palette);
    final int bottomRowOffset = (heightRows - 1) * _rowBytes;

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
      final int lo = lutIdx * 4;
      final int dst = bottomRowOffset + x * 4;
      _pixels[dst] = lut[lo];
      _pixels[dst + 1] = lut[lo + 1];
      _pixels[dst + 2] = lut[lo + 2];
      _pixels[dst + 3] = 255;
    }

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
    // Copy into reusable upload buffer so subsequent pushBands() mutations never
    // tear an active decode and zero per-frame 32 KB heap allocations occur.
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
        old?.dispose();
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
    _image?.dispose();
    _image = null;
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
      spectrumSlopeLine: true,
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

/// Shared allocation-lean 60fps metering state machine gated by active panes.
class MeterIngestController {
  static const int maxWaveSlices = 220;
  static const int maxSpecFallbackRows = 56;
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
  double _vuVelL = 0.0;
  double _vuVelR = 0.0;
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

  static List<double> _sanitizeList(List<double> src) {
    if (src.isEmpty) return const <double>[];
    final out = Float32List(src.length);
    for (int i = 0; i < src.length; i++) {
      out[i] = _safeSample(src[i]);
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
    _vuVelL = 0.0;
    _vuVelR = 0.0;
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
  }) {
    if (identical(stats, _lastStats) && active == _lastActive) return;
    _lastStats = stats;
    _lastActive = active;

    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final double dt = _lastMs == 0
        ? 0.016
        : ((nowMs - _lastMs) / 1000.0).clamp(0.008, 0.10);
    _lastMs = nowMs;

    if (!active) {
      resetAll();
      specTex?.clear();
      return;
    }
    if (paused) return;

    frameSeq++;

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
      final bandsMain = stats.visualizerBands;
      final bandsSide = stats.visualizerBandsSide.length >= 128
          ? stats.visualizerBandsSide
          : stats.visualizerBandsR;
      final bandsPeak = stats.visualizerPeaks;
      final double relFactor = math.pow(10.0, -(54.0 * dt) / 20.0).toDouble();
      final double peakRel = math.pow(10.0, -(26.0 * dt) / 20.0).toDouble();

      double maxBand = 0.0;
      int maxIdx = 0;

      for (int i = 0; i < 128; i++) {
        final raw = i < bandsMain.length ? _safePos(bandsMain[i]) : 0.0;
        final cur = smoothBands[i];
        final next = raw >= cur ? raw : math.max(raw, cur * relFactor);
        smoothBands[i] = next < 1e-5 ? 0.0 : next;

        final pkRaw = i < bandsPeak.length ? _safePos(bandsPeak[i]) : raw;
        final pkCur = smoothPeaks[i];
        final pkNext = pkRaw >= pkCur ? pkRaw : math.max(pkRaw, pkCur * peakRel);
        smoothPeaks[i] = pkNext < 1e-5 ? 0.0 : pkNext;

        if (preset.spectrumPeakVeil) {
          // Veil layer tracks fast peak-hold above smooth main fill (Scenes 4 & 5)
          smoothSecondary[i] = math.max(smoothPeaks[i], smoothBands[i]);
        } else {
          final secRaw = i < bandsSide.length ? _safePos(bandsSide[i]) : 0.0;
          final secCur = smoothSecondary[i];
          final secNext = secRaw >= secCur
              ? secRaw
              : math.max(secRaw, secCur * relFactor);
          smoothSecondary[i] = secNext < 1e-5 ? 0.0 : secNext;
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
        peakNormX = SpectrumPainter.freqToNormX(hz, prefs.spectrumFftScale, nyquist);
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
          sampleRate: sampleRate,
        );
        // Compact synchronous fallback row (used on frame 0 / widget tests before decode callback)
        final row = Float32List(128);
        SpectrogramPainter.applySpectrogramMode(smoothBands, row, prefs.vizSpectrogramMode);
        specFallbackHistory.add(row);
        if (specFallbackHistory.length > maxSpecFallbackRows) {
          specFallbackHistory.removeAt(0);
        }
      }
    }

    // Peak / RMS / LUFS / Calibrated VU Needle physics
    if (needPeakVu) {
      peakL = _safePos(stats.outputPeakL);
      peakR = _safePos(stats.outputPeakR);
      rmsL = _safePos(stats.outputRmsL);
      rmsR = _safePos(stats.outputRmsR);
      final double pkDbL = VizMath.ampToDb(peakL, floorDb: -96.0) + prefs.vuCalDb;
      final double pkDbR = VizMath.ampToDb(peakR, floorDb: -96.0) + prefs.vuCalDb;
      clipL = pkDbL >= prefs.vuClipThresholdDb;
      clipR = pkDbR >= prefs.vuClipThresholdDb;
      peakWarnL = pkDbL >= prefs.vuPeakThresholdDb;
      peakWarnR = pkDbR >= prefs.vuPeakThresholdDb;

      final double holdDecay = math.pow(10.0, -(18.0 * dt) / 20.0).toDouble();
      holdL = peakL >= holdL ? peakL : math.max(peakL, holdL * holdDecay);
      holdR = peakR >= holdR ? peakR : math.max(peakR, holdR * holdDecay);

      final double stLufs = stats.lufsShortTerm.isFinite ? stats.lufsShortTerm : -70.0;
      final double mLufs = stats.lufsMomentary.isFinite ? stats.lufsMomentary : -70.0;
      shortTermLufs = stLufs;
      momentaryLufs = mLufs;
      lufsDb = stLufs > -68.5 ? stLufs : mLufs;

      // True linear power-domain RMS integration (0.3s Fast, 1.0s Slow)
      final double instPower = (rmsL * rmsL + rmsR * rmsR) * 0.5;
      final double alphaFast = (1.0 - math.exp(-dt / 0.30)).clamp(0.01, 1.0);
      final double alphaSlow = (1.0 - math.exp(-dt / 1.00)).clamp(0.005, 1.0);
      _rmsFastPower += (instPower - _rmsFastPower) * alphaFast;
      _rmsSlowPower += (instPower - _rmsSlowPower) * alphaSlow;
      final double rmsFastDb =
          _rmsFastPower > 1e-10 ? (10.0 * math.log(_rmsFastPower) / math.ln10) : -70.0;
      final double rmsSlowDb =
          _rmsSlowPower > 1e-10 ? (10.0 * math.log(_rmsSlowPower) / math.ln10) : -70.0;
      loudnessCurrentDb = switch (prefs.vizLoudnessMode) {
        'LUFS: Short-Term' => stLufs,
        'RMS: Fast' => rmsFastDb,
        'RMS: Slow' => rmsSlowDb,
        _ => mLufs,
      };
      loudnessHistory.add(loudnessCurrentDb);
      if (loudnessHistory.length > 96) {
        loudnessHistory.removeAt(0);
      }

      // Calibrated VU spring-damper (+14.0 dB reference + user vuCalDb)
      final double targetL = (VizMath.ampToDb(_safePos(stats.outputVuL), floorDb: -36.0) +
              14.0 +
              prefs.vuCalDb)
          .clamp(-20.0, 3.0);
      final double targetR = (VizMath.ampToDb(_safePos(stats.outputVuR), floorDb: -36.0) +
              14.0 +
              prefs.vuCalDb)
          .clamp(-20.0, 3.0);
      const double omega = 13.5;
      const double zeta = 0.86;
      _vuVelL += (omega * omega * (targetL - needleDbL) - 2 * zeta * omega * _vuVelL) * dt;
      _vuVelR += (omega * omega * (targetR - needleDbR) - 2 * zeta * omega * _vuVelR) * dt;
      needleDbL = (needleDbL + _vuVelL * dt).clamp(-20.0, 3.0);
      needleDbR = (needleDbR + _vuVelR * dt).clamp(-20.0, 3.0);
    }

    // 60fps Scrolling Waveform & True Correlation-Weighted Mid/Side Dual-Lane
    if (needWave) {
      final baseSlice = WaveSlice.fromStats(stats);
      Color? midCol = baseSlice.midColor;
      Color? sideCol = baseSlice.sideColor;
      if (activePanes.contains('Dual Waveform')) {
        midCol = _colorFrom128Bands(stats.visualizerBandsMid, baseSlice.midPeak);
        sideCol = Color.lerp(
          const Color(0xFF3673F1),
          _colorFrom128Bands(stats.visualizerBandsSide, baseSlice.sidePeak),
          0.45,
        );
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
        ),
      );
      if (waveHistory.length > maxWaveSlices) {
        waveHistory.removeAt(0);
      }
    }

    // Stereometer 4-frame phosphor trail (NaN-sanitized)
    if (needStereo) {
      stereoTrail.add(
        StereoTrailFrame(
          fullL: _sanitizeList(stats.stereoL),
          fullR: _sanitizeList(stats.stereoR),
          lowL: _sanitizeList(stats.stereoLowL),
          lowR: _sanitizeList(stats.stereoLowR),
          midL: _sanitizeList(stats.stereoMidL),
          midR: _sanitizeList(stats.stereoMidR),
          highL: _sanitizeList(stats.stereoHighL),
          highR: _sanitizeList(stats.stereoHighR),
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
        oscBufL[i] = _safeSample(rawL[i]);
      }
      for (int i = 0; i < rawR.length; i++) {
        oscBufR[i] = _safeSample(rawR[i]);
      }
    }
  }
}

/// Multi-Panel Modular Horizontal Audio Meter Bar with 5 Studio Presets.
///
/// Designed for both the bottom [VisualizerBar] (`vizMode = 13`) and the
/// always-on-top [CompactMeterDockShell] (`tab = 9`), scaling edge-to-edge
/// across `464×110` to `1920×248` with zero overflow at 100%–150% DPI.
class ModularMeterBar extends StatefulWidget {
  final bool showPresetChip;

  const ModularMeterBar({super.key, this.showPresetChip = false});

  @override
  State<ModularMeterBar> createState() => _ModularMeterBarState();
}

class _ModularMeterBarState extends State<ModularMeterBar> {
  final VisualizerPrefs _prefs = VisualizerPrefs.instance;
  final StudioMeterNativeService _native = StudioMeterNativeService.instance;
  final MeterIngestController _ingest = MeterIngestController();
  late final SpectrogramTextureController _specTex;
  final List<FlyoutController> _paneFlyouts = List.generate(
    5,
    (_) => FlyoutController(),
  );

  @override
  void initState() {
    super.initState();
    _specTex = SpectrogramTextureController(
      onImageReady: () {
        if (mounted) setState(() {});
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
    final preset = ModularPresetSpec.byIndex(_prefs.vizMeterBarPreset);
    _specTex.setPalette(preset.spectrogramPalette);
    setState(() {});
  }

  void _cyclePreset() {
    final next = (_prefs.vizMeterBarPreset + 1) % ModularPresetSpec.presets.length;
    _prefs.update(() {
      _prefs.vizMeterBarPreset = next;
      _prefs.vizMeterBarPanes = null;
    });
  }

  void _openPaneMenu(int slotIndex, List<String> currentPanes, ModularPresetSpec preset) {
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
                          borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                          onPressed: () {
                            final updated = List<String>.of(currentPanes);
                            updated[slotIndex] = paneType;
                            _prefs.update(() => _prefs.vizMeterBarPanes = updated);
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
                  _prefs.update(() => _prefs.vizMeterBarPanes = null);
                  Navigator.of(ctx).pop();
                },
                builder: (context, hovered, pressed, focused) {
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: hovered
                          ? AppColors.surfaceHover
                          : AppColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(2.5),
                      border: Border.all(
                        color: focused
                            ? AppColors.accent
                            : (hovered ? AppColors.hairlineHover : AppColors.hairline),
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

  static int _defaultFlexForPane(String paneType) {
    return switch (paneType) {
      'Spectrum' => 36,
      'Waveform' || 'Dual Waveform' => 42,
      'Spectrogram' => 42,
      'VU Needle' => 19,
      'Stereometer' => 15,
      'Peak + RMS' || 'Loudness' => 13,
      'Oscilloscope' => 15,
      _ => 20,
    };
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
    final List<String> panes = (_prefs.vizMeterBarPanes != null &&
            _prefs.vizMeterBarPanes!.length >= 2)
        ? _prefs.vizMeterBarPanes!
        : preset.panes;
    final bool usingDefaultPanes = _prefs.vizMeterBarPanes == null;
    final Set<String> activePaneSet = panes.toSet();
    final double sampleRate = sr >= 8000 ? sr.toDouble() : 48000.0;
    _specTex.setPalette(preset.spectrogramPalette);

    return LayoutBuilder(
      builder: (context, constraints) {
        // Guard transient 16 ms collapse/expand animation heights -> zero RenderFlex overflow
        if (constraints.maxHeight < 28.0 || constraints.maxWidth < 60.0) {
          return Container(color: preset.background);
        }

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
                      for (int i = 0; i < panes.length; i++) ...[
                        if (i > 0)
                          Container(width: 1.0, color: preset.dividerColor),
                        Expanded(
                          flex: usingDefaultPanes && i < preset.flexWeights.length
                              ? preset.flexWeights[i]
                              : _defaultFlexForPane(panes[i]),
                          child: FlyoutTarget(
                            controller: _paneFlyouts[i.clamp(0, _paneFlyouts.length - 1)],
                            child: GestureDetector(
                              key: ValueKey('modular_pane_$i'),
                              behavior: HitTestBehavior.opaque,
                              onSecondaryTap: () => _openPaneMenu(i, panes, preset),
                              child: RepaintBoundary(
                                child: _buildPane(
                                  paneType: panes[i],
                                  preset: preset,
                                  stats: stats,
                                  sampleRate: sampleRate,
                                ),
                              ),
                            ),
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
                      tooltip: 'Meter Bar Preset (${preset.name}). Click to cycle',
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
            displayMode: preset.stereoDisplayMode,
            colorMode: preset.stereoColorMode,
            correlationMode: 'Single-Band',
            staticColor: preset.stereoStaticColor,
            corrOverall: stats.corrOverall.isFinite ? stats.corrOverall : 0.0,
            corrLow: stats.corrLow.isFinite ? stats.corrLow : 0.0,
            corrMid: stats.corrMid.isFinite ? stats.corrMid : 0.0,
            corrHigh: stats.corrHigh.isFinite ? stats.corrHigh : 0.0,
            showCorrelation: false,
            compact: true,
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
            lufsDb: _ingest.lufsDb,
            showLufsInPill: preset.peakShowLufs,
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
            colorTheme: 'Frost Ice',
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
        return CustomPaint(
          painter: SpectrumPainter(
            bands: _ingest.smoothBands,
            peaks: _ingest.smoothPeaks,
            secondaryBands: _ingest.smoothSecondary,
            targetCurve: _native.targetCurve,
            style: 'Precision Fill',
            colorMode: preset.spectrumColorMode,
            staticColor: preset.spectrumStaticColor,
            drawingMode: 0,
            fftSize: _prefs.spectrumFftSize,
            fftScale: _prefs.spectrumFftScale,
            showPeakHud: preset.spectrumInlineHud,
            showPeakHold: false,
            sampleRate: sampleRate,
            peakFreqHz: _ingest.peakFreqHz,
            peakDb: _ingest.peakDb,
            peakNormX: _ingest.peakNormX,
            peakNote: _ingest.peakNote,
            hasActivePeak: _ingest.hasActivePeak,
            compact: true,
            showSlopeLine: preset.spectrumSlopeLine,
            inlineHud: preset.spectrumInlineHud,
            inlineHudText: _ingest.inlineHudText,
            frameSeq: _ingest.frameSeq,
          ),
          size: Size.infinite,
        );
      case 'Spectrogram':
        return CustomPaint(
          painter: SpectrogramPainter(
            history: _ingest.specFallbackHistory,
            maxHistory: MeterIngestController.maxSpecFallbackRows,
            palette: preset.spectrogramPalette,
            scale: _prefs.vizSpectrogramScale,
            mode: _prefs.vizSpectrogramMode,
            orientation: 'Vertical',
            loopMode: 'Scrolling',
            sweepIndex: 0,
            leftToRight: leftToRight,
            tiltDbPerOct: _prefs.vizSpectrogramTilt,
            showFreqOverlay: false,
            showPianoOverlay: false,
            sampleRate: sampleRate,
            waterfallImage: _specTex.image,
            verticalScrollUp: true,
            compact: true,
            frameSeq: _ingest.frameSeq,
          ),
          size: Size.infinite,
        );
      case 'Dual Waveform':
        return CustomPaint(
          painter: WaveformPainter(
            history: _ingest.waveHistory,
            maxSlices: MeterIngestController.maxWaveSlices,
            style: 'Dual-Lane Spectral',
            colorMode: 'Multi-Band',
            staticColor: preset.oscColor,
            channel: 'Mid / Side',
            showPeakHistory: true,
            leftToRight: leftToRight,
            compact: true,
            frameSeq: _ingest.frameSeq,
          ),
          size: Size.infinite,
        );
      case 'Waveform':
        return CustomPaint(
          painter: WaveformPainter(
            history: _ingest.waveHistory,
            maxSlices: MeterIngestController.maxWaveSlices,
            style: preset.waveStyle == 'Dual-Lane Spectral'
                ? 'Spectral RGB'
                : preset.waveStyle,
            colorMode: 'Multi-Band',
            staticColor: preset.oscColor,
            channel: 'Left / Right',
            showPeakHistory: true,
            leftToRight: leftToRight,
            compact: true,
            frameSeq: _ingest.frameSeq,
          ),
          size: Size.infinite,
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
