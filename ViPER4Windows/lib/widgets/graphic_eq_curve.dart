import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/utils/ddc_math.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/studio_text_cache.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

/// Real-time spectrum overlay style behind the interactive EQ curve:
/// - [dualFft]: Smooth glowing Pre/Post FFT curve + fill.
/// - [thermalHeatmap]: Vertical thermal energy heatmap.
/// - [both]: Simultaneous thermal heatmap glow + FFT trace.
/// - [off]: Clean grid & biquad transfer curve only.
enum EqSpectrumOverlayMode {
  both('Thermal+FFT'),
  thermalHeatmap('Heat'),
  dualFft('Dual FFT'),
  off('Off');

  final String label;
  const EqSpectrumOverlayMode(this.label);
}

/// Detected live/frozen resonant frequency spike for 1-click surgical notching.
class DetectedResonancePeak {
  final double freqHz;
  final double db;
  final double prominenceDb;

  const DetectedResonancePeak({
    required this.freqHz,
    required this.db,
    required this.prominenceDb,
  });
}

/// Parametric band descriptor used for exact complex RBJ / Butterworth / Tilt
/// biquad plotting & 2D interactive band dragging.
class StudioEqNode {
  final double frequency;
  final double gain;
  final double q;
  final DdcFilterType filterType;
  final double minFreq;
  final double maxFreq;
  final double? thresholdDb;
  final int channelMode; // 0=Stereo, 1=Mid, 2=Side, 3=Left, 4=Right
  final bool enabled; // Per-band mute/bypass
  final int slope; // 0=12dB, 1=6dB, 2=24dB, 3=36dB, 4=48dB/oct
  final bool isTilt; // Baxandall Mastering Tilt Shelf (typeIndex == 8)

  const StudioEqNode({
    required this.frequency,
    required this.gain,
    required this.q,
    required this.filterType,
    this.minFreq = 20.0,
    this.maxFreq = 20000.0,
    this.thresholdDb,
    this.channelMode = 0,
    this.enabled = true,
    this.slope = 0,
    this.isTilt = false,
  });

  static const List<String> slopeLabels = [
    '12 dB/oct',
    '6 dB/oct',
    '24 dB/oct',
    '36 dB/oct',
    '48 dB/oct',
  ];

  static String slopeShort(int slope) => switch (slope) {
    1 => '6dB',
    2 => '24dB',
    3 => '36dB',
    4 => '48dB',
    _ => '12dB',
  };

  /// Maps ViPER Parametric EQ `typeIndex` (0..8) to [DdcFilterType].
  static DdcFilterType fromPeqTypeIndex(int idx) {
    switch (idx) {
      case 0:
        return DdcFilterType.lowPass;
      case 1:
        return DdcFilterType.highPass;
      case 2:
        return DdcFilterType.bandPass2;
      case 3:
        return DdcFilterType.notch;
      case 4:
        return DdcFilterType.allPass;
      case 5:
        return DdcFilterType.peaking;
      case 6:
        return DdcFilterType.lowShelf;
      case 7:
        return DdcFilterType.highShelf;
      case 8:
        return DdcFilterType.highShelf; // Tilt handled via `isTilt = true`
      default:
        return DdcFilterType.peaking;
    }
  }

  /// Maps ViPER Dynamic EQ `filterTypes` (0..7) to [DdcFilterType].
  static DdcFilterType fromDynEqTypeIndex(int idx) {
    switch (idx) {
      case 0:
        return DdcFilterType.peaking;
      case 1:
        return DdcFilterType.lowShelf;
      case 2:
        return DdcFilterType.highShelf;
      case 3:
        return DdcFilterType.lowPass;
      case 4:
        return DdcFilterType.highPass;
      case 5:
        return DdcFilterType.bandPass2;
      case 6:
        return DdcFilterType.notch;
      case 7:
        return DdcFilterType.highShelf;
      default:
        return DdcFilterType.peaking;
    }
  }

  static double _butterworthStageQ(int slope, int stageIdx, double userQ) {
    if (stageIdx == 0) return userQ.clamp(0.1, 12.0);
    switch (slope) {
      case 2: // 24 dB/oct
        return 0.70710678;
      case 3: // 36 dB/oct
        return stageIdx == 1 ? 0.51763809 : 1.93185165;
      case 4: // 48 dB/oct
        if (stageIdx == 1) return 0.50979558;
        if (stageIdx == 2) return 0.89997622;
        return 2.56291545;
      default:
        return 0.70710678;
    }
  }

  static double _firstOrderMagDb(
    bool isHighPass,
    double freqHz,
    double fc,
    double fs,
  ) {
    final safeFc = fc.clamp(10.0, fs * 0.495);
    final k = math.tan(math.pi * safeFc / fs);
    final a0 = k + 1.0;
    final a1 = (k - 1.0) / a0;
    final b0 = (isHighPass ? 1.0 : k) / a0;
    final b1 = (isHighPass ? -1.0 : k) / a0;
    final w = 2.0 * math.pi * freqHz / fs;
    final cw = math.cos(w);
    final sw = -math.sin(w);
    final numRe = b0 + b1 * cw;
    final numIm = b1 * sw;
    final denRe = 1.0 + a1 * cw;
    final denIm = a1 * sw;
    final numMag = math.sqrt(numRe * numRe + numIm * numIm);
    final denMag = math.sqrt(denRe * denRe + denIm * denIm);
    final mag = denMag > 1e-18 ? (numMag / denMag).clamp(1e-5, 64.0) : 1.0;
    return 20.0 * math.log(mag) / math.ln10;
  }

  DdcSosSection toSos(double sampleRate, {double? gainOverride, double? qOverride}) {
    final pt = DdcCalibrationPoint(
      type: filterType,
      freqHz: frequency.clamp(20.0, sampleRate * 0.48),
      bandwidth: DdcCalibrationPoint.qToBandwidth((qOverride ?? q).clamp(0.1, 20.0)),
      gainDb: gainOverride ?? gain,
    );
    return pt.toSos(sampleRate);
  }

  /// Exact magnitude response in dB at [freqHz], matching C++ `ParametricEQ.cpp`
  /// 1:1 (including 6/12/24/36/48 dB/oct slopes, Baxandall Tilt Shelf, Gain Scale & Invert).
  double magnitudeDbAt(
    double freqHz,
    double sampleRate, {
    double gainScale = 1.0,
    bool invertCurve = false,
  }) {
    if (!enabled) return 0.0;
    final effGain = (gain * gainScale * (invertCurve ? -1.0 : 1.0)).clamp(-36.0, 36.0);

    if (isTilt) {
      if (effGain.abs() < 1e-3) return 0.0;
      final tiltQ = (q * 0.55).clamp(0.35, 1.2);
      final lo = DdcCalibrationPoint(
        type: DdcFilterType.lowShelf,
        freqHz: frequency.clamp(20.0, sampleRate * 0.48),
        bandwidth: DdcCalibrationPoint.qToBandwidth(tiltQ),
        gainDb: -effGain * 0.5,
      ).toSos(sampleRate);
      final hi = DdcCalibrationPoint(
        type: DdcFilterType.highShelf,
        freqHz: frequency.clamp(20.0, sampleRate * 0.48),
        bandwidth: DdcCalibrationPoint.qToBandwidth(tiltQ),
        gainDb: effGain * 0.5,
      ).toSos(sampleRate);
      return lo.magnitudeDbAt(freqHz, sampleRate) + hi.magnitudeDbAt(freqHz, sampleRate);
    }

    if (slope == 1) {
      // 6 dB/oct gentle slope
      if (filterType == DdcFilterType.lowPass) {
        return _firstOrderMagDb(false, freqHz, frequency, sampleRate);
      }
      if (filterType == DdcFilterType.highPass) {
        return _firstOrderMagDb(true, freqHz, frequency, sampleRate);
      }
      if (filterType == DdcFilterType.lowShelf || filterType == DdcFilterType.highShelf) {
        return toSos(sampleRate, gainOverride: effGain, qOverride: 0.5)
            .magnitudeDbAt(freqHz, sampleRate);
      }
    }

    final int stages = switch (slope) {
      2 => 2,
      3 => 3,
      4 => 4,
      _ => 1,
    };
    final bool splitGain = filterType == DdcFilterType.peaking ||
        filterType == DdcFilterType.lowShelf ||
        filterType == DdcFilterType.highShelf;
    final double stageGain = splitGain ? (effGain / stages) : effGain;
    final bool isCutFilter =
        filterType == DdcFilterType.lowPass || filterType == DdcFilterType.highPass;

    double sumDb = 0.0;
    for (int s = 0; s < stages; s++) {
      final sq = isCutFilter ? _butterworthStageQ(slope, s, q) : q;
      sumDb += toSos(sampleRate, gainOverride: stageGain, qOverride: sq)
          .magnitudeDbAt(freqHz, sampleRate);
    }
    return sumDb;
  }
}

/// Interactive Studio Parametric Mastering EQ Canvas.
///
/// Features:
/// - Exact complex biquad + Butterworth 6–48 dB/oct + Baxandall Tilt transfer curve.
/// - Live 60 fps Pre/Post FFT + Thermal Heatmap + Spectrum Freeze + Smart Resonance Peak Finder.
/// - Interactive Piano Roll (`C0–G10`) with 1-click musical note frequency snapping.
/// - Double-click empty canvas = spawn band; Double-click node = reset 0 dB;
///   `Ctrl+Click` node = toggle bypass; `Alt+Click/Drag` node = real-time Band Solo;
///   Right-click node = band context menu; Scroll wheel = Q factor.
class GraphicEqCurve extends StatefulWidget {
  final List<double> bands;
  final List<String> labels;
  final List<StudioEqNode>? nodes;
  final double minDb;
  final double maxDb;
  final double sampleRate;
  final double gainScale;
  final bool invertCurve;
  final ValueChanged<int>? onBandSelected;
  final void Function(int index, double value)? onBandChanged;
  final void Function(int index, double freq, double gain)? onNodeChanged;
  final void Function(int index, double q)? onNodeQChanged;
  final void Function(double freq, double gain)? onAddBandAt;
  final ValueChanged<int>? onToggleBandEnabled;
  final void Function(int index, Offset globalPosition)? onNodeContextMenu;
  final ValueChanged<double>? onPianoKeyFreqSelected;
  final int selectedBand;
  final int soloBandIndex;
  final ValueChanged<int>? onSoloBandChanged;
  final bool showLiveSpectrum;
  final bool enableProTools;

  const GraphicEqCurve({
    super.key,
    required this.bands,
    required this.labels,
    this.nodes,
    this.minDb = -18.0,
    this.maxDb = 18.0,
    this.sampleRate = 48000.0,
    this.gainScale = 1.0,
    this.invertCurve = false,
    this.onBandSelected,
    this.onBandChanged,
    this.onNodeChanged,
    this.onNodeQChanged,
    this.onAddBandAt,
    this.onToggleBandEnabled,
    this.onNodeContextMenu,
    this.onPianoKeyFreqSelected,
    this.selectedBand = -1,
    this.soloBandIndex = -1,
    this.onSoloBandChanged,
    this.showLiveSpectrum = true,
    this.enableProTools = true,
  });

  /// Helper exposed for unit testing exact biquad / slope / tilt curve evaluation.
  static double evaluateCompositeDb(
    List<StudioEqNode> nodes,
    double freqHz,
    double sampleRate, {
    double gainScale = 1.0,
    bool invertCurve = false,
  }) {
    double sumDb = 0.0;
    for (final n in nodes) {
      sumDb += n.magnitudeDbAt(
        freqHz,
        sampleRate,
        gainScale: gainScale,
        invertCurve: invertCurve,
      );
    }
    return sumDb;
  }

  /// Exact perceptual pink-weighted RMS Auto-Gain compensation (matches C++ `RecomputeAutoGain`).
  static double computeAutoGainDb(
    List<StudioEqNode> nodes,
    double sampleRate, {
    double gainScale = 1.0,
    bool invertCurve = false,
  }) {
    const int pts = 32;
    final logLo = math.log(80.0);
    final logHi = math.log(math.min(8000.0, sampleRate * 0.45));
    double weightedPwr = 0.0;
    double weightSum = 0.0;
    for (int i = 0; i < pts; i++) {
      final t = i / (pts - 1);
      final f = math.exp(logLo + t * (logHi - logLo));
      final w = 1.0 + 0.5 * math.exp(-0.5 * math.pow((math.log(f) / math.ln10 - 3.0) / 0.55, 2.0));
      double dbL = 0.0;
      double dbR = 0.0;
      for (final n in nodes) {
        if (!n.enabled) continue;
        final d = n.magnitudeDbAt(f, sampleRate, gainScale: gainScale, invertCurve: invertCurve);
        if (n.channelMode == 0 || n.channelMode == 1) {
          dbL += d;
          dbR += d;
        } else if (n.channelMode == 3) {
          dbL += d;
        } else if (n.channelMode == 4) {
          dbR += d;
        }
      }
      final mL = math.pow(10.0, dbL / 20.0).toDouble();
      final mR = math.pow(10.0, dbR / 20.0).toDouble();
      weightedPwr += w * 0.5 * (mL * mL + mR * mR);
      weightSum += w;
    }
    final avg = weightSum > 0 ? weightedPwr / weightSum : 1.0;
    if (avg <= 1e-6) return 0.0;
    return (-10.0 * math.log(avg) / math.ln10).clamp(-18.0, 18.0);
  }

  /// Nearest equal-tempered musical note frequency (`A4 = 440 Hz`).
  static double snapToNearestMusicalFreq(double freqHz) {
    final safe = freqHz.clamp(20.0, 20000.0);
    final midi = (69.0 + 12.0 * (math.log(safe / 440.0) / math.ln2)).round();
    return (440.0 * math.pow(2.0, (midi - 69) / 12.0)).toDouble().clamp(20.0, 20000.0);
  }

  @override
  State<GraphicEqCurve> createState() => _GraphicEqCurveState();
}

class _GraphicEqCurveState extends State<GraphicEqCurve> {
  static const double _padLeft = 36.0;
  static const double _padRight = 12.0;
  static const double _padTop = 26.0;
  static const double _basePadBottom = 22.0;
  static const double _pianoHeight = 20.0;

  static const double _logMin = 1.3010299956639813; // log10(20)
  static const double _logMax = 4.301029995663981; // log10(20000)

  EqSpectrumOverlayMode _overlayMode = EqSpectrumOverlayMode.both;
  bool _showPreFxOverlay = true;
  bool _freezeSpectrum = false;
  bool _showResonancePeaks = false;
  bool _showPianoRoll = true;
  bool _altSoloActive = false;
  int _draggedIndex = -1;
  int _hoveredIndex = -1;
  Offset? _hoverPos;

  final Float32List _smoothFft = Float32List(128);
  final Float32List _smoothPreFft = Float32List(128);
  List<DetectedResonancePeak> _detectedPeaks = const [];
  SharedStats? _lastIngestedStats;
  int _lastFftMs = 0;

  double get _padBottom =>
      (_isParametric && widget.enableProTools && _showPianoRoll)
          ? (_basePadBottom + _pianoHeight)
          : _basePadBottom;

  void _ingestFft(SharedStats? stats, bool active, double sampleRate) {
    if (stats == null || identical(stats, _lastIngestedStats)) return;
    _lastIngestedStats = stats;
    if (_freezeSpectrum) return;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final dt = _lastFftMs == 0
        ? 0.016
        : ((nowMs - _lastFftMs) / 1000.0).clamp(0.008, 0.10);
    _lastFftMs = nowMs;
    final rel = math.pow(10.0, -(80.0 * dt) / 20.0).toDouble();
    final bL = stats.visualizerBandsL;
    final bR = stats.visualizerBandsR;
    final pre = stats.preFxBands;
    final ok = active && bL.length >= 128 && bR.length >= 128;
    final okPre = active && pre.length >= 128;
    for (int i = 0; i < 128; i++) {
      final raw = ok ? (bL[i] + bR[i]) * 0.5 : 0.0;
      final cur = _smoothFft[i];
      if (raw >= cur) {
        _smoothFft[i] = raw;
      } else {
        final dec = cur * rel;
        _smoothFft[i] = raw > dec ? raw : dec;
      }
      if (_smoothFft[i] < 1e-5) _smoothFft[i] = 0.0;

      final rawPre = okPre ? pre[i] : 0.0;
      final curPre = _smoothPreFft[i];
      if (rawPre >= curPre) {
        _smoothPreFft[i] = rawPre;
      } else {
        final decPre = curPre * rel;
        _smoothPreFft[i] = rawPre > decPre ? rawPre : decPre;
      }
      if (_smoothPreFft[i] < 1e-5) _smoothPreFft[i] = 0.0;
    }

    if (_showResonancePeaks) {
      _detectedPeaks = _findResonancePeaks(_smoothFft, sampleRate);
    }
  }

  List<DetectedResonancePeak> _findResonancePeaks(
    Float32List bands,
    double sampleRate,
  ) {
    final nyquist = math.min(20000.0, (sampleRate > 8000 ? sampleRate : 48000.0) * 0.5);
    final dbs = List<double>.generate(
      128,
      (i) => VizMath.ampToDb(bands[i], floorDb: -76.0),
    );
    final candidates = <DetectedResonancePeak>[];
    for (int i = 4; i < 124; i++) {
      final v = dbs[i];
      if (v < -44.0) continue;
      if (v < dbs[i - 1] || v < dbs[i + 1]) continue;
      double localSum = 0.0;
      int cnt = 0;
      for (int k = i - 5; k <= i + 5; k++) {
        if ((k - i).abs() <= 1 || k < 0 || k >= 128) continue;
        localSum += dbs[k];
        cnt++;
      }
      final avg = cnt > 0 ? localSum / cnt : -70.0;
      final prom = v - avg;
      if (prom >= 3.2) {
        final hz = 20.0 * math.pow(nyquist / 20.0, i / 127.0).toDouble();
        candidates.add(DetectedResonancePeak(freqHz: hz, db: v, prominenceDb: prom));
      }
    }
    candidates.sort((a, b) => b.prominenceDb.compareTo(a.prominenceDb));
    final kept = <DetectedResonancePeak>[];
    for (final c in candidates) {
      // Keep at least 1/4 octave separation between resonance pins
      final tooClose = kept.any(
        (k) => (math.log(c.freqHz / k.freqHz) / math.ln2).abs() < 0.30,
      );
      if (!tooClose) kept.add(c);
      if (kept.length >= 4) break;
    }
    return kept;
  }

  bool get _isParametric => widget.nodes != null;

  double _freqToX(double freq, double width) {
    final plotW = math.max(1.0, width - _padLeft - _padRight);
    final logF = math.log(freq.clamp(20.0, 20000.0)) / math.ln10;
    final t = ((logF - _logMin) / (_logMax - _logMin)).clamp(0.0, 1.0);
    return _padLeft + t * plotW;
  }

  double _xToFreq(double x, double width) {
    final plotW = math.max(1.0, width - _padLeft - _padRight);
    final t = ((x - _padLeft) / plotW).clamp(0.0, 1.0);
    final logF = _logMin + t * (_logMax - _logMin);
    return math.pow(10.0, logF).toDouble().clamp(20.0, 20000.0);
  }

  double _dbToY(double db, double height) {
    final plotH = math.max(1.0, height - _padTop - _padBottom);
    final range = math.max(1.0, widget.maxDb - widget.minDb);
    final t = ((widget.maxDb - db) / range).clamp(0.0, 1.0);
    return _padTop + t * plotH;
  }

  double _yToDb(double y, double height) {
    final plotH = math.max(1.0, height - _padTop - _padBottom);
    final range = math.max(1.0, widget.maxDb - widget.minDb);
    final t = ((y - _padTop) / plotH).clamp(0.0, 1.0);
    return (widget.maxDb - t * range).clamp(widget.minDb, widget.maxDb);
  }

  double _displayedNodeGain(StudioEqNode n) {
    final eff = n.gain * widget.gainScale * (widget.invertCurve ? -1.0 : 1.0);
    return eff.clamp(widget.minDb, widget.maxDb);
  }

  int _findNearestNode(Offset pos, Size size, {double maxDist = 24.0}) {
    if (_isParametric) {
      final nodes = widget.nodes!;
      int best = -1;
      double bestDist = maxDist;
      for (int i = 0; i < nodes.length; i++) {
        final nx = _freqToX(nodes[i].frequency, size.width);
        final ny = _dbToY(_displayedNodeGain(nodes[i]), size.height);
        final d = (pos - Offset(nx, ny)).distance;
        if (d < bestDist) {
          bestDist = d;
          best = i;
        }
      }
      return best;
    }
    if (widget.bands.isEmpty) return -1;
    final spacing = size.width / (widget.bands.length + 1);
    for (int i = 0; i < widget.bands.length; i++) {
      final x = spacing * (i + 1);
      if ((pos.dx - x).abs() < spacing / 2) return i;
    }
    return -1;
  }

  DetectedResonancePeak? _findResonancePinAt(Offset pos, Size size) {
    if (!_showResonancePeaks || _detectedPeaks.isEmpty) return null;
    final plotH = math.max(1.0, size.height - _padTop - _padBottom);
    final plotBottom = _padTop + plotH;
    for (final p in _detectedPeaks) {
      final px = _freqToX(p.freqHz, size.width);
      final norm = ((p.db + 66.0) / 66.0).clamp(0.0, 1.0);
      final py = plotBottom - norm * (plotH * 0.92);
      if ((pos - Offset(px, py)).distance <= 14.0) return p;
    }
    return null;
  }

  void _handlePanStart(DragStartDetails details, Size size) {
    final hit = _findNearestNode(details.localPosition, size, maxDist: 34.0);
    _draggedIndex = hit;
    if (hit != -1) {
      widget.onBandSelected?.call(hit);
      if (HardwareKeyboard.instance.isAltPressed &&
          widget.onSoloBandChanged != null) {
        _altSoloActive = true;
        widget.onSoloBandChanged!(hit);
      }
    }
  }

  void _releaseAltSolo() {
    if (_altSoloActive) {
      _altSoloActive = false;
      widget.onSoloBandChanged?.call(-1);
    }
  }

  void _handlePanUpdate(DragUpdateDetails details, Size size) {
    if (_draggedIndex == -1) return;
    final pos = details.localPosition;
    setState(() => _hoverPos = pos);
    if (_isParametric) {
      final nodes = widget.nodes!;
      if (_draggedIndex >= nodes.length) return;
      final node = nodes[_draggedIndex];
      final lo = math.min(node.minFreq, node.maxFreq);
      final hi = math.max(node.minFreq, node.maxFreq);
      final newFreq = _xToFreq(pos.dx, size.width).clamp(lo, hi).toDouble();
      final scaledGain = _yToDb(pos.dy, size.height);
      final denom = widget.gainScale.abs() > 0.05
          ? widget.gainScale * (widget.invertCurve ? -1.0 : 1.0)
          : 1.0;
      final rawGain = (scaledGain / denom).clamp(-24.0, 24.0);
      if (widget.onNodeChanged != null) {
        widget.onNodeChanged!(_draggedIndex, newFreq, rawGain);
      } else {
        widget.onBandChanged?.call(_draggedIndex, rawGain);
      }
    } else if (widget.onBandChanged != null) {
      final db = _yToDb(pos.dy, size.height);
      widget.onBandChanged!(_draggedIndex, db);
    }
  }

  void _handleTapDown(TapDownDetails details, Size size) {
    // Click on interactive Piano Roll strip snaps selected band to exact note!
    if (_isParametric &&
        widget.enableProTools &&
        _showPianoRoll &&
        details.localPosition.dy >= size.height - _pianoHeight) {
      final f = _xToFreq(details.localPosition.dx, size.width);
      final snapped = GraphicEqCurve.snapToNearestMusicalFreq(f);
      widget.onPianoKeyFreqSelected?.call(snapped);
      return;
    }

    // Click on an existing node
    final hit = _findNearestNode(details.localPosition, size);
    if (hit != -1) {
      widget.onBandSelected?.call(hit);
      if (HardwareKeyboard.instance.isControlPressed &&
          widget.onToggleBandEnabled != null) {
        widget.onToggleBandEnabled!(hit);
        return;
      }
      if (HardwareKeyboard.instance.isAltPressed &&
          widget.onSoloBandChanged != null) {
        _altSoloActive = true;
        widget.onSoloBandChanged!(hit);
      }
      return;
    }

    // Click on a Smart Resonance Peak marker -> spawn surgical notch!
    final peakPin = _findResonancePinAt(details.localPosition, size);
    if (peakPin != null && widget.onAddBandAt != null) {
      widget.onAddBandAt!(peakPin.freqHz, -3.5);
    }
  }

  void _handleDoubleTapDown(TapDownDetails details, Size size) {
    final hit = _findNearestNode(details.localPosition, size, maxDist: 22.0);
    if (hit != -1) {
      widget.onBandSelected?.call(hit);
      if (_isParametric && widget.onNodeChanged != null) {
        widget.onNodeChanged!(hit, widget.nodes![hit].frequency, 0.0);
      } else {
        widget.onBandChanged?.call(hit, 0.0);
      }
      return;
    }
    // Double-click empty plot area -> instant new band!
    if (_isParametric && widget.onAddBandAt != null) {
      final plotRect = Rect.fromLTRB(
        _padLeft,
        _padTop,
        size.width - _padRight,
        size.height - _padBottom,
      );
      if (plotRect.contains(details.localPosition)) {
        final f = _xToFreq(details.localPosition.dx, size.width);
        final g = _yToDb(details.localPosition.dy, size.height);
        widget.onAddBandAt!(f, g);
      }
    }
  }

  void _handlePointerScroll(PointerScrollEvent event, Size size) {
    if (!_isParametric || widget.onNodeQChanged == null) return;
    if (event.scrollDelta.dy == 0) return;
    final nodes = widget.nodes!;
    int target = _hoveredIndex != -1
        ? _hoveredIndex
        : (widget.selectedBand >= 0 && widget.selectedBand < nodes.length
              ? widget.selectedBand
              : -1);
    if (target == -1) return;

    GestureBinding.instance.pointerSignalResolver.register(event, (resolved) {
      if (!mounted || !_isParametric || widget.onNodeQChanged == null) return;
      final liveNodes = widget.nodes!;
      if (target < 0 || target >= liveNodes.length) return;
      final scroll = resolved as PointerScrollEvent;
      final factor = scroll.scrollDelta.dy < 0 ? 1.12 : (1.0 / 1.12);
      final nextQ = (liveNodes[target].q * factor).clamp(0.1, 10.0);
      widget.onNodeQChanged!(target, nextQ);
    });
  }

  @override
  Widget build(BuildContext context) {
    ViperState? viper;
    try {
      viper = context.read<ViperState>();
    } catch (_) {
      viper = null;
    }

    final liveFs = (viper != null && viper.apoSampleRate >= 8000)
        ? viper.apoSampleRate.toDouble()
        : widget.sampleRate;

    return ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);

          Widget buildCanvas(SharedStats? stats, bool active) {
            _ingestFft(stats, active, liveFs);
            return Listener(
              onPointerSignal: (event) {
                if (event is PointerScrollEvent) {
                  _handlePointerScroll(event, size);
                }
              },
              child: MouseRegion(
                cursor: _draggedIndex != -1
                    ? SystemMouseCursors.grabbing
                    : (_hoveredIndex != -1
                          ? SystemMouseCursors.grab
                          : SystemMouseCursors.precise),
                onHover: (e) {
                  final hit = _findNearestNode(e.localPosition, size);
                  if (hit != _hoveredIndex || _hoverPos != e.localPosition) {
                    setState(() {
                      _hoveredIndex = hit;
                      _hoverPos = e.localPosition;
                    });
                  }
                },
                onExit: (_) {
                  setState(() {
                    _hoveredIndex = -1;
                    _hoverPos = null;
                  });
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (d) => _handleTapDown(d, size),
                  onTapUp: (_) => _releaseAltSolo(),
                  onTapCancel: _releaseAltSolo,
                  onSecondaryTapUp: (d) {
                    if (!_isParametric || widget.onNodeContextMenu == null) return;
                    final hit = _findNearestNode(d.localPosition, size, maxDist: 26.0);
                    if (hit != -1) {
                      widget.onBandSelected?.call(hit);
                      widget.onNodeContextMenu!(hit, d.globalPosition);
                    }
                  },
                  onDoubleTapDown: (d) => _handleDoubleTapDown(d, size),
                  onDoubleTap: () {},
                  onPanStart: (d) => _handlePanStart(d, size),
                  onPanUpdate: (d) => _handlePanUpdate(d, size),
                  onPanEnd: (_) {
                    _releaseAltSolo();
                    setState(() => _draggedIndex = -1);
                  },
                  onPanCancel: () {
                    _releaseAltSolo();
                    setState(() => _draggedIndex = -1);
                  },
                  child: CustomPaint(
                    size: size,
                    painter: _StudioEqPainter(
                      bands: List<double>.of(widget.bands),
                      labels: widget.labels,
                      nodes: widget.nodes,
                      sampleRate: liveFs,
                      minDb: widget.minDb,
                      maxDb: widget.maxDb,
                      gainScale: widget.gainScale,
                      invertCurve: widget.invertCurve,
                      padBottom: _padBottom,
                      showPianoRoll:
                          _isParametric && widget.enableProTools && _showPianoRoll,
                      pianoHeight: _pianoHeight,
                      selectedBand: widget.selectedBand,
                      soloBandIndex: widget.soloBandIndex,
                      hoveredBand: _hoveredIndex,
                      hoverPos: _hoverPos,
                      smoothFft: (widget.showLiveSpectrum &&
                              _overlayMode != EqSpectrumOverlayMode.off)
                          ? _smoothFft
                          : null,
                      smoothPreFft: (widget.showLiveSpectrum &&
                              _showPreFxOverlay &&
                              _overlayMode != EqSpectrumOverlayMode.off)
                          ? _smoothPreFft
                          : null,
                      resonancePeaks:
                          _showResonancePeaks ? _detectedPeaks : const [],
                      spectrumFrozen: _freezeSpectrum,
                      spectrumActive: active,
                      overlayMode: _overlayMode,
                      bgColor: AppColors.crtBg,
                      gridColor: AppColors.crtGrid,
                      accentColor: AppColors.accent,
                      onAccentColor: AppColors.onAccent,
                      textColor: AppColors.subtitleText,
                    ),
                  ),
                ),
              ),
            );
          }

          return Stack(
            children: [
              Positioned.fill(
                child: RepaintBoundary(
                  child: (widget.showLiveSpectrum &&
                          viper != null &&
                          _overlayMode != EqSpectrumOverlayMode.off &&
                          TickerMode.valuesOf(context).enabled)
                      ? ValueListenableBuilder<SharedStats>(
                          valueListenable: viper.statsNotifier,
                          builder: (_, stats, _) => buildCanvas(
                            stats,
                            viper!.effectiveMasterEnabled && viper.apoProcessing,
                          ),
                        )
                      : buildCanvas(null, false),
                ),
              ),
              if (widget.showLiveSpectrum && _isParametric)
                Positioned(
                  top: 4,
                  right: 8,
                  child: Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: AppColors.background.withValues(alpha: 0.88),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: AppColors.hairline),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.enableProTools) ...[
                          _topTogglePill(
                            label: 'Piano',
                            active: _showPianoRoll,
                            color: AppColors.accent,
                            tooltip: 'Toggle Interactive Piano Roll (click key to snap band to note)',
                            onTap: () => setState(() => _showPianoRoll = !_showPianoRoll),
                          ),
                          const SizedBox(width: 2),
                          _topTogglePill(
                            label: _freezeSpectrum ? 'Frozen' : 'Freeze',
                            active: _freezeSpectrum,
                            color: const Color(0xFF38BDF8),
                            tooltip: 'Freeze live spectrum snapshot for surgical EQ matching',
                            onTap: () => setState(() => _freezeSpectrum = !_freezeSpectrum),
                          ),
                          const SizedBox(width: 2),
                          _topTogglePill(
                            label: 'Peaks',
                            active: _showResonancePeaks,
                            color: const Color(0xFFF59E0B),
                            tooltip: 'Auto-detect resonant spikes. Click any amber pin to create a surgical notch',
                            onTap: () => setState(() {
                              _showResonancePeaks = !_showResonancePeaks;
                              _detectedPeaks = _showResonancePeaks
                                  ? _findResonancePeaks(_smoothFft, liveFs)
                                  : const [];
                            }),
                          ),
                          const SizedBox(width: 3),
                        ],
                        _topTogglePill(
                          label: 'Pre/Post',
                          active: _showPreFxOverlay,
                          color: const Color(0xFFE2E8F0),
                          tooltip: 'Toggle Pre-FX (silver) vs Post-FX (cyan) Dual Spectrum Overlay',
                          onTap: () => setState(() => _showPreFxOverlay = !_showPreFxOverlay),
                        ),
                        const SizedBox(width: 3),
                        for (final mode in EqSpectrumOverlayMode.values)
                          _topTogglePill(
                            label: mode.label,
                            active: _overlayMode == mode,
                            color: AppColors.accent,
                            tooltip: 'Spectrum overlay: ${mode.label}',
                            onTap: () => setState(() => _overlayMode = mode),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _topTogglePill({
    required String label,
    required bool active,
    required Color color,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return StudioPressable(
      tooltip: tooltip,
      semanticLabel: tooltip,
      selected: active,
      borderRadius: const BorderRadius.all(Radius.circular(2.5)),
      onPressed: onTap,
      builder: (_, hovered, _, _) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 2),
        decoration: BoxDecoration(
          color: active
              ? color.withValues(alpha: 0.22)
              : (hovered ? AppColors.surfaceHover : Colors.transparent),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: active
                ? color.withValues(alpha: 0.65)
                : (hovered ? AppColors.hairline : Colors.transparent),
            width: 0.7,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 8.8,
            fontWeight: FontWeight.w600,
            color: active ? Colors.white : AppColors.subtitleText,
          ),
        ),
      ),
    );
  }
}

class _StudioEqPainter extends CustomPainter {
  static const double _padLeft = 36.0;
  static const double _padRight = 12.0;
  static const double _padTop = 26.0;

  static const double _logMin = 1.3010299956639813; // log10(20)
  static const double _logMax = 4.301029995663981; // log10(20000)

  static const List<Color> _bandPalette = [
    Color(0xFFEF4444),
    Color(0xFFF97316),
    Color(0xFFEAB308),
    Color(0xFF22C55E),
    Color(0xFF06B6D4),
    Color(0xFF3B82F6),
    Color(0xFFA855F7),
    Color(0xFFEC4899),
    Color(0xFF14B8A6),
    Color(0xFFF59E0B),
  ];

  final List<double> bands;
  final List<String> labels;
  final List<StudioEqNode>? nodes;
  final double sampleRate;
  final double minDb;
  final double maxDb;
  final double gainScale;
  final bool invertCurve;
  final double padBottom;
  final bool showPianoRoll;
  final double pianoHeight;
  final int selectedBand;
  final int soloBandIndex;
  final int hoveredBand;
  final Offset? hoverPos;
  final Float32List? smoothFft;
  final Float32List? smoothPreFft;
  final List<DetectedResonancePeak> resonancePeaks;
  final bool spectrumFrozen;
  final bool spectrumActive;
  final EqSpectrumOverlayMode overlayMode;
  final Color bgColor;
  final Color gridColor;
  final Color accentColor;
  final Color onAccentColor;
  final Color textColor;

  _StudioEqPainter({
    required this.bands,
    required this.labels,
    required this.nodes,
    required this.sampleRate,
    required this.minDb,
    required this.maxDb,
    required this.gainScale,
    required this.invertCurve,
    required this.padBottom,
    required this.showPianoRoll,
    required this.pianoHeight,
    required this.selectedBand,
    required this.soloBandIndex,
    required this.hoveredBand,
    required this.hoverPos,
    required this.smoothFft,
    required this.smoothPreFft,
    required this.resonancePeaks,
    required this.spectrumFrozen,
    required this.spectrumActive,
    required this.overlayMode,
    required this.bgColor,
    required this.gridColor,
    required this.accentColor,
    required this.onAccentColor,
    required this.textColor,
  });

  double _freqToX(double freq, double width) {
    final plotW = math.max(1.0, width - _padLeft - _padRight);
    final logF = math.log(freq.clamp(20.0, 20000.0)) / math.ln10;
    final t = ((logF - _logMin) / (_logMax - _logMin)).clamp(0.0, 1.0);
    return _padLeft + t * plotW;
  }

  double _xToFreq(double x, double width) {
    final plotW = math.max(1.0, width - _padLeft - _padRight);
    final t = ((x - _padLeft) / plotW).clamp(0.0, 1.0);
    final logF = _logMin + t * (_logMax - _logMin);
    return math.pow(10.0, logF).toDouble().clamp(20.0, 20000.0);
  }

  double _dbToY(double db, double height) {
    final plotH = math.max(1.0, height - _padTop - padBottom);
    final range = math.max(1.0, maxDb - minDb);
    final t = ((maxDb - db) / range).clamp(0.0, 1.0);
    return _padTop + t * plotH;
  }

  void _drawText(
    Canvas canvas,
    String text,
    Offset offset, {
    required TextStyle style,
    bool centerX = false,
    bool centerY = false,
  }) {
    final tp = StudioTextCache.get(text, style);
    final dx = centerX ? offset.dx - tp.width * 0.5 : offset.dx;
    final dy = centerY ? offset.dy - tp.height * 0.5 : offset.dy;
    tp.paint(canvas, Offset(dx, dy));
  }

  /// Paints ephemeral per-frame/per-pixel dynamic labels (hover HUD, peak
  /// frequencies) without thrashing the shared static [StudioTextCache].
  void _drawEphemeralText(
    Canvas canvas,
    String text,
    Offset offset, {
    required TextStyle style,
    bool centerX = false,
    bool centerY = false,
  }) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    try {
      final dx = centerX ? offset.dx - tp.width * 0.5 : offset.dx;
      final dy = centerY ? offset.dy - tp.height * 0.5 : offset.dy;
      tp.paint(canvas, Offset(dx, dy));
    } finally {
      tp.dispose();
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = bgColor);

    final plotRect = Rect.fromLTRB(
      _padLeft,
      _padTop,
      size.width - _padRight,
      size.height - padBottom,
    );
    if (plotRect.width <= 4 || plotRect.height <= 4) return;

    // 1. Live Thermal Heatmap & Pre/Post FFT Overlay behind grid/curve
    if (smoothFft != null && overlayMode != EqSpectrumOverlayMode.off) {
      canvas.save();
      canvas.clipRect(plotRect);
      _paintLiveSpectrumOverlay(canvas, plotRect, smoothFft!);
      canvas.restore();
    }

    // 2. Grid lines (dB horizontal + Log frequency vertical)
    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: 0.72)
      ..strokeWidth = 0.7;
    final zeroPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.24)
      ..strokeWidth = 1.0;

    final double span = maxDb - minDb;
    final int dbStep = span >= 48 ? 10 : (span >= 30 ? 6 : (span >= 20 ? 4 : 2));
    for (int db = maxDb.round(); db >= minDb.round(); db -= dbStep) {
      final y = _dbToY(db.toDouble(), size.height);
      canvas.drawLine(
        Offset(plotRect.left, y),
        Offset(plotRect.right, y),
        db == 0 ? zeroPaint : gridPaint,
      );
      _drawText(
        canvas,
        db > 0 ? '+$db' : '$db',
        Offset(4, y),
        centerY: true,
        style: TextStyle(
          fontFamily: 'Consolas',
          fontSize: 9.0,
          color: db == 0 ? Colors.white.withValues(alpha: 0.80) : textColor,
        ),
      );
    }

    final isParametric = nodes != null;
    if (isParametric) {
      const freqTicks = [
        (20.0, '20'),
        (30.0, '30'),
        (50.0, '50'),
        (100.0, '100'),
        (200.0, '200'),
        (500.0, '500'),
        (1000.0, '1k'),
        (2000.0, '2k'),
        (5000.0, '5k'),
        (10000.0, '10k'),
        (20000.0, '20k'),
      ];
      final double freqLabelY = plotRect.bottom + 10.5;
      for (final tick in freqTicks) {
        final x = _freqToX(tick.$1, size.width);
        canvas.drawLine(
          Offset(x, plotRect.top),
          Offset(x, plotRect.bottom),
          gridPaint,
        );
        _drawText(
          canvas,
          tick.$2,
          Offset(x, freqLabelY),
          centerX: true,
          centerY: true,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.0,
            color: textColor,
          ),
        );
      }

      // 3. Exact Complex Biquad / Multi-Slope / Tilt Transfer Curve
      final activeNodes = nodes!;
      final int samples = (plotRect.width * 0.6).round().clamp(140, 260);
      final zeroY = _dbToY(0.0, size.height);

      canvas.save();
      canvas.clipRect(plotRect);

      // Selected band individual shaded bell curve
      if (selectedBand >= 0 && selectedBand < activeNodes.length) {
        final selNode = activeNodes[selectedBand];
        final selCol = _bandPalette[selectedBand % _bandPalette.length];
        final selFill = Path()..moveTo(plotRect.left, zeroY);
        final selStroke = Path();
        for (int i = 0; i <= samples; i++) {
          final t = i / samples;
          final freq = math.pow(10.0, _logMin + t * (_logMax - _logMin)).toDouble();
          final db = selNode
              .magnitudeDbAt(freq, sampleRate, gainScale: gainScale, invertCurve: invertCurve)
              .clamp(minDb - 6, maxDb + 6);
          final x = plotRect.left + t * plotRect.width;
          final y = _dbToY(db, size.height);
          selFill.lineTo(x, y);
          if (i == 0) {
            selStroke.moveTo(x, y);
          } else {
            selStroke.lineTo(x, y);
          }
        }
        selFill.lineTo(plotRect.right, zeroY);
        selFill.close();
        canvas.drawPath(
          selFill,
          Paint()..color = selCol.withValues(alpha: selNode.enabled ? 0.16 : 0.05),
        );
        canvas.drawPath(
          selStroke,
          Paint()
            ..color = selCol.withValues(alpha: selNode.enabled ? 0.58 : 0.22)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.1,
        );
      }

      // Summed composite EQ transfer function curve
      final compStroke = Path();
      final compFill = Path()..moveTo(plotRect.left, zeroY);
      for (int i = 0; i <= samples; i++) {
        final t = i / samples;
        final freq = math.pow(10.0, _logMin + t * (_logMax - _logMin)).toDouble();
        double sumDb = 0.0;
        for (final n in activeNodes) {
          sumDb += n.magnitudeDbAt(
            freq,
            sampleRate,
            gainScale: gainScale,
            invertCurve: invertCurve,
          );
        }
        final x = plotRect.left + t * plotRect.width;
        final y = _dbToY(sumDb.clamp(minDb - 4, maxDb + 4), size.height);
        compFill.lineTo(x, y);
        if (i == 0) {
          compStroke.moveTo(x, y);
        } else {
          compStroke.lineTo(x, y);
        }
      }
      compFill.lineTo(plotRect.right, zeroY);
      compFill.close();

      canvas.drawPath(
        compFill,
        Paint()..color = accentColor.withValues(alpha: 0.13),
      );
      canvas.drawPath(
        compStroke,
        Paint()
          ..color = accentColor.withValues(alpha: 0.30)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4.6
          ..strokeJoin = StrokeJoin.round,
      );
      canvas.drawPath(
        compStroke,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.94)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.9
          ..strokeJoin = StrokeJoin.round,
      );

      // 3b. Smart Resonance Peak Finder Pins (1-click surgical notch!)
      for (final p in resonancePeaks) {
        final px = _freqToX(p.freqHz, size.width);
        final norm = ((p.db + 66.0) / 66.0).clamp(0.0, 1.0);
        final py = plotRect.bottom - norm * (plotRect.height * 0.92);
        canvas.drawLine(
          Offset(px, py),
          Offset(px, plotRect.bottom),
          Paint()
            ..color = const Color(0xFFF59E0B).withValues(alpha: 0.32)
            ..strokeWidth = 1.0,
        );
        final diamond = Path()
          ..moveTo(px, py - 5.5)
          ..lineTo(px + 5.5, py)
          ..lineTo(px, py + 5.5)
          ..lineTo(px - 5.5, py)
          ..close();
        canvas.drawPath(diamond, Paint()..color = const Color(0xFFF59E0B));
        canvas.drawPath(
          diamond,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0,
        );
        _drawEphemeralText(
          canvas,
          VizMath.formatFreq(p.freqHz),
          Offset(px, math.max(plotRect.top + 8, py - 11)),
          centerX: true,
          centerY: true,
          style: const TextStyle(
            fontFamily: 'Consolas',
            fontSize: 8.0,
            fontWeight: FontWeight.w700,
            color: Color(0xFFFDE68A),
          ),
        );
      }

      canvas.restore();

      // 4. Numbered Draggable Nodes (with M/S, Slope, Bypassed & Solo visual states)
      for (int i = 0; i < activeNodes.length; i++) {
        final n = activeNodes[i];
        final x = _freqToX(n.frequency, size.width);
        final dispGain = (n.gain * gainScale * (invertCurve ? -1.0 : 1.0))
            .clamp(minDb, maxDb);
        final y = _dbToY(dispGain, size.height);
        final isSel = i == selectedBand;
        final isSolo = i == soloBandIndex;
        final isHov = i == hoveredBand;
        final baseCol = isSolo
            ? const Color(0xFFFACC15)
            : _bandPalette[i % _bandPalette.length];
        final col = n.enabled ? baseCol : baseCol.withValues(alpha: 0.35);

        if ((isSolo || isSel || isHov) && n.enabled) {
          canvas.drawCircle(
            Offset(x, y),
            isSolo ? 15.0 : (isSel ? 12.0 : 10.0),
            Paint()..color = baseCol.withValues(alpha: isSolo ? 0.38 : (isSel ? 0.28 : 0.18)),
          );
        }
        canvas.drawCircle(
          Offset(x, y),
          isSolo ? 8.8 : (isSel ? 7.8 : 6.4),
          Paint()
            ..color = n.enabled
                ? ((isSel || isSolo) ? baseCol : const Color(0xFF1F222A))
                : const Color(0xFF111318),
        );
        canvas.drawCircle(
          Offset(x, y),
          isSolo ? 8.8 : (isSel ? 7.8 : 6.4),
          Paint()
            ..color = isSolo
                ? const Color(0xFFFEF08A)
                : (isSel ? Colors.white.withValues(alpha: n.enabled ? 1.0 : 0.45) : col)
            ..style = PaintingStyle.stroke
            ..strokeWidth = isSolo ? 2.2 : (isSel ? 1.6 : 1.5),
        );
        _drawText(
          canvas,
          '${i + 1}',
          Offset(x, y),
          centerX: true,
          centerY: true,
          style: TextStyle(
            color: !n.enabled
                ? Colors.white.withValues(alpha: 0.38)
                : ((isSel || isSolo) ? Colors.black : Colors.white),
            fontSize: 8.8,
            fontWeight: FontWeight.w800,
          ),
        );

        // Diagonal slash across muted node
        if (!n.enabled) {
          canvas.drawLine(
            Offset(x - 5.5, y + 5.5),
            Offset(x + 5.5, y - 5.5),
            Paint()
              ..color = const Color(0xFFEF4444).withValues(alpha: 0.85)
              ..strokeWidth = 1.4,
          );
        }

        // Per-Band Mid/Side/L/R badge above node when non-Stereo
        if (n.channelMode != 0) {
          final String chTag = switch (n.channelMode) {
            1 => 'M',
            2 => 'S',
            3 => 'L',
            4 => 'R',
            _ => '',
          };
          final Color chCol = switch (n.channelMode) {
            1 => const Color(0xFF22C55E),
            2 => const Color(0xFF38BDF8),
            _ => const Color(0xFFF59E0B),
          };
          final badgeRect = RRect.fromRectAndRadius(
            Rect.fromCenter(center: Offset(x + 9, y - 9), width: 12, height: 11),
            const Radius.circular(3),
          );
          canvas.drawRRect(badgeRect, Paint()..color = const Color(0xE6080A0E));
          canvas.drawRRect(
            badgeRect,
            Paint()
              ..color = chCol
              ..style = PaintingStyle.stroke
              ..strokeWidth = 0.9,
          );
          _drawText(
            canvas,
            chTag,
            Offset(x + 9, y - 9),
            centerX: true,
            centerY: true,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 7.5,
              fontWeight: FontWeight.w800,
              color: chCol,
            ),
          );
        }
      }

      // 5. Interactive Piano Roll Keyboard Strip
      if (showPianoRoll) {
        _paintPianoRoll(canvas, size, plotRect);
      }

      // 6. Hover Crosshair + Top-Left Live HUD Readout
      String hudText;
      if (hoverPos != null && plotRect.contains(hoverPos!)) {
        final hp = hoverPos!;
        final crossPaint = Paint()
          ..color = Colors.white.withValues(alpha: 0.16)
          ..strokeWidth = 0.8;
        canvas.drawLine(
          Offset(hp.dx, plotRect.top),
          Offset(hp.dx, plotRect.bottom),
          crossPaint,
        );
        canvas.drawLine(
          Offset(plotRect.left, hp.dy),
          Offset(plotRect.right, hp.dy),
          crossPaint,
        );
        final f = _xToFreq(hp.dx, size.width);
        double eqDb = 0.0;
        for (final n in activeNodes) {
          eqDb += n.magnitudeDbAt(
            f,
            sampleRate,
            gainScale: gainScale,
            invertCurve: invertCurve,
          );
        }
        final note = VizMath.freqToNote(f);
        final fStr = f >= 1000
            ? '${(f / 1000).toStringAsFixed(2)} kHz'
            : '${f.round()} Hz';
        final dbStr = '${eqDb >= 0 ? "+" : ""}${eqDb.toStringAsFixed(1)} dB';
        hudText = '$fStr • $note • EQ $dbStr  |  2×Click = Add/Reset • Right-Click = Menu';
      } else if (selectedBand >= 0 && selectedBand < activeNodes.length) {
        final b = activeNodes[selectedBand];
        final fStr = b.frequency >= 1000
            ? '${(b.frequency / 1000).toStringAsFixed(2)} kHz'
            : '${b.frequency.round()} Hz';
        final dbStr = '${b.gain >= 0 ? "+" : ""}${b.gain.toStringAsFixed(1)} dB';
        final chName = const ['ST', 'MID', 'SIDE', 'L', 'R'][b.channelMode.clamp(0, 4)];
        final shapeName = b.isTilt ? 'TILT' : b.filterType.shortCode;
        final slopeTag = StudioEqNode.slopeShort(b.slope);
        final soloPrefix = soloBandIndex >= 0 ? 'SOLO B${soloBandIndex + 1} • ' : '';
        final muteTag = b.enabled ? '' : ' [MUTED]';
        hudText =
            '${soloPrefix}B${selectedBand + 1} [$chName/$shapeName $slopeTag]$muteTag $fStr • $dbStr • Q ${b.q.toStringAsFixed(2)}';
      } else {
        hudText = '2×Click = Add Band • Drag X/Y • Wheel = Q • Alt+Drag = Solo • Right-Click = Menu';
      }

      _drawEphemeralText(
        canvas,
        hudText,
        Offset(plotRect.left, 13.0),
        centerY: true,
        style: TextStyle(
          fontFamily: 'Consolas',
          fontSize: 9.2,
          color: Colors.white.withValues(alpha: 0.74),
        ),
      );
    } else {
      _paintLegacySpline(canvas, size, plotRect, gridPaint);
    }
  }

  void _paintPianoRoll(Canvas canvas, Size size, Rect plotRect) {
    final pianoRect = Rect.fromLTWH(
      plotRect.left,
      size.height - pianoHeight,
      plotRect.width,
      pianoHeight,
    );
    canvas.drawRect(pianoRect, Paint()..color = const Color(0xFF0A0B0F));

    // Active highlighted MIDI note (from hover position or selected node)
    int activeMidi = -1;
    if (hoverPos != null &&
        hoverPos!.dx >= plotRect.left &&
        hoverPos!.dx <= plotRect.right) {
      final f = _xToFreq(hoverPos!.dx, size.width);
      activeMidi = (69.0 + 12.0 * (math.log(f / 440.0) / math.ln2)).round();
    } else if (nodes != null &&
        selectedBand >= 0 &&
        selectedBand < nodes!.length) {
      final f = nodes![selectedBand].frequency;
      activeMidi = (69.0 + 12.0 * (math.log(f / 440.0) / math.ln2)).round();
    }

    const blackSet = {1, 3, 6, 8, 10};
    // MIDI 16 (~20.6 Hz E0) .. MIDI 135 (~19,912 Hz D#10)
    // Pass 1: White keys
    for (int midi = 16; midi <= 135; midi++) {
      final pc = midi % 12;
      if (blackSet.contains(pc)) continue;
      final fLo = 440.0 * math.pow(2.0, (midi - 0.5 - 69) / 12.0);
      final fHi = 440.0 * math.pow(2.0, (midi + 0.5 - 69) / 12.0);
      final x0 = _freqToX(fLo, size.width);
      final x1 = _freqToX(fHi, size.width);
      final w = math.max(1.0, x1 - x0);
      final isC = pc == 0;
      final isAct = midi == activeMidi;
      canvas.drawRect(
        Rect.fromLTWH(x0, pianoRect.top + 1, w - 0.4, pianoRect.height - 2),
        Paint()
          ..color = isAct
              ? accentColor.withValues(alpha: 0.85)
              : (isC ? const Color(0xFF272B36) : const Color(0xFF1A1D24)),
      );
      if (isC && w >= 6.0) {
        final oct = (midi ~/ 12) - 1;
        _drawText(
          canvas,
          'C$oct',
          Offset(x0 + w * 0.5, pianoRect.bottom - 5.5),
          centerX: true,
          centerY: true,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 7.0,
            fontWeight: FontWeight.w700,
            color: isAct ? Colors.black : Colors.white.withValues(alpha: 0.42),
          ),
        );
      }
    }

    // Pass 2: Black keys
    for (int midi = 16; midi <= 135; midi++) {
      final pc = midi % 12;
      if (!blackSet.contains(pc)) continue;
      final fLo = 440.0 * math.pow(2.0, (midi - 0.42 - 69) / 12.0);
      final fHi = 440.0 * math.pow(2.0, (midi + 0.42 - 69) / 12.0);
      final x0 = _freqToX(fLo, size.width);
      final x1 = _freqToX(fHi, size.width);
      final w = math.max(1.0, x1 - x0);
      final isAct = midi == activeMidi;
      canvas.drawRect(
        Rect.fromLTWH(x0, pianoRect.top + 1, w, pianoRect.height * 0.56),
        Paint()..color = isAct ? accentColor : const Color(0xFF050608),
      );
    }

    canvas.drawLine(
      Offset(pianoRect.left, pianoRect.top),
      Offset(pianoRect.right, pianoRect.top),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.14)
        ..strokeWidth = 0.8,
    );
  }

  void _paintLiveSpectrumOverlay(
    Canvas canvas,
    Rect plotRect,
    Float32List bands,
  ) {
    if (bands.length < 128) return;

    if (overlayMode == EqSpectrumOverlayMode.thermalHeatmap ||
        overlayMode == EqSpectrumOverlayMode.both) {
      final colW = plotRect.width / 128.0;
      final paint = Paint();
      for (int i = 0; i < 128; i++) {
        final amp = bands[i];
        final db = VizMath.ampToDb(amp, floorDb: -68.0);
        final norm = ((db + 68.0) / 68.0).clamp(0.0, 1.0);
        if (norm < 0.08) continue;
        final intensity = math.pow(norm, 1.65).toDouble();
        final col = intensity > 0.72
            ? Color.lerp(
                const Color(0xFFFF6B1A),
                const Color(0xFFFFF3B0),
                (intensity - 0.72) / 0.28,
              )!
            : Color.lerp(
                const Color(0xFF7F1D1D),
                const Color(0xFFFF6B1A),
                intensity / 0.72,
              )!;
        final alpha = (intensity *
                (overlayMode == EqSpectrumOverlayMode.both ? 0.34 : 0.50))
            .clamp(0.0, 0.55);
        paint.color = col.withValues(alpha: alpha);
        canvas.drawRect(
          Rect.fromLTWH(
            plotRect.left + i * colW,
            plotRect.top,
            colW + 0.6,
            plotRect.height,
          ),
          paint,
        );
      }
    }

    if (smoothPreFft != null &&
        smoothPreFft!.length >= 128 &&
        (overlayMode == EqSpectrumOverlayMode.dualFft ||
            overlayMode == EqSpectrumOverlayMode.both)) {
      final preStroke = Path();
      final preFill = Path()..moveTo(plotRect.left, plotRect.bottom);
      for (int i = 0; i < 128; i++) {
        final db = VizMath.ampToDb(smoothPreFft![i], floorDb: -66.0);
        final norm = ((db + 66.0) / 66.0).clamp(0.0, 1.0);
        final x = plotRect.left + (i / 127.0) * plotRect.width;
        final y = plotRect.bottom - norm * (plotRect.height * 0.92);
        preFill.lineTo(x, y);
        if (i == 0) {
          preStroke.moveTo(x, y);
        } else {
          preStroke.lineTo(x, y);
        }
      }
      preFill
        ..lineTo(plotRect.right, plotRect.bottom)
        ..close();
      canvas.drawPath(
        preFill,
        Paint()..color = Colors.white.withValues(alpha: 0.055),
      );
      canvas.drawPath(
        preStroke,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.42)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.05,
      );
    }

    if (overlayMode == EqSpectrumOverlayMode.dualFft ||
        overlayMode == EqSpectrumOverlayMode.both) {
      final path = Path()..moveTo(plotRect.left, plotRect.bottom);
      final stroke = Path();
      for (int i = 0; i < 128; i++) {
        final amp = bands[i];
        final db = VizMath.ampToDb(amp, floorDb: -66.0);
        final norm = ((db + 66.0) / 66.0).clamp(0.0, 1.0);
        final x = plotRect.left + (i / 127.0) * plotRect.width;
        final y = plotRect.bottom - norm * (plotRect.height * 0.92);
        path.lineTo(x, y);
        if (i == 0) {
          stroke.moveTo(x, y);
        } else {
          stroke.lineTo(x, y);
        }
      }
      path.lineTo(plotRect.right, plotRect.bottom);
      path.close();

      final col = spectrumFrozen ? const Color(0xFF06B6D4) : const Color(0xFF38BDF8);
      final grad = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          col.withValues(alpha: spectrumFrozen ? 0.36 : 0.28),
          col.withValues(alpha: 0.03),
        ],
      ).createShader(plotRect);
      canvas.drawPath(path, Paint()..shader = grad);
      canvas.drawPath(
        stroke,
        Paint()
          ..color = (spectrumFrozen ? const Color(0xFF67E8F9) : const Color(0xFF7DD3FC))
              .withValues(alpha: 0.70)
          ..style = PaintingStyle.stroke
          ..strokeWidth = spectrumFrozen ? 1.4 : 1.15,
      );
    }
  }

  void _paintLegacySpline(
    Canvas canvas,
    Size size,
    Rect plotRect,
    Paint gridPaint,
  ) {
    if (bands.isEmpty) return;
    final spacing = size.width / (bands.length + 1);
    for (int i = 0; i < bands.length; i++) {
      final x = spacing * (i + 1);
      canvas.drawLine(Offset(x, plotRect.top), Offset(x, plotRect.bottom), gridPaint);
      if (i < labels.length) {
        _drawText(
          canvas,
          labels[i],
          Offset(x, size.height - 10.5),
          centerX: true,
          centerY: true,
          style: TextStyle(
            fontFamily: 'Consolas',
            color: textColor,
            fontSize: 9.5,
          ),
        );
      }
    }
    final path = Path()..moveTo(0, _dbToY(bands.first, size.height));
    for (int i = 0; i < bands.length; i++) {
      path.lineTo(spacing * (i + 1), _dbToY(bands[i], size.height));
    }
    path.lineTo(size.width, _dbToY(bands.last, size.height));
    canvas.drawPath(
      path,
      Paint()
        ..color = accentColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );
  }

  @override
  bool shouldRepaint(covariant _StudioEqPainter oldDelegate) => true;
}
