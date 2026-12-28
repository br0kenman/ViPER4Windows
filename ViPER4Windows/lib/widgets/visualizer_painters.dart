import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui show Image, PointMode;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/utils/db_format.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

/// Zero-leak TextPainter cache & ephemeral renderer for 30 fps CustomPainters.
/// Prevents native Skia Paragraph heap growth (fixes 200 -> 530 MB RAM climb!).
class _VizText {
  static final Map<String, TextPainter> _staticCache = {};
  static const int _maxStaticEntries = 192;

  static TextPainter cached(String text, TextStyle style) {
    final key =
        '$text|${style.fontSize}|${style.fontWeight?.value}|${style.color?.toARGB32()}|${style.fontFamily}';
    final existing = _staticCache[key];
    if (existing != null) return existing;
    if (_staticCache.length >= _maxStaticEntries) {
      for (final tp in _staticCache.values) {
        tp.dispose();
      }
      _staticCache.clear();
    }
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    _staticCache[key] = tp;
    return tp;
  }

  static void drawDynamic(
    Canvas canvas,
    String text,
    TextStyle style,
    Offset Function(TextPainter tp) offsetOf,
  ) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    try {
      tp.paint(canvas, offsetOf(tp));
    } finally {
      tp.dispose();
    }
  }
}

/// Rolling stereo waveform slice preserving both amplitude and 3-band energy
/// balance so historical slices keep their authentic DJ/Heat colors as they scroll.
class WaveSlice {
  final double peakL;
  final double peakR;
  final double rmsL;
  final double rmsR;
  final double eLow;
  final double eMid;
  final double eHigh;
  final double midPeak;
  final double sidePeak;
  final double midRms;
  final double sideRms;
  final Color? midColor;
  final Color? sideColor;
  final int timestampMs;
  final double histPeakL;
  final double histPeakR;
  final double histMid;
  final double histSide;

  const WaveSlice({
    required this.peakL,
    required this.peakR,
    required this.rmsL,
    required this.rmsR,
    required this.eLow,
    required this.eMid,
    required this.eHigh,
    this.midPeak = 0.0,
    this.sidePeak = 0.0,
    this.midRms = 0.0,
    this.sideRms = 0.0,
    this.midColor,
    this.sideColor,
    this.timestampMs = 0,
    this.histPeakL = 0.0,
    this.histPeakR = 0.0,
    this.histMid = 0.0,
    this.histSide = 0.0,
  });

  /// Builds a fully-populated [WaveSlice] directly from [SharedStats] with
  /// true correlation-weighted Mid/Side peak & RMS (preventing false anti-phase
  /// Mid inflation) and pink-weighted Mid/Side spectral RGB colors.
  factory WaveSlice.fromStats(
    SharedStats stats, {
    double trimGain = 1.0,
    int timestampMs = 0,
  }) {
    double safePos(double v) => (v.isFinite && v > 0.0) ? v : 0.0;
    double safeSample(double v) => v.isFinite ? v.clamp(-2.0, 2.0) : 0.0;

    final pkL = (safePos(stats.outputPeakL) * trimGain).clamp(0.0, 1.0);
    final pkR = (safePos(stats.outputPeakR) * trimGain).clamp(0.0, 1.0);
    final rmL = (safePos(stats.outputRmsL) * trimGain).clamp(0.0, 1.0);
    final rmR = (safePos(stats.outputRmsR) * trimGain).clamp(0.0, 1.0);
    final eL = safePos(stats.energyLow);
    final eM = safePos(stats.energyMid);
    final eH = safePos(stats.energyHigh);

    double mPk = 0.0;
    double sPk = 0.0;
    double mSq = 0.0;
    double sSq = 0.0;
    final int sLen = math.min(stats.stereoL.length, stats.stereoR.length);
    if (sLen > 0) {
      for (int i = 0; i < sLen; i++) {
        final l = safeSample(stats.stereoL[i]) * trimGain;
        final r = safeSample(stats.stereoR[i]) * trimGain;
        final m = (l + r) * 0.5;
        final s = (l - r) * 0.5;
        final ma = m.abs();
        final sa = s.abs();
        if (ma > mPk) mPk = ma;
        if (sa > sPk) sPk = sa;
        mSq += m * m;
        sSq += s * s;
      }
      mSq = math.sqrt(mSq / sLen);
      sSq = math.sqrt(sSq / sLen);
    }
    final double corr =
        stats.corrOverall.isFinite ? stats.corrOverall.clamp(-1.0, 1.0) : 0.0;
    final double envMax = math.max(pkL, pkR);
    final double corrMid =
        envMax * math.sqrt(((1.0 + corr) * 0.5).clamp(0.0, 1.0));
    final double corrSide =
        envMax * math.sqrt(((1.0 - corr) * 0.5).clamp(0.0, 1.0));
    final double finalMidPk = math.max(mPk, corrMid * 0.85).clamp(0.0, 1.0);
    final double finalSidePk = math.max(sPk, corrSide * 0.85).clamp(0.0, 1.0);

    Color? midCol;
    Color? sideCol;
    if (stats.visualizerBandsMid.length >= 128 &&
        stats.visualizerBandsSide.length >= 128) {
      double mLow = 0, mMid = 0, mHigh = 0;
      double sLow = 0, sMid = 0, sHigh = 0;
      for (int i = 0; i < 42; i++) {
        mLow += safePos(stats.visualizerBandsMid[i]);
        sLow += safePos(stats.visualizerBandsSide[i]);
      }
      for (int i = 42; i < 86; i++) {
        mMid += safePos(stats.visualizerBandsMid[i]);
        sMid += safePos(stats.visualizerBandsSide[i]);
      }
      for (int i = 86; i < 128; i++) {
        mHigh += safePos(stats.visualizerBandsMid[i]);
        sHigh += safePos(stats.visualizerBandsSide[i]);
      }
      midCol = WaveformPainter.spectralRgbFromBands(mLow, mMid, mHigh, finalMidPk);
      sideCol = WaveformPainter.spectralRgbFromBands(sLow, sMid, sHigh, finalSidePk);
    }

    return WaveSlice(
      peakL: pkL,
      peakR: pkR,
      rmsL: rmL,
      rmsR: rmR,
      eLow: eL,
      eMid: eM,
      eHigh: eH,
      midPeak: finalMidPk,
      sidePeak: finalSidePk,
      midRms: mSq.clamp(0.0, 1.0),
      sideRms: sSq.clamp(0.0, 1.0),
      midColor: midCol,
      sideColor: sideCol,
      timestampMs: timestampMs,
    );
  }
}

/// One stereometer phosphor frame stored in the short 4-frame persistence buffer.
class StereoTrailFrame {
  final List<double> fullL;
  final List<double> fullR;
  final List<double> lowL;
  final List<double> lowR;
  final List<double> midL;
  final List<double> midR;
  final List<double> highL;
  final List<double> highR;
  final double eLow;
  final double eMid;
  final double eHigh;

  const StereoTrailFrame({
    required this.fullL,
    required this.fullR,
    required this.lowL,
    required this.lowR,
    required this.midL,
    required this.midR,
    required this.highL,
    required this.highR,
    required this.eLow,
    required this.eMid,
    required this.eHigh,
  });
}

// 1. SPECTRUM ANALYZER PAINTER (Tasks #8, #9, #10, #11, #12, #16)

class SpectrumPainter extends CustomPainter {
  final List<double> bands; // 128 smoothed log bands (linear magnitude)
  final List<double> peaks; // 128 peak-hold bands
  final List<double>? secondaryBands; // Optional secondary/Side/peak-veil layer
  final List<double>? targetCurve;
  final String style; // Precision Fill | Solid Bars | LED Bars | Smooth Line | Mirror Bars | Color Bars | Both
  final String colorMode; // Static HEX | Frost Ice | Spectrum Gradient | Rainbow (20Hz-20kHz) | Sunset Coral | Ocean Ice | Slate Frost
  final Color staticColor; // Default #FFFFFF
  final int drawingMode; // 0: Curve/Fill, 1: Bars, 2: Both
  final int fftSize;
  final String fftScale; // Logarithmic | Mel | Linear
  final bool showPeakHud;
  final bool showPeakHold;
  final double sampleRate;
  final double peakFreqHz;
  final double peakDb;
  final double peakNormX;
  final String peakNote;
  final bool hasActivePeak;
  final bool compact; // Edge-to-edge modular bar mode with top-mounted freq labels
  final bool showSlopeLine; // Optional calibrated reference slope guide
  final double slopeDbPerOct;
  final bool inlineHud; // Floating translucent dB | Hz | Note +Cents box inside plot
  final String? inlineHudText;
  final double tiltDbPerOct; // Real spectral tilt around 1 kHz pivot (-6..+6 dB/oct)
  final double minDb; // Dynamic vertical bottom dB (default -66)
  final double maxDb; // Dynamic vertical top dB (default +6)
  final String colorMap; // Active scientific Color Map for Color Bars / Both
  final String freqLinesMode; // Off | On | Bright
  final String hudMode; // Off | Dynamic | Static
  final bool thresholdEnabled;
  final double thresholdDb;
  final bool threshFollowsSlope;
  final bool showTargetCurve;
  final double targetOffsetDb;
  final double targetSpreadDb;
  final int? frameSeq;

  const SpectrumPainter({
    required this.bands,
    required this.peaks,
    this.secondaryBands,
    required this.targetCurve,
    required this.style,
    required this.colorMode,
    required this.staticColor,
    required this.drawingMode,
    required this.fftSize,
    required this.fftScale,
    required this.showPeakHud,
    required this.showPeakHold,
    required this.sampleRate,
    required this.peakFreqHz,
    required this.peakDb,
    required this.peakNormX,
    required this.peakNote,
    required this.hasActivePeak,
    this.compact = false,
    this.showSlopeLine = false,
    this.slopeDbPerOct = 3.0,
    this.inlineHud = false,
    this.inlineHudText,
    this.tiltDbPerOct = 0.0,
    this.minDb = _defaultMinDb,
    this.maxDb = _defaultMaxDb,
    this.colorMap = 'Ultraviolet Magma',
    this.freqLinesMode = 'On',
    this.hudMode = 'Dynamic',
    this.thresholdEnabled = false,
    this.thresholdDb = -24.0,
    this.threshFollowsSlope = false,
    this.showTargetCurve = true,
    this.targetOffsetDb = 0.0,
    this.targetSpreadDb = 0.0,
    this.frameSeq,
  });

  static const double _defaultMaxDb = 6.0;
  static const double _defaultMinDb = -66.0;

  double get _effMinDb => minDb.isFinite ? minDb : _defaultMinDb;
  double get _effMaxDb =>
      (maxDb.isFinite && maxDb > _effMinDb + 12.0) ? maxDb : (_effMinDb + 72.0);
  double get _effDbSpan => math.max(12.0, _effMaxDb - _effMinDb);

  static double dbToY(
    double db,
    double top,
    double height, {
    double minDb = _defaultMinDb,
    double maxDb = _defaultMaxDb,
  }) {
    final span = math.max(12.0, maxDb - minDb);
    final norm = ((maxDb - db) / span).clamp(0.0, 1.0);
    return top + norm * height;
  }

  double _dbToY(double db, double top, double height) =>
      dbToY(db, top, height, minDb: _effMinDb, maxDb: _effMaxDb);

  double _tiltAt(double freqHz) {
    if (tiltDbPerOct.abs() < 1e-4) return 0.0;
    return tiltDbPerOct * (math.log(freqHz.clamp(20.0, 20000.0) / 1000.0) / math.ln2);
  }

  static double freqToNormX(double freq, String scale, double nyquist) {
    final f = freq.clamp(20.0, nyquist);
    if (scale == 'Linear') {
      return ((f - 20.0) / math.max(1.0, nyquist - 20.0)).clamp(0.0, 1.0);
    }
    if (scale == 'Mel') {
      final melMin = 2595.0 * math.log(1.0 + 20.0 / 700.0) / math.ln10;
      final melMax = 2595.0 * math.log(1.0 + nyquist / 700.0) / math.ln10;
      final melF = 2595.0 * math.log(1.0 + f / 700.0) / math.ln10;
      return ((melF - melMin) / math.max(1.0, melMax - melMin)).clamp(0.0, 1.0);
    }
    // Logarithmic (default)
    return (math.log(f / 20.0) / math.log(nyquist / 20.0)).clamp(0.0, 1.0);
  }

  static double normXToFreq(double t, String scale, double nyquist) {
    final x = t.clamp(0.0, 1.0);
    if (scale == 'Linear') return 20.0 + x * (nyquist - 20.0);
    if (scale == 'Mel') {
      final melMin = 2595.0 * math.log(1.0 + 20.0 / 700.0) / math.ln10;
      final melMax = 2595.0 * math.log(1.0 + nyquist / 700.0) / math.ln10;
      final mel = melMin + x * (melMax - melMin);
      return 700.0 * (math.pow(10.0, mel / 2595.0) - 1.0);
    }
    return 20.0 * math.pow(nyquist / 20.0, x).toDouble();
  }

  /// Sample the 128 log-spaced C++ visualizer bands at an arbitrary frequency
  /// with cubic/linear interpolation so 1024..16384 FFT modes scale cleanly
  /// across the FULL 20 Hz - 20 kHz range without ever wrapping at 100 Hz.
  static double _sampleBandsAtFreq(List<double> src, double freqHz, double nyquist) {
    if (src.isEmpty) return 0.0;
    final logRatio =
        (math.log(freqHz.clamp(20.0, nyquist) / 20.0) / math.log(nyquist / 20.0))
            .clamp(0.0, 1.0);
    final pos = logRatio * (src.length - 1);
    final i0 = pos.floor().clamp(0, src.length - 1);
    final i1 = (i0 + 1).clamp(0, src.length - 1);
    final frac = pos - i0;
    return src[i0] * (1.0 - frac) + src[i1] * frac;
  }

  Color _colorAt(double normX, double normHeight) {
    switch (colorMode) {
      case 'Rainbow (20Hz-20kHz)':
        return VizMath.spectrumRainbowColor(
          normX,
          saturation: 0.90,
          lightness: 0.44 + normHeight * 0.22,
        );
      case 'Frost Ice':
        return Color.lerp(
          const Color(0xFF4C7FA8),
          const Color(0xFFE6F4FF),
          normHeight.clamp(0.0, 1.0),
        )!;
      case 'Ultraviolet Magma':
        final lut = VizMath.spectrogramColorLut('Ultraviolet Magma');
        return lut[(normHeight.clamp(0.0, 1.0) * 255.0).round().clamp(0, 255)];
      case 'Sunset Coral':
        return Color.lerp(
          const Color(0xFFCE3631),
          const Color(0xFFF59375),
          normHeight.clamp(0.0, 1.0),
        )!;
      case 'Ocean Ice':
        return Color.lerp(
          const Color(0xFF0A6282),
          const Color(0xFFB1BED8),
          normHeight.clamp(0.0, 1.0),
        )!;
      case 'Slate Frost':
        return Color.lerp(
          const Color(0xFF7B8CA3),
          const Color(0xFFCFD9E6),
          normHeight.clamp(0.0, 1.0),
        )!;
      case 'Spectrum Gradient':
        return Color.lerp(
          Color.lerp(const Color(0xFF38BDF8), const Color(0xFFA78BFA), normX)!,
          const Color(0xFFFFFFFF),
          (normHeight * 0.55).clamp(0.0, 1.0),
        )!;
      case 'Static HEX':
      default:
        return staticColor;
    }
  }

  // Bounded LUT cache (<= 16 entries) + reusable scratch buffers eliminate
  // 1,440 pow/log calls and 3 List allocations per SpectrumPainter frame.
  static final Map<String, ({Int16List i0, Int16List i1, Float32List frac, Float32List octFrom1k})>
      _curveLutCache = {};
  static Float32List _curveDbScratch = Float32List(256);
  static Float32List _peakDbScratch = Float32List(256);
  static Float32List _secDbScratch = Float32List(256);

  static ({Int16List i0, Int16List i1, Float32List frac, Float32List octFrom1k})
      _getCurveLut(String scale, double nyquist, int count) {
    final key = '$scale|${nyquist.round()}|$count';
    final cached = _curveLutCache[key];
    if (cached != null) return cached;
    if (_curveLutCache.length >= 16) {
      _curveLutCache.remove(_curveLutCache.keys.first);
    }
    final i0 = Int16List(count);
    final i1 = Int16List(count);
    final frac = Float32List(count);
    final octFrom1k = Float32List(count);
    final double logDen = math.log(nyquist / 20.0);
    for (int i = 0; i < count; i++) {
      final t = count > 1 ? i / (count - 1) : 0.0;
      final freq = normXToFreq(t, scale, nyquist);
      final logPos = (math.log(freq.clamp(20.0, nyquist) / 20.0) / logDen).clamp(0.0, 1.0);
      final idxF = (logPos * 128.0 - 0.5).clamp(0.0, 127.0);
      final lo = idxF.floor().clamp(0, 127);
      final hi = math.min(127, lo + 1);
      i0[i] = lo;
      i1[i] = hi;
      frac[i] = (idxF - lo).toDouble();
      octFrom1k[i] = (math.log(freq.clamp(20.0, 24000.0) / 1000.0) / math.ln2).toDouble();
    }
    final entry = (i0: i0, i1: i1, frac: frac, octFrom1k: octFrom1k);
    _curveLutCache[key] = entry;
    return entry;
  }

  static double _sampleLutAt(List<double> src, int lo, int hi, double f) {
    if (src.isEmpty) return 0.0;
    final int maxIdx = src.length - 1;
    final double a = src[lo <= maxIdx ? lo : maxIdx];
    final double b = src[hi <= maxIdx ? hi : maxIdx];
    final double sa = (a.isFinite && a > 0.0) ? a : 0.0;
    final double sb = (b.isFinite && b > 0.0) ? b : 0.0;
    return sa + (sb - sa) * f;
  }

  @override
  void paint(Canvas canvas, Size size) {
    // 2-tier Studio Header:
    // Row 1 (0..26px): Visualizer Mode Tabs + Height/Gear controls
    // Row 2 (26..49px, full-width 20Hz-20kHz): Dedicated Live Peak Note HUD lane
    // so the Peak Note pill glides freely across 20 Hz .. 20 kHz directly above
    // the peak crest: NEVER clamped or stuck on the Visualizer mode tab names!
    const double tabRowHeight = 0.0;
    final bool effectiveShowHud = showPeakHud && hudMode != 'Off';
    final bool topLaneHud = effectiveShowHud && !inlineHud && !compact;
    final double peakLaneHeight = topLaneHud ? 22.0 : 0.0;
    final double hudHeight = tabRowHeight + peakLaneHeight;
    final double plotLeft = compact ? 0.0 : 36.0;
    final double plotRightPad = compact ? 0.0 : 8.0;
    final double plotBottomPad = compact ? 0.0 : 16.0;

    final double plotTop = compact ? 0.0 : (hudHeight + 4.0);
    final double plotRight = math.max(plotLeft + 24.0, size.width - plotRightPad);
    final double plotBottom = math.max(plotTop + 20.0, size.height - plotBottomPad);
    final double plotW = plotRight - plotLeft;
    final double plotH = plotBottom - plotTop;
    final double nyquist = math.min(20000.0, (sampleRate > 8000 ? sampleRate : 48000.0) * 0.5);

    if (topLaneHud) {
      canvas.drawLine(
        Offset(0, hudHeight),
        Offset(size.width, hudHeight),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.05)
          ..strokeWidth = 0.8,
      );
    }

    if (!compact) {
      _paintDbAxis(canvas, plotLeft, plotRight, plotTop, plotH);
    }

    _paintFreqAxis(
      canvas,
      plotLeft,
      plotW,
      plotTop,
      plotBottom,
      nyquist,
      topLabels: compact,
    );

    final int targetPts = switch (fftSize) {
      1024 => 96,
      2048 => 144,
      4096 => 192,
      8192 => 224,
      _ => 256,
    };
    final int curvePoints = targetPts.clamp(64, math.max(96, plotW.round()).clamp(96, 256));
    if (_curveDbScratch.length < curvePoints) {
      _curveDbScratch = Float32List(curvePoints);
      _peakDbScratch = Float32List(curvePoints);
      _secDbScratch = Float32List(curvePoints);
    }
    final lut = _getCurveLut(fftScale, nyquist, curvePoints);
    final List<double> curveDb = Float32List.sublistView(_curveDbScratch, 0, curvePoints);
    final List<double> peakDbArr = Float32List.sublistView(_peakDbScratch, 0, curvePoints);
    final bool hasSec = secondaryBands != null && secondaryBands!.isNotEmpty;
    final List<double>? secDb =
        hasSec ? Float32List.sublistView(_secDbScratch, 0, curvePoints) : null;
    final double floorDb = _effMinDb - 18.0;
    final bool hasTilt = tiltDbPerOct.abs() >= 1e-4;
    for (int i = 0; i < curvePoints; i++) {
      final int lo = lut.i0[i];
      final int hi = lut.i1[i];
      final double f = lut.frac[i];
      final double tilt = hasTilt ? lut.octFrom1k[i] * tiltDbPerOct : 0.0;
      curveDb[i] = VizMath.ampToDb(_sampleLutAt(bands, lo, hi, f), floorDb: floorDb) + tilt;
      peakDbArr[i] = VizMath.ampToDb(_sampleLutAt(peaks, lo, hi, f), floorDb: floorDb) + tilt;
      if (secDb != null) {
        secDb[i] = VizMath.ampToDb(_sampleLutAt(secondaryBands!, lo, hi, f), floorDb: floorDb) + tilt;
      }
    }

    canvas.save();
    canvas.clipRect(Rect.fromLTRB(plotLeft, plotTop, plotRight, plotBottom));

    final bool isColorBarsOnly = style == 'Color Bars';
    final bool isColorBarsBoth = style == 'Both';
    if (isColorBarsOnly || isColorBarsBoth) {
      _paintColorBars(
        canvas,
        plotLeft,
        plotW,
        plotTop,
        plotH,
        nyquist,
        opacity: isColorBarsOnly ? 0.94 : 0.72,
      );
    }

    if (showSlopeLine) {
      _paintSlopeGuide(canvas, plotLeft, plotW, plotTop, plotH, nyquist);
    }

    if (thresholdEnabled) {
      _paintThresholdLine(canvas, plotLeft, plotW, plotTop, plotH, nyquist);
    }

    if (showTargetCurve && targetCurve != null && targetCurve!.isNotEmpty) {
      _paintTargetCurve(canvas, plotLeft, plotW, plotTop, plotH, nyquist);
    }

    final bool isPeakVeilMode =
        colorMode == 'Sunset Coral' || colorMode == 'Ocean Ice';
    if (!isColorBarsOnly && isPeakVeilMode && secDb != null) {
      _paintSecondaryLayer(
        canvas,
        secDb,
        plotLeft,
        plotW,
        plotTop,
        plotH,
        veilFill: true,
      );
    }

    final bool isSpecializedBarStyle =
        style == 'LED Bars' || style == 'Mirror Bars';
    final bool drawBars = !compact &&
        !isColorBarsOnly &&
        !isColorBarsBoth &&
        (isSpecializedBarStyle ||
            drawingMode == 1 ||
            drawingMode == 2 ||
            (style == 'Solid Bars' && drawingMode != 0));
    final bool drawCurve = !isColorBarsOnly &&
        (isColorBarsBoth ||
            compact ||
            (!isSpecializedBarStyle &&
                (drawingMode == 0 || drawingMode == 2)));

    if (drawBars && style == 'LED Bars') {
      _paintLedBars(canvas, plotLeft, plotW, plotTop, plotH, nyquist);
    } else if (drawBars && style == 'Mirror Bars') {
      _paintMirrorBars(canvas, plotLeft, plotW, plotTop, plotH, nyquist);
    } else if (drawBars) {
      final double barAlpha = drawCurve ? 0.34 : 0.92;
      _paintSolidBars(canvas, plotLeft, plotW, plotTop, plotH, nyquist, barAlpha);
    }

    if (drawCurve) {
      _paintCurveFill(
        canvas,
        curveDb,
        plotLeft,
        plotW,
        plotTop,
        plotH,
        fillUnder: !isColorBarsBoth && style != 'Smooth Line',
      );
    }

    if (!isColorBarsOnly && !isPeakVeilMode && secDb != null) {
      _paintSecondaryLayer(
        canvas,
        secDb,
        plotLeft,
        plotW,
        plotTop,
        plotH,
        veilFill: false,
      );
    }

    if (showPeakHold && !isColorBarsOnly) {
      _paintPeakHoldLine(canvas, peakDbArr, plotLeft, plotW, plotTop, plotH);
    }

    if (topLaneHud && hasActivePeak) {
      final px = plotLeft + peakNormX.clamp(0.0, 1.0) * plotW;
      final py = _dbToY(peakDb + _tiltAt(peakFreqHz), plotTop, plotH);
      canvas.drawLine(
        Offset(px, plotTop),
        Offset(px, py),
        Paint()
          ..color = _colorAt(peakNormX, 0.9).withValues(alpha: 0.32)
          ..strokeWidth = 1.0,
      );
      canvas.drawCircle(
        Offset(px, py),
        4.5,
        Paint()..color = _colorAt(peakNormX, 1.0).withValues(alpha: 0.28),
      );
      canvas.drawCircle(
        Offset(px, py),
        2.3,
        Paint()..color = Colors.white,
      );
    }

    if (effectiveShowHud && inlineHud && hasActivePeak) {
      _paintInlinePeakHud(canvas, plotLeft, plotW, plotTop, plotH);
    }

    canvas.restore();

    if (topLaneHud && hasActivePeak) {
      _paintPeakHudPill(canvas, size, plotLeft, plotRight, hudHeight);
    }
  }

  void _paintDbAxis(
    Canvas canvas,
    double plotLeft,
    double plotRight,
    double plotTop,
    double plotH,
  ) {
    // Dynamic dB axis ticks derived from [_effMinDb, _effMaxDb], prioritizing 0 dB.
    final double step = _effDbSpan <= 42.0 ? 6.0 : (_effDbSpan <= 84.0 ? 12.0 : 18.0);
    final List<double> priorityTicks = [0.0];
    for (double d = step; d <= _effMaxDb + 0.1; d += step) {
      priorityTicks.add(d);
    }
    for (double d = -step; d >= _effMinDb - 0.1; d -= step) {
      priorityTicks.add(d);
    }
    final List<double> placedYs = [];
    const double minSpacingPx = 15.0;

    for (final db in priorityTicks) {
      if (db < _effMinDb || db > _effMaxDb) continue;
      final y = _dbToY(db, plotTop, plotH);
      if (y < plotTop + 2.0 || y > plotTop + plotH - 4.0) continue;
      bool collides = false;
      for (final existing in placedYs) {
        if ((existing - y).abs() < minSpacingPx) {
          collides = true;
          break;
        }
      }
      if (collides) continue;
      placedYs.add(y);

      final bool isZero = db == 0.0;
      canvas.drawLine(
        Offset(plotLeft, y),
        Offset(plotRight, y),
        Paint()
          ..color = isZero
              ? Colors.white.withValues(alpha: 0.22)
              : Colors.white.withValues(alpha: 0.06)
          ..strokeWidth = isZero ? 1.0 : 0.7,
      );

      final label = db > 0 ? '+${db.round()}' : '${db.round()}';
      final tp = _VizText.cached(
        label,
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 8.5,
          fontWeight: isZero ? FontWeight.w700 : FontWeight.w400,
          color: isZero
              ? Colors.white.withValues(alpha: 0.85)
              : Colors.white.withValues(alpha: 0.42),
        ),
      );
      tp.paint(canvas, Offset(plotLeft - tp.width - 5.0, y - tp.height * 0.5));
    }

    final unitTp = _VizText.cached(
      'dB',
      TextStyle(
        fontFamily: 'Consolas',
        fontSize: 7.5,
        color: Colors.white.withValues(alpha: 0.30),
      ),
    );
    unitTp.paint(canvas, Offset(4, plotTop - 1));
  }

  void _paintFreqAxis(
    Canvas canvas,
    double plotLeft,
    double plotW,
    double plotTop,
    double plotBottom,
    double nyquist, {
    bool topLabels = false,
  }) {
    final bool drawLines = freqLinesMode != 'Off';
    final bool brightLines = freqLinesMode == 'Bright';
    const List<double> freqs = [
      20,
      30,
      50,
      100,
      200,
      500,
      1000,
      2000,
      5000,
      10000,
      20000,
    ];
    final List<double> placedXs = [];
    for (final f in freqs) {
      if (f > nyquist) continue;
      final x = plotLeft + freqToNormX(f, fftScale, nyquist) * plotW;
      final bool isDecade = f == 100 || f == 1000 || f == 10000;
      if (drawLines) {
        final double lineAlpha = brightLines
            ? (isDecade ? 0.34 : 0.18)
            : (topLabels ? (isDecade ? 0.14 : 0.06) : 0.06);
        canvas.drawLine(
          Offset(x, plotTop),
          Offset(x, plotBottom),
          Paint()
            ..color = Colors.white.withValues(alpha: lineAlpha)
            ..strokeWidth = brightLines && isDecade ? 0.95 : 0.7,
        );
      }
      if (topLabels && !isDecade) continue;
      if (topLabels && !drawLines) continue;
      bool collides = false;
      for (final ex in placedXs) {
        if ((ex - x).abs() < (topLabels ? 36.0 : 32.0)) {
          collides = true;
          break;
        }
      }
      if (collides) continue;
      placedXs.add(x);

      final text = topLabels
          ? (f >= 1000 ? '${(f / 1000).round()}kHz' : '${f.round()}Hz')
          : (f >= 1000 ? '${(f / 1000).round()}k' : '${f.round()}');
      final tp = _VizText.cached(
        text,
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: topLabels ? 8.0 : 8.5,
          color: Colors.white.withValues(
            alpha: brightLines ? 0.62 : (topLabels ? 0.34 : 0.42),
          ),
        ),
      );
      if (topLabels) {
        final double drawX = (x + 3.0)
            .clamp(
              plotLeft + 2.0,
              math.max(plotLeft + 2.0, plotLeft + plotW - tp.width - 2.0),
            )
            .toDouble();
        tp.paint(canvas, Offset(drawX, plotTop + 3.0));
      } else {
        final drawX = (x - tp.width * 0.5).clamp(plotLeft, plotLeft + plotW - tp.width);
        tp.paint(canvas, Offset(drawX, plotBottom + 2.5));
      }
    }
  }

  /// Full-height Color Map frequency columns (`Color Bars` and `Both` modes).
  void _paintColorBars(
    Canvas canvas,
    double plotLeft,
    double plotW,
    double plotTop,
    double plotH,
    double nyquist, {
    required double opacity,
  }) {
    final int cols = math.min(128, math.max(32, (plotW / 2.5).floor()));
    final double colW = plotW / cols;
    final lut = VizMath.spectrogramColorLut(colorMap);
    final Paint paint = Paint()..style = PaintingStyle.fill;
    for (int i = 0; i < cols; i++) {
      final t = (i + 0.5) / cols;
      final freq = normXToFreq(t, fftScale, nyquist);
      final amp = _sampleBandsAtFreq(bands, freq, nyquist);
      final db = VizMath.ampToDb(amp, floorDb: _effMinDb) + _tiltAt(freq);
      final norm = ((db - _effMinDb) / _effDbSpan).clamp(0.0, 1.0);
      final idx = (norm * 255.0).round().clamp(0, 255);
      paint.color = lut[idx].withValues(alpha: opacity);
      canvas.drawRect(
        Rect.fromLTWH(plotLeft + i * colW, plotTop, colW + 0.5, plotH),
        paint,
      );
    }
  }

  int _barCountForFftSize(double plotW, {required bool isLed}) {
    final int target = isLed
        ? switch (fftSize) {
            1024 => 28,
            2048 => 40,
            4096 => 56,
            8192 => 80,
            16384 => 112,
            _ => 128,
          }
        : switch (fftSize) {
            1024 => 32,
            2048 => 48,
            4096 => 72,
            8192 => 112,
            16384 => 160,
            _ => 192,
          };
    final double minPitch = isLed ? 4.5 : 3.0;
    final int maxFit = math.max(16, (plotW / minPitch).floor());
    return target.clamp(16, maxFit);
  }

  void _paintSolidBars(
    Canvas canvas,
    double plotLeft,
    double plotW,
    double plotTop,
    double plotH,
    double nyquist,
    double opacity,
  ) {
    final int barCount = _barCountForFftSize(plotW, isLed: false);
    final double slotW = plotW / barCount;
    final bool isMagmaBars = colorMode == 'Ultraviolet Magma';
    final double gap = isMagmaBars
        ? (slotW > 4.0 ? 0.6 : 0.0)
        : (slotW > 5.0 ? 1.5 : (slotW > 3.5 ? 1.0 : 0.6));
    final double barW = math.max(1.2, slotW - gap);
    final double plotBottom = plotTop + plotH;
    final Paint barPaint = Paint()..style = PaintingStyle.fill;
    final List<Color>? magmaLut =
        isMagmaBars ? VizMath.spectrogramColorLut('Ultraviolet Magma') : null;

    // Single plot-wide shader for non-LUT modes (zero per-bar shader allocation!)
    Shader? sharedShader;
    if (!isMagmaBars &&
        colorMode != 'Rainbow (20Hz-20kHz)' &&
        colorMode != 'Spectrum Gradient') {
      final Color topCol = _colorAt(0.5, 1.0).withValues(alpha: opacity);
      final Color botCol =
          _colorAt(0.5, 0.15).withValues(alpha: opacity * 0.28);
      sharedShader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [topCol, botCol],
      ).createShader(Rect.fromLTWH(plotLeft, plotTop, plotW, plotH));
    }

    for (int i = 0; i < barCount; i++) {
      final t = (i + 0.5) / barCount;
      final freq = normXToFreq(t, fftScale, nyquist);
      final amp = _sampleBandsAtFreq(bands, freq, nyquist);
      final db = VizMath.ampToDb(amp, floorDb: _effMinDb) + _tiltAt(freq);
      final y = _dbToY(db, plotTop, plotH);
      final h = plotBottom - y;
      if (h <= 0.8) continue;

      final normH = (h / plotH).clamp(0.0, 1.0);
      final rect = Rect.fromLTWH(plotLeft + i * slotW + gap * 0.5, y, barW, h);
      if (magmaLut != null) {
        final idx = (math.pow(normH, 0.85) * 255.0).round().clamp(16, 255);
        barPaint
          ..shader = null
          ..color = magmaLut[idx].withValues(alpha: math.min(1.0, opacity * 1.15));
        canvas.drawRect(rect, barPaint);
      } else if (sharedShader != null) {
        barPaint.shader = sharedShader;
        canvas.drawRect(rect, barPaint);
      } else {
        barPaint
          ..shader = null
          ..color = _colorAt(t, normH).withValues(alpha: opacity);
        canvas.drawRect(rect, barPaint);
      }
    }
  }

  void _paintLedBars(
    Canvas canvas,
    double plotLeft,
    double plotW,
    double plotTop,
    double plotH,
    double nyquist,
  ) {
    final int cols = _barCountForFftSize(plotW, isLed: true);
    const double segH = 3.5;
    const double segGap = 2.0;
    const double pitch = segH + segGap;
    final int rows = math.max(1, (plotH / pitch).floor());
    final double colW = plotW / cols;
    final double segGapX = colW > 6.0 ? 2.0 : 1.0;
    final double segW = math.max(1.5, colW - segGapX);
    final double plotBottom = plotTop + plotH;
    final Paint segPaint = Paint()..style = PaintingStyle.fill;

    for (int c = 0; c < cols; c++) {
      final t = (c + 0.5) / cols;
      final freq = normXToFreq(t, fftScale, nyquist);
      final double tilt = _tiltAt(freq);
      final amp = _sampleBandsAtFreq(bands, freq, nyquist);
      final pkAmp = _sampleBandsAtFreq(peaks, freq, nyquist);
      final norm =
          (((VizMath.ampToDb(amp, floorDb: _effMinDb) + tilt) - _effMinDb) /
                  _effDbSpan)
              .clamp(0.0, 1.0);
      final pkNorm =
          (((VizMath.ampToDb(pkAmp, floorDb: _effMinDb) + tilt) - _effMinDb) /
                  _effDbSpan)
              .clamp(0.0, 1.0);

      final lit = (norm * rows).round().clamp(0, rows);
      final x = plotLeft + c * colW + segGapX * 0.5;

      for (int r = 0; r < lit; r++) {
        final y = plotBottom - (r + 1) * pitch + segGap;
        final rowNorm = r / math.max(1, rows - 1);
        segPaint.color = _colorAt(t, rowNorm).withValues(alpha: 0.88);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, y, segW, segH),
            const Radius.circular(1.0),
          ),
          segPaint,
        );
      }

      if (pkNorm > 0.02) {
        final pkRow = (pkNorm * rows).ceil().clamp(1, rows) - 1;
        final py = plotBottom - (pkRow + 1) * pitch + segGap;
        segPaint.color = Colors.white.withValues(alpha: 0.92);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, py, segW, segH),
            const Radius.circular(1.0),
          ),
          segPaint,
        );
      }
    }
  }

  void _paintMirrorBars(
    Canvas canvas,
    double plotLeft,
    double plotW,
    double plotTop,
    double plotH,
    double nyquist,
  ) {
    final int barCount = _barCountForFftSize(plotW, isLed: false);
    final double slotW = plotW / barCount;
    final double gap = slotW > 5.0 ? 1.5 : (slotW > 3.5 ? 1.0 : 0.6);
    final double barW = math.max(1.4, slotW - gap);
    final double midY = plotTop + plotH * 0.5;
    final Paint paint = Paint()..style = PaintingStyle.fill;

    for (int i = 0; i < barCount; i++) {
      final t = (i + 0.5) / barCount;
      final freq = normXToFreq(t, fftScale, nyquist);
      final amp = _sampleBandsAtFreq(bands, freq, nyquist);
      final db = VizMath.ampToDb(amp, floorDb: _effMinDb) + _tiltAt(freq);
      final norm = ((db - _effMinDb) / _effDbSpan).clamp(0.0, 1.0);
      final halfH = norm * (plotH * 0.48);
      if (halfH < 0.8) continue;

      paint.color = _colorAt(t, norm).withValues(alpha: 0.88);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(plotLeft + i * slotW + gap * 0.5, midY - halfH, barW, halfH * 2),
          const Radius.circular(1.5),
        ),
        paint,
      );
    }
  }

  void _paintCurveFill(
    Canvas canvas,
    List<double> curveDb,
    double plotLeft,
    double plotW,
    double plotTop,
    double plotH,
    {required bool fillUnder}
  ) {
    if (curveDb.length < 2) return;
    final double plotBottom = plotTop + plotH;
    final Path strokePath = Path();
    final Path fillPath = Path();

    final List<Offset> pts = List.generate(curveDb.length, (i) {
      final t = i / (curveDb.length - 1);
      final x = plotLeft + t * plotW;
      final y = _dbToY(curveDb[i], plotTop, plotH);
      return Offset(x, y);
    });

    strokePath.moveTo(pts.first.dx, pts.first.dy);
    fillPath.moveTo(plotLeft, plotBottom);
    fillPath.lineTo(pts.first.dx, pts.first.dy);

    for (int i = 0; i < pts.length - 1; i++) {
      final p0 = pts[i];
      final p1 = pts[i + 1];
      final midX = (p0.dx + p1.dx) * 0.5;
      final midY = (p0.dy + p1.dy) * 0.5;
      strokePath.quadraticBezierTo(p0.dx, p0.dy, midX, midY);
      fillPath.quadraticBezierTo(p0.dx, p0.dy, midX, midY);
    }
    strokePath.lineTo(pts.last.dx, pts.last.dy);
    fillPath.lineTo(pts.last.dx, pts.last.dy);
    fillPath.lineTo(plotLeft + plotW, plotBottom);
    fillPath.close();

    final bounds = Rect.fromLTWH(plotLeft, plotTop, plotW, plotH);

    // Synchronized full-width horizontal shader (20 Hz -> 20 kHz!)
    Shader buildHorizontalShader(double topAlpha, double bottomAlpha) {
      if (colorMode == 'Rainbow (20Hz-20kHz)') {
        return LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: List.generate(
            9,
            (i) => VizMath.spectrumRainbowColor(i / 8.0)
                .withValues(alpha: topAlpha),
          ),
        ).createShader(bounds);
      }
      if (colorMode == 'Frost Ice') {
        return LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            const Color(0xFFE6F4FF).withValues(alpha: topAlpha),
            const Color(0xFF4C7FA8).withValues(alpha: bottomAlpha),
          ],
        ).createShader(bounds);
      }
      if (colorMode == 'Ultraviolet Magma') {
        return LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            const Color(0xFFB8C8E0).withValues(alpha: topAlpha),
            const Color(0xFF8B0876).withValues(alpha: bottomAlpha),
          ],
        ).createShader(bounds);
      }
      if (colorMode == 'Sunset Coral') {
        return LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            const Color(0xFFF59375).withValues(alpha: math.min(1.0, topAlpha * 2.2)),
            const Color(0xFFDD4B3E).withValues(alpha: math.min(1.0, topAlpha * 1.9)),
            const Color(0xFFA62039).withValues(alpha: math.max(bottomAlpha, 0.55)),
          ],
          stops: const [0.0, 0.55, 1.0],
        ).createShader(bounds);
      }
      if (colorMode == 'Ocean Ice') {
        return LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            const Color(0xFF1482A6).withValues(alpha: math.min(1.0, topAlpha * 2.1)),
            const Color(0xFF0A6282).withValues(alpha: math.min(1.0, topAlpha * 1.8)),
            const Color(0xFF06374D).withValues(alpha: math.max(bottomAlpha, 0.55)),
          ],
          stops: const [0.0, 0.5, 1.0],
        ).createShader(bounds);
      }
      if (colorMode == 'Slate Frost') {
        return LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            const Color(0xFFCFD9E6).withValues(alpha: topAlpha),
            const Color(0xFF8EA1B8).withValues(alpha: bottomAlpha),
          ],
        ).createShader(bounds);
      }
      if (colorMode == 'Spectrum Gradient') {
        return LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            const Color(0xFF38BDF8).withValues(alpha: topAlpha),
            const Color(0xFF818CF8).withValues(alpha: topAlpha),
            const Color(0xFFC084FC).withValues(alpha: topAlpha),
          ],
        ).createShader(bounds);
      }
      // Static HEX (Default Pure White #FFFFFF!)
      return LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          staticColor.withValues(alpha: topAlpha),
          staticColor.withValues(alpha: bottomAlpha),
        ],
      ).createShader(bounds);
    }

    if (fillUnder && !(colorMode == 'Ultraviolet Magma' && drawingMode == 2)) {
      final bool solidFillMode =
          colorMode == 'Sunset Coral' || colorMode == 'Ocean Ice';
      canvas.drawPath(
        fillPath,
        Paint()
          ..style = PaintingStyle.fill
          ..shader = buildHorizontalShader(
            solidFillMode ? 0.44 : 0.36,
            solidFillMode ? 0.25 : 0.04,
          ),
      );
    }

    canvas.drawPath(
      strokePath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = compact ? 1.3 : 1.65
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..color = colorMode == 'Ultraviolet Magma'
            ? const Color(0xFFB8C8E0).withValues(alpha: 0.96)
            : Colors.white
        ..shader = colorMode == 'Ultraviolet Magma'
            ? null
            : buildHorizontalShader(0.98, 0.85),
    );
  }

  void _paintSlopeGuide(
    Canvas canvas,
    double plotLeft,
    double plotW,
    double plotTop,
    double plotH,
    double nyquist,
  ) {
    // 64-point reference slope polyline accurate on Log, Mel, and Linear scales
    const double anchorHz = 200.0;
    const double anchorDb = -4.0;
    final path = Path();
    for (int i = 0; i < 64; i++) {
      final t = i / 63.0;
      final freq = normXToFreq(t, fftScale, nyquist);
      final double oct = math.log(freq / anchorHz) / math.ln2;
      final double y = _dbToY(anchorDb + oct * slopeDbPerOct, plotTop, plotH);
      final double x = plotLeft + t * plotW;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xFFB4C3D6).withValues(alpha: 0.72)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.25,
    );
  }

  void _paintThresholdLine(
    Canvas canvas,
    double plotLeft,
    double plotW,
    double plotTop,
    double plotH,
    double nyquist,
  ) {
    final path = Path();
    final double slope = threshFollowsSlope
        ? (tiltDbPerOct.abs() > 1e-4 ? tiltDbPerOct : slopeDbPerOct)
        : 0.0;
    for (int i = 0; i < 64; i++) {
      final t = i / 63.0;
      final freq = normXToFreq(t, fftScale, nyquist);
      final double octFrom1k = math.log(freq / 1000.0) / math.ln2;
      final double db = thresholdDb + slope * octFrom1k;
      final double x = plotLeft + t * plotW;
      final double y = _dbToY(db, plotTop, plotH);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xFFF59E0B).withValues(alpha: 0.78)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  void _paintSecondaryLayer(
    Canvas canvas,
    List<double> secDb,
    double plotLeft,
    double plotW,
    double plotTop,
    double plotH, {
    required bool veilFill,
  }) {
    if (secDb.length < 2) return;
    final double plotBottom = plotTop + plotH;
    final strokePath = Path();
    final fillPath = Path();
    for (int i = 0; i < secDb.length; i++) {
      final t = i / (secDb.length - 1);
      final x = plotLeft + t * plotW;
      final y = _dbToY(secDb[i], plotTop, plotH);
      if (i == 0) {
        strokePath.moveTo(x, y);
        fillPath.moveTo(plotLeft, plotBottom);
        fillPath.lineTo(x, y);
      } else {
        strokePath.lineTo(x, y);
        fillPath.lineTo(x, y);
      }
    }
    fillPath.lineTo(plotLeft + plotW, plotBottom);
    fillPath.close();

    if (veilFill) {
      final Color veilColor = colorMode == 'Sunset Coral'
          ? const Color(0xFF2AA6B8)
          : const Color(0xFFB1BED8);
      canvas.drawPath(
        fillPath,
        Paint()
          ..style = PaintingStyle.fill
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              veilColor.withValues(alpha: 0.82),
              veilColor.withValues(alpha: 0.14),
            ],
          ).createShader(Rect.fromLTWH(plotLeft, plotTop, plotW, plotH)),
      );
      canvas.drawPath(
        strokePath,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.15
          ..color = veilColor.withValues(alpha: 0.92),
      );
    } else {
      final Color secColor = colorMode == 'Slate Frost'
          ? const Color(0xFF7B8CA3).withValues(alpha: 0.65)
          : const Color(0xFF94A3B8).withValues(alpha: 0.58);
      canvas.drawPath(
        strokePath,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.05
          ..color = secColor,
      );
    }
  }

  void _paintInlinePeakHud(
    Canvas canvas,
    double plotLeft,
    double plotW,
    double plotTop,
    double plotH,
  ) {
    if (plotW < 85.0 || plotH < 32.0) return;
    final double sr = sampleRate > 8000 ? sampleRate : 48000.0;
    final double binW = sr / math.max(1024, fftSize);
    final String dbStr = '${peakDb.toStringAsFixed(2)}dB';
    final String hzStr = VizMath.formatAdaptiveFreq(peakFreqHz, binWidthHz: binW);
    final String full = inlineHudText ??
        '$dbStr | $hzStr | ${VizMath.freqToNote(peakFreqHz, verboseCents: true)}';
    final String medium =
        '${peakDb.toStringAsFixed(1)}dB | ${peakFreqHz.round()}Hz | ${peakNote.split(' ').first}';
    final String tiny = '${peakFreqHz.round()}Hz ${peakNote.split(' ').first}';

    final Color textCol = colorMode == 'Sunset Coral'
        ? const Color(0xFFF38EA5)
        : const Color(0xFFE5EDF8);

    TextPainter makeTp(String s, double fs) => TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
          fontFamily: 'Consolas',
          fontSize: fs,
          fontWeight: FontWeight.w700,
          color: textCol,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    var tp = makeTp(full, 10.5);
    if (tp.width + 14.0 > plotW - 8.0) {
      tp.dispose();
      tp = makeTp(medium, 9.5);
    }
    if (tp.width + 14.0 > plotW - 8.0) {
      tp.dispose();
      tp = makeTp(tiny, 8.8);
    }
    try {
      if (tp.width + 12.0 > plotW) return;
      final double boxW = tp.width + 12.0;
      final double boxH = tp.height + 6.0;
      final double targetX = hudMode == 'Static'
          ? (plotLeft + plotW * 0.5)
          : (plotLeft + peakNormX.clamp(0.15, 0.85) * plotW);
      final double left = (targetX - boxW * 0.5).clamp(
        plotLeft + 4.0,
        math.max(plotLeft + 4.0, plotLeft + plotW - boxW - 4.0),
      );
      final double top = (plotTop + 14.0).clamp(
        plotTop + 2.0,
        math.max(plotTop + 2.0, plotTop + plotH - boxH - 2.0),
      );
      final box = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, top, boxW, boxH),
        const Radius.circular(2.5),
      );
      canvas.drawRRect(box, Paint()..color = const Color(0xB8090B10));
      tp.paint(canvas, Offset(left + 6.0, top + 3.0));
    } finally {
      tp.dispose();
    }
  }

  void _paintPeakHoldLine(
    Canvas canvas,
    List<double> peakDbArr,
    double plotLeft,
    double plotW,
    double plotTop,
    double plotH,
  ) {
    if (peakDbArr.length < 2) return;
    final path = Path();
    for (int i = 0; i < peakDbArr.length; i++) {
      final t = i / (peakDbArr.length - 1);
      final x = plotLeft + t * plotW;
      final y = _dbToY(peakDbArr[i], plotTop, plotH);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    final bounds = Rect.fromLTWH(plotLeft, plotTop, plotW, plotH);
    final Paint paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    if (colorMode == 'Rainbow (20Hz-20kHz)') {
      paint.shader = LinearGradient(
        colors: List.generate(
          9,
          (i) => VizMath.spectrumRainbowColor(i / 8.0).withValues(alpha: 0.48),
        ),
      ).createShader(bounds);
    } else {
      paint.color = staticColor.withValues(alpha: 0.45);
    }
    canvas.drawPath(path, paint);
  }

  void _paintTargetCurve(
    Canvas canvas,
    double plotLeft,
    double plotW,
    double plotTop,
    double plotH,
    double nyquist,
  ) {
    final curve = targetCurve!;
    final centerPath = Path();
    final bool drawSpread = targetSpreadDb > 0.05;
    final List<Offset> upperPts = drawSpread ? <Offset>[] : const <Offset>[];
    final List<Offset> lowerPts = drawSpread ? <Offset>[] : const <Offset>[];

    for (int i = 0; i < 128; i++) {
      final t = i / 127.0;
      final freq = normXToFreq(t, fftScale, nyquist);
      final val = _sampleBandsAtFreq(curve, freq, nyquist);
      final db = VizMath.ampToDb(val, floorDb: _effMinDb - 18.0) +
          _tiltAt(freq) +
          targetOffsetDb;
      final x = plotLeft + t * plotW;
      final y = _dbToY(db, plotTop, plotH);
      if (i == 0) {
        centerPath.moveTo(x, y);
      } else {
        centerPath.lineTo(x, y);
      }
      if (drawSpread) {
        upperPts.add(Offset(x, _dbToY(db + targetSpreadDb, plotTop, plotH)));
        lowerPts.add(Offset(x, _dbToY(db - targetSpreadDb, plotTop, plotH)));
      }
    }

    if (drawSpread && upperPts.length >= 2) {
      final corridor = Path()..moveTo(upperPts.first.dx, upperPts.first.dy);
      for (int i = 1; i < upperPts.length; i++) {
        corridor.lineTo(upperPts[i].dx, upperPts[i].dy);
      }
      for (int i = lowerPts.length - 1; i >= 0; i--) {
        corridor.lineTo(lowerPts[i].dx, lowerPts[i].dy);
      }
      corridor.close();
      canvas.drawPath(
        corridor,
        Paint()
          ..color = const Color(0xFFF5C542).withValues(alpha: 0.14)
          ..style = PaintingStyle.fill,
      );
    }

    canvas.drawPath(
      centerPath,
      Paint()
        ..color = const Color(0xFFF5C542).withValues(alpha: 0.78)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.25,
    );
  }

  void _paintPeakHudPill(
    Canvas canvas,
    Size size,
    double plotLeft,
    double plotRight,
    double hudHeight,
  ) {
    // Dedicated full-width Peak Note HUD lane (y = 26..49px) directly below the
    // mode tabs: spans the ENTIRE 20 Hz .. 20 kHz plot width with zero obstacles!
    const double tabRowHeight = 0.0;
    final double laneH = math.max(18.0, hudHeight - tabRowHeight);
    final double hudAvailW = plotRight - plotLeft;
    if (hudAvailW < 110.0) return;

    final dbStr = formatSignedDb(peakDb);
    final hzStr = VizMath.formatFreq(peakFreqHz);
    final String fullLabel = '$dbStr  •  $hzStr  •  $peakNote';
    final String compactNote = peakNote.split(' ').first;
    final String compactLabel = '$dbStr • $hzStr • $compactNote';

    TextPainter layoutText(String text, double fontSize) => TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: 'Consolas',
          fontSize: fontSize,
          fontWeight: FontWeight.w600,
          color: const Color(0xFFF4F6FA),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    var tp = layoutText(fullLabel, 10.0);
    if (tp.width + 18.0 > hudAvailW) {
      tp.dispose();
      tp = layoutText(compactLabel, 9.2);
    }
    if (tp.width + 18.0 > hudAvailW) {
      tp.dispose();
      tp = layoutText('$dbStr • $hzStr', 9.0);
    }

    try {
      final pillW = tp.width + 18.0;
      const pillH = 19.0;
      final targetCenterX = plotLeft + peakNormX.clamp(0.0, 1.0) * (plotRight - plotLeft);
      final double minLeft = plotLeft;
      final double maxLeft = math.max(minLeft, plotRight - pillW);
      final double pillLeft = (targetCenterX - pillW * 0.5).clamp(minLeft, maxLeft);
      final double pillTop = tabRowHeight + (laneH - pillH) * 0.5;

      final pillRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(pillLeft, pillTop, pillW, pillH),
        const Radius.circular(4),
      );
      final accent = _colorAt(peakNormX, 0.9);

      // Tiny vertical stem from pill bottom directly into the vertical peak indicator
      final double stemX = targetCenterX.clamp(pillLeft + 5.0, pillLeft + pillW - 5.0);
      canvas.drawLine(
        Offset(stemX, pillTop + pillH),
        Offset(targetCenterX, hudHeight + 4.0),
        Paint()
          ..color = accent.withValues(alpha: 0.55)
          ..strokeWidth = 1.0,
      );

      canvas.drawRRect(
        pillRect,
        Paint()..color = const Color(0xF0000000),
      );
      canvas.drawRRect(
        pillRect,
        Paint()
          ..color = accent.withValues(alpha: 0.62)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.9,
      );

      canvas.drawCircle(
        Offset(pillLeft + 7.5, pillTop + pillH * 0.5),
        2.4,
        Paint()..color = accent,
      );
      tp.paint(canvas, Offset(pillLeft + 13.0, pillTop + (pillH - tp.height) * 0.5));
    } finally {
      tp.dispose();
    }
  }

  @override
  bool shouldRepaint(covariant SpectrumPainter old) {
    if (frameSeq != null && old.frameSeq != null) {
      return frameSeq != old.frameSeq ||
          style != old.style ||
          colorMode != old.colorMode ||
          staticColor != old.staticColor ||
          drawingMode != old.drawingMode ||
          fftSize != old.fftSize ||
          fftScale != old.fftScale ||
          targetCurve != old.targetCurve ||
          sampleRate != old.sampleRate ||
          hasActivePeak != old.hasActivePeak ||
          peakFreqHz != old.peakFreqHz ||
          compact != old.compact ||
          showSlopeLine != old.showSlopeLine ||
          inlineHud != old.inlineHud ||
          inlineHudText != old.inlineHudText ||
          showPeakHud != old.showPeakHud ||
          showPeakHold != old.showPeakHold ||
          tiltDbPerOct != old.tiltDbPerOct ||
          minDb != old.minDb ||
          maxDb != old.maxDb ||
          colorMap != old.colorMap ||
          freqLinesMode != old.freqLinesMode ||
          hudMode != old.hudMode ||
          thresholdEnabled != old.thresholdEnabled ||
          thresholdDb != old.thresholdDb ||
          threshFollowsSlope != old.threshFollowsSlope ||
          showTargetCurve != old.showTargetCurve ||
          targetOffsetDb != old.targetOffsetDb ||
          targetSpreadDb != old.targetSpreadDb;
    }
    return true;
  }
}

// 2. STEREOMETER PAINTER

class StereometerPainter extends CustomPainter {
  final List<StereoTrailFrame> trail;
  final String displayMode; // Scaled - Unipolar | Scaled - Bipolar | Linear - Unipolar | Linear - Bipolar | Lissajous | Linear | Scaled
  final String colorMode; // Static | RGB | Multi-Band
  final String correlationMode; // Off | Single-Band | Multi-Band
  final Color staticColor;
  final double corrOverall;
  final double corrLow;
  final double corrMid;
  final double corrHigh;
  final bool showCorrelation;
  final bool compact;
  final double pointSize; // 0.0 = Auto, 1.0..3.5 px
  final bool normalize;
  final bool showGuides;
  final int? frameSeq;

  const StereometerPainter({
    required this.trail,
    required this.displayMode,
    required this.colorMode,
    required this.correlationMode,
    required this.staticColor,
    required this.corrOverall,
    required this.corrLow,
    required this.corrMid,
    required this.corrHigh,
    this.showCorrelation = true,
    this.compact = false,
    this.pointSize = 0.0,
    this.normalize = false,
    this.showGuides = true,
    this.frameSeq,
  });

  static const Color _lowColor = Color(0xFFFF4D6A); // Red
  static const Color _midColor = Color(0xFF38E878); // Green
  static const Color _highColor = Color(0xFF38A8FF); // Blue

  // Shared zero-allocation scratch buffer for Canvas.drawRawPoints (256 samples × 2 coords)
  static Float32List _scratchPts = Float32List(1024);

  String get _canonicalMode {
    if (displayMode == 'Scaled') return 'Scaled - Unipolar';
    if (displayMode == 'Linear') return 'Linear - Bipolar';
    return displayMode;
  }

  /// Computes frame auto-normalize gain with strict noise gate (> 0.01) and
  /// max gain ceiling (12.0x) so silence never amplifies noise floor.
  double _computeNormGain(StereoTrailFrame frame) {
    if (!normalize) return 1.0;
    double maxMag = 0.0;
    final srcL = frame.fullL.isNotEmpty ? frame.fullL : frame.midL;
    final srcR = frame.fullR.isNotEmpty ? frame.fullR : frame.midR;
    final n = math.min(srcL.length, srcR.length);
    for (int i = 0; i < n; i++) {
      final l = srcL[i];
      final r = srcR[i];
      if (!l.isFinite || !r.isFinite) continue;
      final mag = math.max(l.abs(), r.abs());
      if (mag > maxMag) maxMag = mag;
    }
    if (maxMag <= 0.01) return 1.0;
    return (0.88 / maxMag).clamp(1.0, 12.0);
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    final bool drawCorr = showCorrelation &&
        correlationMode != 'Off' &&
        size.width >= 150.0;
    final double topPad = compact ? 3.0 : 8.0;
    final double bottomPad = compact ? 3.0 : 10.0;
    final double corrPanelW = compact ? 54.0 : 68.0;

    final double viewTop = topPad;
    final double viewH = math.max(24.0, size.height - topPad - bottomPad);
    final double viewW = drawCorr
        ? math.max(40.0, size.width - corrPanelW - 14.0)
        : math.max(24.0, size.width - (compact ? 4.0 : 16.0));
    final Rect scopeRect = Rect.fromLTWH(
      compact ? 2.0 : 8.0,
      viewTop,
      viewW,
      viewH,
    );
    final Rect corrRect = Rect.fromLTWH(
      size.width - corrPanelW - 4.0,
      viewTop,
      corrPanelW,
      viewH,
    );

    final mode = _canonicalMode;
    if (showGuides) {
      if (mode == 'Scaled - Unipolar') {
        _paintScaledGrid(canvas, scopeRect);
      } else if (mode == 'Scaled - Bipolar') {
        _paintScaledBipolarGrid(canvas, scopeRect);
      } else if (mode == 'Linear - Unipolar') {
        _paintLinearUnipolarGrid(canvas, scopeRect);
      } else if (mode == 'Lissajous') {
        _paintLissajousGrid(canvas, scopeRect);
      } else {
        _paintLinearDiamondGrid(canvas, scopeRect);
      }
    }

    final double customRadius = pointSize > 0.1
        ? (pointSize.clamp(1.0, 3.5) * 0.52)
        : 0.0;

    // Draw phosphor stereo sample trail (oldest -> newest) via zero-alloc drawRawPoints
    canvas.save();
    canvas.clipRect(scopeRect);
    for (int f = 0; f < trail.length; f++) {
      final frame = trail[f];
      final ageRatio = (f + 1) / trail.length; // newest == 1.0
      final alpha = (0.14 + 0.82 * ageRatio * ageRatio).clamp(0.1, 0.96);
      final double normGain = _computeNormGain(frame);

      if (colorMode == 'Multi-Band') {
        _paintPointCloud(
          canvas,
          scopeRect,
          frame.lowL,
          frame.lowR,
          _lowColor.withValues(alpha: alpha * 0.92),
          dotRadius: customRadius > 0 ? customRadius : (compact ? 1.25 : 1.55),
          gain: normGain,
        );
        _paintPointCloud(
          canvas,
          scopeRect,
          frame.midL,
          frame.midR,
          _midColor.withValues(alpha: alpha * 0.92),
          dotRadius: customRadius > 0 ? customRadius * 0.92 : (compact ? 1.15 : 1.4),
          gain: normGain,
        );
        _paintPointCloud(
          canvas,
          scopeRect,
          frame.highL,
          frame.highR,
          _highColor.withValues(alpha: alpha * 0.92),
          dotRadius: customRadius > 0 ? customRadius * 0.85 : (compact ? 1.05 : 1.25),
          gain: normGain,
        );
      } else if (colorMode == 'RGB') {
        final col = _rgbFromEnergy(frame.eLow, frame.eMid, frame.eHigh);
        _paintPointCloud(
          canvas,
          scopeRect,
          frame.fullL,
          frame.fullR,
          col.withValues(alpha: alpha),
          dotRadius: customRadius > 0 ? customRadius : (compact ? 1.15 : 1.45),
          gain: normGain,
        );
      } else {
        _paintPointCloud(
          canvas,
          scopeRect,
          frame.fullL,
          frame.fullR,
          staticColor.withValues(alpha: alpha),
          dotRadius: customRadius > 0 ? customRadius : (compact ? 1.15 : 1.45),
          gain: normGain,
        );
      }
    }
    canvas.restore();

    if (drawCorr) {
      _paintCorrelationMeter(canvas, corrRect);
    }
    canvas.restore();
  }

  Color _rgbFromEnergy(double low, double mid, double high) {
    final double l = (low.isFinite && low > 0.0) ? low : 0.0;
    final double m = (mid.isFinite && mid > 0.0) ? mid : 0.0;
    final double h = (high.isFinite && high > 0.0) ? high : 0.0;
    final sum = l + m + h;
    if (!sum.isFinite || sum < 1e-6) return const Color(0xFFDCE7F3);
    final maxE = math.max(l, math.max(m, h));
    if (!maxE.isFinite || maxE <= 0.0) return const Color(0xFFDCE7F3);
    final r = ((l / maxE) * 235.0 + 20.0).round().clamp(40, 255);
    final g = ((m / maxE) * 235.0 + 20.0).round().clamp(40, 255);
    final b = ((h / maxE) * 235.0 + 20.0).round().clamp(40, 255);
    return Color.fromARGB(255, r, g, b);
  }

  @visibleForTesting
  Offset mapSampleForTest(double rawL, double rawR, Rect rect, {double gain = 1.0}) =>
      _mapSample(rawL, rawR, rect, gain: gain);

  Offset _mapSample(double rawL, double rawR, Rect rect, {double gain = 1.0}) {
    final l = rawL.isFinite ? (rawL * gain).clamp(-2.0, 2.0) : 0.0;
    final r = rawR.isFinite ? (rawR * gain).clamp(-2.0, 2.0) : 0.0;
    const double invSqrt2 = 0.70710678;
    final mode = _canonicalMode;
    if (mode == 'Scaled - Unipolar') {
      // Half-circle fan: Mono (+C) straight up, Left (-45°), Right (+45°), Anti-phase (±90°)
      final mid = (l + r) * invSqrt2;
      final side = (r - l) * invSqrt2;
      final mag = math.sqrt(mid * mid + side * side);
      final boosted = math.log(1.0 + mag * 18.0) / math.log(19.0);
      final angle = math.atan2(side, mid.abs());
      final radius = math.min(rect.width * 0.48, rect.height * (compact ? 0.94 : 0.88));
      final cx = rect.center.dx;
      final cy = rect.bottom - (compact ? 3.0 : 10.0);
      return Offset(
        cx + math.sin(angle) * boosted * radius,
        cy - math.cos(angle) * boosted * radius,
      );
    }
    if (mode == 'Scaled - Bipolar') {
      // Full 360-degree log-scaled polar vectorscope
      final mid = (l + r) * invSqrt2;
      final side = (r - l) * invSqrt2;
      final mag = math.sqrt(mid * mid + side * side);
      final boosted = math.log(1.0 + mag * 18.0) / math.log(19.0);
      final angle = math.atan2(side, mid);
      final radius = math.min(rect.width, rect.height) * (compact ? 0.47 : 0.46);
      return Offset(
        rect.center.dx + math.sin(angle) * boosted * radius,
        rect.center.dy - math.cos(angle) * boosted * radius,
      );
    }
    if (mode == 'Linear - Unipolar') {
      // Upper half-diamond fan (linear magnitude, folded positive mid)
      final radius = math.min(rect.width * 0.48, rect.height * (compact ? 0.94 : 0.88));
      final cx = rect.center.dx;
      final cy = rect.bottom - (compact ? 3.0 : 10.0);
      final x = (r - l) * invSqrt2;
      final y = ((l + r) * invSqrt2).abs();
      return Offset(
        cx + x.clamp(-1.05, 1.05) * radius,
        cy - y.clamp(0.0, 1.05) * radius,
      );
    }
    if (mode == 'Lissajous') {
      // Broadcast 45°-rotated Audio Goniometer Lissajous: Mono (L == R) stands
      // strictly VERTICAL (M axis), Left leans -45°, Right leans +45°, Anti-phase
      // lies HORIZONTAL (S axis) — never a crooked 45° mono diagonal!
      final radius = math.min(rect.width, rect.height) * (compact ? 0.47 : 0.45);
      final x = (r - l) * invSqrt2;
      final y = (l + r) * invSqrt2;
      return Offset(
        rect.center.dx + x.clamp(-1.05, 1.05) * radius,
        rect.center.dy - y.clamp(-1.05, 1.05) * radius,
      );
    }
    // Linear - Bipolar (1:1 rotated diamond goniometer)
    final radius = math.min(rect.width, rect.height) * (compact ? 0.48 : 0.47);
    final x = (r - l) * invSqrt2;
    final y = (l + r) * invSqrt2;
    return Offset(
      rect.center.dx + x.clamp(-1.05, 1.05) * radius,
      rect.center.dy - y.clamp(-1.05, 1.05) * radius,
    );
  }

  void _paintPointCloud(
    Canvas canvas,
    Rect rect,
    List<double> left,
    List<double> right,
    Color color, {
    required double dotRadius,
    double gain = 1.0,
  }) {
    final int n = math.min(left.length, right.length);
    if (n == 0) return;

    if (_scratchPts.length < n * 2) {
      _scratchPts = Float32List(n * 2);
    }
    int validCount = 0;
    for (int i = 0; i < n; i++) {
      final l = left[i];
      final r = right[i];
      if (!l.isFinite || !r.isFinite) continue;
      final pt = _mapSample(l, r, rect, gain: gain);
      if (!pt.dx.isFinite || !pt.dy.isFinite) continue;
      final idx = validCount * 2;
      _scratchPts[idx] = pt.dx;
      _scratchPts[idx + 1] = pt.dy;
      validCount++;
    }
    if (validCount == 0) return;

    if (_canonicalMode == 'Lissajous' && !compact) {
      final path = Path();
      for (int i = 0; i < validCount; i++) {
        final px = _scratchPts[i * 2];
        final py = _scratchPts[i * 2 + 1];
        if (i == 0) {
          path.moveTo(px, py);
        } else {
          path.lineTo(px, py);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = color.withValues(alpha: (color.a * 0.42).clamp(0.0, 1.0))
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );
    }

    final pointsView = Float32List.sublistView(_scratchPts, 0, validCount * 2);
    if (colorMode == 'Multi-Band' || colorMode == 'RGB') {
      canvas.drawRawPoints(
        ui.PointMode.points,
        pointsView,
        Paint()
          ..color = color.withValues(alpha: (color.a * 0.26).clamp(0.0, 0.32))
          ..strokeWidth = (dotRadius * 3.6).clamp(2.4, 7.2)
          ..strokeCap = StrokeCap.round,
      );
    }
    final Paint dotPaint = Paint()
      ..color = color
      ..strokeWidth = (dotRadius * 2.0).clamp(1.2, 4.4)
      ..strokeCap = StrokeCap.round;
    canvas.drawRawPoints(ui.PointMode.points, pointsView, dotPaint);
  }

  void _paintScaledBipolarGrid(Canvas canvas, Rect rect) {
    final radius = math.min(rect.width, rect.height) * (compact ? 0.47 : 0.46);
    final cx = rect.center.dx;
    final cy = rect.center.dy;
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: compact ? 0.22 : 0.10)
      ..style = PaintingStyle.stroke
      ..strokeWidth = compact ? 1.0 : 0.8;
    for (final s in const [0.33, 0.66, 1.0]) {
      canvas.drawCircle(Offset(cx, cy), radius * s, gridPaint);
    }
    canvas.drawLine(Offset(cx, cy - radius), Offset(cx, cy + radius), gridPaint);
    canvas.drawLine(Offset(cx - radius, cy), Offset(cx + radius, cy), gridPaint);
    final d = radius * 0.7071;
    canvas.drawLine(Offset(cx - d, cy - d), Offset(cx + d, cy + d), gridPaint);
    canvas.drawLine(Offset(cx + d, cy - d), Offset(cx - d, cy + d), gridPaint);
    if (!compact) {
      _drawAxisTag(canvas, 'L', Offset(cx - d - 10, cy - d - 8));
      _drawAxisTag(canvas, 'R', Offset(cx + d + 3, cy - d - 8));
      _drawAxisTag(canvas, 'M', Offset(cx - 4, cy - radius - 11));
    }
  }

  void _paintLinearUnipolarGrid(Canvas canvas, Rect rect) {
    final radius = math.min(rect.width * 0.48, rect.height * (compact ? 0.94 : 0.88));
    final cx = rect.center.dx;
    final cy = rect.bottom - (compact ? 3.0 : 10.0);
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: compact ? 0.22 : 0.10)
      ..style = PaintingStyle.stroke
      ..strokeWidth = compact ? 1.0 : 0.8;
    for (final s in const [0.33, 0.66, 1.0]) {
      final r = radius * s;
      final path = Path()
        ..moveTo(cx - r, cy)
        ..lineTo(cx, cy - r)
        ..lineTo(cx + r, cy);
      canvas.drawPath(path, gridPaint);
    }
    canvas.drawLine(Offset(cx - radius, cy), Offset(cx + radius, cy), gridPaint);
    canvas.drawLine(Offset(cx, cy), Offset(cx, cy - radius), gridPaint);
    final d = radius * 0.5;
    canvas.drawLine(Offset(cx, cy), Offset(cx - d, cy - d), gridPaint);
    canvas.drawLine(Offset(cx, cy), Offset(cx + d, cy - d), gridPaint);
    if (!compact) {
      _drawAxisTag(canvas, 'L', Offset(cx - d - 12, cy - d - 10));
      _drawAxisTag(canvas, 'C', Offset(cx - 3.5, cy - radius - 11));
      _drawAxisTag(canvas, 'R', Offset(cx + d + 4, cy - d - 10));
    }
  }

  void _paintLinearDiamondGrid(Canvas canvas, Rect rect) {
    final radius = math.min(rect.width, rect.height) * (compact ? 0.48 : 0.47);
    final cx = rect.center.dx;
    final cy = rect.center.dy;

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: compact ? 0.16 : 0.09)
      ..style = PaintingStyle.stroke
      ..strokeWidth = compact ? 1.0 : 0.8;

    // Concentric diamonds
    for (final s in const [0.33, 0.66, 1.0]) {
      final r = radius * s;
      final path = Path()
        ..moveTo(cx, cy - r)
        ..lineTo(cx + r, cy)
        ..lineTo(cx, cy + r)
        ..lineTo(cx - r, cy)
        ..close();
      canvas.drawPath(path, gridPaint);
    }

    // Vertical (Mono / M) and Horizontal (Side / S) crosshairs
    canvas.drawLine(Offset(cx, cy - radius), Offset(cx, cy + radius), gridPaint);
    canvas.drawLine(Offset(cx - radius, cy), Offset(cx + radius, cy), gridPaint);

    // 45° L and R axes
    final d = radius * 0.5;
    final axisPaint = Paint()
      ..color = Colors.white.withValues(alpha: compact ? 0.22 : 0.14)
      ..strokeWidth = 0.8;
    canvas.drawLine(Offset(cx - d, cy - d), Offset(cx + d, cy + d), axisPaint);
    canvas.drawLine(Offset(cx + d, cy - d), Offset(cx - d, cy + d), axisPaint);

    if (!compact) {
      _drawAxisTag(canvas, 'L', Offset(cx - d - 12, cy - d - 10));
      _drawAxisTag(canvas, 'R', Offset(cx + d + 4, cy - d - 10));
      _drawAxisTag(canvas, 'M', Offset(cx - 4, cy - radius - 11));
    }
  }

  void _paintScaledGrid(Canvas canvas, Rect rect) {
    final radius = math.min(rect.width * 0.48, rect.height * (compact ? 0.94 : 0.88));
    final cx = rect.center.dx;
    final cy = rect.bottom - (compact ? 3.0 : 10.0);

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: compact ? 0.26 : 0.10)
      ..style = PaintingStyle.stroke
      ..strokeWidth = compact ? 1.0 : 0.8;

    // Concentric semi-circles
    for (final s in const [0.33, 0.66, 1.0]) {
      final r = radius * s;
      canvas.drawArc(
        Rect.fromCircle(center: Offset(cx, cy), radius: r),
        math.pi,
        math.pi,
        false,
        gridPaint,
      );
    }
    // Base & radial rays (-90°, -45°, 0°, +45°, +90°)
    canvas.drawLine(Offset(cx - radius, cy), Offset(cx + radius, cy), gridPaint);
    for (final deg in const [-45.0, 0.0, 45.0]) {
      final rad = deg * math.pi / 180.0;
      canvas.drawLine(
        Offset(cx, cy),
        Offset(cx + math.sin(rad) * radius, cy - math.cos(rad) * radius),
        gridPaint,
      );
    }
    if (!compact) {
      _drawAxisTag(canvas, 'L', Offset(cx - radius * 0.75 - 10, cy - radius * 0.72));
      _drawAxisTag(canvas, 'C', Offset(cx - 3.5, cy - radius - 11));
      _drawAxisTag(canvas, 'R', Offset(cx + radius * 0.75 + 2, cy - radius * 0.72));
    }
  }

  void _paintLissajousGrid(Canvas canvas, Rect rect) {
    final radius = math.min(rect.width, rect.height) * (compact ? 0.47 : 0.45);
    final cx = rect.center.dx;
    final cy = rect.center.dy;
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: compact ? 0.28 : 0.10)
      ..style = PaintingStyle.stroke
      ..strokeWidth = compact ? 1.1 : 0.8;

    for (final s in compact ? const [0.55, 1.0] : const [0.33, 0.66, 1.0]) {
      canvas.drawCircle(Offset(cx, cy), radius * s, gridPaint);
    }
    if (!compact) {
      canvas.drawLine(Offset(cx, cy - radius), Offset(cx, cy + radius), gridPaint);
      canvas.drawLine(Offset(cx - radius, cy), Offset(cx + radius, cy), gridPaint);
    }
    final d = radius * 0.7071;
    canvas.drawLine(Offset(cx - d, cy - d), Offset(cx + d, cy + d), gridPaint);
    canvas.drawLine(Offset(cx + d, cy - d), Offset(cx - d, cy + d), gridPaint);

    if (!compact) {
      // Broadcast 45°-rotated Audio Goniometer: Vertical = M (Mono),
      // -45° = L, +45° = R, Horizontal = S (Side / Anti-phase)
      _drawAxisTag(canvas, 'M', Offset(cx - 4.0, cy - radius - 11));
      _drawAxisTag(canvas, 'L', Offset(cx - d - 11, cy - d - 8));
      _drawAxisTag(canvas, 'R', Offset(cx + d + 3, cy - d - 8));
      _drawAxisTag(canvas, 'S', Offset(cx + radius + 3, cy - 5));
    }
  }

  void _paintCorrelationMeter(Canvas canvas, Rect rect) {
    // Background recessed track
    final meterLeft = rect.left + 20.0;
    final meterW = math.max(24.0, rect.width - 26.0);
    final meterTop = rect.top + 8.0;
    final meterBottom = rect.bottom - 18.0;
    final meterH = math.max(24.0, meterBottom - meterTop);
    final midY = meterTop + meterH * 0.5;

    final trackRect = Rect.fromLTWH(meterLeft, meterTop, meterW, meterH);
    canvas.drawRRect(
      RRect.fromRectAndRadius(trackRect, const Radius.circular(3)),
      Paint()..color = AppColors.meterWell,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(trackRect, const Radius.circular(3)),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.12)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );

    // +1 / 0 / -1 labels
    _drawAxisTag(canvas, '+1', Offset(rect.left + 2, meterTop - 4));
    _drawAxisTag(canvas, ' 0', Offset(rect.left + 2, midY - 4.5));
    _drawAxisTag(canvas, '-1', Offset(rect.left + 2, meterBottom - 6));

    // Zero reference hairline
    canvas.drawLine(
      Offset(meterLeft, midY),
      Offset(meterLeft + meterW, midY),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.25)
        ..strokeWidth = 0.8,
    );

    void drawCorrBar(double x, double w, double val, Color color) {
      final c = val.isFinite ? val.clamp(-1.0, 1.0) : 0.0;
      final targetY = midY - c * (meterH * 0.48);
      final top = math.min(midY, targetY);
      final h = (midY - targetY).abs();
      if (h >= 0.8) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, top, w, h),
            const Radius.circular(1.5),
          ),
          Paint()..color = color.withValues(alpha: 0.42),
        );
      }
      // Crisp glowing indicator cap at the live correlation coordinate
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x - 0.5, (targetY - 1.8).clamp(meterTop, meterBottom - 3.6), w + 1.0, 3.6),
          const Radius.circular(1.2),
        ),
        Paint()..color = color,
      );
    }

    final double safeOverall = corrOverall.isFinite ? corrOverall.clamp(-1.0, 1.0) : 0.0;
    final double safeLow = corrLow.isFinite ? corrLow.clamp(-1.0, 1.0) : 0.0;
    final double safeMid = corrMid.isFinite ? corrMid.clamp(-1.0, 1.0) : 0.0;
    final double safeHigh = corrHigh.isFinite ? corrHigh.clamp(-1.0, 1.0) : 0.0;

    if (correlationMode == 'Multi-Band') {
      // 3 vertical bars: Low (Red), Mid (Green), High (Blue)
      final gap = 2.5;
      final barW = (meterW - 4 * gap) / 3.0;
      drawCorrBar(meterLeft + gap, barW, safeLow, _lowColor);
      drawCorrBar(meterLeft + 2 * gap + barW, barW, safeMid, _midColor);
      drawCorrBar(meterLeft + 3 * gap + 2 * barW, barW, safeHigh, _highColor);

      // Overall horizontal marker bar spanning all 3 bands
      final overallY = midY - safeOverall * (meterH * 0.48);
      canvas.drawLine(
        Offset(meterLeft + 1, overallY),
        Offset(meterLeft + meterW - 1, overallY),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.92)
          ..strokeWidth = 2.0,
      );
    } else {
      final col = safeOverall >= 0.2
          ? const Color(0xFF38E878)
          : (safeOverall >= -0.1 ? const Color(0xFFF5C542) : const Color(0xFFFF4D6A));
      drawCorrBar(meterLeft + 4, meterW - 8, safeOverall, col);
    }

    // Digital correlation readout at bottom
    final corrStr =
        '${safeOverall >= 0 ? "+" : ""}${safeOverall.toStringAsFixed(2)}';
    _VizText.drawDynamic(
      canvas,
      corrStr,
      TextStyle(
        fontFamily: 'Consolas',
        fontSize: 9.0,
        fontWeight: FontWeight.w600,
        color: safeOverall < 0 ? _lowColor : Colors.white.withValues(alpha: 0.8),
      ),
      (tp) => Offset(meterLeft + (meterW - tp.width) * 0.5, meterBottom + 4),
    );
  }

  void _drawAxisTag(Canvas canvas, String text, Offset pos) {
    final tp = _VizText.cached(
      text,
      TextStyle(
        fontFamily: 'Consolas',
        fontSize: 8.5,
        color: Colors.white.withValues(alpha: 0.48),
      ),
    );
    tp.paint(canvas, pos);
  }

  @override
  bool shouldRepaint(covariant StereometerPainter old) {
    if (frameSeq != null && old.frameSeq != null) {
      return frameSeq != old.frameSeq ||
          displayMode != old.displayMode ||
          colorMode != old.colorMode ||
          correlationMode != old.correlationMode ||
          staticColor != old.staticColor ||
          showCorrelation != old.showCorrelation ||
          compact != old.compact ||
          pointSize != old.pointSize ||
          normalize != old.normalize ||
          showGuides != old.showGuides;
    }
    return true;
  }
}

// 3. CALIBRATED VU / PEAK+RMS PAINTER

/// Computed analog VU dial geometry guaranteeing the entire scale arc and needle
/// tip stay strictly inside [inner] across every aspect ratio (landscape, square,
/// or narrow/tall pop-out).
class AnalogVuDialGeometry {
  final Rect inner;
  final Offset pivot;
  final double radius;
  final double labelRadius;
  final double dialBottom;

  const AnalogVuDialGeometry({
    required this.inner,
    required this.pivot,
    required this.radius,
    required this.labelRadius,
    required this.dialBottom,
  });

  Offset pointAt(double angle, double r) =>
      Offset(pivot.dx + math.cos(angle) * r, pivot.dy + math.sin(angle) * r);
}

/// Computed geometry for the Flat Architectural VU Needle meter guaranteeing
/// the straight baseline scale, ticks, and sweeping orange needle stay strictly
/// inside [inner] across every aspect ratio (400×140 down to 72×82).
class FlatVuGeometry {
  final Rect inner;
  final Offset pivot;
  final double barLeft;
  final double barRight;
  final double barY;
  final double tickTopY;
  final double dotY;
  final double needleTopY;

  const FlatVuGeometry({
    required this.inner,
    required this.pivot,
    required this.barLeft,
    required this.barRight,
    required this.barY,
    required this.tickTopY,
    required this.dotY,
    required this.needleTopY,
  });

  /// Returns the exact needle tip point on the calibrated tick top line for
  /// [vuDb] in `-20..+3`, aligned with the slight architectural tick slant.
  Offset needleTipForDb(double vuDb) {
    final safe = vuDb.isFinite ? vuDb.clamp(-20.0, 3.0) : -20.0;
    final norm = ((safe + 20.0) / 23.0).clamp(0.0, 1.0);
    final curved = math.pow(norm, 1.24).toDouble();
    final double barSpan = barRight - barLeft;
    final double slant = math.min(8.0, inner.width * 0.032);
    final double tickLean = (curved - 0.5) * slant * 0.7;
    final double x = barLeft + curved * barSpan + tickLean;
    return Offset(x.clamp(inner.left + 1.0, inner.right - 1.0), needleTopY);
  }
}

class VuMeterPainter extends CustomPainter {
  final String style; // Broadcast Level Meter | Peak + RMS | Peak + RMS Pill | Flat Architectural VU | Cream Analog VU | Analog VU Needle | Studio LED
  final String colorTheme; // Studio Cyan | Frost Ice | Broadcast | Custom HEX
  final Color customColor;
  final String channel; // Stereo | Left | Right | Mid | Side | LRmax
  final double calDb;
  final double peakL;
  final double peakR;
  final double rmsL;
  final double rmsR;
  final double peakHoldL;
  final double peakHoldR;
  final double needleDbL;
  final double needleDbR;
  final bool clipL;
  final bool clipR;
  final bool peakWarnL;
  final bool peakWarnR;
  final bool showPeakIndicator;
  final bool showClipIndicator;
  final Color? backgroundColor;
  final double? lufsDb;
  final bool showLufsInPill;
  final bool singleDial;
  final bool compact;
  final Color? pillBgColor;
  final Color? wellBgColor;
  final String dialStyle; // Style 1 (Flat) | Style 2 (Curved Arc + Channel Badge)
  final double? overrideNeedleDb;
  final int? frameSeq;

  const VuMeterPainter({
    required this.style,
    required this.colorTheme,
    required this.customColor,
    required this.channel,
    required this.calDb,
    required this.peakL,
    required this.peakR,
    required this.rmsL,
    required this.rmsR,
    required this.peakHoldL,
    required this.peakHoldR,
    required this.needleDbL,
    required this.needleDbR,
    required this.clipL,
    required this.clipR,
    this.peakWarnL = false,
    this.peakWarnR = false,
    this.showPeakIndicator = true,
    this.showClipIndicator = true,
    this.backgroundColor,
    this.lufsDb,
    this.showLufsInPill = false,
    this.singleDial = false,
    this.compact = false,
    this.pillBgColor,
    this.wellBgColor,
    this.dialStyle = 'Style 1',
    this.overrideNeedleDb,
    this.frameSeq,
  });

  /// Computes strictly bounded geometry for [Flat Architectural VU] across all aspect ratios.
  static FlatVuGeometry computeFlatVuGeometry(Rect rect) {
    final inner = rect.deflate(4.0);
    if (inner.width <= 12.0 || inner.height <= 12.0) {
      return FlatVuGeometry(
        inner: inner,
        pivot: inner.bottomCenter,
        barLeft: inner.left,
        barRight: inner.right,
        barY: inner.center.dy,
        tickTopY: inner.top,
        dotY: inner.bottom,
        needleTopY: inner.top,
      );
    }
    final double hPad = (inner.width * 0.08).clamp(4.0, 22.0);
    final double barLeft = inner.left + hPad;
    final double barRight = math.max(barLeft + 10.0, inner.right - hPad);
    final double barY = inner.top + inner.height * 0.58;
    // Leave clean headroom above ticks for the 20..3 numerals so the needle NEVER
    // pierces through the numbers or shoots into top blank margin.
    final double tickTopY = math.max(inner.top + 14.0, barY - inner.height * 0.18);
    final double dotY = math.min(inner.bottom - 12.0, barY + inner.height * 0.14);
    final double needleTopY = tickTopY;
    final Offset pivot = Offset(
      inner.center.dx,
      math.min(inner.bottom - 1.5, barY + inner.height * 0.34),
    );
    return FlatVuGeometry(
      inner: inner,
      pivot: pivot,
      barLeft: barLeft,
      barRight: barRight,
      barY: barY,
      tickTopY: tickTopY,
      dotY: dotY,
      needleTopY: needleTopY,
    );
  }

  static const double _analogStartAngle = -132.0 * math.pi / 180.0; // -20 VU
  static const double _analogEndAngle = -48.0 * math.pi / 180.0; // +3 VU
  static const double _analogHalfAngle = 42.0 * math.pi / 180.0;

  /// Maps VU dB (`-20 .. +3 VU`) to sweep angle with authentic IEC 60268-17 curve.
  static double vuDbToAngle(double db) {
    final safe = db.isFinite ? db.clamp(-20.0, 3.0) : -20.0;
    final norm = ((safe + 20.0) / 23.0).clamp(0.0, 1.0);
    final curved = math.pow(norm, 1.32).toDouble();
    return _analogStartAngle + curved * (_analogEndAngle - _analogStartAngle);
  }

  /// Derives [pivot] from [radius] (never raw `rect.height`) so the arc, ticks,
  /// and needle tip can NEVER clip below [inner.bottom] regardless of aspect ratio.
  static AnalogVuDialGeometry computeAnalogDialGeometry(Rect rect) {
    final inner = rect.deflate(3.0);
    if (inner.width <= 12.0 || inner.height <= 12.0) {
      return AnalogVuDialGeometry(
        inner: inner,
        pivot: inner.center,
        radius: 0.0,
        labelRadius: 0.0,
        dialBottom: inner.bottom,
      );
    }

    final sinHalf = math.sin(_analogHalfAngle); // ~0.6691
    const double labelPad = 10.0;
    const double tipExtra = 2.0;
    const double pivotDropRatio = 0.28; // pivot sits 0.28*R below dialBottom
    // Top of needle tip sits (1 - 0.28)*R + 2 above dialBottom; reserve top margin for numbers.
    final double rFromW =
        ((inner.width * 0.5 - 4.0) / sinHalf) - labelPad;
    final double rFromH =
        (inner.height - (labelPad + tipExtra + 6.0)) / (1.0 - pivotDropRatio);
    final double radius = math.min(rFromW, rFromH).clamp(10.0, 2000.0);

    // Anchor at bottom for landscape dials; center gracefully if box is unusually tall
    final double maxBottom = inner.bottom - 2.0;
    final double centeredBottom = inner.center.dy + radius * 0.44;
    final double dialBottom = math.min(maxBottom, centeredBottom);
    final double pivotY = dialBottom + radius * pivotDropRatio;

    return AnalogVuDialGeometry(
      inner: inner,
      pivot: Offset(inner.center.dx, pivotY),
      radius: radius,
      labelRadius: radius + labelPad,
      dialBottom: dialBottom,
    );
  }

  Color get _primaryColor => switch (colorTheme) {
        'Frost Ice' => const Color(0xFFBBDDF5),
        'Broadcast' => const Color(0xFF22C55E),
        'Custom HEX' => customColor,
        _ => const Color(0xFF3CE6C8), // Studio Cyan
      };

  Color get _rmsColor => switch (colorTheme) {
        'Frost Ice' => const Color(0xFF5D8BB0),
        'Broadcast' => const Color(0xFF16A34A),
        'Custom HEX' => customColor.withValues(alpha: 0.58),
        _ => const Color(0xFF1A9D8F),
      };

  @override
  void paint(Canvas canvas, Size size) {
    if (style == 'Broadcast Level Meter') {
      _paintBroadcastLevelMeter(canvas, size);
    } else if (style == 'Flat Architectural VU') {
      if (dialStyle == 'Style 2') {
        _paintCurvedStudioVu(canvas, size);
      } else {
        _paintFlatArchitecturalVu(canvas, size);
      }
    } else if (style == 'Peak + RMS Pill' || (compact && style == 'Peak + RMS')) {
      _paintCompactPeakRmsPill(canvas, size);
    } else if (style == 'Cream Analog VU') {
      _paintAnalogVu(canvas, size, warmCream: true);
    } else if (style == 'Analog VU Needle') {
      _paintAnalogVu(canvas, size, warmCream: false);
    } else if (style == 'Studio LED') {
      _paintStudioLed(canvas, size);
    } else {
      _paintPeakRmsMeter(canvas, size);
    }
  }

  double _resolvedSingleNeedleDb() {
    if (overrideNeedleDb != null && overrideNeedleDb!.isFinite) {
      return overrideNeedleDb!.clamp(-20.0, 3.0);
    }
    return switch (channel) {
      'Left' => needleDbL,
      'Right' => needleDbR,
      'LRmax' => math.max(needleDbL, needleDbR),
      _ => (needleDbL + needleDbR) * 0.5,
    };
  }

  String _channelShortBadge() {
    return switch (channel) {
      'Left' => 'L',
      'Right' => 'R',
      'Mid' => 'M',
      'Side' => 'S',
      'LRmax' => 'LR',
      _ => 'M',
    };
  }

  /// Studio Curved Arc VU Needle (Style 2):
  /// Curved pale-ice arc (-20..0 VU) + vivid crimson overload arc (0..+3 VU),
  /// calibrated radiating ticks, sweeping orange needle bounded strictly by
  /// [computeAnalogDialGeometry], centered channel badge (M/L/R/S/LR), and
  /// configurable Peak/Clip LEDs.
  void _paintCurvedStudioVu(Canvas canvas, Size size) {
    if (backgroundColor != null) {
      canvas.drawRect(Offset.zero & size, Paint()..color = backgroundColor!);
    }
    final bool dual = !singleDial && channel == 'Stereo' && size.width >= 320.0;
    final int count = dual ? 2 : 1;
    const double gap = 10.0;
    final double dialW = (size.width - (count - 1) * gap) / count;

    const Color iceCol = Color(0xFFB4C3D6);
    const Color redCol = Color(0xFFFF261B);

    for (int d = 0; d < count; d++) {
      final Rect box = Rect.fromLTWH(d * (dialW + gap), 0, dialW, size.height);
      final g = computeAnalogDialGeometry(box);
      if (g.radius < 12.0) continue;

      canvas.save();
      canvas.clipRect(box);

      final double zeroAngle = vuDbToAngle(0.0);
      final double arcThick = (g.radius * 0.045).clamp(2.2, 4.5);
      final Rect arcRect = Rect.fromCircle(center: g.pivot, radius: g.radius);

      canvas.drawArc(
        arcRect,
        _analogStartAngle,
        zeroAngle - _analogStartAngle,
        false,
        Paint()
          ..color = iceCol
          ..style = PaintingStyle.stroke
          ..strokeWidth = arcThick
          ..strokeCap = StrokeCap.butt,
      );
      canvas.drawArc(
        arcRect,
        zeroAngle,
        _analogEndAngle - zeroAngle,
        false,
        Paint()
          ..color = redCol
          ..style = PaintingStyle.stroke
          ..strokeWidth = arcThick * 1.15
          ..strokeCap = StrokeCap.butt,
      );

      const ticks = [
        (-20.0, '20'),
        (-10.0, '10'),
        (-7.0, '7'),
        (-5.0, '5'),
        (-3.0, '3'),
        (-2.0, '2'),
        (-1.0, '1'),
        (0.0, '0'),
        (1.0, '1'),
        (2.0, '2'),
        (3.0, '3'),
      ];
      final bool showAll = g.inner.width >= 150.0;
      final bool showSparse = g.inner.width >= 82.0;

      for (final (vu, label) in ticks) {
        final angle = vuDbToAngle(vu);
        final bool isOver = vu > 0.0;
        final double tickInnerR = g.radius - (g.radius * 0.09).clamp(3.0, 8.0);
        final double tickOuterR = g.radius + (g.radius * 0.03).clamp(1.5, 4.0);
        final p1 = g.pointAt(angle, tickInnerR);
        final p2 = g.pointAt(angle, tickOuterR);
        canvas.drawLine(
          p1,
          p2,
          Paint()
            ..color = isOver ? redCol : iceCol
            ..strokeWidth = (vu == 0.0 || vu == -20.0 || vu == 3.0) ? 2.0 : 1.3,
        );

        final bool drawLabel = showAll ||
            (showSparse && (vu == -20.0 || vu == -10.0 || vu == -3.0 || vu == 0.0 || vu == 3.0));
        if (drawLabel) {
          final lp = g.pointAt(angle, g.labelRadius - 2.0);
          final tp = _VizText.cached(
            label,
            TextStyle(
              fontFamily: 'Consolas',
              fontSize: g.inner.height < 85.0 ? 7.5 : 8.8,
              fontWeight: FontWeight.w700,
              color: isOver ? redCol : iceCol,
            ),
          );
          final lx = (lp.dx - tp.width * 0.5)
              .clamp(g.inner.left, math.max(g.inner.left, g.inner.right - tp.width))
              .toDouble();
          final ly = (lp.dy - tp.height * 0.5)
              .clamp(g.inner.top, math.max(g.inner.top, g.inner.bottom - tp.height))
              .toDouble();
          tp.paint(canvas, Offset(lx, ly));
        }
      }

      // Centered channel indicator tag (M / L / R / S / LR) below arc
      if (g.inner.height >= 54.0) {
        final tag = dual ? (d == 0 ? 'L' : 'R') : _channelShortBadge();
        final tp = _VizText.cached(
          tag,
          TextStyle(
            fontFamily: 'Consolas',
            fontSize: g.inner.height < 85.0 ? 9.5 : 11.5,
            fontWeight: FontWeight.w800,
            color: iceCol.withValues(alpha: 0.72),
          ),
        );
        tp.paint(
          canvas,
          Offset(
            g.inner.center.dx - tp.width * 0.5,
            math.min(g.inner.bottom - tp.height - 2.0, g.dialBottom - tp.height - 4.0),
          ),
        );
      }

      final double db = dual ? (d == 0 ? needleDbL : needleDbR) : _resolvedSingleNeedleDb();
      final double nAngle = vuDbToAngle(db);
      final Offset tip = g.pointAt(nAngle, g.radius + 1.5);
      final Offset base = g.pointAt(nAngle, math.max(4.0, g.radius * 0.25));
      canvas.drawLine(
        base + const Offset(1.5, 0),
        tip + const Offset(1.5, 0),
        Paint()
          ..color = Colors.black.withValues(alpha: 0.35)
          ..strokeWidth = 3.0
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawLine(
        base,
        tip,
        Paint()
          ..color = const Color(0xFFFF7F00)
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round,
      );

      // Peak & Clip LED indicators (bottom-right)
      if ((showPeakIndicator || showClipIndicator) && g.inner.width >= 96.0) {
        final bool isPeak = dual
            ? (d == 0 ? peakWarnL : peakWarnR)
            : (channel == 'Right' ? peakWarnR : (channel == 'Left' ? peakWarnL : (peakWarnL || peakWarnR)));
        final bool isClip = dual
            ? (d == 0 ? clipL : clipR)
            : (channel == 'Right' ? clipR : (channel == 'Left' ? clipL : (clipL || clipR)));
        double rx = g.inner.right - 6.0;
        final double ly = g.inner.bottom - 7.0;
        if (showClipIndicator) {
          canvas.drawCircle(
            Offset(rx - 3.0, ly),
            2.8,
            Paint()..color = isClip ? redCol : const Color(0xFF3A1A1A),
          );
          rx -= 10.0;
        }
        if (showPeakIndicator) {
          canvas.drawCircle(
            Offset(rx - 3.0, ly),
            2.8,
            Paint()..color = isPeak ? const Color(0xFFFACC15) : const Color(0xFF3A3418),
          );
        }
      }

      canvas.restore();
    }
  }

  /// Modern Flat Architectural Linear-Scale VU Needle (Style 1):
  /// Straight pale-ice baseline `20 10 7 5 4 3 2 1 0` + vivid red overload `1 2 3`,
  /// percentage dots `0 20 40 60 80 100`, bold sweeping orange needle, and
  /// configurable Yellow Peak + Red Clip LED indicators.
  void _paintFlatArchitecturalVu(Canvas canvas, Size size) {
    if (backgroundColor != null) {
      canvas.drawRect(Offset.zero & size, Paint()..color = backgroundColor!);
    }
    final bool dual = !singleDial && channel == 'Stereo' && size.width >= 320.0;
    final int count = dual ? 2 : 1;
    const double gap = 10.0;
    final double dialW = (size.width - (count - 1) * gap) / count;

    for (int d = 0; d < count; d++) {
      final Rect box = Rect.fromLTWH(d * (dialW + gap), 0, dialW, size.height);
      final g = computeFlatVuGeometry(box);
      if (g.inner.width <= 12.0 || g.inner.height <= 12.0) continue;

      canvas.save();
      canvas.clipRect(box);

      final double barSpan = g.barRight - g.barLeft;
      final double zeroNorm = math.pow(20.0 / 23.0, 1.24).toDouble();
      final double zeroX = g.barLeft + zeroNorm * barSpan;
      final double slant = math.min(10.0, barSpan * 0.055);
      final double barThick = (g.inner.height * 0.055).clamp(2.5, 5.5);

      const Color iceCol = Color(0xFFB4C3D6);
      const Color redCol = Color(0xFFFF261B);

      // Pale ice-blue base bar (left wing angled up + flat body to 0 VU)
      final icePath = Path()
        ..moveTo(g.barLeft - slant * 0.65, g.tickTopY)
        ..lineTo(g.barLeft, g.barY)
        ..lineTo(zeroX, g.barY);
      canvas.drawPath(
        icePath,
        Paint()
          ..color = iceCol
          ..style = PaintingStyle.stroke
          ..strokeWidth = barThick
          ..strokeCap = StrokeCap.square
          ..strokeJoin = StrokeJoin.miter,
      );

      // Red overload bar (0 -> +3 VU with angled right wing)
      final redPath = Path()
        ..moveTo(zeroX, g.barY)
        ..lineTo(g.barRight, g.barY)
        ..lineTo(g.barRight + slant * 0.65, g.tickTopY);
      canvas.drawPath(
        redPath,
        Paint()
          ..color = redCol
          ..style = PaintingStyle.stroke
          ..strokeWidth = barThick * 1.15
          ..strokeCap = StrokeCap.square
          ..strokeJoin = StrokeJoin.miter,
      );

      // Calibrated VU tick marks & numbers
      const ticks = [
        (-20.0, '20'),
        (-10.0, '10'),
        (-7.0, '7'),
        (-5.0, '5'),
        (-4.0, '4'),
        (-3.0, '3'),
        (-2.0, '2'),
        (-1.0, '1'),
        (0.0, '0'),
        (1.0, '1'),
        (2.0, '2'),
        (3.0, '3'),
      ];
      final bool showAllLabels = g.inner.width >= 150.0;
      final bool showSparseLabels = g.inner.width >= 82.0;

      for (final (vu, label) in ticks) {
        final norm = math.pow((vu + 20.0) / 23.0, 1.24).toDouble();
        final double x = g.barLeft + norm * barSpan;
        final bool isOver = vu > 0.0;
        final double tickLean = (norm - 0.5) * slant * 0.7;
        final double tickW = (vu == 0.0 || vu == -20.0 || vu == 3.0) ? 2.2 : 1.5;

        canvas.drawLine(
          Offset(x, g.barY),
          Offset(x + tickLean, g.tickTopY),
          Paint()
            ..color = isOver ? redCol : iceCol
            ..strokeWidth = tickW,
        );

        final bool drawLabel = showAllLabels ||
            (showSparseLabels && (vu == -20.0 || vu == -10.0 || vu == -3.0 || vu == 0.0 || vu == 3.0));
        if (drawLabel) {
          final tp = _VizText.cached(
            label,
            TextStyle(
              fontFamily: 'Consolas',
              fontSize: g.inner.height < 85.0 ? 8.0 : 9.5,
              fontWeight: FontWeight.w700,
              color: isOver ? redCol : iceCol,
            ),
          );
          final double lx = (x + tickLean - tp.width * 0.5).clamp(
            g.inner.left,
            math.max(g.inner.left, g.inner.right - tp.width),
          );
          final double ly = math.max(g.inner.top, g.tickTopY - tp.height - 3.0);
          tp.paint(canvas, Offset(lx, ly));
        }
      }

      // Percentage modulation dots (0, 20, 40, 60, 80, 100) underneath -20..0 VU
      if (g.inner.height >= 64.0) {
        const pcts = [0, 20, 40, 60, 80, 100];
        for (int p = 0; p < pcts.length; p++) {
          final frac = p / (pcts.length - 1);
          final dx = g.barLeft + frac * (zeroX - g.barLeft);
          canvas.drawCircle(
            Offset(dx, g.dotY),
            1.7,
            Paint()..color = iceCol.withValues(alpha: 0.78),
          );
          if (showAllLabels && g.inner.height >= 82.0) {
            final tp = _VizText.cached(
              '${pcts[p]}',
              TextStyle(
                fontFamily: 'Consolas',
                fontSize: 7.5,
                fontWeight: FontWeight.w600,
                color: iceCol.withValues(alpha: 0.72),
              ),
            );
            tp.paint(
              canvas,
              Offset(
                (dx - tp.width * 0.5).clamp(g.inner.left, g.inner.right - tp.width),
                math.min(g.inner.bottom - tp.height, g.dotY + 3.0),
              ),
            );
          }
        }
      }

      // Bold sweeping orange needle clipped strictly to the calibrated scale band
      // [tickTopY .. barY + barThick * 0.65] so it never slashes through top numerals
      // or bottom percentage modulation dots!
      final double db = dual
          ? (d == 0 ? needleDbL : needleDbR)
          : _resolvedSingleNeedleDb();
      final Offset tip = g.needleTipForDb(db);
      final double needleBottomY = math.min(g.dotY - 4.0, g.barY + barThick * 0.65);
      canvas.save();
      canvas.clipRect(Rect.fromLTRB(
        g.inner.left,
        g.tickTopY - 1.0,
        g.inner.right,
        math.max(g.tickTopY + 2.0, needleBottomY),
      ));
      canvas.drawLine(
        g.pivot + const Offset(1.5, 0),
        tip + const Offset(1.5, 0),
        Paint()
          ..color = Colors.black.withValues(alpha: 0.35)
          ..strokeWidth = 3.0
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawLine(
        g.pivot,
        tip,
        Paint()
          ..color = const Color(0xFFFF7F00)
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round,
      );
      canvas.restore();

      // Peak (Yellow) & Clip (Red) LED Indicators (bottom-right, avoiding +3 numeral)
      if ((showPeakIndicator || showClipIndicator) && g.inner.width >= 104.0) {
        final bool isPeak = dual
            ? (d == 0 ? peakWarnL : peakWarnR)
            : (channel == 'Right' ? peakWarnR : (channel == 'Left' ? peakWarnL : (peakWarnL || peakWarnR)));
        final bool isClip = dual
            ? (d == 0 ? clipL : clipR)
            : (channel == 'Right' ? clipR : (channel == 'Left' ? clipL : (clipL || clipR)));
        final bool showLedText = g.inner.width >= 136.0;
        double rightCursor = g.inner.right - 6.0;
        final double ledY = g.inner.bottom - 8.0;

        void drawLed(String tag, bool lit, Color litCol, Color offCol) {
          if (showLedText) {
            final tp = _VizText.cached(
              tag,
              TextStyle(
                fontFamily: 'Consolas',
                fontSize: 7.5,
                fontWeight: FontWeight.w700,
                color: lit ? litCol : Colors.white.withValues(alpha: 0.36),
              ),
            );
            rightCursor -= tp.width;
            tp.paint(canvas, Offset(rightCursor, ledY - tp.height * 0.5));
            rightCursor -= 4.0;
          }
          rightCursor -= 3.2;
          if (lit) {
            canvas.drawCircle(
              Offset(rightCursor, ledY),
              5.4,
              Paint()..color = litCol.withValues(alpha: 0.30),
            );
          }
          canvas.drawCircle(
            Offset(rightCursor, ledY),
            3.0,
            Paint()..color = lit ? litCol : offCol,
          );
          rightCursor -= 8.0;
        }

        if (showClipIndicator) {
          drawLed('CLIP', isClip, const Color(0xFFFF261B), const Color(0xFF3A1A1A));
        }
        if (showPeakIndicator) {
          drawLed('PEAK', isPeak, const Color(0xFFFACC15), const Color(0xFF3A3418));
        }
      }

      canvas.restore();
    }
  }

  /// Compact Vertical Peak + RMS Bars with Solid Floating Readout Pill (Scenes 1, 4, 5):
  /// Calibrated left ticks `0, 6, 12, 24, 36, 50`, dual slim L/R bars + peak-hold `--`,
  /// and crisp solid accent pill (`-11.8LUFS` / `-5.62RMS` / `-8.22RMS`).
  void _paintCompactPeakRmsPill(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    const double topPad = 6.0;
    const double bottomPad = 6.0;
    const double minDb = -60.0;
    const double maxDb = 0.0;
    final double meterTop = topPad;
    final double meterBottom = math.max(meterTop + 24.0, size.height - bottomPad);
    final double meterH = meterBottom - meterTop;

    double dbToY(double db) {
      final norm = (maxDb - db.clamp(minDb, maxDb)) / (maxDb - minDb);
      return meterTop + norm * meterH;
    }

    final Color barColor = pillBgColor ?? _primaryColor;
    final Color wellColor = wellBgColor ?? const Color(0xFF1D2430);

    final bool showTicks = size.width >= 68.0;
    final bool showPill = size.width >= 96.0;
    final double scaleW = showTicks ? 24.0 : 4.0;
    final double barW = (size.width >= 115.0) ? 9.5 : 7.0;
    const double barGap = 4.0;
    final double barsLeft = scaleW + 4.0;
    final double barsRight = barsLeft + barW * 2.0 + barGap;

    // Calibrated dB tick marks (0, 6, 12, 24, 36, 50)
    if (showTicks) {
      const ticks = [0.0, -6.0, -12.0, -24.0, -36.0, -50.0];
      double? lastY;
      for (final db in ticks) {
        final y = dbToY(db);
        if (lastY != null && (y - lastY).abs() < 11.0) continue;
        lastY = y;
        final label = db == 0.0 ? '0' : '${db.abs().round()}';
        final tp = _VizText.cached(
          label,
          TextStyle(
            fontFamily: 'Consolas',
            fontSize: 8.5,
            fontWeight: FontWeight.w600,
            color: barColor.withValues(alpha: 0.78),
          ),
        );
        tp.paint(canvas, Offset(scaleW - tp.width - 3.0, y - tp.height * 0.5));
        canvas.drawLine(
          Offset(scaleW - 1.0, y),
          Offset(scaleW + 2.0, y),
          Paint()
            ..color = barColor.withValues(alpha: 0.55)
            ..strokeWidth = 0.9,
        );
      }
    }

    // Dual slim L/R vertical bars + peak-hold dashes
    final double pkL = (VizMath.ampToDb(peakL, floorDb: minDb) + calDb).clamp(minDb, maxDb);
    final double pkR = (VizMath.ampToDb(peakR, floorDb: minDb) + calDb).clamp(minDb, maxDb);
    final double rmL = (VizMath.ampToDb(rmsL, floorDb: minDb) + calDb).clamp(minDb, maxDb);
    final double rmR = (VizMath.ampToDb(rmsR, floorDb: minDb) + calDb).clamp(minDb, maxDb);
    final double hdL = (VizMath.ampToDb(peakHoldL, floorDb: minDb) + calDb).clamp(minDb, maxDb);
    final double hdR = (VizMath.ampToDb(peakHoldR, floorDb: minDb) + calDb).clamp(minDb, maxDb);

    void drawSlimBar(int idx, double pkDb, double rmDb, double holdDb, bool clipped) {
      final double bx = barsLeft + idx * (barW + barGap);
      canvas.drawRect(
        Rect.fromLTWH(bx, meterTop, barW, meterH),
        Paint()..color = wellColor,
      );
      final double pkY = dbToY(pkDb);
      if (meterBottom - pkY > 0.6) {
        canvas.drawRect(
          Rect.fromLTWH(bx, pkY, barW, meterBottom - pkY),
          Paint()..color = barColor.withValues(alpha: 0.55),
        );
      }
      final double rmY = dbToY(rmDb);
      if (meterBottom - rmY > 0.6) {
        canvas.drawRect(
          Rect.fromLTWH(bx, rmY, barW, meterBottom - rmY),
          Paint()..color = barColor,
        );
      }
      if (holdDb > minDb + 0.5) {
        final double hy = dbToY(holdDb);
        canvas.drawLine(
          Offset(bx, hy),
          Offset(bx + barW, hy),
          Paint()
            ..color = clipped ? const Color(0xFFFF4D6A) : barColor
            ..strokeWidth = 1.5,
        );
      }
    }

    drawSlimBar(0, pkL, rmL, hdL, clipL);
    drawSlimBar(1, pkR, rmR, hdR, clipR);

    // Crisp solid rectangular readout pill (-11.8LUFS / -5.62RMS / -8.22RMS)
    if (showPill) {
      final double pillLeft = barsRight + 5.0;
      final double availW = size.width - pillLeft - 3.0;
      if (availW >= 38.0) {
        final String text;
        if (showLufsInPill) {
          final double v = (lufsDb != null && lufsDb!.isFinite && lufsDb! > -68.5)
              ? lufsDb!.clamp(-70.0, 6.0)
              : -70.0;
          text = v <= -68.5 ? '--LUFS' : '${v.toStringAsFixed(1)}LUFS';
        } else {
          final double avgRms = (rmL + rmR) * 0.5;
          text = avgRms <= minDb + 0.5 ? '--RMS' : '${avgRms.toStringAsFixed(2)}RMS';
        }

        final double fs = availW >= 68.0 ? 10.0 : 8.5;
        final tp = TextPainter(
          text: TextSpan(
            text: text,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: fs,
              fontWeight: FontWeight.w800,
              color: const Color(0xFF0A0D12),
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        try {
          final double pw = math.min(availW, tp.width + 8.0);
          final double ph = tp.height + 6.0;
          final double py = meterTop + (meterH * 0.14).clamp(2.0, math.max(2.0, meterH - ph - 2.0));
          canvas.drawRect(
            Rect.fromLTWH(pillLeft, py, pw, ph),
            Paint()..color = barColor,
          );
          canvas.save();
          canvas.clipRect(Rect.fromLTWH(pillLeft, py, pw, ph));
          tp.paint(canvas, Offset(pillLeft + (pw - tp.width) * 0.5, py + 3.0));
          canvas.restore();
        } finally {
          tp.dispose();
        }
      }
    }

    canvas.restore();
  }

  /// Broadcast-grade Horizontal Precision Level Meter:
  /// -60..0 dB with 1 dB ticks, Green -> Yellow -> Red broadcast gradient,
  /// crisp yellow peak-hold markers, subtle RMS core, and square red CLIP LEDs.
  void _paintBroadcastLevelMeter(Canvas canvas, Size size) {
    const double topPad = 8.0;
    const double leftPad = 32.0;
    const double clipW = 14.0;
    const double clipGap = 5.0;
    const double rightReadoutW = 66.0;
    const double minDb = -60.0;
    const double maxDb = 0.0;

    final double barW = math.max(
      80.0,
      size.width - leftPad - clipGap - clipW - rightReadoutW - 10.0,
    );
    final double clipX = leftPad + barW + clipGap;
    final double availH = math.max(54.0, size.height - topPad - 10.0);
    final double rulerTop = topPad + 2.0;
    final double barsTop = rulerTop + 16.0;
    final double barsBottom = topPad + availH - 16.0;
    final bool stereo = channel == 'Stereo';
    final double totalBarsH = math.max(26.0, barsBottom - barsTop);
    final double rowGap = 5.0;
    final double rowH = stereo ? math.max(12.0, (totalBarsH - rowGap) * 0.5) : math.min(34.0, totalBarsH);

    double dbToX(double db) {
      final norm = ((db.clamp(minDb, maxDb) - minDb) / (maxDb - minDb));
      return leftPad + norm * barW;
    }

    // Precision 1 dB ruler ticks (top & bottom of meter rails)
    final minorTickPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.14)
      ..strokeWidth = 0.7;
    final medTickPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.30)
      ..strokeWidth = 0.9;
    final majorTickPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.52)
      ..strokeWidth = 1.0;

    for (int db = -60; db <= 0; db++) {
      final x = dbToX(db.toDouble());
      final isMajor = db % 6 == 0 || db == -3 || db == -9;
      final isMed = db % 3 == 0;
      final tickLen = isMajor ? 5.0 : (isMed ? 3.5 : 2.0);
      final p = isMajor ? majorTickPaint : (isMed ? medTickPaint : minorTickPaint);

      canvas.drawLine(Offset(x, barsTop - 1.5), Offset(x, barsTop - 1.5 - tickLen), p);
      canvas.drawLine(Offset(x, barsBottom + 1.5), Offset(x, barsBottom + 1.5 + tickLen), p);

      if (db % 6 == 0 || db == -3) {
        final label = '$db';
        final tp = _VizText.cached(
          label,
          TextStyle(
            fontFamily: 'Consolas',
            fontSize: 8.0,
            fontWeight: db == 0 ? FontWeight.w700 : FontWeight.w500,
            color: db >= -3
                ? const Color(0xFFFF6B81)
                : (db >= -12
                    ? const Color(0xFFFACC15)
                    : Colors.white.withValues(alpha: 0.55)),
          ),
        );
        tp.paint(canvas, Offset(x - tp.width * 0.5, rulerTop - 1.0));
        tp.paint(canvas, Offset(x - tp.width * 0.5, barsBottom + 6.5));
      }
    }

    // Subtle vertical gridlines at -48, -36, -24, -18, -12, -6, -3
    for (final gdb in const [-48, -36, -24, -18, -12, -6, -3]) {
      final x = dbToX(gdb.toDouble());
      canvas.drawLine(
        Offset(x, barsTop),
        Offset(x, barsBottom),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.06)
          ..strokeWidth = 0.7,
      );
    }

    // Draw L & R horizontal level rails
    final Gradient audGrad = const LinearGradient(
      colors: [
        Color(0xFF15803D), // -60 dB deep green
        Color(0xFF22C55E), // -24 dB vivid emerald
        Color(0xFF84CC16), // -18 dB lime transition
        Color(0xFFFACC15), // -12 dB broadcast yellow
        Color(0xFFF97316), // -6 dB hot orange
        Color(0xFFEF4444), // -2..0 dB peak red
      ],
      stops: [0.0, 0.60, 0.70, 0.80, 0.90, 1.0],
    );

    void drawChannelBar(
      double y,
      String chLabel,
      double pkAmp,
      double rmsAmp,
      double holdAmp,
      bool clipped,
    ) {
      final pkDb = (VizMath.ampToDb(pkAmp, floorDb: minDb) + calDb).clamp(minDb, maxDb);
      final rmsDb = (VizMath.ampToDb(rmsAmp, floorDb: minDb) + calDb).clamp(minDb, maxDb);
      final holdDb = (VizMath.ampToDb(holdAmp, floorDb: minDb) + calDb).clamp(minDb, maxDb);

      // Left channel badge (L / R)
      final ltp = _VizText.cached(
        chLabel,
        const TextStyle(
          fontFamily: 'Consolas',
          fontSize: 10.0,
          fontWeight: FontWeight.w700,
          color: Color(0xFFD1D5DB),
        ),
      );
      ltp.paint(canvas, Offset(12.0, y + (rowH - ltp.height) * 0.5));

      // Recessed dark meter trough
      final trough = Rect.fromLTWH(leftPad, y, barW, rowH);
      canvas.drawRRect(
        RRect.fromRectAndRadius(trough, const Radius.circular(2.0)),
        Paint()..color = AppColors.meterWell,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(trough, const Radius.circular(2.0)),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.12)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8,
      );

      // Active peak fill bar (Green->Yellow->Red gradient)
      final pkW = (dbToX(pkDb) - leftPad).clamp(0.0, barW);
      if (pkW > 0.8) {
        final fillRect = Rect.fromLTWH(leftPad + 1, y + 1, math.max(0.0, pkW - 1), rowH - 2);
        canvas.drawRect(
          fillRect,
          Paint()..shader = audGrad.createShader(trough),
        );
      }

      // Subtle inner RMS highlight trace (shows loudness body inside peak transients)
      final rmsW = (dbToX(rmsDb) - leftPad).clamp(0.0, barW);
      if (rmsW > 1.0) {
        canvas.drawRect(
          Rect.fromLTWH(leftPad + 1, y + rowH * 0.35, math.max(0.0, rmsW - 1), math.max(2.0, rowH * 0.30)),
          Paint()..color = Colors.white.withValues(alpha: 0.24),
        );
      }

      // Crisp yellow/red Peak Hold marker tick (2px wide)
      if (holdDb > minDb + 0.8) {
        final hx = dbToX(holdDb).clamp(leftPad + 1.0, leftPad + barW - 2.0);
        canvas.drawRect(
          Rect.fromLTWH(hx, y + 0.5, 2.2, rowH - 1.0),
          Paint()
            ..color = holdDb >= -3.0
                ? const Color(0xFFFF3B5C)
                : const Color(0xFFFEF08A),
        );
      }

      // Dedicated square Clip LED at 0 dB
      final clipRect = Rect.fromLTWH(clipX, y, clipW, rowH);
      canvas.drawRRect(
        RRect.fromRectAndRadius(clipRect, const Radius.circular(2.0)),
        Paint()
          ..color = clipped
              ? const Color(0xFFFF1744)
              : const Color(0xFF1F1215),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(clipRect, const Radius.circular(2.0)),
        Paint()
          ..color = clipped
              ? const Color(0xFFFF8A80)
              : Colors.white.withValues(alpha: 0.14)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8,
      );

      // Right numeric dBFS peak readout
      final dbStr = pkDb <= minDb + 0.5 ? '-inf' : '${pkDb.toStringAsFixed(1)} dB';
      _VizText.drawDynamic(
        canvas,
        dbStr,
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          color: clipped || pkDb >= -3.0
              ? const Color(0xFFFF4D6A)
              : Colors.white.withValues(alpha: 0.88),
        ),
        (tp) => Offset(
          size.width - tp.width - 8.0,
          y + (rowH - tp.height) * 0.5,
        ),
      );
    }

    if (stereo) {
      drawChannelBar(barsTop, 'L', peakL, rmsL, peakHoldL, clipL);
      drawChannelBar(barsTop + rowH + rowGap, 'R', peakR, rmsR, peakHoldR, clipR);
    } else if (channel == 'LRmax') {
      drawChannelBar(
        barsTop + (totalBarsH - rowH) * 0.5,
        'LR',
        math.max(peakL, peakR),
        math.max(rmsL, rmsR),
        math.max(peakHoldL, peakHoldR),
        clipL || clipR,
      );
    } else {
      final isRight = channel == 'Right';
      final chLbl = switch (channel) {
        'Right' => 'R',
        'Mid' => 'M',
        'Side' => 'S',
        _ => 'L',
      };
      drawChannelBar(
        barsTop + (totalBarsH - rowH) * 0.5,
        chLbl,
        isRight ? peakR : peakL,
        isRight ? rmsR : rmsL,
        isRight ? peakHoldR : peakHoldL,
        isRight ? clipR : clipL,
      );
    }
  }

  void _paintPeakRmsMeter(Canvas canvas, Size size) {
    const double topPad = 8.0;
    const double bottomPad = 14.0;
    const double minDb = -60.0;
    const double maxDb = 0.0;

    final double meterTop = topPad;
    final double meterBottom = math.max(meterTop + 36.0, size.height - bottomPad);
    final double meterH = meterBottom - meterTop;

    double dbToY(double db) {
      final norm = ((maxDb - db.clamp(minDb, maxDb)) / (maxDb - minDb));
      return meterTop + norm * meterH;
    }

    // Center the sleek vertical peak+RMS console cleanly inside the wide bar
    final double panelW = math.min(size.width - 24.0, 560.0);
    final double left = (size.width - panelW) * 0.5;
    final double scaleLeft = left;
    final double laneLeft = left + 36.0;
    final double laneRight = left + panelW - 120.0;
    final double laneW = math.max(60.0, laneRight - laneLeft);

    // Horizontal calibrated dB scale ticks (0, -6, -12, -18, -24, -36, -50)
    const ticks = [0.0, -6.0, -12.0, -18.0, -24.0, -36.0, -50.0];
    double? lastY;
    for (final db in ticks) {
      final y = dbToY(db);
      if (lastY != null && (y - lastY).abs() < 13.0) continue;
      lastY = y;
      final isZero = db == 0.0;
      canvas.drawLine(
        Offset(laneLeft - 4, y),
        Offset(laneRight + 4, y),
        Paint()
          ..color = isZero
              ? const Color(0xFFFF4D6A).withValues(alpha: 0.45)
              : Colors.white.withValues(alpha: 0.08)
          ..strokeWidth = isZero ? 1.0 : 0.7,
      );
      final tp = _VizText.cached(
        db == 0 ? '0' : '${db.round()}',
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 8.5,
          color: isZero
              ? const Color(0xFFFF6B81)
              : Colors.white.withValues(alpha: 0.46),
        ),
      );
      tp.paint(canvas, Offset(scaleLeft + 28 - tp.width, y - tp.height * 0.5));
    }

    // Draw L and R dual Peak + RMS vertical columns
    final double peakDbL = (VizMath.ampToDb(peakL, floorDb: minDb) + calDb).clamp(minDb, maxDb);
    final double peakDbR = (VizMath.ampToDb(peakR, floorDb: minDb) + calDb).clamp(minDb, maxDb);
    final double rmsDbL = (VizMath.ampToDb(rmsL, floorDb: minDb) + calDb).clamp(minDb, maxDb);
    final double rmsDbR = (VizMath.ampToDb(rmsR, floorDb: minDb) + calDb).clamp(minDb, maxDb);
    final double holdDbL = (VizMath.ampToDb(peakHoldL, floorDb: minDb) + calDb).clamp(minDb, maxDb);
    final double holdDbR = (VizMath.ampToDb(peakHoldR, floorDb: minDb) + calDb).clamp(minDb, maxDb);

    final bool stereo = channel == 'Stereo';
    final int cols = stereo ? 2 : 1;
    const double colGap = 12.0;
    final double colW = (laneW - (cols - 1) * colGap) / cols;

    void drawChannelColumn(
      int idx,
      String chLabel,
      double pkDb,
      double rmsDb,
      double holdDb,
      bool clipped,
    ) {
      final cx = laneLeft + idx * (colW + colGap);
      final bgRect = Rect.fromLTWH(cx, meterTop, colW, meterH);
      canvas.drawRRect(
        RRect.fromRectAndRadius(bgRect, const Radius.circular(3)),
        Paint()..color = AppColors.meterWell,
      );

      // Peak fill (outer bright translucent column)
      final pkY = dbToY(pkDb);
      final pkH = meterBottom - pkY;
      if (pkH > 0.8) {
        final pkRect = Rect.fromLTWH(cx + 2, pkY, colW - 4, pkH);
        final Paint pkPaint = Paint();
        if (colorTheme == 'Broadcast') {
          pkPaint.shader = const LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [
              Color(0xFF16A34A),
              Color(0xFF22C55E),
              Color(0xFFFACC15),
              Color(0xFFFF4D6A),
            ],
            stops: [0.0, 0.65, 0.85, 1.0],
          ).createShader(bgRect);
        } else {
          pkPaint.color = _primaryColor.withValues(alpha: 0.35);
        }
        canvas.drawRRect(
          RRect.fromRectAndRadius(pkRect, const Radius.circular(2)),
          pkPaint,
        );
      }

      // RMS core fill (inner solid studio bar)
      final rmsY = dbToY(rmsDb);
      final rmsH = meterBottom - rmsY;
      if (rmsH > 0.8) {
        final inset = math.max(5.0, colW * 0.14);
        final rmsRect = Rect.fromLTWH(cx + inset, rmsY, colW - inset * 2, rmsH);
        canvas.drawRRect(
          RRect.fromRectAndRadius(rmsRect, const Radius.circular(2)),
          Paint()..color = colorTheme == 'Broadcast' ? const Color(0xFF4ADE80) : _rmsColor,
        );
      }

      // Crisp bright Peak-Hold cap line
      if (holdDb > minDb + 0.5) {
        final hy = dbToY(holdDb);
        canvas.drawLine(
          Offset(cx + 2, hy),
          Offset(cx + colW - 2, hy),
          Paint()
            ..color = clipped ? const Color(0xFFFF4D6A) : _primaryColor
            ..strokeWidth = 2.0,
        );
      }

      // Channel label beneath column
      final ltp = _VizText.cached(
        chLabel,
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 9,
          fontWeight: FontWeight.w600,
          color: clipped ? const Color(0xFFFF4D6A) : Colors.white.withValues(alpha: 0.58),
        ),
      );
      ltp.paint(canvas, Offset(cx + (colW - ltp.width) * 0.5, meterBottom + 2));
    }

    if (stereo) {
      drawChannelColumn(0, 'L', peakDbL, rmsDbL, holdDbL, clipL);
      drawChannelColumn(1, 'R', peakDbR, rmsDbR, holdDbR, clipR);
    } else if (channel == 'LRmax') {
      drawChannelColumn(
        0,
        'LR',
        math.max(peakDbL, peakDbR),
        math.max(rmsDbL, rmsDbR),
        math.max(holdDbL, holdDbR),
        clipL || clipR,
      );
    } else if (channel == 'Right') {
      drawChannelColumn(0, 'R', peakDbR, rmsDbR, holdDbR, clipR);
    } else {
      drawChannelColumn(0, _channelShortBadge(), peakDbL, rmsDbL, holdDbL, clipL);
    }

    // Floating Digital Readout Card (RMS + PEAK + CLIP)
    final double avgRmsDb = stereo
        ? (rmsDbL + rmsDbR) * 0.5
        : (channel == 'LRmax'
              ? math.max(rmsDbL, rmsDbR)
              : (channel == 'Right' ? rmsDbR : rmsDbL));
    final double maxPkDb = (stereo || channel == 'LRmax')
        ? math.max(holdDbL, holdDbR)
        : (channel == 'Right' ? holdDbR : holdDbL);
    final String rmsStr = avgRmsDb <= minDb + 0.5 ? '-inf' : avgRmsDb.toStringAsFixed(2);
    final String pkStr = maxPkDb <= minDb + 0.5 ? '-inf' : maxPkDb.toStringAsFixed(1);

    final double badgeH = math.min(76.0, math.max(44.0, meterH));
    final badgeRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(laneRight + 14, meterTop + (meterH - badgeH) * 0.5, 106, badgeH),
      const Radius.circular(6),
    );
    canvas.drawRRect(badgeRect, Paint()..color = AppColors.meterWell);
    canvas.drawRRect(
      badgeRect,
      Paint()
        ..color = _primaryColor.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    canvas.save();
    canvas.clipRRect(badgeRect);
    final compactBadge = badgeH < 66.0;
    _VizText.drawDynamic(
      canvas,
      rmsStr,
      TextStyle(
        fontFamily: 'Consolas',
        fontSize: compactBadge ? 14 : 16,
        fontWeight: FontWeight.w700,
        color: _primaryColor,
      ),
      (tp) => Offset(
        badgeRect.left + (badgeRect.width - tp.width) * 0.5,
        badgeRect.top + (compactBadge ? 6.0 : 10.0),
      ),
    );

    if (!compactBadge) {
      final rmsTagTp = _VizText.cached(
        'dBFS RMS',
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 8.5,
          color: Colors.white.withValues(alpha: 0.50),
        ),
      );
      rmsTagTp.paint(
        canvas,
        Offset(
          badgeRect.left + (badgeRect.width - rmsTagTp.width) * 0.5,
          badgeRect.top + 31,
        ),
      );
    }

    _VizText.drawDynamic(
      canvas,
      'PK $pkStr dB',
      TextStyle(
        fontFamily: 'Consolas',
        fontSize: compactBadge ? 9.5 : 10.0,
        fontWeight: FontWeight.w600,
        color: (clipL || clipR)
            ? const Color(0xFFFF4D6A)
            : Colors.white.withValues(alpha: 0.85),
      ),
      (tp) => Offset(
        badgeRect.left + (badgeRect.width - tp.width) * 0.5,
        compactBadge
            ? (badgeRect.bottom - tp.height - 5.0)
            : (badgeRect.top + 50.0),
      ),
    );
    canvas.restore();
  }

  void _paintAnalogVu(Canvas canvas, Size size, {required bool warmCream}) {
    const double topPad = 6.0;
    final double h = math.max(54.0, size.height - topPad - 6.0);
    final bool stereo = channel == 'Stereo';
    if (stereo) {
      final double halfW = (size.width - 26.0) * 0.5;
      _drawSingleAnalogDial(
        canvas,
        Rect.fromLTWH(9.0, topPad, halfW, h),
        'LEFT VU',
        needleDbL,
        clipL,
        warmCream: warmCream,
      );
      _drawSingleAnalogDial(
        canvas,
        Rect.fromLTWH(17.0 + halfW, topPad, halfW, h),
        'RIGHT VU',
        needleDbR,
        clipR,
        warmCream: warmCream,
      );
    } else {
      final double w = math.min(size.width - 18.0, 420.0);
      _drawSingleAnalogDial(
        canvas,
        Rect.fromLTWH((size.width - w) * 0.5, topPad, w, h),
        '${channel.toUpperCase()} VU',
        channel == 'Right' ? needleDbR : needleDbL,
        channel == 'Right' ? clipR : clipL,
        warmCream: warmCream,
      );
    }
  }

  void _drawSingleAnalogDial(
    Canvas canvas,
    Rect rect,
    String title,
    double vuDb,
    bool clipped, {
    required bool warmCream,
  }) {
    final g = computeAnalogDialGeometry(rect);
    if (g.radius <= 0.0) return;

    // Outer bakelite/metal bezel frame
    final outerRRect = RRect.fromRectAndRadius(rect, const Radius.circular(3.0));
    canvas.drawRRect(
      outerRRect,
      Paint()..color = warmCream ? const Color(0xFF14161A) : AppColors.meterWell,
    );
    canvas.drawRRect(
      outerRRect,
      Paint()
        ..color = warmCream
            ? const Color(0xFF2D323A)
            : Colors.white.withValues(alpha: 0.12)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    final innerRRect = RRect.fromRectAndRadius(g.inner, const Radius.circular(2.0));
    if (warmCream) {
      // Warm backlit cream analog VU dial face
      const faceGrad = RadialGradient(
        center: Alignment(0.0, 0.25),
        radius: 1.05,
        colors: [
          Color(0xFFF3EBD6),
          Color(0xFFE3D5B4),
          Color(0xFFCBB891),
        ],
      );
      canvas.drawRRect(innerRRect, Paint()..shader = faceGrad.createShader(g.inner));
    }

    canvas.save();
    canvas.clipRRect(innerRRect);

    final pivot = g.pivot;
    final radius = g.radius;
    final zeroAngle = vuDbToAngle(0.0);

    final Color normalInk =
        warmCream ? const Color(0xFF1F2329) : Colors.white.withValues(alpha: 0.68);
    final Color redInk =
        warmCream ? const Color(0xFFC81E1E) : const Color(0xFFFF4D6A);

    // Calibrated arc scale (-20..0 VU normal, 0..+3 VU overload red)
    canvas.drawArc(
      Rect.fromCircle(center: pivot, radius: radius),
      _analogStartAngle,
      zeroAngle - _analogStartAngle,
      false,
      Paint()
        ..color = normalInk
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );
    canvas.drawArc(
      Rect.fromCircle(center: pivot, radius: radius),
      zeroAngle,
      _analogEndAngle - zeroAngle,
      false,
      Paint()
        ..color = redInk
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6,
    );

    // Tick marks & calibration numerals
    const marks = [-20, -10, -7, -5, -3, -1, 0, 1, 2, 3];
    final showNumbers = g.inner.width >= 110.0 && g.inner.height >= 64.0;
    for (final m in marks) {
      final a = vuDbToAngle(m.toDouble());
      final rIn = radius - 5.5;
      final rOut = radius + 2.0;
      final isRed = m > 0;
      canvas.drawLine(
        Offset(pivot.dx + math.cos(a) * rIn, pivot.dy + math.sin(a) * rIn),
        Offset(pivot.dx + math.cos(a) * rOut, pivot.dy + math.sin(a) * rOut),
        Paint()
          ..color = isRed ? redInk : normalInk
          ..strokeWidth = m == 0 ? 1.6 : 1.0,
      );
      if (showNumbers && const [-20, -10, -7, -5, -3, 0, 3].contains(m)) {
        final tp = _VizText.cached(
          m > 0 ? '+$m' : '$m',
          TextStyle(
            fontFamily: 'Consolas',
            fontSize: 8.0,
            fontWeight: m == 0 ? FontWeight.w800 : FontWeight.w600,
            color: isRed
                ? redInk
                : (warmCream
                    ? const Color(0xFF27272A)
                    : Colors.white.withValues(alpha: 0.72)),
          ),
        );
        final lx = (pivot.dx + math.cos(a) * g.labelRadius - tp.width * 0.5)
            .clamp(g.inner.left + 2.0, g.inner.right - tp.width - 2.0);
        final ly = (pivot.dy + math.sin(a) * g.labelRadius - tp.height * 0.5)
            .clamp(g.inner.top + 1.0, g.inner.bottom - tp.height - 1.0);
        tp.paint(canvas, Offset(lx, ly));
      }
    }

    // Center "VU" silkscreen legend
    final vuTag = _VizText.cached(
      'VU',
      TextStyle(
        fontFamily: 'Consolas',
        fontSize: 9.0,
        fontWeight: FontWeight.w800,
        letterSpacing: 1.0,
        color: warmCream
            ? const Color(0xFF27272A).withValues(alpha: 0.78)
            : Colors.white.withValues(alpha: 0.38),
      ),
    );
    vuTag.paint(
      canvas,
      Offset(
        g.inner.center.dx - vuTag.width * 0.5,
        (g.dialBottom - radius * 0.28 - vuTag.height * 0.5)
            .clamp(g.inner.top + 16.0, g.inner.bottom - vuTag.height - 10.0),
      ),
    );

    // Clipped analog needle with subtle cast shadow
    final needleAngle = vuDbToAngle(vuDb);
    final tip = Offset(
      pivot.dx + math.cos(needleAngle) * (radius + 2.0),
      pivot.dy + math.sin(needleAngle) * (radius + 2.0),
    );
    if (warmCream) {
      canvas.drawLine(
        pivot + const Offset(1.2, 1.2),
        tip + const Offset(1.2, 1.2),
        Paint()
          ..color = Colors.black.withValues(alpha: 0.24)
          ..strokeWidth = 1.8
          ..strokeCap = StrokeCap.round,
      );
    }
    canvas.drawLine(
      pivot,
      tip,
      Paint()
        ..color = warmCream ? const Color(0xFF111317) : _primaryColor
        ..strokeWidth = 1.7
        ..strokeCap = StrokeCap.round,
    );

    // Pivot cap at dial bottom
    canvas.drawCircle(
      Offset(g.inner.center.dx, g.dialBottom),
      5.5,
      Paint()..color = warmCream ? const Color(0xFF1E2025) : const Color(0xFF272C35),
    );

    // Title & top-right Peak (Yellow) + Clip (Red) LEDs
    final titleTp = _VizText.cached(
      title,
      TextStyle(
        fontFamily: 'Consolas',
        fontSize: 8.0,
        fontWeight: FontWeight.w700,
        color: warmCream
            ? const Color(0xFF27272A).withValues(alpha: 0.85)
            : Colors.white.withValues(alpha: 0.55),
      ),
    );
    titleTp.paint(
      canvas,
      Offset(g.inner.left + 6.0, g.inner.bottom - titleTp.height - 3.0),
    );

    final bool isPeak = title.startsWith('RIGHT')
        ? peakWarnR
        : (title.startsWith('LEFT') ? peakWarnL : (peakWarnL || peakWarnR));
    if (showPeakIndicator) {
      final double px = g.inner.right - (showClipIndicator ? 18.0 : 8.0);
      if (isPeak) {
        canvas.drawCircle(
          Offset(px, g.inner.top + 8.0),
          5.0,
          Paint()..color = const Color(0xFFFACC15).withValues(alpha: 0.34),
        );
      }
      canvas.drawCircle(
        Offset(px, g.inner.top + 8.0),
        3.0,
        Paint()
          ..color = isPeak
              ? const Color(0xFFFACC15)
              : (warmCream ? const Color(0x444D3D10) : const Color(0xFF2F2C1E)),
      );
    }
    if (showClipIndicator) {
      if (clipped) {
        canvas.drawCircle(
          Offset(g.inner.right - 8.0, g.inner.top + 8.0),
          5.0,
          Paint()..color = const Color(0xFFEF4444).withValues(alpha: 0.36),
        );
      }
      canvas.drawCircle(
        Offset(g.inner.right - 8.0, g.inner.top + 8.0),
        3.0,
        Paint()
          ..color = clipped
              ? const Color(0xFFEF4444)
              : (warmCream ? const Color(0x44451A1A) : const Color(0xFF282D38)),
      );
    }

    canvas.restore();
  }

  void _paintStudioLed(Canvas canvas, Size size) {
    const double topPad = 10.0;
    const double leftPad = 32.0;
    const double rightPad = 78.0;
    const double minDb = -54.0;
    const double maxDb = 0.0;

    final double barW = math.max(60.0, size.width - leftPad - rightPad);
    final double midY = topPad + (size.height - topPad - 22.0) * 0.5;
    const double rowH = 18.0;

    void drawHorizontalLedRow(double y, String label, double amp, double holdAmp) {
      final db = (VizMath.ampToDb(amp, floorDb: minDb) + calDb).clamp(minDb, maxDb);
      final holdDb = (VizMath.ampToDb(holdAmp, floorDb: minDb) + calDb).clamp(minDb, maxDb);
      final norm = (db - minDb) / (maxDb - minDb);
      final holdNorm = (holdDb - minDb) / (maxDb - minDb);

      final ltp = _VizText.cached(
        label,
        const TextStyle(
          fontFamily: 'Consolas',
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      );
      ltp.paint(canvas, Offset(12, y + (rowH - ltp.height) * 0.5));

      const int segs = 48;
      final double step = barW / segs;
      final double segW = math.max(2.0, step - 2.0);
      final int lit = (norm * segs).round().clamp(0, segs);
      final int holdIdx = (holdNorm * segs).round().clamp(0, segs - 1);

      for (int i = 0; i < segs; i++) {
        final segDb = minDb + (i / (segs - 1)) * (maxDb - minDb);
        Color activeCol;
        if (colorTheme == 'Broadcast') {
          activeCol = segDb >= -3.0
              ? const Color(0xFFFF4D6A)
              : (segDb >= -12.0 ? const Color(0xFFFACC15) : const Color(0xFF22C55E));
        } else {
          activeCol = segDb >= -3.0 ? const Color(0xFFFF4D6A) : _primaryColor;
        }
        final isLit = i < lit || (holdNorm > 0.02 && i == holdIdx);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(leftPad + i * step, y, segW, rowH),
            const Radius.circular(1.5),
          ),
          Paint()..color = isLit ? activeCol : Colors.white.withValues(alpha: 0.07),
        );
      }

      final dbText = db <= minDb + 0.5 ? '-inf dB' : '${db.toStringAsFixed(1)} dB';
      _VizText.drawDynamic(
        canvas,
        dbText,
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 9.5,
          fontWeight: FontWeight.w600,
          color: db >= -1.0 ? const Color(0xFFFF4D6A) : Colors.white.withValues(alpha: 0.8),
        ),
        (dtp) => Offset(size.width - dtp.width - 10, y + (rowH - dtp.height) * 0.5),
      );
    }

    if (channel == 'Stereo') {
      drawHorizontalLedRow(midY - rowH - 4, 'L', peakL, peakHoldL);
      drawHorizontalLedRow(midY + 4, 'R', peakR, peakHoldR);
    } else if (channel == 'LRmax') {
      drawHorizontalLedRow(
        midY - rowH * 0.5,
        'LR',
        math.max(peakL, peakR),
        math.max(peakHoldL, peakHoldR),
      );
    } else if (channel == 'Right') {
      drawHorizontalLedRow(midY - rowH * 0.5, 'R', peakR, peakHoldR);
    } else {
      drawHorizontalLedRow(
        midY - rowH * 0.5,
        _channelShortBadge(),
        peakL,
        peakHoldL,
      );
    }

    // Bottom dB scale ticks
    for (final db in const [-54, -42, -30, -18, -12, -6, -3, 0]) {
      final x = leftPad + ((db - minDb) / (maxDb - minDb)) * barW;
      final tp = _VizText.cached(
        '$db',
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 8.0,
          color: db == 0 ? const Color(0xFFFF6B81) : Colors.white.withValues(alpha: 0.45),
        ),
      );
      tp.paint(canvas, Offset(x - tp.width * 0.5, midY + rowH + 10));
    }
  }

  @override
  bool shouldRepaint(covariant VuMeterPainter old) {
    if (frameSeq != null && old.frameSeq != null) {
      return frameSeq != old.frameSeq ||
          style != old.style ||
          colorTheme != old.colorTheme ||
          customColor != old.customColor ||
          channel != old.channel ||
          calDb != old.calDb ||
          showPeakIndicator != old.showPeakIndicator ||
          showClipIndicator != old.showClipIndicator ||
          peakWarnL != old.peakWarnL ||
          peakWarnR != old.peakWarnR ||
          clipL != old.clipL ||
          clipR != old.clipR ||
          backgroundColor != old.backgroundColor ||
          pillBgColor != old.pillBgColor ||
          wellBgColor != old.wellBgColor ||
          compact != old.compact ||
          singleDial != old.singleDial ||
          showLufsInPill != old.showLufsInPill ||
          dialStyle != old.dialStyle ||
          overrideNeedleDb != old.overrideNeedleDb;
    }
    return true;
  }
}

// 4. WAVEFORM PAINTER

class WaveformPainter extends CustomPainter {
  final List<WaveSlice> history;
  final int maxSlices;
  final String style; // Dual-Lane Stereo | Spectral RGB | Dual-Lane Spectral | Sunset Coral | Crimson Neon | Thermal Heat | 3-Band DJ RGB | Neon Violet | Transient Bars | Static HEX
  final String colorMode; // Multi-Band | Color Map | Static
  final Color staticColor;
  final String channel; // Left / Right | Mid / Side | Left | Right | Mid | Side | Stereo (legacy)
  final String loopMode; // Scrolling | Static
  final int sweepIndex;
  final bool showPeakHistory;
  final bool leftToRight;
  final bool compact;
  final Color? backgroundColor;
  final String colorMap;
  final String channel1; // Optional explicit Ch1 (Left | Right | Mid | Side)
  final String channel2; // Optional explicit Ch2 (Off | Left | Right | Mid | Side)
  final String historyMode; // Off | Fast | Slow
  final double speed; // 0.25..3.0 visible time-window speed
  final int? frameSeq;

  const WaveformPainter({
    required this.history,
    required this.maxSlices,
    required this.style,
    this.colorMode = 'Multi-Band',
    required this.staticColor,
    required this.channel,
    this.loopMode = 'Scrolling',
    this.sweepIndex = 0,
    required this.showPeakHistory,
    required this.leftToRight,
    this.compact = false,
    this.backgroundColor,
    this.colorMap = 'Ultraviolet Magma',
    this.channel1 = '',
    this.channel2 = '',
    this.historyMode = 'Off',
    this.speed = 1.0,
    this.frameSeq,
  });

  /// Single-source time-window mapping across the entire `0.25x .. 3.0x` range
  /// (at `0.25x` shows full [maxSlices] buffer; at `1.0x` shows 25% of buffer;
  /// at `3.0x` zooms to the fastest 30-slice window).
  static int visibleSlicesForSpeed(int maxSlices, double speed) {
    final int cap = math.max(30, maxSlices);
    final double nominal = cap * 0.25;
    return (nominal / speed.clamp(0.25, 3.0)).round().clamp(30, cap);
  }

  int get _effectiveVisibleSlices => visibleSlicesForSpeed(maxSlices, speed);

  List<WaveSlice> get _visibleHistory {
    if (loopMode == 'Static') return history;
    final vis = _effectiveVisibleSlices;
    if (history.length <= vis) return history;
    return history.sublist(history.length - vis);
  }

  (double pk, double rm, double hist) _singleChannelMetric(WaveSlice s, String ch) {
    switch (ch) {
      case 'Right':
        return (s.peakR.clamp(0.0, 1.0), s.rmsR.clamp(0.0, 1.0), s.histPeakR.clamp(0.0, 1.0));
      case 'Mid':
        final mPk = (s.midPeak > 0.0 ? s.midPeak : (s.peakL + s.peakR) * 0.5).clamp(0.0, 1.0);
        final mRm = (s.midRms > 0.0 ? s.midRms : (s.rmsL + s.rmsR) * 0.5).clamp(0.0, 1.0);
        final mHs = (s.histMid > 0.0 ? s.histMid : mPk).clamp(0.0, 1.0);
        return (mPk, mRm, mHs);
      case 'Side':
        final sPk = (s.sidePeak > 0.0 ? s.sidePeak : (s.peakL - s.peakR).abs()).clamp(0.0, 1.0);
        final sRm = (s.sideRms > 0.0 ? s.sideRms : (s.rmsL - s.rmsR).abs()).clamp(0.0, 1.0);
        final sHs = (s.histSide > 0.0 ? s.histSide : sPk).clamp(0.0, 1.0);
        return (sPk, sRm, sHs);
      case 'Left':
      default:
        return (s.peakL.clamp(0.0, 1.0), s.rmsL.clamp(0.0, 1.0), s.histPeakL.clamp(0.0, 1.0));
    }
  }

  /// Perceptual spectral-centroid RGB color (pink-weighted Low/Mid/High):
  /// Deep scarlet bass -> vivid magenta/violet mid -> electric cyan treble -> warm yellow/white transients.
  static Color spectralRgbFromBands(double eLow, double eMid, double eHigh, double peak) {
    final l = eLow * 0.72;
    final m = eMid * 1.35;
    final h = eHigh * 2.45;
    final sum = l + m + h;
    if (sum < 1e-6) return const Color(0xFF4C1D35);
    // Centroid in [0.0 (pure sub) .. 1.0 (pure air)]
    final c = ((m * 0.52 + h * 1.0) / sum).clamp(0.0, 1.0);
    final Color base;
    if (c < 0.30) {
      base = Color.lerp(const Color(0xFFE62038), const Color(0xFFFF3B6B), c / 0.30)!;
    } else if (c < 0.58) {
      base = Color.lerp(const Color(0xFFFF3B6B), const Color(0xFFB54CFF), (c - 0.30) / 0.28)!;
    } else if (c < 0.82) {
      base = Color.lerp(const Color(0xFFB54CFF), const Color(0xFF38B6FF), (c - 0.58) / 0.24)!;
    } else {
      base = Color.lerp(const Color(0xFF38B6FF), const Color(0xFF7DF9FF), (c - 0.82) / 0.18)!;
    }
    if (peak > 0.78) {
      return Color.lerp(base, const Color(0xFFFFF4C2), ((peak - 0.78) / 0.22) * 0.45)!;
    }
    return base;
  }

  Color _slicePeakColor(WaveSlice s) {
    final peak = math.max(s.peakL, s.peakR).clamp(0.0, 1.0);
    if (colorMode == 'Static' && style != 'Sunset Coral' && style != 'Crimson Neon') {
      return staticColor;
    }
    if (colorMode == 'Color Map' && style != 'Sunset Coral' && style != 'Crimson Neon') {
      final lut = VizMath.spectrogramColorLut(colorMap);
      return lut[(peak * 255.0).round().clamp(24, 255)];
    }
    switch (style) {
      case 'Spectral RGB':
        return spectralRgbFromBands(s.eLow, s.eMid, s.eHigh, peak);
      case 'Sunset Coral':
        // Scene 4: crimson-magenta quiet -> vivid coral-orange transients (#C9184A -> #F47C5C -> #F59375)
        if (peak < 0.35) {
          return Color.lerp(const Color(0xFFC9184A), const Color(0xFFE1524A), peak / 0.35)!;
        }
        return Color.lerp(const Color(0xFFE1524A), const Color(0xFFF59375), (peak - 0.35) / 0.65)!;
      case 'Crimson Neon':
        // Scene 5: fiery crimson -> hot neon pink-magenta transient crest (#C9182B -> #F6406B -> #FF85B3)
        if (peak < 0.45) {
          return Color.lerp(const Color(0xFFB81424), const Color(0xFFF6406B), peak / 0.45)!;
        }
        return Color.lerp(const Color(0xFFF6406B), const Color(0xFFFF96C2), (peak - 0.45) / 0.55)!;
      case '3-Band DJ RGB':
        final double l = (s.eLow.isFinite && s.eLow > 0.0) ? s.eLow : 0.0;
        final double m = (s.eMid.isFinite && s.eMid > 0.0) ? s.eMid : 0.0;
        final double h = (s.eHigh.isFinite && s.eHigh > 0.0) ? s.eHigh : 0.0;
        final sum = l + m + h;
        if (!sum.isFinite || sum < 1e-6) return const Color(0xFF475569);
        final maxE = math.max(l, math.max(m, h));
        if (!maxE.isFinite || maxE <= 0.0) return const Color(0xFF475569);
        final r = ((l / maxE) * 235 + 20).round().clamp(35, 255);
        final g = ((m / maxE) * 235 + 20).round().clamp(35, 255);
        final b = ((h / maxE) * 235 + 20).round().clamp(35, 255);
        return Color.fromARGB(255, r, g, b);
      case 'Neon Violet':
        return Color.lerp(const Color(0xFF6366F1), const Color(0xFFE879F9), peak)!;
      case 'Static HEX':
        return staticColor;
      case 'Transient Bars':
        return Color.lerp(staticColor.withValues(alpha: 0.7), Colors.white, peak)!;
      case 'Thermal Heat':
      default:
        if (peak < 0.45) {
          return Color.lerp(const Color(0xFF6B21A8), const Color(0xFFEA580C), peak / 0.45)!;
        }
        return Color.lerp(const Color(0xFFEA580C), const Color(0xFFFFF7ED), (peak - 0.45) / 0.55)!;
    }
  }

  Color _sliceRmsColor(WaveSlice s) {
    if (colorMode == 'Static' && style != 'Sunset Coral' && style != 'Crimson Neon') {
      return Color.lerp(staticColor, Colors.white, 0.25)!;
    }
    if (colorMode == 'Color Map' && style != 'Sunset Coral' && style != 'Crimson Neon') {
      return Color.lerp(_slicePeakColor(s), Colors.white, 0.28)!;
    }
    switch (style) {
      case 'Spectral RGB':
        return Color.lerp(_slicePeakColor(s), const Color(0xFF280515), 0.32)!;
      case 'Sunset Coral':
        return const Color(0xFF5A0C08).withValues(alpha: 0.72);
      case 'Crimson Neon':
        return const Color(0xFF48020A).withValues(alpha: 0.70);
      case '3-Band DJ RGB':
        return Color.lerp(_slicePeakColor(s), Colors.white, 0.35)!;
      case 'Neon Violet':
        return const Color(0xFFC4B5FD);
      case 'Static HEX':
        return Color.lerp(staticColor, Colors.white, 0.25)!;
      case 'Thermal Heat':
      default:
        return const Color(0xFF9333EA).withValues(alpha: 0.85);
    }
  }

  double _sliceX(int i, int len, double plotW, double colW) {
    if (loopMode == 'Static') {
      return i * colW;
    }
    return leftToRight ? (len - 1 - i) * colW : plotW - (len - i) * colW;
  }

  void _paintStaticSweepCursor(Canvas canvas, double plotW, double top, double bottom) {
    if (loopMode != 'Static' || maxSlices <= 0) return;
    final double colW = plotW / maxSlices;
    final double sx = (sweepIndex % maxSlices) * colW;
    canvas.drawLine(
      Offset(sx, top),
      Offset(sx, bottom),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.82)
        ..strokeWidth = 1.4,
    );
  }

  (double pkA, double rmA, double pkB, double rmB) _channelValues(WaveSlice s) {
    if (channel1.isNotEmpty) {
      final a = _singleChannelMetric(s, channel1);
      if (channel2.isEmpty || channel2 == 'Off') {
        return (a.$1, a.$2, a.$1, a.$2);
      }
      final b = _singleChannelMetric(s, channel2);
      return (a.$1, a.$2, b.$1, b.$2);
    }
    switch (channel) {
      case 'Mid / Side':
        final mPk = s.midPeak > 0.0 ? s.midPeak : (s.peakL + s.peakR) * 0.5;
        final sPk = s.sidePeak > 0.0 ? s.sidePeak : (s.peakL - s.peakR).abs();
        final mRm = s.midRms > 0.0 ? s.midRms : (s.rmsL + s.rmsR) * 0.5;
        final sRm = s.sideRms > 0.0 ? s.sideRms : (s.rmsL - s.rmsR).abs();
        return (mPk.clamp(0.0, 1.0), mRm.clamp(0.0, 1.0), sPk.clamp(0.0, 1.0), sRm.clamp(0.0, 1.0));
      case 'Mid':
        final mPk = (s.midPeak > 0.0 ? s.midPeak : (s.peakL + s.peakR) * 0.5).clamp(0.0, 1.0);
        final mRm = (s.midRms > 0.0 ? s.midRms : (s.rmsL + s.rmsR) * 0.5).clamp(0.0, 1.0);
        return (mPk, mRm, mPk, mRm);
      case 'Side':
        final sPk = (s.sidePeak > 0.0 ? s.sidePeak : (s.peakL - s.peakR).abs()).clamp(0.0, 1.0);
        final sRm = (s.sideRms > 0.0 ? s.sideRms : (s.rmsL - s.rmsR).abs()).clamp(0.0, 1.0);
        return (sPk, sRm, sPk, sRm);
      case 'Left':
        return (s.peakL.clamp(0.0, 1.0), s.rmsL.clamp(0.0, 1.0), s.peakL.clamp(0.0, 1.0), s.rmsL.clamp(0.0, 1.0));
      case 'Right':
        return (s.peakR.clamp(0.0, 1.0), s.rmsR.clamp(0.0, 1.0), s.peakR.clamp(0.0, 1.0), s.rmsR.clamp(0.0, 1.0));
      case 'Left / Right':
      case 'Stereo':
      default:
        return (s.peakL.clamp(0.0, 1.0), s.rmsL.clamp(0.0, 1.0), s.peakR.clamp(0.0, 1.0), s.rmsR.clamp(0.0, 1.0));
    }
  }

  (double hA, double hB) _historyValues(WaveSlice s) {
    if (channel1.isNotEmpty) {
      final a = _singleChannelMetric(s, channel1).$3;
      final b = (channel2.isEmpty || channel2 == 'Off')
          ? a
          : _singleChannelMetric(s, channel2).$3;
      return (a, b);
    }
    if (channel == 'Mid / Side') {
      return (s.histMid.clamp(0.0, 1.0), s.histSide.clamp(0.0, 1.0));
    }
    return (s.histPeakL.clamp(0.0, 1.0), s.histPeakR.clamp(0.0, 1.0));
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (backgroundColor != null) {
      canvas.drawRect(Offset.zero & size, Paint()..color = backgroundColor!);
    }
    if (style == 'Dual-Lane Stereo') {
      _paintDualLaneStereo(canvas, size);
      return;
    }
    if (style == 'Dual-Lane Spectral') {
      _paintDualLaneSpectral(canvas, size);
      return;
    }
    final double topPad = compact ? 2.0 : 6.0;
    final double bottomPad = compact ? 2.0 : 6.0;
    final double drawH = math.max(20.0, size.height - topPad - bottomPad);
    final double centerY = topPad + drawH * 0.5;
    final double halfH = drawH * (compact ? 0.49 : 0.46);

    if (!compact) {
      canvas.drawLine(
        Offset(0, centerY),
        Offset(size.width, centerY),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.08)
          ..strokeWidth = 0.8,
      );
    }

    final visHistory = _visibleHistory;
    if (visHistory.isEmpty) return;

    final int denom = loopMode == 'Static' ? maxSlices : _effectiveVisibleSlices;
    final double colW = size.width / math.max(1, denom);
    final Paint paint = Paint()..style = PaintingStyle.fill;
    final bool isTransientBars = style == 'Transient Bars';
    final bool isVividStrip = style == 'Spectral RGB' ||
        style == 'Sunset Coral' ||
        style == 'Crimson Neon';
    final bool drawHistEnvelope = historyMode != 'Off';

    for (int i = 0; i < visHistory.length; i++) {
      final s = visHistory[i];
      final double x = _sliceX(i, visHistory.length, size.width, colW);
      final (pkTop, rmTop, pkBot, rmBot) = _channelValues(s);

      final double drawW = isTransientBars
          ? math.max(1.2, colW - 1.2)
          : (isVividStrip ? math.max(1.0, colW + 0.35) : colW + 0.6);

      if (drawHistEnvelope) {
        final (hA, hB) = _historyValues(s);
        final double envUp = hA * halfH;
        final double envDn = hB * halfH;
        if (envUp + envDn > 0.6) {
          paint.color = _slicePeakColor(s).withValues(alpha: 0.24);
          canvas.drawRect(
            Rect.fromLTWH(x, centerY - envUp, drawW, envUp + envDn),
            paint,
          );
        }
      }

      if (showPeakHistory) {
        final double hUp = pkTop * halfH;
        final double hDn = pkBot * halfH;
        if (hUp + hDn > 0.6) {
          paint.color = _slicePeakColor(s).withValues(
            alpha: isVividStrip ? 0.96 : (isTransientBars ? 0.92 : 0.78),
          );
          canvas.drawRect(
            Rect.fromLTWH(x, centerY - hUp, drawW, hUp + hDn),
            paint,
          );
        }
      }

      final double rUp = rmTop * halfH;
      final double rDn = rmBot * halfH;
      if (rUp + rDn > 0.6) {
        paint.color = _sliceRmsColor(s);
        canvas.drawRect(
          Rect.fromLTWH(x, centerY - rUp, drawW, rUp + rDn),
          paint,
        );
      }
    }
    _paintStaticSweepCursor(canvas, size.width, topPad, size.height - bottomPad);
  }

  /// Dual-Lane Spectral Waveform (Mid/Side or Left/Right):
  /// Crisp spectral RGB fill with dark transient peak striations and optional Peak History crest.
  void _paintDualLaneSpectral(Canvas canvas, Size size) {
    final visHistory = _visibleHistory;
    if (visHistory.isEmpty) {
      return;
    }
    final bool dualLane = channel1.isNotEmpty
        ? (channel2.isNotEmpty && channel2 != 'Off')
        : (channel == 'Left / Right' ||
            channel == 'Mid / Side' ||
            channel == 'Stereo');
    final bool isMidSide = channel1.isEmpty && (channel == 'Mid / Side' || compact);
    final double topLaneH = dualLane ? size.height * 0.54 : size.height;
    final double botLaneTop = topLaneH + 2.0;
    final double botLaneH = math.max(10.0, size.height - botLaneTop);
    final double topCy = topLaneH * 0.5;
    final double botCy = botLaneTop + botLaneH * 0.5;
    final double topHalf = topLaneH * 0.47;
    final double botHalf = botLaneH * 0.47;

    final int denom = loopMode == 'Static' ? maxSlices : _effectiveVisibleSlices;
    final double colW = size.width / math.max(1, denom);
    final double drawW = math.max(1.0, colW + 0.35);
    final Paint paint = Paint()..style = PaintingStyle.fill;
    final Paint peakCrestPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.78)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;
    final Path? topCrest = showPeakHistory && !compact ? Path() : null;
    bool topCrestStarted = false;
    final bool drawHistEnvelope = historyMode != 'Off';
    final lut = VizMath.spectrogramColorLut(colorMap);

    for (int i = 0; i < visHistory.length; i++) {
      final s = visHistory[i];
      final double x = _sliceX(i, visHistory.length, size.width, colW);
      final (pkA, rmA, pkB, rmB) = isMidSide && dualLane
          ? (
              (s.midPeak > 0.0 ? s.midPeak : (s.peakL + s.peakR) * 0.5).clamp(0.0, 1.0),
              (s.midRms > 0.0 ? s.midRms : (s.rmsL + s.rmsR) * 0.5).clamp(0.0, 1.0),
              (s.sidePeak > 0.0 ? s.sidePeak : (s.peakL - s.peakR).abs()).clamp(0.0, 1.0),
              (s.sideRms > 0.0 ? s.sideRms : (s.rmsL - s.rmsR).abs()).clamp(0.0, 1.0),
            )
          : _channelValues(s);

      if (drawHistEnvelope) {
        final (hA, hB) = _historyValues(s);
        final double ehA = hA * topHalf;
        if (ehA > 0.5) {
          paint.color = Colors.white.withValues(alpha: 0.16);
          canvas.drawRect(Rect.fromLTWH(x, topCy - ehA, drawW, ehA * 2.0), paint);
        }
        if (dualLane) {
          final double ehB = hB * botHalf;
          if (ehB > 0.5) {
            paint.color = Colors.white.withValues(alpha: 0.14);
            canvas.drawRect(Rect.fromLTWH(x, botCy - ehB, drawW, ehB * 2.0), paint);
          }
        }
      }

      final double mH = pkA * topHalf;
      if (mH > 0.5) {
        final Color baseCol = colorMode == 'Static'
            ? staticColor
            : (colorMode == 'Color Map'
                  ? lut[(pkA * 255.0).round().clamp(24, 255)]
                  : (s.midColor ?? spectralRgbFromBands(s.eLow, s.eMid, s.eHigh, pkA)));
        paint.color = baseCol;
        final double stripeW = (colW >= 1.6 && (i & 1) == 1 && pkA > rmA + 0.08)
            ? math.max(0.9, colW * 0.72)
            : drawW;
        canvas.drawRect(Rect.fromLTWH(x, topCy - mH, stripeW, mH * 2.0), paint);
        if (topCrest != null) {
          if (!topCrestStarted) {
            topCrest.moveTo(x, topCy - mH);
            topCrestStarted = true;
          } else {
            topCrest.lineTo(x, topCy - mH);
          }
        }
      }
      if (dualLane) {
        final double sH = pkB * botHalf;
        if (sH > 0.5) {
          final Color sideCol = colorMode == 'Static'
              ? staticColor.withValues(alpha: 0.82)
              : (colorMode == 'Color Map'
                    ? lut[(pkB * 255.0).round().clamp(24, 255)]
                    : (s.sideColor ?? Color.lerp(const Color(0xFF3673F1), const Color(0xFF67F3D8), pkB)!));
          paint.color = sideCol;
          final double stripeW = (colW >= 1.6 && (i & 1) == 1 && pkB > rmB + 0.08)
              ? math.max(0.9, colW * 0.72)
              : drawW;
          canvas.drawRect(Rect.fromLTWH(x, botCy - sH, stripeW, sH * 2.0), paint);
        }
      }
    }
    if (topCrest != null && topCrestStarted) {
      canvas.drawPath(topCrest, peakCrestPaint);
    }
    _paintStaticSweepCursor(canvas, size.width, 0.0, size.height);
  }

  /// Dual-Lane Stereo Waveform:
  /// Top = L channel, Bottom = R channel, deep studio emerald peak envelope
  /// (#1F5B42) + crisp pale-mint inner RMS core (#C8E6D8), 0 dB centerlines,
  /// -6/-12 dB reference dashes, and bright red vertical live playhead cursor.
  void _paintDualLaneStereo(Canvas canvas, Size size) {
    const double topPad = 6.0;
    const double bottomPad = 4.0;
    const double rightScaleW = 34.0;
    final double plotW = math.max(60.0, size.width - rightScaleW);
    final double totalH = math.max(44.0, size.height - topPad - bottomPad);
    final bool splitStereo = channel1.isNotEmpty
        ? (channel2.isNotEmpty && channel2 != 'Off')
        : (channel == 'Left / Right' ||
            channel == 'Mid / Side' ||
            channel == 'Stereo');
    final bool isMidSide = channel1.isNotEmpty
        ? (channel1 == 'Mid' && channel2 == 'Side')
        : channel == 'Mid / Side';
    final double laneGap = splitStereo ? 3.0 : 0.0;
    final double laneH = splitStereo ? (totalH - laneGap) * 0.5 : totalH;
    final visHistory = _visibleHistory;
    final int denom = loopMode == 'Static' ? maxSlices : _effectiveVisibleSlices;
    final bool drawHistEnvelope = historyMode != 'Off';
    final lut = VizMath.spectrogramColorLut(colorMap);

    String tagFor(String ch) => switch (ch) {
          'Left' => 'L',
          'Right' => 'R',
          'Mid' => 'M',
          'Side' => 'S',
          _ => 'L',
        };

    void drawLane(double laneTop, String tag, bool isSecondLane) {
      final Rect laneRect = Rect.fromLTWH(0, laneTop, plotW, laneH);
      canvas.drawRect(laneRect, Paint()..color = AppColors.meterWell);

      final double cy = laneTop + laneH * 0.5;
      final double halfH = laneH * 0.46;

      // Subtle -6 dB (0.50) and -12 dB (0.25) horizontal reference lines
      final refPaint = Paint()
        ..color = const Color(0xFF34D399).withValues(alpha: 0.11)
        ..strokeWidth = 0.7;
      for (final frac in const [0.50, 0.25]) {
        canvas.drawLine(Offset(0, cy - halfH * frac), Offset(plotW, cy - halfH * frac), refPaint);
        canvas.drawLine(Offset(0, cy + halfH * frac), Offset(plotW, cy + halfH * frac), refPaint);
      }

      // Crisp 0 dB centerline
      canvas.drawLine(
        Offset(0, cy),
        Offset(plotW, cy),
        Paint()
          ..color = const Color(0xFF34D399).withValues(alpha: 0.26)
          ..strokeWidth = 0.8,
      );

      // Channel tag top-left of lane
      final tagTp = _VizText.cached(
        tag,
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 8.5,
          fontWeight: FontWeight.w700,
          color: const Color(0xFF6EE7B7).withValues(alpha: 0.65),
        ),
      );
      tagTp.paint(canvas, Offset(6, laneTop + 3));

      // Right-side dB ticks (+0 / -inf)
      final zeroTp = _VizText.cached(
        '0',
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 7.5,
          color: Colors.white.withValues(alpha: 0.35),
        ),
      );
      zeroTp.paint(canvas, Offset(plotW + 5, laneTop + 1));
      final infTp = _VizText.cached(
        '-∞',
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 7.5,
          color: Colors.white.withValues(alpha: 0.42),
        ),
      );
      infTp.paint(canvas, Offset(plotW + 5, cy - infTp.height * 0.5));

      if (visHistory.isEmpty) return;

      final double colW = plotW / math.max(1, denom);
      final Paint peakFill = Paint()..color = const Color(0xFF1F5B42);
      final Paint peakRim = Paint()..color = const Color(0xFF34D399).withValues(alpha: 0.75);
      final Paint rmsCore = Paint()..color = const Color(0xFFC8E6D8).withValues(alpha: 0.90);

      for (int i = 0; i < visHistory.length; i++) {
        final s = visHistory[i];
        final double x = _sliceX(i, visHistory.length, plotW, colW);
        final (pkA, rmA, pkB, rmB) = _channelValues(s);
        final double pk = isSecondLane ? pkB : pkA;
        final double rm = isSecondLane ? rmB : rmA;

        if (drawHistEnvelope) {
          final (hA, hB) = _historyValues(s);
          final double eh = (isSecondLane ? hB : hA) * halfH;
          if (eh > 0.5) {
            canvas.drawRect(
              Rect.fromLTWH(x, cy - eh, colW + 0.6, eh * 2.0),
              Paint()..color = Colors.white.withValues(alpha: 0.14),
            );
          }
        }

        final double pH = pk * halfH;
        if (pH > 0.5) {
          if (colorMode == 'Multi-Band') {
            peakFill.color = (isSecondLane && isMidSide
                    ? (s.sideColor ?? const Color(0xFF38BDF8))
                    : spectralRgbFromBands(s.eLow, s.eMid, s.eHigh, pk))
                .withValues(alpha: 0.88);
          } else if (colorMode == 'Color Map') {
            peakFill.color = lut[(pk * 255.0).round().clamp(24, 255)];
          } else {
            peakFill.color = staticColor.withValues(alpha: 0.55);
          }
          canvas.drawRect(
            Rect.fromLTWH(x, cy - pH, colW + 0.6, pH * 2.0),
            peakFill,
          );
          if (showPeakHistory) {
            canvas.drawRect(Rect.fromLTWH(x, cy - pH, colW + 0.5, 1.1), peakRim);
            canvas.drawRect(Rect.fromLTWH(x, cy + pH - 1.1, colW + 0.5, 1.1), peakRim);
          }
        }

        final double rH = math.min(pH, rm * halfH);
        if (rH > 0.5) {
          canvas.drawRect(
            Rect.fromLTWH(x, cy - rH, colW + 0.5, rH * 2.0),
            rmsCore,
          );
        }
      }
    }

    if (splitStereo) {
      final tag1 = channel1.isNotEmpty ? tagFor(channel1) : (isMidSide ? 'M' : 'L');
      final tag2 = channel2.isNotEmpty && channel2 != 'Off'
          ? tagFor(channel2)
          : (isMidSide ? 'S' : 'R');
      drawLane(topPad, tag1, false);
      canvas.drawLine(
        Offset(0, topPad + laneH + laneGap * 0.5),
        Offset(size.width, topPad + laneH + laneGap * 0.5),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.16)
          ..strokeWidth = 1.0,
      );
      drawLane(topPad + laneH + laneGap, tag2, true);
    } else {
      final tag = channel1.isNotEmpty
          ? tagFor(channel1)
          : (channel == 'Right'
              ? 'R'
              : (channel == 'Mid' ? 'M' : (channel == 'Side' ? 'S' : 'L')));
      drawLane(topPad, tag, false);
    }

    // Right-scale vertical border & live playhead cursor
    canvas.drawLine(
      Offset(plotW, topPad),
      Offset(plotW, size.height - bottomPad),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.14)
        ..strokeWidth = 0.8,
    );
    if (loopMode == 'Static') {
      _paintStaticSweepCursor(canvas, plotW, topPad, size.height - bottomPad);
    } else {
      final double cursorX = leftToRight ? 2.0 : (plotW - 2.0);
      canvas.drawLine(
        Offset(cursorX, topPad),
        Offset(cursorX, size.height - bottomPad),
        Paint()
          ..color = const Color(0xFFEF4444)
          ..strokeWidth = 1.6,
      );
    }
  }

  @override
  bool shouldRepaint(covariant WaveformPainter old) {
    if (frameSeq != null && old.frameSeq != null) {
      return frameSeq != old.frameSeq ||
          style != old.style ||
          colorMode != old.colorMode ||
          staticColor != old.staticColor ||
          channel != old.channel ||
          loopMode != old.loopMode ||
          sweepIndex != old.sweepIndex ||
          showPeakHistory != old.showPeakHistory ||
          compact != old.compact ||
          leftToRight != old.leftToRight ||
          backgroundColor != old.backgroundColor ||
          maxSlices != old.maxSlices ||
          colorMap != old.colorMap ||
          channel1 != old.channel1 ||
          channel2 != old.channel2 ||
          historyMode != old.historyMode ||
          speed != old.speed;
    }
    return true;
  }
}

// 5. SPECTROGRAM PAINTER

class SpectrogramPainter extends CustomPainter {
  final List<List<double>> history;
  final int maxHistory;
  final String palette;
  final String scale; // Logarithmic | Mel | Linear
  final String mode; // Classic | Sharp | Sharper
  final String orientation; // Horizontal | Vertical
  final String loopMode; // Scrolling | Static
  final int sweepIndex;
  final bool leftToRight;
  final double tiltDbPerOct;
  final bool showFreqOverlay;
  final bool showPianoOverlay;
  final double sampleRate;
  final ui.Image? waterfallImage; // Optional 128-bin GPU texture (1 draw call @ 60fps)
  final ui.Image? Function()? getWaterfallImage;
  final bool verticalScrollUp; // Authentic upward waterfall (dy < 0)
  final bool compact;
  final double fade; // 0.0..1.0 trailing edge fade into floor
  final double speed; // 0.25..3.0 GPU texture time-window zoom
  final double sweepFraction; // 0.0..1.0 Static sweep cursor position
  final int? frameSeq;

  const SpectrogramPainter({
    super.repaint,
    required this.history,
    required this.maxHistory,
    required this.palette,
    this.scale = 'Logarithmic',
    this.mode = 'Sharp',
    required this.orientation,
    required this.loopMode,
    required this.sweepIndex,
    required this.leftToRight,
    required this.tiltDbPerOct,
    required this.showFreqOverlay,
    required this.showPianoOverlay,
    this.sampleRate = 48000.0,
    this.waterfallImage,
    this.getWaterfallImage,
    this.verticalScrollUp = true,
    this.compact = false,
    this.fade = 0.0,
    this.speed = 1.0,
    this.sweepFraction = 0.0,
    this.frameSeq,
  });

  /// Applies 1D frequency-axis harmonic ridge contrast (`Classic` | `Sharp` | `Sharper`)
  /// ONCE per incoming FFT frame at ingest time (zero per-frame paint loop overhead).
  static void applySpectrogramMode(
    List<double> src,
    List<double> dst,
    String mode,
  ) {
    final int n = math.min(src.length, dst.length);
    if (n <= 0) return;
    if (mode == 'Classic' || n < 3) {
      for (int i = 0; i < n; i++) {
        final v = src[i];
        dst[i] = (v.isFinite && v > 0.0) ? v : 0.0;
      }
      return;
    }
    final double gain = mode == 'Sharper' ? 0.85 : 0.42;
    final double floorSuppress = mode == 'Sharper' ? 0.82 : 0.92;
    for (int i = 0; i < n; i++) {
      final c = (src[i].isFinite && src[i] > 0.0) ? src[i] : 0.0;
      final l = (i > 0 && src[i - 1].isFinite && src[i - 1] > 0.0) ? src[i - 1] : c;
      final r = (i + 1 < n && src[i + 1].isFinite && src[i + 1] > 0.0) ? src[i + 1] : c;
      final avg = (l + r) * 0.5;
      final diff = c - avg;
      final enhanced = diff > 0.0
          ? c + diff * gain
          : (c * floorSuppress).clamp(0.0, c);
      dst[i] = enhanced.clamp(0.0, 4.0);
    }
  }

  /// Cached resampling LUT mapping display bins `0..rows-1` in `Mel`/`Log`/`Linear`
  /// onto the 128 logarithmic C++ FFT bands (`idx0`, `idx1`, `frac`, `octaves`).
  static final Map<String, ({Int16List i0, Int16List i1, Float32List frac, Float32List oct})>
      _remapCache = {};

  static ({Int16List i0, Int16List i1, Float32List frac, Float32List oct})
      scaleRemapLut(String scale, int rows, double nyquist) {
    final int nyqKey = nyquist.round();
    final key = '$scale|$rows|$nyqKey';
    final cached = _remapCache[key];
    if (cached != null) return cached;
    if (_remapCache.length >= 24) _remapCache.clear();

    final i0 = Int16List(rows);
    final i1 = Int16List(rows);
    final frac = Float32List(rows);
    final oct = Float32List(rows);
    final double logSpan = math.log(nyquist / 20.0);

    for (int f = 0; f < rows; f++) {
      final double normDisplay = (f + 0.5) / rows;
      final double hz = SpectrumPainter.normXToFreq(normDisplay, scale, nyquist);
      final double logNorm = (math.log(hz.clamp(20.0, nyquist) / 20.0) / logSpan).clamp(0.0, 1.0);
      final double srcPos = logNorm * 127.0;
      final int lo = srcPos.floor().clamp(0, 127);
      final int hi = (lo + 1).clamp(0, 127);
      i0[f] = lo;
      i1[f] = hi;
      frac[f] = (srcPos - lo).toDouble();
      oct[f] = (math.log(hz.clamp(20.0, nyquist) / 20.0) / math.ln2).toDouble();
    }
    final entry = (i0: i0, i1: i1, frac: frac, oct: oct);
    _remapCache[key] = entry;
    return entry;
  }

  /// Maps spectrogram time-window `speed` (`0.25 .. 3.0`) across the full
  /// slider range without a dead zone below `1.0` (both GPU texture & CPU fallback).
  static int visibleRowsForSpeed(int totalRows, double speed) {
    final int cap = math.max(24, totalRows);
    final double nominal = cap * 0.25;
    return (nominal / speed.clamp(0.25, 3.0)).round().clamp(24, cap);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final double nyquist =
        math.min(20000.0, (sampleRate >= 8000 ? sampleRate : 48000.0) * 0.5);
    final bool horiz = orientation == 'Horizontal';
    final bool allowOverlays = !compact || (size.width >= 110.0 && size.height >= 56.0);
    final bool drawPiano = allowOverlays && showPianoOverlay;
    final bool drawFreq = allowOverlays && showFreqOverlay;
    final double pianoW = drawPiano ? 18.0 : 0.0;
    final double freqW = drawFreq ? 24.0 : 0.0;
    final double leftPad = horiz ? (pianoW + freqW) : 0.0;
    final double bottomPad = (!horiz && (drawPiano || drawFreq))
        ? ((drawPiano ? 16.0 : 0.0) + (drawFreq ? 12.0 : 0.0))
        : 0.0;
    final double topPad = compact ? 0.0 : 4.0;

    final Rect plot = Rect.fromLTWH(
      leftPad,
      topPad,
      math.max(24.0, size.width - leftPad),
      math.max(20.0, size.height - topPad - bottomPad),
    );

    final lut = VizMath.spectrogramColorLut(palette);
    canvas.drawRect(Offset.zero & size, Paint()..color = lut[0]);

    // Fast GPU-uploaded 128-bin waterfall texture path (1 drawImageRect call!)
    final img = getWaterfallImage?.call() ?? waterfallImage;
    if (img != null) {
      final double imgW = img.width.toDouble();
      final double imgH = img.height.toDouble();
      final double visRows = loopMode == 'Static'
          ? imgH
          : visibleRowsForSpeed(img.height, speed).toDouble();
      final Rect src = Rect.fromLTWH(0.0, imgH - visRows, imgW, visRows);
      final imgPaint = Paint()..filterQuality = FilterQuality.low;

      if (!horiz) {
        canvas.drawImageRect(img, src, plot, imgPaint);
        if (loopMode == 'Static') {
          final sy = plot.top + sweepFraction.clamp(0.0, 1.0) * plot.height;
          canvas.drawLine(
            Offset(plot.left, sy),
            Offset(plot.right, sy),
            Paint()
              ..color = Colors.white.withValues(alpha: 0.78)
              ..strokeWidth = 1.2,
          );
        }
      } else {
        // GPU Canvas rotation (-90 deg): low freq at bottom, high freq at top,
        // newest time at right (or left when leftToRight). Zero CPU transpose.
        canvas.save();
        canvas.clipRect(plot);
        if (leftToRight) {
          canvas.translate(plot.right, plot.bottom);
          canvas.scale(-1.0, 1.0);
          canvas.rotate(-math.pi * 0.5);
        } else {
          canvas.translate(plot.left, plot.bottom);
          canvas.rotate(-math.pi * 0.5);
        }
        canvas.drawImageRect(
          img,
          src,
          Rect.fromLTWH(0.0, 0.0, plot.height, plot.width),
          imgPaint,
        );
        canvas.restore();
        if (loopMode == 'Static') {
          final double frac = sweepFraction.clamp(0.0, 1.0);
          final double sx = leftToRight
              ? plot.right - frac * plot.width
              : plot.left + frac * plot.width;
          canvas.drawLine(
            Offset(sx, plot.top),
            Offset(sx, plot.bottom),
            Paint()
              ..color = Colors.white.withValues(alpha: 0.78)
              ..strokeWidth = 1.2,
          );
        }
      }
    } else if (history.isNotEmpty) {
      const int freqRows = 48;
      final remap = scaleRemapLut(scale, freqRows, nyquist);
      final Paint cellPaint = Paint()..style = PaintingStyle.fill;
      final int visCap = loopMode == 'Static'
          ? math.max(1, maxHistory)
          : visibleRowsForSpeed(maxHistory, speed);
      final int startIdx = loopMode == 'Static'
          ? 0
          : math.max(0, history.length - visCap);
      final int visLen = history.length - startIdx;

      if (horiz) {
        final double colW = plot.width / math.max(1, visCap);
        final double rowH = plot.height / freqRows;

        for (int i = 0; i < visLen; i++) {
          final bands = history[startIdx + i];
          if (bands.length < 128) continue;
          final double x = loopMode == 'Static'
              ? plot.left + i * colW
              : (leftToRight
                  ? plot.left + (visLen - 1 - i) * colW
                  : plot.right - (visLen - i) * colW);

          for (int f = 0; f < freqRows; f++) {
            final double v0 = bands[remap.i0[f]];
            final double v1 = bands[remap.i1[f]];
            final double amp = v0 + (v1 - v0) * remap.frac[f];
            final double db = VizMath.ampToDb(amp, floorDb: -68.0) +
                (remap.oct[f] - 4.0) * tiltDbPerOct * 0.5;
            final double norm = ((db + 64.0) / 64.0).clamp(0.0, 1.0);
            if (norm <= 0.02) continue;

            cellPaint.color = lut[(norm * 255.0).round().clamp(0, 255)];
            final double y = plot.bottom - (f + 1) * rowH;
            canvas.drawRect(Rect.fromLTWH(x, y, colW + 0.6, rowH + 0.6), cellPaint);
          }
        }

        if (loopMode == 'Static') {
          final sx = plot.left + (sweepIndex % math.max(1, visCap)) * colW;
          canvas.drawLine(
            Offset(sx, plot.top),
            Offset(sx, plot.bottom),
            Paint()
              ..color = Colors.white.withValues(alpha: 0.78)
              ..strokeWidth = 1.2,
          );
        }
      } else {
        const int vBins = 64;
        final vRemap = scaleRemapLut(scale, vBins, nyquist);
        final double rowH = plot.height / math.max(1, visCap);
        final double colW = plot.width / vBins;
        for (int i = 0; i < visLen; i++) {
          final bands = history[startIdx + i];
          if (bands.length < 128) continue;
          final double y = loopMode == 'Static'
              ? plot.top + i * rowH
              : (verticalScrollUp
                    ? plot.bottom - (visLen - i) * rowH
                    : plot.top + (visLen - 1 - i) * rowH);
          for (int f = 0; f < vBins; f++) {
            final double v0 = bands[vRemap.i0[f]];
            final double v1 = bands[vRemap.i1[f]];
            final double amp = v0 + (v1 - v0) * vRemap.frac[f];
            final double db = VizMath.ampToDb(amp, floorDb: -68.0) +
                (vRemap.oct[f] - 4.0) * tiltDbPerOct * 0.5;
            final double norm = ((db + 64.0) / 64.0).clamp(0.0, 1.0);
            if (norm <= 0.02) continue;
            cellPaint.color = lut[(norm * 255.0).round().clamp(0, 255)];
            canvas.drawRect(
              Rect.fromLTWH(plot.left + f * colW, y, colW + 0.6, rowH + 0.6),
              cellPaint,
            );
          }
        }
        if (loopMode == 'Static') {
          final sy = plot.top + (sweepIndex % math.max(1, maxHistory)) * rowH;
          canvas.drawLine(
            Offset(plot.left, sy),
            Offset(plot.right, sy),
            Paint()
              ..color = Colors.white.withValues(alpha: 0.78)
              ..strokeWidth = 1.2,
          );
        }
      }
    }

    // Single GPU linear-gradient trailing Fade overlay (0.0..1.0)
    if (fade > 0.01) {
      final f = fade.clamp(0.0, 1.0);
      final Alignment begin;
      final Alignment end;
      if (horiz) {
        begin = leftToRight ? Alignment.centerRight : Alignment.centerLeft;
        end = leftToRight ? Alignment.centerLeft : Alignment.centerRight;
      } else {
        begin = verticalScrollUp ? Alignment.topCenter : Alignment.bottomCenter;
        end = verticalScrollUp ? Alignment.bottomCenter : Alignment.topCenter;
      }
      canvas.drawRect(
        plot,
        Paint()
          ..shader = LinearGradient(
            begin: begin,
            end: end,
            colors: [
              lut[0].withValues(alpha: f * 0.96),
              lut[0].withValues(alpha: 0.0),
            ],
            stops: [0.0, (0.20 + f * 0.65).clamp(0.20, 0.95)],
          ).createShader(plot),
      );
    }

    // Frequency-accurate 88-key MIDI (A0..C8) Piano Overlay (52 white keys + 36 black keys)
    if (drawPiano) {
      _paintPianoOverlay(
        canvas,
        horiz
            ? Rect.fromLTWH(0.0, plot.top, pianoW, plot.height)
            : Rect.fromLTWH(plot.left, size.height - 16.0, plot.width, 16.0),
        horizontalOrientation: horiz,
        nyquist: nyquist,
      );
    }

    // Crisp logarithmic / Mel / Linear Frequency Overlay (100 / 1k / 10k + sub-ticks)
    if (drawFreq) {
      _paintFreqOverlay(
        canvas,
        plot,
        rulerRect: horiz
            ? Rect.fromLTWH(pianoW, plot.top, freqW, plot.height)
            : Rect.fromLTWH(plot.left, plot.bottom, plot.width, 12.0),
        horizontalOrientation: horiz,
        nyquist: nyquist,
      );
    }
  }

  void _paintPianoOverlay(
    Canvas canvas,
    Rect strip, {
    required bool horizontalOrientation,
    required double nyquist,
  }) {
    canvas.save();
    canvas.clipRect(strip);
    canvas.drawRect(strip, Paint()..color = const Color(0xFF0E1016));

    double midiFreq(int midi) => 440.0 * math.pow(2.0, (midi - 69) / 12.0).toDouble();
    bool isBlackKey(int midi) => const {1, 3, 6, 8, 10}.contains(midi % 12);

    // Draw 52 contiguous white keys across MIDI 21 (A0 = 27.5 Hz) .. 108 (C8 = 4186 Hz)
    final whitePaint = Paint()..color = const Color(0xFFB8C4D4);
    final whiteSepPaint = Paint()
      ..color = const Color(0xFF1A1E26)
      ..strokeWidth = 0.6;
    final blackPaint = Paint()..color = const Color(0xFF10131A);

    final whiteMidis = <int>[];
    for (int m = 21; m <= 108; m++) {
      if (!isBlackKey(m)) whiteMidis.add(m);
    }
    for (int i = 0; i < whiteMidis.length; i++) {
      final int m = whiteMidis[i];
      final double fLo = i == 0 ? midiFreq(m - 1) : math.sqrt(midiFreq(whiteMidis[i - 1]) * midiFreq(m));
      final double fHi = i + 1 < whiteMidis.length
          ? math.sqrt(midiFreq(m) * midiFreq(whiteMidis[i + 1]))
          : midiFreq(m + 1);
      final double nLo = SpectrumPainter.freqToNormX(fLo, scale, nyquist);
      final double nHi = SpectrumPainter.freqToNormX(fHi, scale, nyquist);
      if (horizontalOrientation) {
        final double y1 = strip.bottom - nHi * strip.height;
        final double y2 = strip.bottom - nLo * strip.height;
        final double h = math.max(0.8, y2 - y1);
        canvas.drawRect(Rect.fromLTWH(strip.left + 1.0, y1, strip.width - 2.0, h), whitePaint);
        canvas.drawLine(Offset(strip.left + 1.0, y1), Offset(strip.right - 1.0, y1), whiteSepPaint);
      } else {
        final double x1 = strip.left + nLo * strip.width;
        final double x2 = strip.left + nHi * strip.width;
        final double w = math.max(0.8, x2 - x1);
        canvas.drawRect(Rect.fromLTWH(x1, strip.top + 1.0, w, strip.height - 2.0), whitePaint);
        canvas.drawLine(Offset(x1, strip.top + 1.0), Offset(x1, strip.bottom - 1.0), whiteSepPaint);
      }
    }

    // Overlay 36 sharp/flat black keys at 60% depth on top
    for (int m = 21; m <= 108; m++) {
      if (!isBlackKey(m)) continue;
      final double fCenter = midiFreq(m);
      final double fLo = fCenter / 1.03;
      final double fHi = fCenter * 1.03;
      final double nLo = SpectrumPainter.freqToNormX(fLo, scale, nyquist);
      final double nHi = SpectrumPainter.freqToNormX(fHi, scale, nyquist);
      if (horizontalOrientation) {
        final double y1 = strip.bottom - nHi * strip.height;
        final double y2 = strip.bottom - nLo * strip.height;
        final double h = math.max(1.0, y2 - y1);
        canvas.drawRect(
          Rect.fromLTWH(strip.left + 1.0, y1, (strip.width - 2.0) * 0.62, h),
          blackPaint,
        );
      } else {
        final double x1 = strip.left + nLo * strip.width;
        final double x2 = strip.left + nHi * strip.width;
        final double w = math.max(1.0, x2 - x1);
        canvas.drawRect(
          Rect.fromLTWH(x1, strip.top + 1.0, w, (strip.height - 2.0) * 0.62),
          blackPaint,
        );
      }
    }
    canvas.restore();
  }

  void _paintFreqOverlay(
    Canvas canvas,
    Rect plot, {
    required Rect rulerRect,
    required bool horizontalOrientation,
    required double nyquist,
  }) {
    canvas.drawRect(rulerRect, Paint()..color = const Color(0xCC0A0C12));
    final tickPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.36)
      ..strokeWidth = 0.7;
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.09)
      ..strokeWidth = 0.6;

    const subTicks = [
      30.0, 40.0, 50.0, 60.0, 70.0, 80.0, 90.0, 100.0,
      200.0, 300.0, 400.0, 500.0, 600.0, 700.0, 800.0, 900.0, 1000.0,
      2000.0, 3000.0, 4000.0, 5000.0, 6000.0, 7000.0, 8000.0, 9000.0, 10000.0,
    ];
    for (final f in subTicks) {
      if (f > nyquist) continue;
      final norm = SpectrumPainter.freqToNormX(f, scale, nyquist);
      final bool isDecade = f == 100.0 || f == 1000.0 || f == 10000.0;
      if (horizontalOrientation) {
        final y = plot.bottom - norm * plot.height;
        canvas.drawLine(
          Offset(rulerRect.right - (isDecade ? 8.0 : 4.5), y),
          Offset(rulerRect.right, y),
          tickPaint,
        );
        if (isDecade) {
          canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), gridPaint);
          final label = f >= 1000 ? '${(f / 1000).round()}k' : '${f.round()}';
          final tp = _VizText.cached(
            label,
            TextStyle(
              fontFamily: 'Consolas',
              fontSize: 7.5,
              fontWeight: FontWeight.w600,
              color: Colors.white.withValues(alpha: 0.78),
            ),
          );
          tp.paint(
            canvas,
            Offset(
              rulerRect.left + 2.0,
              (y - tp.height * 0.5).clamp(rulerRect.top, rulerRect.bottom - tp.height),
            ),
          );
        }
      } else {
        final x = plot.left + norm * plot.width;
        if (isDecade) {
          canvas.drawLine(Offset(x, plot.top), Offset(x, plot.bottom), gridPaint);
          final label = f >= 1000 ? '${(f / 1000).round()}k' : '${f.round()}';
          final tp = _VizText.cached(
            label,
            TextStyle(
              fontFamily: 'Consolas',
              fontSize: 7.5,
              fontWeight: FontWeight.w600,
              color: Colors.white.withValues(alpha: 0.78),
            ),
          );
          tp.paint(
            canvas,
            Offset(
              (x - tp.width * 0.5).clamp(rulerRect.left, rulerRect.right - tp.width),
              rulerRect.top + 1.0,
            ),
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant SpectrogramPainter old) {
    if (frameSeq != null && old.frameSeq != null) {
      return frameSeq != old.frameSeq ||
          waterfallImage != old.waterfallImage ||
          palette != old.palette ||
          scale != old.scale ||
          mode != old.mode ||
          orientation != old.orientation ||
          loopMode != old.loopMode ||
          sweepIndex != old.sweepIndex ||
          leftToRight != old.leftToRight ||
          tiltDbPerOct != old.tiltDbPerOct ||
          showFreqOverlay != old.showFreqOverlay ||
          showPianoOverlay != old.showPianoOverlay ||
          sampleRate != old.sampleRate ||
          verticalScrollUp != old.verticalScrollUp ||
          compact != old.compact ||
          fade != old.fade ||
          speed != old.speed ||
          sweepFraction != old.sweepFraction;
    }
    return true;
  }
}

// 6. ITU-R BS.1770-4 LOUDNESS PAINTER

class LoudnessPainter extends CustomPainter {
  final List<double> historyDb;
  final int maxHistory;
  final double currentValue;
  final double shortTermLufs;
  final double momentaryLufs;
  final double truePeakDb;
  final double peakL;
  final double peakR;
  final String mode;
  final String style; // Compact Peak + Badge | History Graph
  final Color accentColor;
  final bool compact;
  final int? frameSeq;

  const LoudnessPainter({
    required this.historyDb,
    required this.maxHistory,
    required this.currentValue,
    required this.shortTermLufs,
    required this.momentaryLufs,
    required this.truePeakDb,
    this.peakL = 0.0,
    this.peakR = 0.0,
    required this.mode,
    this.style = 'Compact Peak + Badge',
    required this.accentColor,
    this.compact = false,
    this.frameSeq,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (style == 'Compact Peak + Badge' || compact) {
      _paintCompactPeakAndBadge(canvas, size);
      return;
    }
    _paintHistoryGraph(canvas, size);
  }

  /// Vertical Immediate Peak (L|R) + LUFS/RMS Bar + Level-Tracking Floating Badge
  /// with calibrated left scale ticks (`0, 6, 12, 24, 36, 50`).
  void _paintCompactPeakAndBadge(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    if (!compact) {
      canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF000000));
    }

    const double minDb = -60.0;
    const double maxDb = 6.0;
    final double topPad = compact ? 6.0 : 10.0;
    final double bottomPad = compact ? 6.0 : 10.0;
    final double meterTop = topPad;
    final double meterBottom = math.max(meterTop + 26.0, size.height - bottomPad);
    final double meterH = meterBottom - meterTop;

    double dbToY(double db) {
      final safe = db.isFinite ? db.clamp(minDb, maxDb) : minDb;
      final norm = (maxDb - safe) / (maxDb - minDb);
      return meterTop + norm * meterH;
    }

    const Color barCol = Color(0xFFB0C4DE);
    const Color wellCol = Color(0xFF14181F);

    final bool wideView = size.width >= 260.0;
    final double groupW = wideView ? 196.0 : math.min(size.width - 8.0, 168.0);
    final double startX = wideView ? (size.width - groupW) * 0.5 : 4.0;
    final bool showTicks = size.width >= 76.0;
    final double scaleW = showTicks ? 26.0 : 2.0;
    final double peakBarW = size.width >= 120.0 ? 7.5 : 5.5;
    const double peakInnerGap = 1.5;
    const double groupGap = 5.0;
    final double lufsBarW = size.width >= 120.0 ? 13.0 : 9.0;

    final double pkLeftX = startX + scaleW + 4.0;
    final double pkRightX = pkLeftX + peakBarW + peakInnerGap;
    final double lufsBarX = pkRightX + peakBarW + groupGap;
    final double badgeLeft = lufsBarX + lufsBarW + 5.0;

    // Calibrated dB tick marks (0, 6, 12, 24, 36, 50)
    final double zeroY = dbToY(0.0);
    if (showTicks) {
      const ticks = [0.0, -6.0, -12.0, -24.0, -36.0, -50.0];
      double? lastY;
      for (final db in ticks) {
        final y = dbToY(db);
        if (lastY != null && (y - lastY).abs() < 11.0) continue;
        lastY = y;
        final label = db == 0.0 ? '0' : '${db.abs().round()}';
        final tp = _VizText.cached(
          label,
          const TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.0,
            fontWeight: FontWeight.w700,
            color: barCol,
          ),
        );
        tp.paint(canvas, Offset(startX + scaleW - tp.width - 5.0, y - tp.height * 0.5));
        canvas.drawLine(
          Offset(startX + scaleW - 3.0, y),
          Offset(startX + scaleW + 1.0, y),
          Paint()
            ..color = barCol.withValues(alpha: 0.72)
            ..strokeWidth = 1.0,
        );
      }
    }

    // Twin slim Immediate Peak L | R vertical columns
    final double pkDbL = peakL > 0.0
        ? VizMath.ampToDb(peakL, floorDb: minDb)
        : (truePeakDb.isFinite ? truePeakDb.clamp(minDb, maxDb) : minDb);
    final double pkDbR = peakR > 0.0 ? VizMath.ampToDb(peakR, floorDb: minDb) : pkDbL;

    void drawBar(double x, double w, double db) {
      canvas.drawRect(Rect.fromLTWH(x, meterTop, w, meterH), Paint()..color = wellCol);
      // 0 dB hairline inside well
      canvas.drawLine(
        Offset(x, zeroY),
        Offset(x + w, zeroY),
        Paint()
          ..color = barCol.withValues(alpha: 0.42)
          ..strokeWidth = 1.0,
      );
      final double topY = dbToY(db);
      final double h = meterBottom - topY;
      if (h > 0.6) {
        canvas.drawRect(
          Rect.fromLTWH(x, topY, w, h),
          Paint()..color = db > -0.2 ? const Color(0xFFFF4D6A) : barCol,
        );
      }
    }

    drawBar(pkLeftX, peakBarW, pkDbL);
    drawBar(pkRightX, peakBarW, pkDbR);

    // Wider vertical LUFS / RMS meter bar
    final double safeVal =
        currentValue.isFinite ? currentValue.clamp(-70.0, maxDb) : -70.0;
    drawBar(lufsBarX, lufsBarW, safeVal);

    // Floating level-tracking numeric badge (-19.9LUFS / -12.4dB)
    final double availBadgeW = size.width - badgeLeft - 4.0;
    if (availBadgeW >= 44.0) {
      final bool isLufs = mode.startsWith('LUFS');
      final String unit = isLufs ? 'LUFS' : 'dB';
      final String badgeText = safeVal <= -68.5
          ? '--$unit'
          : '${safeVal.toStringAsFixed(1)}$unit';
      final double fs = availBadgeW >= 78.0 ? 11.0 : 9.0;
      final tp = TextPainter(
        text: TextSpan(
          text: badgeText,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: fs,
            fontWeight: FontWeight.w800,
            color: const Color(0xFF000000),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      try {
        final double pw = math.min(availBadgeW, tp.width + 10.0);
        final double ph = tp.height + 7.0;
        final double targetY = dbToY(safeVal) - ph * 0.5;
        final double py = targetY.clamp(
          meterTop,
          math.max(meterTop, meterBottom - ph),
        );
        canvas.drawRect(
          Rect.fromLTWH(badgeLeft, py, pw, ph),
          Paint()..color = barCol,
        );
        canvas.save();
        canvas.clipRect(Rect.fromLTWH(badgeLeft, py, pw, ph));
        tp.paint(canvas, Offset(badgeLeft + (pw - tp.width) * 0.5, py + 3.5));
        canvas.restore();
      } finally {
        tp.dispose();
      }
    }

    // Optional compact mode + M/S/TP telemetry strip on wide canvases
    if (wideView && !compact) {
      final double mL = momentaryLufs.isFinite ? momentaryLufs : -70.0;
      final double sL = shortTermLufs.isFinite ? shortTermLufs : -70.0;
      final double tpDb = truePeakDb.isFinite ? truePeakDb : -70.0;
      final info =
          '$mode  •  M ${mL <= -68 ? "-inf" : mL.toStringAsFixed(1)}  •  S ${sL <= -68 ? "-inf" : sL.toStringAsFixed(1)}  •  TP ${tpDb <= -68 ? "-inf" : tpDb.toStringAsFixed(1)} dB';
      _VizText.drawDynamic(
        canvas,
        info,
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 8.5,
          color: Colors.white.withValues(alpha: 0.48),
        ),
        (tp) => Offset(size.width - tp.width - 10.0, size.height - tp.height - 6.0),
      );
    }

    canvas.restore();
  }

  void _paintHistoryGraph(Canvas canvas, Size size) {
    const double topPad = 8.0;
    const double bottomPad = 12.0;
    const double readoutW = 148.0;
    const double minLufs = -48.0;
    const double maxLufs = 0.0;

    final Rect chart = Rect.fromLTWH(
      34.0,
      topPad,
      math.max(60.0, size.width - readoutW - 44.0),
      math.max(36.0, size.height - topPad - bottomPad),
    );

    double lufsToY(double v) {
      final safe = v.isFinite ? v.clamp(minLufs, maxLufs) : minLufs;
      final norm = ((maxLufs - safe) / (maxLufs - minLufs));
      return chart.top + norm * chart.height;
    }

    for (final lvl in const [-6.0, -14.0, -23.0, -36.0]) {
      final y = lufsToY(lvl);
      final isTarget = lvl == -14.0;
      canvas.drawLine(
        Offset(chart.left, y),
        Offset(chart.right, y),
        Paint()
          ..color = isTarget
              ? const Color(0xFF38BDF8).withValues(alpha: 0.45)
              : Colors.white.withValues(alpha: 0.08)
          ..strokeWidth = isTarget ? 1.0 : 0.7,
      );
      final tp = _VizText.cached(
        '${lvl.round()}',
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 8.5,
          color: isTarget
              ? const Color(0xFF7DD3FC)
              : Colors.white.withValues(alpha: 0.44),
        ),
      );
      tp.paint(canvas, Offset(chart.left - tp.width - 5, y - tp.height * 0.5));
    }

    if (historyDb.length >= 2) {
      final stroke = Path();
      final fill = Path();
      final stepX = chart.width / math.max(1, maxHistory - 1);
      final startX = chart.right - (historyDb.length - 1) * stepX;

      for (int i = 0; i < historyDb.length; i++) {
        final x = startX + i * stepX;
        final y = lufsToY(historyDb[i]);
        if (i == 0) {
          stroke.moveTo(x, y);
          fill.moveTo(x, chart.bottom);
          fill.lineTo(x, y);
        } else {
          stroke.lineTo(x, y);
          fill.lineTo(x, y);
        }
      }
      fill.lineTo(startX + (historyDb.length - 1) * stepX, chart.bottom);
      fill.close();

      canvas.save();
      canvas.clipRect(chart);
      canvas.drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              accentColor.withValues(alpha: 0.34),
              accentColor.withValues(alpha: 0.03),
            ],
          ).createShader(chart),
      );
      canvas.drawPath(
        stroke,
        Paint()
          ..color = accentColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6,
      );
      canvas.restore();
    }

    final box = RRect.fromRectAndRadius(
      Rect.fromLTWH(size.width - readoutW - 6, topPad + 4, readoutW, chart.height - 8),
      const Radius.circular(6),
    );
    canvas.drawRRect(box, Paint()..color = AppColors.meterWell);
    canvas.drawRRect(
      box,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.10)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9,
    );

    final mainStr = currentValue <= -68.0 ? '-inf' : currentValue.toStringAsFixed(1);
    final unit = mode.startsWith('LUFS') ? 'LUFS' : 'dBFS';
    _VizText.drawDynamic(
      canvas,
      '$mainStr $unit',
      TextStyle(
        fontFamily: 'Consolas',
        fontSize: 16,
        fontWeight: FontWeight.w700,
        color: currentValue > -9.0 ? const Color(0xFFFF6B81) : Colors.white,
      ),
      (tp) => Offset(box.left + (box.width - tp.width) * 0.5, box.top + 12),
    );

    final double mL = momentaryLufs.isFinite ? momentaryLufs : -70.0;
    final double sL = shortTermLufs.isFinite ? shortTermLufs : -70.0;
    final double tpDb = truePeakDb.isFinite ? truePeakDb : -70.0;
    final subLines = [
      'M: ${mL <= -68 ? "-inf" : mL.toStringAsFixed(1)}  S: ${sL <= -68 ? "-inf" : sL.toStringAsFixed(1)}',
      'True Peak: ${tpDb <= -68 ? "-inf" : tpDb.toStringAsFixed(1)} dB',
    ];
    for (int i = 0; i < subLines.length; i++) {
      _VizText.drawDynamic(
        canvas,
        subLines[i],
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 9.0,
          color: Colors.white.withValues(alpha: 0.62),
        ),
        (tp) => Offset(box.left + (box.width - tp.width) * 0.5, box.top + 38 + i * 15),
      );
    }
  }

  @override
  bool shouldRepaint(covariant LoudnessPainter old) {
    if (frameSeq != null && old.frameSeq != null) {
      return frameSeq != old.frameSeq ||
          mode != old.mode ||
          style != old.style ||
          compact != old.compact ||
          accentColor != old.accentColor;
    }
    return true;
  }
}

// 7. OSCILLOSCOPE PAINTER

class OscilloscopePainter extends CustomPainter {
  final List<double> waveL;
  final List<double> waveR;
  final String style; // Neon Glow | Clean Mono | Classic Studio | Dual L/R | Filled Ribbon
  final Color color;
  final bool followPitch;
  final String cycleMode; // Single | Multi
  final bool compact;
  final int? frameSeq;

  const OscilloscopePainter({
    required this.waveL,
    required this.waveR,
    required this.style,
    required this.color,
    required this.followPitch,
    required this.cycleMode,
    this.compact = false,
    this.frameSeq,
  });

  /// Estimates fundamental period (in samples) via YIN-style Cumulative Mean
  /// Normalized Difference Function (CMNDF), picking the first local minimum
  /// below threshold `0.35` so `Single` cycle view locks steadily without
  /// octave doubling or RangeErrors on 256-sample buffers.
  static int estimatePitchPeriod(List<double> clean, int start) {
    final int avail = clean.length - start;
    if (avail < 32) return math.max(8, avail);
    final int maxLag = math.min(128, avail ~/ 2);
    if (maxLag < 24) return math.min(64, avail);

    double energy = 0.0;
    for (int i = 0; i < maxLag; i++) {
      final v = clean[start + i];
      energy += v * v;
    }
    if (energy / maxLag < 1e-5) {
      return math.min(96, avail);
    }

    double runningSum = 0.0;
    double bestVal = double.infinity;
    int bestLag = math.min(64, avail);
    double prevCmndf = 1.0;

    for (int tau = 1; tau <= maxLag; tau++) {
      double diffSum = 0.0;
      for (int j = 0; j < maxLag; j++) {
        final d = clean[start + j] - clean[start + j + tau];
        diffSum += d * d;
      }
      runningSum += diffSum;
      final double cmndf =
          runningSum > 1e-12 ? (diffSum * tau) / runningSum : 1.0;

      if (tau >= 24) {
        if (cmndf < bestVal) {
          bestVal = cmndf;
          bestLag = tau;
        }
        // First local minimum below 0.35 wins (prevents 2x/3x octave jump!)
        if (prevCmndf < 0.35 && cmndf > prevCmndf) {
          return (tau - 1).clamp(24, avail);
        }
      }
      prevCmndf = cmndf;
    }
    return bestLag.clamp(24, avail);
  }

  List<double> _triggerSlice(List<double> src) {
    if (src.length < 16) return src;
    final clean = Float32List(src.length);
    for (int i = 0; i < src.length; i++) {
      final v = src[i];
      clean[i] = v.isFinite ? v.clamp(-2.0, 2.0) : 0.0;
    }

    int start = 0;
    if (followPitch) {
      // Rising zero-crossing trigger in first half for rock-steady pitch lock
      final int limit = clean.length ~/ 2;
      for (int i = 1; i < limit; i++) {
        if (clean[i - 1] <= 0.0 && clean[i] > 0.0) {
          start = i;
          break;
        }
      }
    }
    final int avail = clean.length - start;
    final int len = cycleMode == 'Single'
        ? estimatePitchPeriod(clean, start).clamp(8, avail)
        : avail;
    return clean.sublist(start, start + math.max(8, math.min(len, avail)));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final bool isCleanMono = style == 'Clean Mono';
    final double topPad = compact ? 3.0 : 6.0;
    final double bottomPad = compact ? 3.0 : 8.0;
    final double plotH = math.max(20.0, size.height - topPad - bottomPad);
    final double centerY = topPad + plotH * 0.5;
    final double scaleY = plotH * (isCleanMono ? 0.46 : 0.44);

    // Subtle oscilloscope graticule (omitted in Clean Mono for razor-sharp edge-to-edge scope)
    if (!isCleanMono) {
      final gridPaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.07)
        ..strokeWidth = 0.7;
      canvas.drawLine(Offset(0, centerY), Offset(size.width, centerY), gridPaint);
      canvas.drawLine(
        Offset(0, centerY - scaleY * 0.5),
        Offset(size.width, centerY - scaleY * 0.5),
        gridPaint,
      );
      canvas.drawLine(
        Offset(0, centerY + scaleY * 0.5),
        Offset(size.width, centerY + scaleY * 0.5),
        gridPaint,
      );
    }

    if (waveL.isEmpty) return;

    void drawWave(List<double> samples, Color col, {required bool glow, required bool fill}) {
      final sliced = _triggerSlice(samples);
      if (sliced.length < 2) return;
      final stepX = size.width / (sliced.length - 1);
      final path = Path();
      final fillPath = Path();
      for (int i = 0; i < sliced.length; i++) {
        final x = i * stepX;
        final raw = sliced[i].isFinite ? sliced[i] : 0.0;
        final y = centerY - raw.clamp(-1.05, 1.05) * scaleY;
        if (i == 0) {
          path.moveTo(x, y);
          fillPath.moveTo(x, centerY);
          fillPath.lineTo(x, y);
        } else {
          path.lineTo(x, y);
          fillPath.lineTo(x, y);
        }
      }
      fillPath.lineTo(size.width, centerY);
      fillPath.close();

      if (fill) {
        canvas.drawPath(
          fillPath,
          Paint()..color = col.withValues(alpha: 0.22),
        );
      }
      if (glow) {
        canvas.drawPath(
          path,
          Paint()
            ..color = col.withValues(alpha: 0.26)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 5.0
            ..strokeJoin = StrokeJoin.round,
        );
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = col
          ..style = PaintingStyle.stroke
          ..strokeWidth = isCleanMono ? 1.45 : 1.7
          ..strokeJoin = StrokeJoin.round,
      );
    }

    if (style == 'Dual L/R') {
      drawWave(waveL, const Color(0xFF38BDF8), glow: true, fill: false);
      if (waveR.isNotEmpty) {
        drawWave(waveR, const Color(0xFFF43F5E), glow: false, fill: false);
      }
    } else {
      final mono = Float32List(waveL.length);
      for (int i = 0; i < waveL.length; i++) {
        final l = waveL[i].isFinite ? waveL[i] : 0.0;
        final r = (i < waveR.length && waveR[i].isFinite) ? waveR[i] : l;
        mono[i] = (l + r) * 0.5;
      }
      drawWave(
        mono,
        color,
        glow: style == 'Neon Glow',
        fill: style == 'Filled Ribbon',
      );
    }
  }

  @override
  bool shouldRepaint(covariant OscilloscopePainter old) {
    if (frameSeq != null && old.frameSeq != null) {
      return frameSeq != old.frameSeq ||
          style != old.style ||
          color != old.color ||
          followPitch != old.followPitch ||
          cycleMode != old.cycleMode ||
          compact != old.compact;
    }
    return true;
  }
}

// 8. PRECISION FREQUENCY ANALYSIS PAINTER
//    Log / Linear scale, 0..-100 dB right-side axis (5 dB ticks),
//    8 Color-Coded Hold Snapshots [1..8], Lines / Area / Bars, live crosshair

class PrecisionFreqAnalysisPainter extends CustomPainter {
  static const List<Color> holdSlotColors = [
    Color(0xFFEF4444), // 1: Red
    Color(0xFFF97316), // 2: Orange
    Color(0xFFEAB308), // 3: Yellow
    Color(0xFF84CC16), // 4: Lime
    Color(0xFF22C55E), // 5: Green
    Color(0xFF06B6D4), // 6: Cyan
    Color(0xFF3B82F6), // 7: Blue
    Color(0xFFD946EF), // 8: Magenta
  ];

  final List<double> liveBands;
  final List<List<double>?> holdSnapshots; // length 8
  final String style; // Lines | Area | Bars
  final String scale; // Logarithmic | Linear
  final double sampleRate;
  final Offset? hoverPos;
  final ValueNotifier<Offset?>? hoverPosNotifier;
  final Color liveColor;

  const PrecisionFreqAnalysisPainter({
    required this.liveBands,
    required this.holdSnapshots,
    required this.style,
    required this.scale,
    required this.sampleRate,
    this.hoverPos,
    this.hoverPosNotifier,
    required this.liveColor,
  }) : super(repaint: hoverPosNotifier);

  static const double _minDb = -100.0;
  static const double _maxDb = 0.0;

  @override
  void paint(Canvas canvas, Size size) {
    const double topPad = 6.0;
    const double bottomPad = 18.0;
    const double leftPad = 8.0;
    const double rightAxisW = 42.0;

    final double plotLeft = leftPad;
    final double plotRight = math.max(plotLeft + 60.0, size.width - rightAxisW);
    final double plotTop = topPad;
    final double plotBottom = math.max(plotTop + 36.0, size.height - bottomPad);
    final double plotW = plotRight - plotLeft;
    final double plotH = plotBottom - plotTop;
    final double nyquist = math.min(20000.0, math.max(8000.0, sampleRate) * 0.5);

    double freqToX(double hz) {
      final f = hz.clamp(20.0, nyquist);
      final t = scale == 'Linear'
          ? (f - 20.0) / (nyquist - 20.0)
          : math.log(f / 20.0) / math.log(nyquist / 20.0);
      return plotLeft + t.clamp(0.0, 1.0) * plotW;
    }

    double xToFreq(double x) {
      final t = ((x - plotLeft) / plotW).clamp(0.0, 1.0);
      if (scale == 'Linear') {
        return 20.0 + t * (nyquist - 20.0);
      }
      return 20.0 * math.pow(nyquist / 20.0, t).toDouble();
    }

    double dbToY(double db) {
      final norm = ((db.clamp(_minDb, _maxDb) - _minDb) / (_maxDb - _minDb));
      return plotBottom - norm * plotH;
    }

    double bandToFreq(int i) {
      final frac = i / 127.0;
      return 20.0 * math.pow(nyquist / 20.0, frac).toDouble();
    }

    // Background dark frequency analysis graph area
    final Rect plotRect = Rect.fromLTRB(plotLeft, plotTop, plotRight, plotBottom);
    canvas.drawRect(plotRect, Paint()..color = AppColors.meterWell);

    // Horizontal 5 dB / 10 dB gridlines + right-side dB axis (0..-100 dB)
    final minorGrid = Paint()
      ..color = Colors.white.withValues(alpha: 0.045)
      ..strokeWidth = 0.6;
    final majorGrid = Paint()
      ..color = Colors.white.withValues(alpha: 0.10)
      ..strokeWidth = 0.8;

    double? lastLabelY;
    for (int db = 0; db >= -100; db -= 5) {
      final y = dbToY(db.toDouble());
      final isMajor = db % 10 == 0;
      canvas.drawLine(
        Offset(plotLeft, y),
        Offset(plotRight, y),
        isMajor ? majorGrid : minorGrid,
      );
      if (isMajor && (lastLabelY == null || (y - lastLabelY).abs() >= 13.0)) {
        lastLabelY = y;
        final tp = _VizText.cached(
          '$db',
          TextStyle(
            fontFamily: 'Consolas',
            fontSize: 8.0,
            fontWeight: db == 0 ? FontWeight.w700 : FontWeight.w400,
            color: db == 0
                ? const Color(0xFFFF6B81)
                : Colors.white.withValues(alpha: 0.52),
          ),
        );
        tp.paint(canvas, Offset(plotRight + 5.0, y - tp.height * 0.5));
      }
    }

    // Vertical frequency gridlines & bottom labels
    final List<double> gridFreqs = scale == 'Linear'
        ? const [2000, 4000, 6000, 8000, 10000, 12000, 14000, 16000, 18000, 20000]
        : const [20, 30, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000];
    double? lastLabelX;
    for (final hz in gridFreqs) {
      if (hz > nyquist) continue;
      final x = freqToX(hz);
      canvas.drawLine(Offset(x, plotTop), Offset(x, plotBottom), majorGrid);
      if (lastLabelX == null || (x - lastLabelX).abs() >= 28.0) {
        lastLabelX = x;
        final lbl = hz >= 1000
            ? '${(hz / 1000).toStringAsFixed(hz % 1000 == 0 ? 0 : 1)}k'
            : '${hz.round()}';
        final tp = _VizText.cached(
          lbl,
          TextStyle(
            fontFamily: 'Consolas',
            fontSize: 8.0,
            color: Colors.white.withValues(alpha: 0.50),
          ),
        );
        tp.paint(
          canvas,
          Offset((x - tp.width * 0.5).clamp(plotLeft, plotRight - tp.width), plotBottom + 3.0),
        );
      }
    }

    // Helper to draw a 128-band spectrum trace
    void drawSpectrumCurve(
      List<double> bands,
      Color col, {
      required double strokeW,
      required bool fillArea,
      required bool bars,
    }) {
      if (bands.length < 2) return;
      if (bars) {
        final paint = Paint()..color = col.withValues(alpha: 0.78);
        for (int i = 0; i < bands.length; i++) {
          final x0 = freqToX(bandToFreq(i));
          final x1 = i + 1 < bands.length ? freqToX(bandToFreq(i + 1)) : plotRight;
          final db = VizMath.ampToDb(bands[i], floorDb: _minDb);
          final y = dbToY(db);
          final h = plotBottom - y;
          if (h > 0.6) {
            canvas.drawRect(
              Rect.fromLTWH(x0, y, math.max(1.2, (x1 - x0) - 0.8), h),
              paint,
            );
          }
        }
        return;
      }

      final path = Path();
      final fillPath = Path();
      bool started = false;
      for (int i = 0; i < bands.length; i++) {
        final x = freqToX(bandToFreq(i));
        final db = VizMath.ampToDb(bands[i], floorDb: _minDb);
        final y = dbToY(db);
        if (!started) {
          path.moveTo(x, y);
          fillPath.moveTo(x, plotBottom);
          fillPath.lineTo(x, y);
          started = true;
        } else {
          path.lineTo(x, y);
          fillPath.lineTo(x, y);
        }
      }
      if (!started) return;

      if (fillArea) {
        fillPath.lineTo(plotRight, plotBottom);
        fillPath.close();
        canvas.drawPath(
          fillPath,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                col.withValues(alpha: 0.32),
                col.withValues(alpha: 0.03),
              ],
            ).createShader(plotRect),
        );
      }

      canvas.drawPath(
        path,
        Paint()
          ..color = col
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeW
          ..strokeJoin = StrokeJoin.round,
      );
    }

    canvas.save();
    canvas.clipRect(plotRect);

    // Draw frozen Hold Snapshot slots [1..8] behind live trace
    for (int s = 0; s < holdSnapshots.length && s < holdSlotColors.length; s++) {
      final snap = holdSnapshots[s];
      if (snap == null || snap.isEmpty) continue;
      drawSpectrumCurve(
        snap,
        holdSlotColors[s].withValues(alpha: 0.86),
        strokeW: 1.35,
        fillArea: false,
        bars: false,
      );
    }

    // Draw live curve on top (crisp emerald/cyan or user color)
    drawSpectrumCurve(
      liveBands,
      liveColor,
      strokeW: 1.75,
      fillArea: style == 'Area',
      bars: style == 'Bars',
    );

    canvas.restore();

    // Plot frame border
    canvas.drawRect(
      plotRect,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.16)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );

    // Interactive cursor crosshair readout (Freq Hz • dB • Musical Note)
    final Offset? activeHover = hoverPosNotifier?.value ?? hoverPos;
    if (activeHover != null && plotRect.contains(activeHover)) {
      final hx = activeHover.dx;
      final hy = activeHover.dy;
      final crossPaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.30)
        ..strokeWidth = 0.8;
      canvas.drawLine(Offset(hx, plotTop), Offset(hx, plotBottom), crossPaint);
      canvas.drawLine(Offset(plotLeft, hy), Offset(plotRight, hy), crossPaint);

      final hoverHz = xToFreq(hx);
      final hoverDb = _minDb + ((plotBottom - hy) / plotH) * (_maxDb - _minDb);
      final note = VizMath.freqToNote(hoverHz);
      final info = '${VizMath.formatFreq(hoverHz)} • ${hoverDb.toStringAsFixed(1)} dB • $note';

      _VizText.drawDynamic(
        canvas,
        info,
        const TextStyle(
          fontFamily: 'Consolas',
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          color: Color(0xFFF8FAFC),
        ),
        (tp) {
          final double minBx = plotLeft + 4.0;
          final double maxBx = math.max(minBx, plotRight - tp.width - 12.0);
          final double bx = (hx + 10.0 + tp.width + 10.0 > plotRight)
              ? (hx - tp.width - 18.0).clamp(minBx, maxBx)
              : (hx + 10.0).clamp(minBx, maxBx);
          final double minBy = plotTop + 4.0;
          final double maxBy = math.max(minBy, plotBottom - tp.height - 8.0);
          final double by = (hy - tp.height - 10.0).clamp(minBy, maxBy);
          final rect = RRect.fromRectAndRadius(
            Rect.fromLTWH(bx - 5.0, by - 3.0, tp.width + 10.0, tp.height + 6.0),
            const Radius.circular(4),
          );
          canvas.drawRRect(rect, Paint()..color = const Color(0xEB080A0D));
          canvas.drawRRect(
            rect,
            Paint()
              ..color = liveColor.withValues(alpha: 0.55)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 0.8,
          );
          return Offset(bx, by);
        },
      );
    }
  }

  @override
  bool shouldRepaint(covariant PrecisionFreqAnalysisPainter old) => true;
}

/// One time-slice in the Real-Time Scrolling Limiter Dynamics Scope.
class LimiterSlice {
  final double inPeakDb; // pre-DSP dry input peak in dBFS (-60..0)
  final double outPeakDb; // post-DSP output peak in dBFS (-60..0)
  final double outRmsDb; // post-DSP RMS in dBFS (-60..0)
  final double gainDeltaDb; // outPeakDb - inPeakDb (negative = gain reduction / limiting)

  const LimiterSlice({
    required this.inPeakDb,
    required this.outPeakDb,
    required this.outRmsDb,
    required this.gainDeltaDb,
  });
}

/// Real-Time Scrolling Limiter Dynamics & Gain-Reduction Scope.
///
/// Renders simultaneously at 60 fps:
/// - Ghost Input Peak envelope (pre-DSP dry transient height)
/// - Processed Output Peak + RMS shaded envelope
/// - Gain-Reduction drop-down ribbon descending from 0 dB ceiling in amber/crimson
/// - Live dashed Master Limiter ceiling line matching `state.active.out.limiter`
class LimiterScopePainter extends CustomPainter {
  final List<LimiterSlice> history;
  final int maxSlices;
  final double ceilingDb;
  final bool leftToRight;
  final Color accentColor;

  static const double _minDb = -48.0;
  static const double _maxDb = 0.0;

  const LimiterScopePainter({
    required this.history,
    required this.maxSlices,
    required this.ceilingDb,
    required this.leftToRight,
    required this.accentColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = AppColors.meterWell);

    const double padLeft = 36.0;
    const double padRight = 10.0;
    const double padTop = 10.0;
    const double padBottom = 10.0;
    final plotW = math.max(20.0, size.width - padLeft - padRight);
    final plotH = math.max(20.0, size.height - padTop - padBottom);
    final plotRect = Rect.fromLTWH(padLeft, padTop, plotW, plotH);

    double dbToY(double db) {
      final t = ((_maxDb - db.clamp(_minDb, _maxDb)) / (_maxDb - _minDb));
      return padTop + t * plotH;
    }

    // Horizontal dB gridlines (0, -6, -12, -18, -24, -36, -48 dBFS)
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..strokeWidth = 0.7;
    for (final db in const [0.0, -6.0, -12.0, -18.0, -24.0, -36.0, -48.0]) {
      final y = dbToY(db);
      canvas.drawLine(Offset(padLeft, y), Offset(plotRect.right, y), gridPaint);
      final tp = _VizText.cached(
        '${db.round()}',
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 8.5,
          color: db == 0.0
              ? Colors.white.withValues(alpha: 0.65)
              : Colors.white.withValues(alpha: 0.36),
        ),
      );
      tp.paint(canvas, Offset(padLeft - tp.width - 5.0, y - tp.height * 0.5));
    }

    if (history.isNotEmpty) {
      canvas.save();
      canvas.clipRect(plotRect);

      final double stepX = plotW / math.max(1, maxSlices - 1);
      final int n = history.length;

      final inPath = Path();
      final outArea = Path();
      final outLine = Path();
      final rmsArea = Path();
      final grArea = Path();
      final grLine = Path();

      double xAt(int i) => leftToRight
          ? padLeft + (n - 1 - i) * stepX
          : plotRect.right - (n - 1 - i) * stepX;

      final firstX = xAt(0);
      final lastX = xAt(n - 1);
      outArea.moveTo(firstX, plotRect.bottom);
      rmsArea.moveTo(firstX, plotRect.bottom);
      grArea.moveTo(firstX, padTop);

      for (int i = 0; i < n; i++) {
        final s = history[i];
        final x = xAt(i);
        final yIn = dbToY(s.inPeakDb);
        final yOut = dbToY(s.outPeakDb);
        final yRms = dbToY(s.outRmsDb);
        // Gain Reduction ribbon drops downward from 0 dB top line (scale: 0..-24 dB GR across top 60% of plot)
        final grDb = s.gainDeltaDb < 0.0 ? (-s.gainDeltaDb).clamp(0.0, 24.0) : 0.0;
        final yGr = padTop + (grDb / 24.0) * (plotH * 0.65);

        if (i == 0) {
          inPath.moveTo(x, yIn);
          outLine.moveTo(x, yOut);
          grLine.moveTo(x, yGr);
        } else {
          inPath.lineTo(x, yIn);
          outLine.lineTo(x, yOut);
          grLine.lineTo(x, yGr);
        }
        outArea.lineTo(x, yOut);
        rmsArea.lineTo(x, yRms);
        grArea.lineTo(x, yGr);
      }

      outArea
        ..lineTo(lastX, plotRect.bottom)
        ..close();
      rmsArea
        ..lineTo(lastX, plotRect.bottom)
        ..close();
      grArea
        ..lineTo(lastX, padTop)
        ..close();

      // Processed Output Peak Envelope (cool teal/blue body)
      final outGrad = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          const Color(0xFF38BDF8).withValues(alpha: 0.34),
          const Color(0xFF0EA5E9).withValues(alpha: 0.06),
        ],
      ).createShader(plotRect);
      canvas.drawPath(outArea, Paint()..shader = outGrad);

      // Inner Output RMS Core
      canvas.drawPath(
        rmsArea,
        Paint()..color = const Color(0xFF22C55E).withValues(alpha: 0.24),
      );

      // Pre-DSP Ghost Input Envelope (white/silver line showing dry transient height)
      canvas.drawPath(
        inPath,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.42)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.15,
      );

      // Processed Output Peak Crest Line
      canvas.drawPath(
        outLine,
        Paint()
          ..color = const Color(0xFF7DD3FC).withValues(alpha: 0.92)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.45,
      );

      // Gain Reduction Drop-Down Envelope (orange/crimson top ribbon)
      canvas.drawPath(
        grArea,
        Paint()..color = const Color(0xFFEF4444).withValues(alpha: 0.26),
      );
      canvas.drawPath(
        grLine,
        Paint()
          ..color = const Color(0xFFF97316).withValues(alpha: 0.95)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );

      canvas.restore();
    }

    // Live Master Limiter Ceiling Dashed Line (tracks `out.limiter` live!)
    final ceilY = dbToY(ceilingDb);
    final ceilPaint = Paint()
      ..color = const Color(0xFFFACC15).withValues(alpha: 0.80)
      ..strokeWidth = 1.1;
    for (double dx = padLeft; dx < plotRect.right; dx += 8.0) {
      canvas.drawLine(
        Offset(dx, ceilY),
        Offset(math.min(dx + 4.5, plotRect.right), ceilY),
        ceilPaint,
      );
    }

    // Live Numeric Dynamics Readout HUD (top-right inside canvas, avoiding left tabs)
    final latest = history.isNotEmpty
        ? history.last
        : const LimiterSlice(
            inPeakDb: -60,
            outPeakDb: -60,
            outRmsDb: -60,
            gainDeltaDb: 0,
          );
    final grStr = latest.gainDeltaDb < -0.05
        ? 'GR ${latest.gainDeltaDb.toStringAsFixed(1)} dB'
        : 'Δ ${formatSignedDb(latest.gainDeltaDb)}';
    final hud =
        'IN ${latest.inPeakDb.toStringAsFixed(1)}  •  OUT ${latest.outPeakDb.toStringAsFixed(1)} dB  •  $grStr  •  CEIL ${ceilingDb.toStringAsFixed(1)} dB';

    _VizText.drawDynamic(
      canvas,
      hud,
      const TextStyle(
        fontFamily: 'Consolas',
        fontSize: 9.2,
        fontWeight: FontWeight.w700,
        color: Color(0xFFE2E8F0),
      ),
      (tp) {
        final bx = (plotRect.right - tp.width - 6.0).clamp(padLeft + 4.0, plotRect.right);
        final by = padTop + 4.0;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(bx - 5, by - 2, tp.width + 10, tp.height + 4),
            const Radius.circular(4),
          ),
          Paint()..color = const Color(0xCC06070A),
        );
        return Offset(bx, by);
      },
    );

    // Subtle border
    canvas.drawRect(
      plotRect,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.14)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );
  }

  @override
  bool shouldRepaint(covariant LimiterScopePainter old) => true;
}

// 10. REAL-TIME TRANSFER FUNCTION / DELTA CURVE PAINTER

/// Plots the real-time live DSP transfer function `Δ(f) = 20·log10(Post(f) / Pre(f))`
/// across 20 Hz .. 20 kHz (`-24 dB .. +24 dB`) with coherence gating so silent
/// frequency regions stay flat at 0 dB instead of amplifying noise floor.
class DeltaTransferPainter extends CustomPainter {
  final List<double> preBands;
  final List<double> postBands;
  final double sampleRate;
  final Offset? hoverPos;
  final ValueNotifier<Offset?>? hoverPosNotifier;

  const DeltaTransferPainter({
    required this.preBands,
    required this.postBands,
    required this.sampleRate,
    this.hoverPos,
    this.hoverPosNotifier,
  }) : super(repaint: hoverPosNotifier);

  static const double _maxDeltaDb = 24.0;
  static const double _minDeltaDb = -24.0;
  static const double _padLeft = 36.0;
  static const double _padRight = 10.0;
  static const double _padTop = 10.0;
  static const double _padBottom = 18.0;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = AppColors.meterWell);
    final plotW = math.max(10.0, size.width - _padLeft - _padRight);
    final plotH = math.max(10.0, size.height - _padTop - _padBottom);
    final plotRect = Rect.fromLTWH(_padLeft, _padTop, plotW, plotH);
    final nyquist = math.min(20000.0, (sampleRate > 8000 ? sampleRate : 48000.0) * 0.5);

    double dbToY(double db) {
      final t = ((_maxDeltaDb - db.clamp(_minDeltaDb, _maxDeltaDb)) /
          (_maxDeltaDb - _minDeltaDb));
      return _padTop + t * plotH;
    }

    final double zeroY = dbToY(0.0);

    // 1. Horizontal dB grid (+24, +12, +6, 0, -6, -12, -24)
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..strokeWidth = 0.7;
    final zeroPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.30)
      ..strokeWidth = 1.0;

    for (final db in const [24.0, 12.0, 6.0, 0.0, -6.0, -12.0, -24.0]) {
      final y = dbToY(db);
      canvas.drawLine(
        Offset(plotRect.left, y),
        Offset(plotRect.right, y),
        db == 0.0 ? zeroPaint : gridPaint,
      );
      if (plotH < 95 && (db == 6.0 || db == -6.0)) continue;
      final label = db > 0 ? '+${db.round()}' : '${db.round()}';
      final tp = _VizText.cached(
        label,
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 8.5,
          color: db == 0.0
              ? Colors.white.withValues(alpha: 0.78)
              : Colors.white.withValues(alpha: 0.42),
        ),
      );
      tp.paint(canvas, Offset(_padLeft - tp.width - 5.0, y - tp.height * 0.5));
    }

    // 2. Log frequency vertical grid (20..20k)
    final logMin = math.log(20.0);
    final logSpan = math.max(0.01, math.log(nyquist) - logMin);
    for (final tick in const [
      (20.0, '20'),
      (50.0, '50'),
      (100.0, '100'),
      (200.0, '200'),
      (500.0, '500'),
      (1000.0, '1k'),
      (2000.0, '2k'),
      (5000.0, '5k'),
      (10000.0, '10k'),
      (20000.0, '20k'),
    ]) {
      if (tick.$1 > nyquist) continue;
      final t = ((math.log(tick.$1) - logMin) / logSpan).clamp(0.0, 1.0);
      final x = _padLeft + t * plotW;
      canvas.drawLine(Offset(x, plotRect.top), Offset(x, plotRect.bottom), gridPaint);
      final tp = _VizText.cached(
        tick.$2,
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 8.5,
          color: Colors.white.withValues(alpha: 0.44),
        ),
      );
      tp.paint(canvas, Offset((x - tp.width * 0.5).clamp(2.0, size.width - tp.width - 2.0), plotRect.bottom + 3.0));
    }

    // 3. Compute coherence-gated Delta(f) = Post_dB - Pre_dB
    final int n = math.min(preBands.length, postBands.length);
    double maxBoostDb = 0.0;
    double maxBoostHz = 0.0;
    double maxCutDb = 0.0;
    double maxCutHz = 0.0;

    if (n >= 16) {
      final deltas = List<double>.filled(n, 0.0);
      for (int i = 0; i < n; i++) {
        final preA = preBands[i];
        final postA = postBands[i];
        final preDb = VizMath.ampToDb(preA, floorDb: -76.0);
        final postDb = VizMath.ampToDb(postA, floorDb: -76.0);
        final peakDb = math.max(preDb, postDb);
        // Smooth coherence gate: full trust >= -46 dBFS, fades smoothly down to -64 dBFS
        final conf = ((peakDb + 64.0) / 18.0).clamp(0.0, 1.0);
        final rawDelta = (postDb - preDb).clamp(_minDeltaDb, _maxDeltaDb);
        deltas[i] = rawDelta * conf;
      }

      // 3-tap binomial smoothing along log-frequency axis for clean engineering curve
      final smoothed = List<double>.filled(n, 0.0);
      for (int i = 0; i < n; i++) {
        final l = i > 0 ? deltas[i - 1] : deltas[i];
        final c = deltas[i];
        final r = i < n - 1 ? deltas[i + 1] : deltas[i];
        smoothed[i] = 0.25 * l + 0.5 * c + 0.25 * r;
        final hz = 20.0 * math.pow(nyquist / 20.0, i / (n - 1)).toDouble();
        if (smoothed[i] > maxBoostDb) {
          maxBoostDb = smoothed[i];
          maxBoostHz = hz;
        }
        if (smoothed[i] < maxCutDb) {
          maxCutDb = smoothed[i];
          maxCutHz = hz;
        }
      }

      canvas.save();
      canvas.clipRect(plotRect);

      // Faint Pre-FX (silver) and Post-FX (cyan) spectrum backdrop along bottom
      final preBg = Path();
      final postBg = Path();
      for (int i = 0; i < n; i++) {
        final x = _padLeft + (i / (n - 1)) * plotW;
        final pNorm = ((VizMath.ampToDb(preBands[i], floorDb: -72.0) + 72.0) / 72.0).clamp(0.0, 1.0);
        final wNorm = ((VizMath.ampToDb(postBands[i], floorDb: -72.0) + 72.0) / 72.0).clamp(0.0, 1.0);
        final py = plotRect.bottom - pNorm * plotH * 0.45;
        final wy = plotRect.bottom - wNorm * plotH * 0.45;
        if (i == 0) {
          preBg.moveTo(x, py);
          postBg.moveTo(x, wy);
        } else {
          preBg.lineTo(x, py);
          postBg.lineTo(x, wy);
        }
      }
      canvas.drawPath(
        preBg,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.18)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.9,
      );
      canvas.drawPath(
        postBg,
        Paint()
          ..color = const Color(0xFF38BDF8).withValues(alpha: 0.24)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.9,
      );

      // Boost fill (emerald above 0 dB) & Cut fill (rose/amber below 0 dB)
      final boostArea = Path()..moveTo(_padLeft, zeroY);
      final cutArea = Path()..moveTo(_padLeft, zeroY);
      final curve = Path();
      for (int i = 0; i < n; i++) {
        final x = _padLeft + (i / (n - 1)) * plotW;
        final d = smoothed[i];
        final y = dbToY(d);
        boostArea.lineTo(x, d > 0 ? y : zeroY);
        cutArea.lineTo(x, d < 0 ? y : zeroY);
        if (i == 0) {
          curve.moveTo(x, y);
        } else {
          curve.lineTo(x, y);
        }
      }
      boostArea
        ..lineTo(plotRect.right, zeroY)
        ..close();
      cutArea
        ..lineTo(plotRect.right, zeroY)
        ..close();

      canvas.drawPath(
        boostArea,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              const Color(0xFF22C55E).withValues(alpha: 0.44),
              const Color(0xFF22C55E).withValues(alpha: 0.04),
            ],
          ).createShader(Rect.fromLTRB(plotRect.left, plotRect.top, plotRect.right, zeroY)),
      );
      canvas.drawPath(
        cutArea,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              const Color(0xFFEF4444).withValues(alpha: 0.06),
              const Color(0xFFEF4444).withValues(alpha: 0.44),
            ],
          ).createShader(Rect.fromLTRB(plotRect.left, zeroY, plotRect.right, plotRect.bottom)),
      );
      canvas.drawPath(
        curve,
        Paint()
          ..color = const Color(0xFFF8FAFC)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.65
          ..strokeJoin = StrokeJoin.round,
      );

      // Hover crosshair & live Hz / Note / Delta readout
      final Offset? activeHover = hoverPosNotifier?.value ?? hoverPos;
      if (activeHover != null && plotRect.contains(activeHover)) {
        final hx = activeHover.dx;
        final t = ((hx - _padLeft) / plotW).clamp(0.0, 1.0);
        final idx = (t * (n - 1)).round().clamp(0, n - 1);
        final dAt = smoothed[idx];
        final hzAt = 20.0 * math.pow(nyquist / 20.0, t).toDouble();
        final hy = dbToY(dAt);

        canvas.drawLine(
          Offset(hx, plotRect.top),
          Offset(hx, plotRect.bottom),
          Paint()
            ..color = Colors.white.withValues(alpha: 0.25)
            ..strokeWidth = 0.8,
        );
        canvas.drawCircle(
          Offset(hx, hy),
          4.0,
          Paint()..color = dAt >= 0 ? const Color(0xFF22C55E) : const Color(0xFFEF4444),
        );
        final hStr =
            '${VizMath.formatFreq(hzAt)} • ${VizMath.freqToNote(hzAt)} • Δ ${formatSignedDb(dAt)}';
        _VizText.drawDynamic(
          canvas,
          hStr,
          const TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.2,
            fontWeight: FontWeight.w700,
            color: Color(0xFFF8FAFC),
          ),
          (tp) {
            final double minTx = plotRect.left + 3.0;
            final double maxTx = math.max(minTx, plotRect.right - tp.width - 3.0);
            final tx = (hx + 8.0 + tp.width > plotRect.right)
                ? (hx - tp.width - 8.0).clamp(minTx, maxTx)
                : (hx + 8.0).clamp(minTx, maxTx);
            final double minTy = plotRect.top + 3.0;
            final double maxTy = math.max(minTy, plotRect.bottom - tp.height - 3.0);
            final ty = (hy - tp.height - 6.0).clamp(minTy, maxTy);
            canvas.drawRRect(
              RRect.fromRectAndRadius(
                Rect.fromLTWH(tx - 4, ty - 2, tp.width + 8, tp.height + 4),
                const Radius.circular(3.5),
              ),
              Paint()..color = const Color(0xDD06070A),
            );
            return Offset(tx, ty);
          },
        );
      }

      canvas.restore();
    }

    // 4. Top-right Peak Boost / Cut HUD
    final boostTxt = maxBoostDb > 0.2
        ? '+${maxBoostDb.toStringAsFixed(1)} dB @ ${VizMath.formatFreq(maxBoostHz)}'
        : '0.0 dB';
    final cutTxt = maxCutDb < -0.2
        ? '${maxCutDb.toStringAsFixed(1)} dB @ ${VizMath.formatFreq(maxCutHz)}'
        : '0.0 dB';
    _VizText.drawDynamic(
      canvas,
      'WET−DRY Δ  •  BOOST $boostTxt  •  CUT $cutTxt',
      const TextStyle(
        fontFamily: 'Consolas',
        fontSize: 9.0,
        fontWeight: FontWeight.w700,
        color: Color(0xFFE2E8F0),
      ),
      (tp) {
        final bx = (plotRect.right - tp.width - 6.0).clamp(plotRect.left + 4.0, plotRect.right);
        final by = _padTop + 4.0;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(bx - 5, by - 2, tp.width + 10, tp.height + 4),
            const Radius.circular(4),
          ),
          Paint()..color = const Color(0xCC06070A),
        );
        return Offset(bx, by);
      },
    );

    canvas.drawRect(
      plotRect,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.14)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );
  }

  @override
  bool shouldRepaint(covariant DeltaTransferPainter old) => true;
}
