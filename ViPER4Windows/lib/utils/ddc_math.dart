import 'dart:math' as math;
import 'dart:typed_data';

/// Complete DDCToolbox Biquad Engine, Transfer-Function Analyzer
/// (Magnitude dB, Phase deg, Shpak Group Delay ms, Pole Stability),
/// `.vdc` / `.vdcprj` / EqualizerAPO / REW / AutoEQ Parser & Serializer,
/// and `libMultivariateOpt`-inspired Bounded IIR Curve Fitter.
///
/// Formulas verified directly against:
/// - DDCToolbox `Biquad.cpp` (RBJ coeffs, Shpak GD, iirroots)
/// - DDCToolbox `VdcProjectManager.cpp` (.vdc negated -a1,-a2)
/// - libMultivariateOpt `IIROptimizer.c`

enum DdcFilterType {
  peaking('Peaking', 'PK'),
  lowShelf('Low Shelf', 'LS'),
  highShelf('High Shelf', 'HS'),
  lowPass('Low Pass', 'LP'),
  highPass('High Pass', 'HP'),
  bandPass1('Band Pass (Skirt)', 'BP1'),
  bandPass2('Band Pass (Peak)', 'BP2'),
  notch('Notch', 'NO'),
  allPass('All Pass', 'AP'),
  unityGain('Unity Gain', 'UG'),
  onePoleLowPass('1-Pole Low Pass', '1PLP'),
  onePoleHighPass('1-Pole High Pass', '1PHP'),
  custom('Custom Coeffs', 'CUST');

  final String label;
  final String shortCode;
  const DdcFilterType(this.label, this.shortCode);

  bool get usesGain =>
      this == peaking ||
      this == lowShelf ||
      this == highShelf ||
      this == unityGain;

  bool get usesBandwidth =>
      this != unityGain &&
      this != onePoleLowPass &&
      this != onePoleHighPass &&
      this != custom;

  bool get usesFrequency => this != unityGain && this != custom;

  static DdcFilterType fromName(String raw) {
    final s = raw.trim().toLowerCase().replaceAll(' ', '').replaceAll('_', '').replaceAll('-', '');
    switch (s) {
      case 'pk':
      case 'peaking':
      case 'peak':
        return DdcFilterType.peaking;
      case 'ls':
      case 'lsc':
      case 'lsq':
      case 'lowshelf':
        return DdcFilterType.lowShelf;
      case 'hs':
      case 'hsc':
      case 'hsq':
      case 'highshelf':
        return DdcFilterType.highShelf;
      case 'lp':
      case 'lpq':
      case 'lowpass':
        return DdcFilterType.lowPass;
      case 'hp':
      case 'hpq':
      case 'highpass':
        return DdcFilterType.highPass;
      case 'bp':
      case 'bp1':
      case 'bandpass1':
      case 'bandpassskirt':
        return DdcFilterType.bandPass1;
      case 'bp2':
      case 'bandpass2':
      case 'bandpasspeak':
        return DdcFilterType.bandPass2;
      case 'no':
      case 'notch':
        return DdcFilterType.notch;
      case 'ap':
      case 'allpass':
        return DdcFilterType.allPass;
      case 'ug':
      case 'unitygain':
        return DdcFilterType.unityGain;
      case '1plp':
      case 'onepolelowpass':
        return DdcFilterType.onePoleLowPass;
      case '1php':
      case 'onepolehighpass':
        return DdcFilterType.onePoleHighPass;
      case 'cust':
      case 'custom':
      case 'customcoeffs':
        return DdcFilterType.custom;
      default:
        return DdcFilterType.peaking;
    }
  }
}

enum DdcStability { stable, partiallyStable, unstable }

/// Normalized 5-coefficient SOS section stored in ViPER `.vdc` convention:
/// `b0 = B0/A0, b1 = B1/A0, b2 = B2/A0, negA1 = -A1/A0, negA2 = -A2/A0`.
class DdcSosSection {
  final double b0;
  final double b1;
  final double b2;
  final double negA1; // -a1 (ViPER .vdc sign convention!)
  final double negA2; // -a2 (ViPER .vdc sign convention!)

  const DdcSosSection({
    required this.b0,
    required this.b1,
    required this.b2,
    required this.negA1,
    required this.negA2,
  });

  /// Standard textbook denominator coefficients (`1 + a1 z^-1 + a2 z^-2`).
  double get a1 => -negA1;
  double get a2 => -negA2;

  /// Exact complex transfer function H(e^{jw}) = (b0 + b1 z^-1 + b2 z^-2) / (1 + a1 z^-1 + a2 z^-2).
  ({double re, double im}) complexResponse(double freqHz, double fs) {
    final w = 2.0 * math.pi * freqHz / fs;
    final cosW = math.cos(w);
    final sinW = math.sin(w);
    final cos2W = math.cos(2.0 * w);
    final sin2W = math.sin(2.0 * w);

    final numRe = b0 + b1 * cosW + b2 * cos2W;
    final numIm = -(b1 * sinW + b2 * sin2W);

    final denRe = 1.0 + a1 * cosW + a2 * cos2W;
    final denIm = -(a1 * sinW + a2 * sin2W);

    final denomMagSq = denRe * denRe + denIm * denIm;
    if (denomMagSq < 1e-30) return (re: 0.0, im: 0.0);

    return (
      re: (numRe * denRe + numIm * denIm) / denomMagSq,
      im: (numIm * denRe - numRe * denIm) / denomMagSq,
    );
  }

  double magnitudeDbAt(double freqHz, double fs) {
    final h = complexResponse(freqHz, fs);
    return 20.0 * math.log(math.sqrt(h.re * h.re + h.im * h.im + 1e-30)) / math.ln10;
  }

  double phaseDegAt(double freqHz, double fs) {
    final h = complexResponse(freqHz, fs);
    return math.atan2(h.im, h.re) * (180.0 / math.pi);
  }

  /// Exact Simplified Shpak SOS Group Delay (samples) from `DDCToolbox/Biquad.cpp:345-372`
  ///: analytic derivative formula, ZERO phase-unwrapping spikes!
  double groupDelaySamplesAt(double freqHz, double fs) {
    final w = 2.0 * math.pi * freqHz / fs;
    final cw = math.cos(w);
    final c2w = math.cos(2.0 * w);
    final sw = math.sin(w);
    final s2w = math.sin(2.0 * w);

    double polyDelay(double p1, double p2, double p3) {
      final u = p1 * s2w + p2 * sw;
      final v = p1 * c2w + p2 * cw + p3;
      final du = 2.0 * p1 * c2w + p2 * cw;
      final dv = -(2.0 * p1 * s2w + p2 * sw);
      final u2v2 = p1 * p1 +
          p2 * p2 +
          p3 * p3 +
          2.0 * (p1 * p2 + p2 * p3) * cw +
          2.0 * p1 * p3 * c2w;
      if (u2v2.abs() < 1e-24) return 0.0;
      return 2.0 - (v * du - u * dv) / u2v2;
    }

    final gdNum = polyDelay(b0, b1, b2);
    final gdDen = polyDelay(1.0, a1, a2);
    final gd = gdNum - gdDen;
    return gd.isFinite ? gd : 0.0;
  }

  double groupDelayMsAt(double freqHz, double fs) =>
      groupDelaySamplesAt(freqHz, fs) * 1000.0 / fs;

  /// Quadratic root pole check (`DDCToolbox/Biquad.cpp:258-291`):
  /// Solves `z^2 + a1 z + a2 = 0` and returns max pole radius & stability tier.
  ({double maxPoleRadius, DdcStability stability}) checkStability() {
    if (!b0.isFinite ||
        !b1.isFinite ||
        !b2.isFinite ||
        !negA1.isFinite ||
        !negA2.isFinite) {
      return (maxPoleRadius: double.infinity, stability: DdcStability.unstable);
    }
    final disc = a1 * a1 - 4.0 * a2;
    double r1, r2;
    if (disc >= 0.0) {
      final sq = math.sqrt(disc);
      r1 = ((-a1 - sq) * 0.5).abs();
      r2 = ((-a1 + sq) * 0.5).abs();
    } else {
      final re = -a1 * 0.5;
      final im = math.sqrt(-disc) * 0.5;
      r1 = math.sqrt(re * re + im * im);
      r2 = r1;
    }
    final maxR = math.max(r1, r2);
    if (!maxR.isFinite || maxR >= 1.0) {
      return (maxPoleRadius: maxR, stability: DdcStability.unstable);
    }
    if ((1.0 - maxR) < 8e-14) {
      return (maxPoleRadius: maxR, stability: DdcStability.partiallyStable);
    }
    return (maxPoleRadius: maxR, stability: DdcStability.stable);
  }
}

/// One editable calibration point in DDCToolbox (or Parametric EQ).
class DdcCalibrationPoint {
  DdcFilterType type;
  double freqHz;
  double bandwidth; // octaves (DDCToolbox native)
  double gainDb;
  bool enabled;
  // Optional raw custom coeffs (44.1k & 48k) for DdcFilterType.custom
  DdcSosSection? custom441;
  DdcSosSection? custom48;

  DdcCalibrationPoint({
    this.type = DdcFilterType.peaking,
    required this.freqHz,
    required this.bandwidth,
    required this.gainDb,
    this.enabled = true,
    this.custom441,
    this.custom48,
  });

  DdcCalibrationPoint copy() => DdcCalibrationPoint(
        type: type,
        freqHz: freqHz,
        bandwidth: bandwidth,
        gainDb: gainDb,
        enabled: enabled,
        custom441: custom441,
        custom48: custom48,
      );

  /// Convert Q factor to octave bandwidth (`DDCToolbox/VdcProjectManager.cpp:568`).
  static double qToBandwidth(double q) {
    final safe = (q.isFinite && q > 0.0) ? q : 0.7071;
    final qc = safe.clamp(0.05, 100.0);
    final q1 = (2.0 * qc * qc + 1.0) / (2.0 * qc * qc);
    return math.log(q1 + math.sqrt(math.max(0.0, q1 * q1 - 1.0))) / math.ln2;
  }

  /// Convert octave bandwidth to Q factor.
  static double bandwidthToQ(double bw) {
    final safe = (bw.isFinite && bw > 0.0) ? bw : 1.0;
    final bwc = safe.clamp(0.01, 20.0);
    final twoBw = math.pow(2.0, bwc).toDouble();
    final denom = twoBw - 1.0;
    if (denom <= 1e-12) return 10.0;
    return math.sqrt(twoBw) / denom;
  }

  double get qFactor => bandwidthToQ(bandwidth);
  set qFactor(double q) => bandwidth = qToBandwidth(q);

  /// Computes unnormalized `[B0, B1, B2, A0, A1, A2]` exactly matching
  /// `DDCToolbox/src/model/Biquad.cpp:75-224`.
  ({double b0, double b1, double b2, double a0, double a1, double a2})
      computeRawCoeffs(double fs) {
    final safeFs = (fs.isFinite && fs >= 8000.0) ? fs.clamp(8000.0, 768000.0) : 48000.0;
    final safeGain = gainDb.isFinite ? gainDb.clamp(-60.0, 60.0) : 0.0;

    if (type == DdcFilterType.custom) {
      final s = (safeFs <= 44200.0 ? custom441 : custom48) ??
          custom48 ??
          custom441 ??
          const DdcSosSection(b0: 1, b1: 0, b2: 0, negA1: 0, negA2: 0);
      return (b0: s.b0, b1: s.b1, b2: s.b2, a0: 1.0, a1: s.a1, a2: s.a2);
    }

    if (type == DdcFilterType.unityGain) {
      final lin = math.pow(10.0, safeGain / 20.0).toDouble();
      return (b0: lin, b1: 0.0, b2: 0.0, a0: 1.0, a1: 0.0, a2: 0.0);
    }

    final fc = (freqHz.isFinite ? freqHz : 1000.0).clamp(1.0, safeFs * 0.495);
    final bw = (bandwidth.isFinite && bandwidth > 0.0 ? bandwidth : 1.0).clamp(0.01, 20.0);
    final w = 2.0 * math.pi * fc / safeFs;
    final sn = math.sin(w);
    final cs = math.cos(w);

    if (type == DdcFilterType.onePoleLowPass ||
        type == DdcFilterType.onePoleHighPass) {
      final t = math.tan(math.pi * fc / safeFs);
      final k = t / (1.0 + t);
      final a1 = -(1.0 - t) / (1.0 + t);
      if (type == DdcFilterType.onePoleLowPass) {
        return (b0: k, b1: k, b2: 0.0, a0: 1.0, a1: a1, a2: 0.0);
      } else {
        final b0 = 1.0 - k;
        return (b0: b0, b1: -b0, b2: 0.0, a0: 1.0, a1: a1, a2: 0.0);
      }
    }

    final double a = (type == DdcFilterType.peaking ||
            type == DdcFilterType.lowShelf ||
            type == DdcFilterType.highShelf)
        ? math.pow(10.0, safeGain / 40.0).toDouble()
        : math.pow(10.0, safeGain / 20.0).toDouble();

    double alpha;
    double beta = 0.0;
    if (type == DdcFilterType.lowShelf || type == DdcFilterType.highShelf) {
      // Exact RBJ Audio EQ Cookbook Q-parametrized shelf (matches EqualizerAPO LSQ/HSQ & Hangout.Audio):
      //   alpha = sin(w0) / (2 * Q)
      //   beta  = 2 * sqrt(A) * alpha
      // At Q = 1/sqrt(2) (~0.7071), this yields a maximally flat Butterworth shelf with
      // exact gainDb / 2 at fc; for Q > 0.7071 it produces a clean finite resonant shelf.
      final q = bandwidthToQ(bw).clamp(0.05, 50.0);
      alpha = sn / (2.0 * q);
      beta = 2.0 * math.sqrt(a) * alpha;
    } else {
      final sinhArg = ((math.ln2 * 0.5) * bw * (w / math.max(1e-9, sn)))
          .clamp(-40.0, 40.0);
      final sinhVal = 0.5 * (math.exp(sinhArg) - math.exp(-sinhArg));
      alpha = sn * sinhVal;
    }

    double b0 = 1, b1 = 0, b2 = 0, a0 = 1, a1 = 0, a2 = 0;
    switch (type) {
      case DdcFilterType.peaking:
        b0 = 1.0 + alpha * a;
        b1 = -2.0 * cs;
        b2 = 1.0 - alpha * a;
        a0 = 1.0 + alpha / a;
        a1 = -2.0 * cs;
        a2 = 1.0 - alpha / a;
        break;
      case DdcFilterType.lowPass:
        b0 = (1.0 - cs) * 0.5;
        b1 = 1.0 - cs;
        b2 = (1.0 - cs) * 0.5;
        a0 = 1.0 + alpha;
        a1 = -2.0 * cs;
        a2 = 1.0 - alpha;
        break;
      case DdcFilterType.highPass:
        b0 = (1.0 + cs) * 0.5;
        b1 = -(1.0 + cs);
        b2 = (1.0 + cs) * 0.5;
        a0 = 1.0 + alpha;
        a1 = -2.0 * cs;
        a2 = 1.0 - alpha;
        break;
      case DdcFilterType.bandPass1:
        b0 = bw * alpha;
        b1 = 0.0;
        b2 = -bw * alpha;
        a0 = 1.0 + alpha;
        a1 = -2.0 * cs;
        a2 = 1.0 - alpha;
        break;
      case DdcFilterType.bandPass2:
        b0 = alpha;
        b1 = 0.0;
        b2 = -alpha;
        a0 = 1.0 + alpha;
        a1 = -2.0 * cs;
        a2 = 1.0 - alpha;
        break;
      case DdcFilterType.notch:
        b0 = 1.0;
        b1 = -2.0 * cs;
        b2 = 1.0;
        a0 = 1.0 + alpha;
        a1 = -2.0 * cs;
        a2 = 1.0 - alpha;
        break;
      case DdcFilterType.allPass:
        b0 = 1.0 - alpha;
        b1 = -2.0 * cs;
        b2 = 1.0 + alpha;
        a0 = 1.0 + alpha;
        a1 = -2.0 * cs;
        a2 = 1.0 - alpha;
        break;
      case DdcFilterType.lowShelf:
        b0 = a * ((a + 1.0) - (a - 1.0) * cs + beta);
        b1 = 2.0 * a * ((a - 1.0) - (a + 1.0) * cs);
        b2 = a * ((a + 1.0) - (a - 1.0) * cs - beta);
        a0 = (a + 1.0) + (a - 1.0) * cs + beta;
        a1 = -2.0 * ((a - 1.0) + (a + 1.0) * cs);
        a2 = (a + 1.0) + (a - 1.0) * cs - beta;
        break;
      case DdcFilterType.highShelf:
        b0 = a * ((a + 1.0) + (a - 1.0) * cs + beta);
        b1 = -2.0 * a * ((a - 1.0) + (a + 1.0) * cs);
        b2 = a * ((a + 1.0) + (a - 1.0) * cs - beta);
        a0 = (a + 1.0) - (a - 1.0) * cs + beta;
        a1 = 2.0 * ((a - 1.0) - (a + 1.0) * cs);
        a2 = (a + 1.0) - (a - 1.0) * cs - beta;
        break;
      default:
        break;
    }

    return (b0: b0, b1: b1, b2: b2, a0: a0, a1: a1, a2: a2);
  }

  DdcSosSection toSos(double fs) {
    final c = computeRawCoeffs(fs);
    final invA0 = c.a0.abs() > 1e-24 ? 1.0 / c.a0 : 1.0;
    return DdcSosSection(
      b0: c.b0 * invA0,
      b1: c.b1 * invA0,
      b2: c.b2 * invA0,
      negA1: -c.a1 * invA0,
      negA2: -c.a2 * invA0,
    );
  }
}

/// Complete frequency-domain & structural analysis of a `.vdc` file or filter chain.
class DdcAnalysisResult {
  final List<double> freqsHz;
  final List<double> magnitudeDb;
  final List<double> phaseDeg;
  final List<double> groupDelayMs;
  final List<DdcSosSection> sections441;
  final List<DdcSosSection> sections48;
  final bool hasSr44100;
  final bool hasSr48000;
  final double evalSampleRate;
  final double peakBoostDb;
  final double peakBoostFreqHz;
  final double peakCutDb;
  final double peakCutFreqHz;
  final double maxGroupDelayMs;
  final double minGroupDelayMs;
  final double maxPoleRadius;
  final DdcStability stability;
  final int unstableSectionCount;
  final String? error;

  const DdcAnalysisResult({
    required this.freqsHz,
    required this.magnitudeDb,
    required this.phaseDeg,
    required this.groupDelayMs,
    required this.sections441,
    required this.sections48,
    required this.hasSr44100,
    required this.hasSr48000,
    required this.evalSampleRate,
    required this.peakBoostDb,
    required this.peakBoostFreqHz,
    required this.peakCutDb,
    required this.peakCutFreqHz,
    required this.maxGroupDelayMs,
    required this.minGroupDelayMs,
    required this.maxPoleRadius,
    required this.stability,
    required this.unstableSectionCount,
    this.error,
  });

  int get sectionCount => sections48.isNotEmpty ? sections48.length : sections441.length;
  bool get isValid => error == null && sectionCount > 0;

  static List<double> logFreqGrid({
    int points = 240,
    double fMin = 20.0,
    double fMax = 20000.0,
  }) {
    final n = points < 2 ? 2 : points;
    final lo = (fMin.isFinite && fMin > 0.0) ? fMin : 20.0;
    final hi = (fMax.isFinite && fMax > lo) ? fMax : math.max(lo + 1.0, 20000.0);
    final ratio = hi / lo;
    return List<double>.generate(
      n,
      (i) => lo * math.pow(ratio, i / (n - 1)).toDouble(),
    );
  }

  /// Parses raw `.vdc` text (`SR_44100:` / `SR_48000:`) and computes exact
  /// Magnitude (dB), Phase (deg), Group Delay (ms), and Pole Stability.
  static DdcAnalysisResult analyzeVdcText(
    String text, {
    double evalFs = 48000.0,
    int gridPoints = 240,
  }) {
    List<DdcSosSection> parseLine(String line) {
      final idx = line.indexOf(':');
      if (idx < 0) return const [];
      final raw = line.substring(idx + 1).split(',');
      final vals = <double>[];
      for (final tok in raw) {
        final t = tok.trim();
        if (t.isEmpty) continue;
        final v = double.tryParse(t);
        vals.add(v ?? double.nan);
      }
      final count = vals.length ~/ 5;
      final out = <DdcSosSection>[];
      for (int i = 0; i < count; i++) {
        final base = i * 5;
        final b0 = vals[base];
        final b1 = vals[base + 1];
        final b2 = vals[base + 2];
        final nA1 = vals[base + 3];
        final nA2 = vals[base + 4];
        if (b0.isFinite && b1.isFinite && b2.isFinite && nA1.isFinite && nA2.isFinite) {
          out.add(DdcSosSection(b0: b0, b1: b1, b2: b2, negA1: nA1, negA2: nA2));
        }
      }
      return out;
    }

    List<DdcSosSection> s441 = const [];
    List<DdcSosSection> s48 = const [];
    for (final rawLine in text.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.startsWith('SR_44100:')) {
        s441 = parseLine(line);
      } else if (line.startsWith('SR_48000:')) {
        s48 = parseLine(line);
      }
    }

    if (s441.isEmpty && s48.isEmpty) {
      return DdcAnalysisResult(
        freqsHz: const [],
        magnitudeDb: const [],
        phaseDeg: const [],
        groupDelayMs: const [],
        sections441: const [],
        sections48: const [],
        hasSr44100: false,
        hasSr48000: false,
        evalSampleRate: evalFs,
        peakBoostDb: 0,
        peakBoostFreqHz: 1000,
        peakCutDb: 0,
        peakCutFreqHz: 1000,
        maxGroupDelayMs: 0,
        minGroupDelayMs: 0,
        maxPoleRadius: 0,
        stability: DdcStability.stable,
        unstableSectionCount: 0,
        error: 'No valid SR_44100 / SR_48000 biquad coefficients found',
      );
    }

    final activeSections = (evalFs <= 44200.0 && s441.isNotEmpty)
        ? s441
        : (s48.isNotEmpty ? s48 : s441);
    final usedFs = (identical(activeSections, s441) && s441.isNotEmpty)
        ? 44100.0
        : 48000.0;

    return analyzeSections(
      activeSections,
      fs: usedFs,
      sections441: s441,
      sections48: s48,
      gridPoints: gridPoints,
    );
  }

  static DdcAnalysisResult analyzePoints(
    List<DdcCalibrationPoint> points, {
    double fs = 48000.0,
    int gridPoints = 240,
  }) {
    final active = points.where((p) => p.enabled).toList();
    final s441 = active.map((p) => p.toSos(44100.0)).toList();
    final s48 = active.map((p) => p.toSos(48000.0)).toList();
    return analyzeSections(
      fs <= 44200.0 ? s441 : s48,
      fs: fs,
      sections441: s441,
      sections48: s48,
      gridPoints: gridPoints,
    );
  }

  static DdcAnalysisResult analyzeSections(
    List<DdcSosSection> sections, {
    double fs = 48000.0,
    List<DdcSosSection>? sections441,
    List<DdcSosSection>? sections48,
    int gridPoints = 240,
  }) {
    final freqs = logFreqGrid(points: gridPoints, fMin: 20.0, fMax: math.min(20000.0, fs * 0.49));
    final mags = List<double>.filled(freqs.length, 0.0);
    final phases = List<double>.filled(freqs.length, 0.0);
    final gds = List<double>.filled(freqs.length, 0.0);

    double maxR = 0.0;
    int unstableCnt = 0;
    DdcStability worstStab = DdcStability.stable;

    void foldRateStability(List<DdcSosSection> rateSections, Set<int> unstableIndices) {
      for (int i = 0; i < rateSections.length; i++) {
        final st = rateSections[i].checkStability();
        if (st.maxPoleRadius > maxR) maxR = st.maxPoleRadius;
        if (st.stability == DdcStability.unstable) {
          unstableIndices.add(i);
          worstStab = DdcStability.unstable;
        } else if (st.stability == DdcStability.partiallyStable &&
            worstStab == DdcStability.stable) {
          worstStab = DdcStability.partiallyStable;
        }
      }
    }

    final unstableIndices = <int>{};
    if (sections441 != null && sections48 != null) {
      foldRateStability(sections441, unstableIndices);
      foldRateStability(sections48, unstableIndices);
    } else {
      foldRateStability(sections, unstableIndices);
    }
    unstableCnt = unstableIndices.length;

    double peakBoost = -999.0;
    double peakBoostF = 1000.0;
    double peakCut = 999.0;
    double peakCutF = 1000.0;
    double maxGd = -999.0;
    double minGd = 999.0;

    for (int i = 0; i < freqs.length; i++) {
      final f = freqs[i];
      double mSum = 0.0;
      double pSum = 0.0;
      double gdSum = 0.0;
      for (final s in sections) {
        mSum += s.magnitudeDbAt(f, fs);
        pSum += s.phaseDegAt(f, fs);
        gdSum += s.groupDelayMsAt(f, fs);
      }
      mags[i] = mSum.isFinite ? mSum : 0.0;
      phases[i] = pSum.isFinite ? pSum : 0.0;
      gds[i] = gdSum.isFinite ? gdSum : 0.0;

      if (mags[i] > peakBoost) {
        peakBoost = mags[i];
        peakBoostF = f;
      }
      if (mags[i] < peakCut) {
        peakCut = mags[i];
        peakCutF = f;
      }
      if (gds[i] > maxGd) maxGd = gds[i];
      if (gds[i] < minGd) minGd = gds[i];
    }

    if (sections.isEmpty) {
      peakBoost = 0.0;
      peakCut = 0.0;
      maxGd = 0.0;
      minGd = 0.0;
    }

    return DdcAnalysisResult(
      freqsHz: freqs,
      magnitudeDb: mags,
      phaseDeg: phases,
      groupDelayMs: gds,
      sections441: sections441 ?? sections,
      sections48: sections48 ?? sections,
      hasSr44100: (sections441 ?? sections).isNotEmpty,
      hasSr48000: (sections48 ?? sections).isNotEmpty,
      evalSampleRate: fs,
      peakBoostDb: peakBoost,
      peakBoostFreqHz: peakBoostF,
      peakCutDb: peakCut,
      peakCutFreqHz: peakCutF,
      maxGroupDelayMs: maxGd,
      minGroupDelayMs: minGd,
      maxPoleRadius: maxR,
      stability: worstStab,
      unstableSectionCount: unstableCnt,
    );
  }
}

/// Serialization & Importers matching `DDCToolbox/VdcProjectManager.cpp`
/// + full REW/AutoEQ/Hangout.Audio `ParametricEQ.txt` support (`PK/LS/LSC/LSQ/HS/HSC/HSQ/LP/HP`).
class DdcCodec {
  static String serializeVdc(List<DdcCalibrationPoint> points) {
    final active = points.where((p) => p.enabled).toList();
    if (active.isEmpty) return '';

    String formatRow(double fs) {
      final parts = <String>[];
      for (final pt in active) {
        final sos = pt.toSos(fs);
        parts.add(sos.b0.toStringAsFixed(16));
        parts.add(sos.b1.toStringAsFixed(16));
        parts.add(sos.b2.toStringAsFixed(16));
        parts.add(sos.negA1.toStringAsFixed(16));
        parts.add(sos.negA2.toStringAsFixed(16));
      }
      return parts.join(',');
    }

    return 'SR_44100:${formatRow(44100.0)}\nSR_48000:${formatRow(48000.0)}\n';
  }

  static String serializeEqualizerApo(
    List<DdcCalibrationPoint> points, {
    double preampDb = 0.0,
  }) {
    final buf = StringBuffer();
    buf.writeln('Preamp: ${preampDb.toStringAsFixed(2)} dB');
    int idx = 1;
    for (final pt in points) {
      if (!pt.enabled) continue;
      final code = switch (pt.type) {
        DdcFilterType.peaking => 'PK',
        DdcFilterType.lowShelf => 'LSC',
        DdcFilterType.highShelf => 'HSC',
        DdcFilterType.lowPass => 'LPQ',
        DdcFilterType.highPass => 'HPQ',
        DdcFilterType.notch => 'NO',
        DdcFilterType.allPass => 'AP',
        _ => 'PK',
      };
      buf.writeln(
        'Filter $idx: ON $code Fc ${pt.freqHz.toStringAsFixed(1)} Hz Gain ${pt.gainDb.toStringAsFixed(2)} dB Q ${pt.qFactor.toStringAsFixed(3)}',
      );
      idx++;
    }
    return buf.toString();
  }

  static String serializeVdcPrj(List<DdcCalibrationPoint> points) {
    final buf = StringBuffer('# DDCToolbox Project File, v4.0.0.0\n');
    for (final pt in points) {
      if (!pt.enabled) continue;
      if (pt.type == DdcFilterType.custom) {
        final s441 = pt.toSos(44100.0);
        final s48 = pt.toSos(48000.0);
        final payload = [
          pt.type.label,
          s441.b0.toStringAsFixed(16),
          s441.b1.toStringAsFixed(16),
          s441.b2.toStringAsFixed(16),
          s441.negA1.toStringAsFixed(16),
          s441.negA2.toStringAsFixed(16),
          s48.b0.toStringAsFixed(16),
          s48.b1.toStringAsFixed(16),
          s48.b2.toStringAsFixed(16),
          s48.negA1.toStringAsFixed(16),
          s48.negA2.toStringAsFixed(16),
        ].join(';');
        buf.writeln(
          '${pt.freqHz.toStringAsFixed(4)},${pt.bandwidth.toStringAsFixed(6)},${pt.gainDb.toStringAsFixed(4)},$payload',
        );
      } else {
        buf.writeln(
          '${pt.freqHz.toStringAsFixed(4)},${pt.bandwidth.toStringAsFixed(6)},${pt.gainDb.toStringAsFixed(4)},${pt.type.label}',
        );
      }
    }
    return buf.toString();
  }

  /// Exports evaluated Frequency Response (Magnitude, Phase, Shpak Group Delay)
  /// as CSV matching `DDCToolbox/src/widget/CsvExportDialog.cpp`.
  static String serializeAnalysisCsv(DdcAnalysisResult analysis) {
    final buf = StringBuffer(
      'Frequency (Hz),Magnitude (dB),Phase (deg),Group Delay (ms)\n',
    );
    final n = analysis.freqsHz.length;
    for (int i = 0; i < n; i++) {
      final f = analysis.freqsHz[i];
      final m = i < analysis.magnitudeDb.length ? analysis.magnitudeDb[i] : 0.0;
      final p = i < analysis.phaseDeg.length ? analysis.phaseDeg[i] : 0.0;
      final gd =
          i < analysis.groupDelayMs.length ? analysis.groupDelayMs[i] : 0.0;
      buf.writeln(
        '${f.toStringAsFixed(4)},${m.toStringAsFixed(6)},${p.toStringAsFixed(4)},${gd.toStringAsFixed(6)}',
      );
    }
    return buf.toString();
  }

  static List<DdcCalibrationPoint> parseVdcPrj(String text) {
    final out = <DdcCalibrationPoint>[];
    for (final raw in text.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final parts = line.split(',');
      if (parts.length < 3) continue;
      final f = double.tryParse(parts[0].trim());
      final bw = double.tryParse(parts[1].trim());
      final g = double.tryParse(parts[2].trim());
      if (f == null ||
          bw == null ||
          g == null ||
          !f.isFinite ||
          !bw.isFinite ||
          !g.isFinite) {
        continue;
      }
      final rawTypeField = parts.length >= 4 ? parts[3].trim() : '';
      final typeTokens = rawTypeField.split(';');
      final type = rawTypeField.isNotEmpty
          ? DdcFilterType.fromName(typeTokens.first)
          : DdcFilterType.peaking;
      DdcSosSection? c441;
      DdcSosSection? c48;
      if (type == DdcFilterType.custom && typeTokens.length >= 11) {
        final nums = <double>[];
        for (int i = 1; i <= 10; i++) {
          final v = double.tryParse(typeTokens[i].trim());
          if (v != null && v.isFinite) nums.add(v);
        }
        if (nums.length == 10) {
          c441 = DdcSosSection(
            b0: nums[0],
            b1: nums[1],
            b2: nums[2],
            negA1: nums[3],
            negA2: nums[4],
          );
          c48 = DdcSosSection(
            b0: nums[5],
            b1: nums[6],
            b2: nums[7],
            negA1: nums[8],
            negA2: nums[9],
          );
        }
      }
      out.add(DdcCalibrationPoint(
        type: type,
        freqHz: f.clamp(10.0, 22000.0),
        bandwidth: bw.clamp(0.02, 20.0),
        gainDb: g.clamp(-30.0, 30.0),
        custom441: c441,
        custom48: c48,
      ));
    }
    return out;
  }

  /// Shifts frequencies of all frequency-bearing calibration points (`DDCToolbox/ShiftFrequencyDialog.cpp`),
  /// supporting both additive Hz offset and multiplicative scaling, clamped strictly to `[20, 20000] Hz`.
  /// Points that do not use frequency (`unityGain`, `custom`) are preserved untouched.
  static List<DdcCalibrationPoint> shiftFrequencies(
    List<DdcCalibrationPoint> points, {
    double offsetHz = 0.0,
    double scaleFactor = 1.0,
  }) {
    final safeScale = scaleFactor.isFinite && scaleFactor > 0.0 ? scaleFactor : 1.0;
    final safeOffset = offsetHz.isFinite ? offsetHz : 0.0;
    return points.map((pt) {
      final copy = pt.copy();
      if (copy.type.usesFrequency) {
        final shifted = (copy.freqHz * safeScale + safeOffset).clamp(20.0, 20000.0);
        copy.freqHz = (shifted * 10.0).round() / 10.0;
      }
      return copy;
    }).toList();
  }

  /// Sorts calibration points ascending by frequency, placing non-frequency points (`unityGain`, `custom`) last.
  static List<DdcCalibrationPoint> sortPointsByFrequency(
    List<DdcCalibrationPoint> points,
  ) {
    final out = points.map((p) => p.copy()).toList();
    out.sort((a, b) {
      if (a.type.usesFrequency != b.type.usesFrequency) {
        return a.type.usesFrequency ? -1 : 1;
      }
      return a.freqHz.compareTo(b.freqHz);
    });
    return out;
  }

  /// Evaluates per-filter pole stability at BOTH `44.1 kHz` and `48 kHz` in both double precision
  /// (`DdcStability`, `8e-14` DDCToolbox tolerance) and float32 quantized precision (matching
  /// `BulkDataService`'s float32 shared-memory layout for `ViPER4WindowsAPO`).
  static DdcDualRateStabilityReport buildDualRateStabilityReport(
    List<DdcCalibrationPoint> points,
  ) {
    DdcSosSection quantizeF32(DdcSosSection s) {
      final f32 = Float32List.fromList([s.b0, s.b1, s.b2, s.negA1, s.negA2]);
      return DdcSosSection(
        b0: f32[0],
        b1: f32[1],
        b2: f32[2],
        negA1: f32[3],
        negA2: f32[4],
      );
    }

    final entries = <DdcFilterStabilityReportEntry>[];
    for (int i = 0; i < points.length; i++) {
      final pt = points[i];
      final s441 = pt.toSos(44100.0);
      final s48 = pt.toSos(48000.0);
      final st441 = s441.checkStability();
      final st48 = s48.checkStability();
      final f32_441 = quantizeF32(s441).checkStability();
      final f32_48 = quantizeF32(s48).checkStability();

      final maxR = math.max(st441.maxPoleRadius, st48.maxPoleRadius);
      final maxF32R = math.max(f32_441.maxPoleRadius, f32_48.maxPoleRadius);
      final nearUnit = maxR >= 0.9999 || maxF32R >= 0.9999;

      DdcStability worst = DdcStability.stable;
      for (final st in [st441.stability, st48.stability]) {
        if (st == DdcStability.unstable) {
          worst = DdcStability.unstable;
        } else if (st == DdcStability.partiallyStable &&
            worst == DdcStability.stable) {
          worst = DdcStability.partiallyStable;
        }
      }
      final f32Unstable = f32_441.stability == DdcStability.unstable ||
          f32_48.stability == DdcStability.unstable;

      entries.add(DdcFilterStabilityReportEntry(
        index: i,
        point: pt,
        poleRadius441: st441.maxPoleRadius,
        poleRadius48: st48.maxPoleRadius,
        stability441: st441.stability,
        stability48: st48.stability,
        float32PoleRadius441: f32_441.maxPoleRadius,
        float32PoleRadius48: f32_48.maxPoleRadius,
        float32Unstable: f32Unstable,
        nearUnitCircle: nearUnit,
        worstStability: worst,
      ));
    }

    return DdcDualRateStabilityReport(entries: entries);
  }

  /// Parses REW / EqualizerAPO / AutoEq / Hangout.Audio / Oratory1990 `ParametricEQ.txt`
  /// with full support for `PK, LS, LSC, LSQ, HS, HSC, HSQ, LP, LPQ, HP, HPQ, NO, AP`,
  /// unnumbered `Filter:`, reordered `Fc`/`Gain`/`Q`, comma decimals (`-1,9 dB`),
  /// and tabular copy-paste rows (`PK\t26\t-1.1\t1.1`).
  static ({double preampDb, List<DdcCalibrationPoint> points}) parseParametricEqText(
    String text,
  ) {
    double preamp = 0.0;
    final out = <DdcCalibrationPoint>[];

    // Normalize locale comma decimals like "-1,9" -> "-1.9" without breaking CSV separators
    String normNum(String raw) => raw.trim().replaceAll(',', '.');

    final preampRx = RegExp(
      r'Pre-?amp\s*:\s*([+-]?\d+(?:[.,]\d+)?(?:[eE][+-]?\d+)?)\s*(?:dB)?',
      caseSensitive: false,
    );
    final filterHdrRx = RegExp(
      r'Filter(?:\s+\d+)?\s*:\s*(ON|OFF)\s+([A-Za-z0-9]+)\b(.*)$',
      caseSensitive: false,
    );
    final fcRx = RegExp(r'\bFc\s+([0-9]+(?:[.,][0-9]+)?)\s*(?:Hz)?', caseSensitive: false);
    final gainRx = RegExp(r'\bGain\s+([+-]?[0-9]+(?:[.,][0-9]+)?)\s*(?:dB)?', caseSensitive: false);
    final qRx = RegExp(r'\bQ\s+([+-]?[0-9]+(?:[.,][0-9]+)?)', caseSensitive: false);
    final slopeDbRx = RegExp(r'^\s*([+-]?[0-9]+(?:[.,][0-9]+)?)\s*dB\b', caseSensitive: false);
    final tableRowRx = RegExp(
      r'^(?:\d+\s+)?(PK|PEAKING|LS|LSC|LSQ|HS|HSC|HSQ|LP|LPQ|HP|HPQ|NO|NOTCH|AP|BP|BP1|BP2)\s+([0-9]+(?:[.,][0-9]+)?)\s*(?:Hz)?\s+([+-]?[0-9]+(?:[.,][0-9]+)?)\s*(?:dB)?(?:\s+([+-]?[0-9]+(?:[.,][0-9]+)?))?',
      caseSensitive: false,
    );

    // Defensive shelf slope validation (parity with evoeram/equalizerAPO64 e3d0eaf):
    // clamp shelf slope to RBJ (0, 12] dB (<= 0 falls back to 10.8 dB) and convert
    // slope S = slopeDb / 12 into a strictly positive finite RBJ Q factor.
    double shelfSlopeToSafeQ(double rawSlopeDb) {
      final double clampedSlope = rawSlopeDb <= 0.0
          ? 10.8
          : rawSlopeDb.clamp(0.5, 12.0);
      final double s = (clampedSlope / 12.0).clamp(0.05, 1.0);
      return (0.70710678 * math.sqrt(s)).clamp(0.15, 2.0);
    }

    const int maxInputChars = 2 * 1024 * 1024;
    const int maxFilters = 512;
    final boundedText = text.length > maxInputChars
        ? text.substring(0, maxInputChars)
        : text;

    for (final raw in boundedText.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#') || line.startsWith('//')) continue;

      final pm = preampRx.firstMatch(line);
      if (pm != null) {
        final pv = double.tryParse(normNum(pm.group(1)!));
        if (pv != null && pv.isFinite) preamp = pv.clamp(-48.0, 48.0);
        continue;
      }
      if (out.length >= maxFilters) continue;

      final fm = filterHdrRx.firstMatch(line);
      if (fm != null) {
        final on = fm.group(1)!.toUpperCase() == 'ON';
        final type = DdcFilterType.fromName(fm.group(2)!);
        final rest = fm.group(3) ?? '';
        final fcMatch = fcRx.firstMatch(rest);
        if (fcMatch == null) continue;
        final fc = double.tryParse(normNum(fcMatch.group(1)!)) ?? 0.0;
        final gainMatch = gainRx.firstMatch(rest);
        final qMatch = qRx.firstMatch(rest);
        final slopeMatch =
            (type == DdcFilterType.lowShelf || type == DdcFilterType.highShelf)
                ? slopeDbRx.firstMatch(rest)
                : null;
        final gain = gainMatch != null
            ? (double.tryParse(normNum(gainMatch.group(1)!)) ?? 0.0)
            : 0.0;
        double q;
        if (qMatch != null) {
          final parsedQ = double.tryParse(normNum(qMatch.group(1)!)) ?? 1.0;
          // Negative Q flips RBJ alpha sign (poles outside unit circle): use abs();
          // zero Q falls back cleanly to 0.7071 instead of extreme Q=0.05.
          q = parsedQ.abs() < 1e-6 ? 0.7071 : parsedQ.abs();
        } else if (slopeMatch != null) {
          final parsedSlope =
              double.tryParse(normNum(slopeMatch.group(1)!)) ?? 10.8;
          q = shelfSlopeToSafeQ(parsedSlope);
        } else {
          q = 0.7071;
        }
        if (!fc.isFinite || !gain.isFinite || !q.isFinite || fc <= 0.0) continue;
        out.add(DdcCalibrationPoint(
          type: type,
          freqHz: fc.clamp(10.0, 22000.0),
          bandwidth: DdcCalibrationPoint.qToBandwidth(q.clamp(0.05, 50.0)),
          gainDb: gain.clamp(-30.0, 30.0),
          enabled: on,
        ));
        continue;
      }

      final tm = tableRowRx.firstMatch(line);
      if (tm != null) {
        final type = DdcFilterType.fromName(tm.group(1)!);
        final fc = double.tryParse(normNum(tm.group(2)!)) ?? 0.0;
        final gain = double.tryParse(normNum(tm.group(3)!)) ?? 0.0;
        final rawQ = tm.group(4) != null
            ? (double.tryParse(normNum(tm.group(4)!)) ?? 1.0)
            : 0.7071;
        final q = rawQ.abs() < 1e-6 ? 0.7071 : rawQ.abs();
        if (fc.isFinite && gain.isFinite && q.isFinite && fc >= 10.0 && fc <= 22000.0) {
          out.add(DdcCalibrationPoint(
            type: type,
            freqHz: fc,
            bandwidth: DdcCalibrationPoint.qToBandwidth(q.clamp(0.05, 50.0)),
            gainDb: gain.clamp(-30.0, 30.0),
            enabled: true,
          ));
        }
      }
    }
    return (preampDb: preamp, points: out);
  }

  /// Parses a target frequency-response CSV/TXT (`freq, dB` or `freq dB` or `GraphicEQ: f g; ...`).
  static List<({double freqHz, double db})> parseFrequencyResponseCsv(String text) {
    const int maxInputChars = 2 * 1024 * 1024;
    const int maxPoints = 16384;
    final bounded = text.length > maxInputChars
        ? text.substring(0, maxInputChars)
        : text;
    final trimmed = bounded.trim();
    if (trimmed.toLowerCase().startsWith('graphiceq:')) {
      final body = trimmed.substring(trimmed.indexOf(':') + 1);
      final pts = <({double freqHz, double db})>[];
      for (final seg in body.split(';')) {
        if (pts.length >= maxPoints) break;
        final parts = seg.trim().split(RegExp(r'[\s]+'));
        if (parts.length >= 2) {
          final f = double.tryParse(parts[0].replaceAll(',', '.'));
          final g = double.tryParse(parts[1].replaceAll(',', '.'));
          if (f != null && g != null && f.isFinite && g.isFinite && f >= 5.0 && f <= 24000.0) {
            pts.add((freqHz: f, db: g));
          }
        }
      }
      pts.sort((a, b) => a.freqHz.compareTo(b.freqHz));
      return pts;
    }

    final pts = <({double freqHz, double db})>[];
    for (final raw in bounded.split(RegExp(r'\r?\n'))) {
      if (pts.length >= maxPoints) break;
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#') || line.startsWith('*')) continue;
      final parts = line.split(RegExp(r'[,;\t\s]+'));
      if (parts.length < 2) continue;
      final f = double.tryParse(parts[0]);
      final g = double.tryParse(parts[1]);
      if (f != null && g != null && f >= 5.0 && f <= 24000.0 && g.isFinite) {
        pts.add((freqHz: f, db: g));
      }
    }
    pts.sort((a, b) => a.freqHz.compareTo(b.freqHz));
    return pts;
  }

  /// Analytically recovers peaking/custom calibration points from a `.vdc` file
  /// so any `.vdc` can be opened directly inside DDCToolbox for inspection/editing!
  static List<DdcCalibrationPoint> importVdcToPoints(String vdcText) {
    final analysis = DdcAnalysisResult.analyzeVdcText(vdcText);
    if (!analysis.isValid) return const [];

    final count = math.max(analysis.sections441.length, analysis.sections48.length);
    final out = <DdcCalibrationPoint>[];
    for (int i = 0; i < count; i++) {
      final s441 = i < analysis.sections441.length
          ? analysis.sections441[i]
          : analysis.sections48[i];
      final s48 = i < analysis.sections48.length
          ? analysis.sections48[i]
          : analysis.sections441[i];
      // Estimate peak frequency & gain for quick visual labeling
      double bestF = 1000.0;
      double bestAbs = 0.0;
      double bestG = 0.0;
      for (final f in analysis.freqsHz) {
        final g = s48.magnitudeDbAt(f, 48000.0);
        if (g.abs() > bestAbs) {
          bestAbs = g.abs();
          bestG = g;
          bestF = f;
        }
      }
      out.add(DdcCalibrationPoint(
        type: DdcFilterType.custom,
        freqHz: bestF,
        bandwidth: 1.0,
        gainDb: bestG,
        custom441: s441,
        custom48: s48,
      ));
    }
    return out;
  }
}

/// Fast `libMultivariateOpt`-inspired IIR Peaking Auto-Fitter.
///
/// Uses the exact trig-free peaking magnitude formula from
/// `libMultivariateOpt/PracticalExamples/PeakingFit/IIROptimizer.c`:
///   `phi_k = 4 * sin^2(pi * f_k / fs)`
/// combined with greedy peak initialization + bounded coordinate refinement
/// to fit `M` peaking filters (1..12) to any target correction curve in <120 ms!
class DdcCurveFitter {
  static double _peakingMagDbFast(
    double fc,
    double q,
    double gainDb,
    double phi,
    double fs,
  ) {
    if (!fc.isFinite || !q.isFinite || !gainDb.isFinite || !phi.isFinite || !fs.isFinite || fs <= 0.0) {
      return 0.0;
    }
    final safeQ = q.clamp(0.05, 100.0);
    final safeFc = fc.clamp(1.0, fs * 0.499);
    final a = math.pow(10.0, gainDb / 40.0).toDouble();
    final w0 = 2.0 * math.pi * safeFc / fs;
    final sn = math.sin(w0);
    final cs = math.cos(w0);
    final alpha = sn / (2.0 * safeQ);

    final a0 = 1.0 + alpha / a;
    final invA0 = 1.0 / a0;
    final b0 = (1.0 + alpha * a) * invA0;
    final b1 = (-2.0 * cs) * invA0;
    final b2 = (1.0 - alpha * a) * invA0;
    final a1 = (-2.0 * cs) * invA0;
    final a2 = (1.0 - alpha / a) * invA0;

    final numSum = b0 + b1 + b2;
    final denSum = 1.0 + a1 + a2;
    final num = numSum * numSum + (b0 * b2 * phi - (b1 * (b0 + b2) + 4.0 * b0 * b2)) * phi;
    final den = denSum * denSum + (a2 * phi - (a1 * (1.0 + a2) + 4.0 * a2)) * phi;
    if (den <= 1e-30 || num <= 1e-30) return 0.0;
    return 10.0 * math.log(num / den) / math.ln10;
  }

  /// Fits `bandCount` peaking filters to a desired correction curve `(freqHz, targetGainDb)`.
  static ({
    List<DdcCalibrationPoint> points,
    double preampDb,
    double rmseDb,
  }) fitPeakingFilters(
    List<({double freqHz, double db})> rawTarget, {
    int bandCount = 9,
    double minFreq = 20.0,
    double maxFreq = 16000.0,
    double minGain = -12.0,
    double maxGain = 12.0,
    double minQ = 0.5,
    double maxQ = 6.0,
    double fs = 48000.0,
  }) {
    final cleanTarget = rawTarget
        .where((p) => p.freqHz.isFinite && p.freqHz > 0.0 && p.db.isFinite)
        .toList()
      ..sort((a, b) => a.freqHz.compareTo(b.freqHz));
    if (cleanTarget.length < 2) {
      return (points: const [], preampDb: 0.0, rmseDb: 0.0);
    }

    // Resample target onto 96 log-spaced evaluation points in [minFreq, maxFreq]
    const int nGrid = 96;
    final fLo = (minFreq.isFinite ? minFreq : 20.0).clamp(20.0, 18000.0).toDouble();
    final fHi = (maxFreq.isFinite ? maxFreq : 16000.0).clamp(fLo + 100.0, 20000.0).toDouble();
    final gridF = DdcAnalysisResult.logFreqGrid(points: nGrid, fMin: fLo, fMax: fHi);
    final phi = List<double>.generate(nGrid, (i) {
      final s = math.sin(math.pi * gridF[i] / fs);
      return 4.0 * s * s;
    });

    double interpTarget(double f) {
      if (f <= cleanTarget.first.freqHz) return cleanTarget.first.db;
      if (f >= cleanTarget.last.freqHz) return cleanTarget.last.db;
      int lo = 0, hi = cleanTarget.length - 1;
      while (hi - lo > 1) {
        final mid = (lo + hi) >> 1;
        if (cleanTarget[mid].freqHz <= f) {
          lo = mid;
        } else {
          hi = mid;
        }
      }
      final f0 = math.log(cleanTarget[lo].freqHz);
      final f1 = math.log(cleanTarget[hi].freqHz);
      final t = (f1 - f0).abs() < 1e-9 ? 0.0 : (math.log(f) - f0) / (f1 - f0);
      return cleanTarget[lo].db + t * (cleanTarget[hi].db - cleanTarget[lo].db);
    }

    final target = List<double>.generate(nGrid, (i) => interpTarget(gridF[i]));
    final residual = List<double>.of(target);
    final fittedFc = <double>[];
    final fittedQ = <double>[];
    final fittedG = <double>[];

    // Stage 1: Greedy matching-pursuit initialization (places each band at the
    // largest remaining spectral error & optimizes its local Q and Gain)
    final bands = bandCount.clamp(1, 15);
    for (int b = 0; b < bands; b++) {
      int bestIdx = 0;
      double bestAbs = 0.0;
      for (int i = 0; i < nGrid; i++) {
        final a = residual[i].abs();
        if (a > bestAbs) {
          bestAbs = a;
          bestIdx = i;
        }
      }
      if (bestAbs < 0.15) break;

      final fc = gridF[bestIdx];
      final initG = residual[bestIdx].clamp(minGain, maxGain);
      double bestQ = 1.4;
      double bestG = initG;
      double bestErr = double.infinity;

      for (final qCand in const [0.7, 1.0, 1.4, 2.0, 3.0, 4.5]) {
        final qc = qCand.clamp(minQ, maxQ);
        double err = 0.0;
        for (int i = 0; i < nGrid; i++) {
          final d = residual[i] - _peakingMagDbFast(fc, qc, initG, phi[i], fs);
          err += d * d;
        }
        if (err < bestErr) {
          bestErr = err;
          bestQ = qc;
        }
      }

      fittedFc.add(fc);
      fittedQ.add(bestQ);
      fittedG.add(bestG);
      for (int i = 0; i < nGrid; i++) {
        residual[i] -= _peakingMagDbFast(fc, bestQ, bestG, phi[i], fs);
      }
    }

    final m = fittedFc.length;
    if (m == 0) return (points: const [], preampDb: 0.0, rmseDb: 0.0);

    // Maintain cached per-band curves for O(nGrid) fast coordinate descent!
    final bandCurves = List<List<double>>.generate(
      m,
      (b) => List<double>.generate(
        nGrid,
        (i) => _peakingMagDbFast(fittedFc[b], fittedQ[b], fittedG[b], phi[i], fs),
      ),
    );
    final totalCurve = List<double>.filled(nGrid, 0.0);
    for (int b = 0; b < m; b++) {
      for (int i = 0; i < nGrid; i++) {
        totalCurve[i] += bandCurves[b][i];
      }
    }

    double evalBandMse(int b, double fc, double q, double g) {
      double mse = 0.0;
      final oldC = bandCurves[b];
      for (int i = 0; i < nGrid; i++) {
        final pred = totalCurve[i] - oldC[i] + _peakingMagDbFast(fc, q, g, phi[i], fs);
        final d = pred - target[i];
        mse += d * d;
      }
      return mse;
    }

    void commitBand(int b, double fc, double q, double g) {
      final oldC = bandCurves[b];
      for (int i = 0; i < nGrid; i++) {
        final next = _peakingMagDbFast(fc, q, g, phi[i], fs);
        totalCurve[i] = totalCurve[i] - oldC[i] + next;
        oldC[i] = next;
      }
      fittedFc[b] = fc;
      fittedQ[b] = q;
      fittedG[b] = g;
    }

    // Stage 2: Multi-pass bounded pattern search over (log10(fc), Q, Gain)
    double stepLogF = 0.10;
    double stepQ = 0.65;
    double stepG = 1.6;
    for (int iter = 0; iter < 14; iter++) {
      for (int b = 0; b < m; b++) {
        double fc = fittedFc[b];
        double q = fittedQ[b];
        double g = fittedG[b];
        double bestMse = evalBandMse(b, fc, q, g);

        // Optimize log10(fc)
        final logF = math.log(fc) / math.ln10;
        for (final dir in const [-1.0, 1.0]) {
          final candF = math.pow(10.0, logF + dir * stepLogF).toDouble().clamp(fLo, fHi);
          final mse = evalBandMse(b, candF, q, g);
          if (mse < bestMse) {
            bestMse = mse;
            fc = candF;
          }
        }
        // Optimize Gain
        for (final dir in const [-1.0, 1.0]) {
          final candG = (g + dir * stepG).clamp(minGain, maxGain);
          final mse = evalBandMse(b, fc, q, candG);
          if (mse < bestMse) {
            bestMse = mse;
            g = candG;
          }
        }
        // Optimize Q
        for (final dir in const [-1.0, 1.0]) {
          final candQ = (q + dir * stepQ).clamp(minQ, maxQ);
          final mse = evalBandMse(b, fc, candQ, g);
          if (mse < bestMse) {
            bestMse = mse;
            q = candQ;
          }
        }
        commitBand(b, fc, q, g);
      }
      stepLogF *= 0.78;
      stepQ *= 0.78;
      stepG *= 0.78;
    }

    // Sort by frequency & compute final RMSE + safe negative preamp
    final order = List<int>.generate(m, (i) => i)
      ..sort((a, b) => fittedFc[a].compareTo(fittedFc[b]));

    final points = <DdcCalibrationPoint>[];
    for (final idx in order) {
      if (fittedG[idx].abs() < 0.08) continue;
      points.add(DdcCalibrationPoint(
        type: DdcFilterType.peaking,
        freqHz: fittedFc[idx].roundToDouble(),
        bandwidth: DdcCalibrationPoint.qToBandwidth(fittedQ[idx]),
        gainDb: (fittedG[idx] * 10.0).round() / 10.0,
      ));
    }

    double sumSq = 0.0;
    double maxBoost = 0.0;
    for (int i = 0; i < nGrid; i++) {
      final d = totalCurve[i] - target[i];
      sumSq += d * d;
      if (totalCurve[i] > maxBoost) maxBoost = totalCurve[i];
    }
    final rmse = math.sqrt(sumSq / nGrid);
    final preamp = maxBoost > 0.0 ? -((maxBoost * 10.0).ceil() / 10.0) : 0.0;

    return (points: points, preampDb: preamp, rmseDb: rmse);
  }

  /// Ridge-regularized + bounded coordinate-refinement fixed-band Graphic EQ solver
  /// matching AutoEq's `10_BAND_GRAPHIC_EQ` (`31.25 * 2^i`, `Q = sqrt(2)`),
  /// `31_BAND_GRAPHIC_EQ` (`20 * 2^(i/3)`, `Q = 4.318473`), and `SPOTIFY` 6-band configs.
  static ({
    List<DdcCalibrationPoint> points,
    double preampDb,
    double rmseDb,
  }) fitFixedBandEq(
    List<({double freqHz, double db})> rawTarget, {
    required List<double> centerFreqsHz,
    required double q,
    double minGain = -12.0,
    double maxGain = 12.0,
    double fs = 48000.0,
    double ridgeLambda = 0.08,
  }) {
    final sortedTarget = rawTarget
        .where((p) => p.freqHz.isFinite && p.freqHz > 0.0 && p.db.isFinite)
        .toList()
      ..sort((a, b) => a.freqHz.compareTo(b.freqHz));
    if (sortedTarget.length < 2 || centerFreqsHz.isEmpty) {
      return (points: const [], preampDb: 0.0, rmseDb: 0.0);
    }
    final m = centerFreqsHz.length;
    const int nGrid = 112;
    final gridF = DdcAnalysisResult.logFreqGrid(
      points: nGrid,
      fMin: 20.0,
      fMax: math.min(20000.0, fs * 0.48),
    );
    final phi = List<double>.generate(nGrid, (i) {
      final s = math.sin(math.pi * gridF[i] / fs);
      return 4.0 * s * s;
    });

    double interpTarget(double f) {
      if (f <= sortedTarget.first.freqHz) return sortedTarget.first.db;
      if (f >= sortedTarget.last.freqHz) return sortedTarget.last.db;
      int lo = 0, hi = sortedTarget.length - 1;
      while (hi - lo > 1) {
        final mid = (lo + hi) >> 1;
        if (sortedTarget[mid].freqHz <= f) {
          lo = mid;
        } else {
          hi = mid;
        }
      }
      final f0 = math.log(sortedTarget[lo].freqHz);
      final f1 = math.log(sortedTarget[hi].freqHz);
      final t = (f1 - f0).abs() < 1e-9 ? 0.0 : (math.log(f) - f0) / (f1 - f0);
      return sortedTarget[lo].db + t * (sortedTarget[hi].db - sortedTarget[lo].db);
    }

    final target = List<double>.generate(nGrid, (i) => interpTarget(gridF[i]));
    final safeQ = q.clamp(0.1, 20.0);

    // Build linearized 1 dB basis matrix A[nGrid][m] & solve (A^T A + lambda I) g = A^T target
    final basis = List<List<double>>.generate(
      m,
      (b) => List<double>.generate(
        nGrid,
        (i) => _peakingMagDbFast(centerFreqsHz[b].clamp(20.0, fs * 0.48), safeQ, 1.0, phi[i], fs),
      ),
    );

    final ata = List<List<double>>.generate(m, (_) => List<double>.filled(m, 0.0));
    final aty = List<double>.filled(m, 0.0);
    for (int r = 0; r < m; r++) {
      for (int c = r; c < m; c++) {
        double sum = 0.0;
        for (int i = 0; i < nGrid; i++) {
          sum += basis[r][i] * basis[c][i];
        }
        ata[r][c] = sum;
        ata[c][r] = sum;
      }
      ata[r][r] += ridgeLambda * nGrid / m;
      double rhs = 0.0;
      for (int i = 0; i < nGrid; i++) {
        rhs += basis[r][i] * target[i];
      }
      aty[r] = rhs;
    }

    final gains = _solveLinearSystem(ata, aty)
        .map((g) => (g.isFinite ? g : 0.0).clamp(minGain, maxGain))
        .toList();

    // Nonlinear exact-biquad bounded coordinate refinement
    final bandCurves = List<List<double>>.generate(
      m,
      (b) => List<double>.generate(
        nGrid,
        (i) => _peakingMagDbFast(centerFreqsHz[b].clamp(20.0, fs * 0.48), safeQ, gains[b], phi[i], fs),
      ),
    );
    final totalCurve = List<double>.filled(nGrid, 0.0);
    for (int b = 0; b < m; b++) {
      for (int i = 0; i < nGrid; i++) {
        totalCurve[i] += bandCurves[b][i];
      }
    }

    double stepG = 1.2;
    for (int iter = 0; iter < 8; iter++) {
      for (int b = 0; b < m; b++) {
        final fc = centerFreqsHz[b].clamp(20.0, fs * 0.48);
        final oldC = bandCurves[b];
        double bestG = gains[b];
        double bestMse = 0.0;
        for (int i = 0; i < nGrid; i++) {
          final d = totalCurve[i] - target[i];
          bestMse += d * d;
        }
        for (final dir in const [-1.0, 1.0]) {
          final candG = (gains[b] + dir * stepG).clamp(minGain, maxGain);
          if ((candG - gains[b]).abs() < 1e-6) continue;
          double mse = 0.0;
          for (int i = 0; i < nGrid; i++) {
            final pred = totalCurve[i] - oldC[i] + _peakingMagDbFast(fc, safeQ, candG, phi[i], fs);
            final d = pred - target[i];
            mse += d * d;
          }
          if (mse < bestMse) {
            bestMse = mse;
            bestG = candG;
          }
        }
        if ((bestG - gains[b]).abs() > 1e-6) {
          for (int i = 0; i < nGrid; i++) {
            final next = _peakingMagDbFast(fc, safeQ, bestG, phi[i], fs);
            totalCurve[i] = totalCurve[i] - oldC[i] + next;
            oldC[i] = next;
          }
          gains[b] = bestG;
        }
      }
      stepG *= 0.65;
    }

    final bw = DdcCalibrationPoint.qToBandwidth(safeQ);
    final points = List<DdcCalibrationPoint>.generate(m, (b) {
      final roundedG = (gains[b] * 10.0).round() / 10.0;
      return DdcCalibrationPoint(
        type: DdcFilterType.peaking,
        freqHz: (centerFreqsHz[b] * 10.0).round() / 10.0,
        bandwidth: bw,
        gainDb: roundedG,
      );
    });

    double sumSq = 0.0;
    double maxBoost = 0.0;
    for (int i = 0; i < nGrid; i++) {
      final d = totalCurve[i] - target[i];
      sumSq += d * d;
      if (totalCurve[i] > maxBoost) maxBoost = totalCurve[i];
    }
    final rmse = math.sqrt(sumSq / nGrid);
    final preamp = maxBoost > 0.0 ? -((maxBoost * 10.0).ceil() / 10.0) : 0.0;
    return (points: points, preampDb: preamp, rmseDb: rmse);
  }

  /// Fits a mixed parametric filter bank (`LowShelf` + `HighShelf` + `N Peaking` with per-filter
  /// fixed or bounded `Fc`, `Q`, and `Gain` constraints), matching AutoEq.app's `PEQ_CONFIGS`.
  static ({
    List<DdcCalibrationPoint> points,
    double preampDb,
    double rmseDb,
  }) fitParametricPreset(
    List<({double freqHz, double db})> rawTarget, {
    required List<DdcParametricFilterSpec> filterSpecs,
    double minOptFreq = 20.0,
    double maxOptFreq = 10000.0,
    double fs = 48000.0,
  }) {
    final sortedTarget = rawTarget
        .where((p) => p.freqHz.isFinite && p.freqHz > 0.0 && p.db.isFinite)
        .toList()
      ..sort((a, b) => a.freqHz.compareTo(b.freqHz));
    if (sortedTarget.length < 2 || filterSpecs.isEmpty) {
      return (points: const [], preampDb: 0.0, rmseDb: 0.0);
    }
    const int nGrid = 96;
    final fLo = (minOptFreq.isFinite ? minOptFreq : 20.0).clamp(20.0, 18000.0).toDouble();
    final fHi = (maxOptFreq.isFinite ? maxOptFreq : 20000.0)
        .clamp(fLo + 100.0, math.min(20000.0, fs * 0.48))
        .toDouble();
    final gridF = DdcAnalysisResult.logFreqGrid(points: nGrid, fMin: fLo, fMax: fHi);
    final phi = List<double>.generate(nGrid, (i) {
      final s = math.sin(math.pi * gridF[i] / fs);
      return 4.0 * s * s;
    });

    double interpTarget(double f) {
      if (f <= sortedTarget.first.freqHz) return sortedTarget.first.db;
      if (f >= sortedTarget.last.freqHz) return sortedTarget.last.db;
      int lo = 0, hi = sortedTarget.length - 1;
      while (hi - lo > 1) {
        final mid = (lo + hi) >> 1;
        if (sortedTarget[mid].freqHz <= f) {
          lo = mid;
        } else {
          hi = mid;
        }
      }
      final f0 = math.log(sortedTarget[lo].freqHz);
      final f1 = math.log(sortedTarget[hi].freqHz);
      final t = (f1 - f0).abs() < 1e-9 ? 0.0 : (math.log(f) - f0) / (f1 - f0);
      return sortedTarget[lo].db + t * (sortedTarget[hi].db - sortedTarget[lo].db);
    }

    final target = List<double>.generate(nGrid, (i) => interpTarget(gridF[i]));
    final residual = List<double>.of(target);
    final m = filterSpecs.length;
    final fcArr = List<double>.filled(m, 1000.0);
    final qArr = List<double>.filled(m, 1.0);
    final gArr = List<double>.filled(m, 0.0);

    List<double> evalFilterCurve(DdcFilterType type, double fc, double q, double g) {
      if (g.abs() < 1e-6) return List<double>.filled(nGrid, 0.0);
      if (type == DdcFilterType.peaking) {
        return List<double>.generate(
          nGrid,
          (i) => _peakingMagDbFast(fc, q, g, phi[i], fs),
        );
      }
      final sos = DdcCalibrationPoint(
        type: type,
        freqHz: fc,
        bandwidth: DdcCalibrationPoint.qToBandwidth(q),
        gainDb: g,
      ).toSos(fs);
      return List<double>.generate(nGrid, (i) => sos.magnitudeDbAt(gridF[i], fs));
    }

    // Stage 1a: Initialize shelves first (low/high residual mean)
    for (int b = 0; b < m; b++) {
      final spec = filterSpecs[b];
      if (spec.type != DdcFilterType.lowShelf && spec.type != DdcFilterType.highShelf) {
        continue;
      }
      final fc = (spec.fixedFc ?? (spec.type == DdcFilterType.lowShelf ? 105.0 : 10000.0))
          .clamp(spec.minFc, spec.maxFc);
      final q = (spec.fixedQ ?? 0.7).clamp(spec.minQ, spec.maxQ);
      double sum = 0.0;
      int cnt = 0;
      for (int i = 0; i < nGrid; i++) {
        final match = spec.type == DdcFilterType.lowShelf
            ? gridF[i] <= fc * 0.8
            : gridF[i] >= math.min(fc * 0.8, fHi * 0.85);
        if (match) {
          sum += residual[i];
          cnt++;
        }
      }
      final initG = (cnt > 0 ? sum / cnt : 0.0).clamp(spec.minGain, spec.maxGain);
      fcArr[b] = fc;
      qArr[b] = q;
      gArr[b] = initG;
      final curve = evalFilterCurve(spec.type, fc, q, initG);
      for (int i = 0; i < nGrid; i++) {
        residual[i] -= curve[i];
      }
    }

    // Stage 1b: Greedy matching-pursuit initialization for peaking filters
    for (int b = 0; b < m; b++) {
      final spec = filterSpecs[b];
      if (spec.type == DdcFilterType.lowShelf || spec.type == DdcFilterType.highShelf) {
        continue;
      }
      int bestIdx = 0;
      double bestAbs = -1.0;
      if (spec.fixedFc != null) {
        double bestDist = double.infinity;
        for (int i = 0; i < nGrid; i++) {
          final dist = (gridF[i] - spec.fixedFc!).abs();
          if (dist < bestDist) {
            bestDist = dist;
            bestIdx = i;
          }
        }
      } else {
        for (int i = 0; i < nGrid; i++) {
          if (gridF[i] < spec.minFc || gridF[i] > spec.maxFc) continue;
          final a = residual[i].abs();
          if (a > bestAbs) {
            bestAbs = a;
            bestIdx = i;
          }
        }
        if (bestAbs < 0.0) {
          final midFc = math.sqrt(spec.minFc * spec.maxFc);
          double bestDist = double.infinity;
          for (int i = 0; i < nGrid; i++) {
            final dist = (gridF[i] - midFc).abs();
            if (dist < bestDist) {
              bestDist = dist;
              bestIdx = i;
            }
          }
        }
      }
      final fc = (spec.fixedFc ?? gridF[bestIdx]).clamp(spec.minFc, spec.maxFc);
      final initG = residual[bestIdx].clamp(spec.minGain, spec.maxGain);
      double bestQ = (spec.fixedQ ?? 1.4).clamp(spec.minQ, spec.maxQ);
      if (spec.fixedQ == null) {
        double bestErr = double.infinity;
        for (final qCand in const [0.7, 1.0, 1.4, 2.2, 3.5, 5.0]) {
          final qc = qCand.clamp(spec.minQ, spec.maxQ);
          double err = 0.0;
          for (int i = 0; i < nGrid; i++) {
            final d = residual[i] - _peakingMagDbFast(fc, qc, initG, phi[i], fs);
            err += d * d;
          }
          if (err < bestErr) {
            bestErr = err;
            bestQ = qc;
          }
        }
      }
      fcArr[b] = fc;
      qArr[b] = bestQ;
      gArr[b] = initG;
      final curve = evalFilterCurve(spec.type, fc, bestQ, initG);
      for (int i = 0; i < nGrid; i++) {
        residual[i] -= curve[i];
      }
    }

    // Stage 2: Joint bounded coordinate refinement across all filters (shelves + peaking)
    final bandCurves = List<List<double>>.generate(
      m,
      (b) => evalFilterCurve(filterSpecs[b].type, fcArr[b], qArr[b], gArr[b]),
    );
    final totalCurve = List<double>.filled(nGrid, 0.0);
    for (int b = 0; b < m; b++) {
      for (int i = 0; i < nGrid; i++) {
        totalCurve[i] += bandCurves[b][i];
      }
    }

    double evalMse(int b, double fc, double q, double g) {
      final oldC = bandCurves[b];
      final candC = evalFilterCurve(filterSpecs[b].type, fc, q, g);
      double mse = 0.0;
      for (int i = 0; i < nGrid; i++) {
        final d = totalCurve[i] - oldC[i] + candC[i] - target[i];
        mse += d * d;
      }
      return mse;
    }

    void commit(int b, double fc, double q, double g) {
      final oldC = bandCurves[b];
      final nextC = evalFilterCurve(filterSpecs[b].type, fc, q, g);
      for (int i = 0; i < nGrid; i++) {
        totalCurve[i] = totalCurve[i] - oldC[i] + nextC[i];
        oldC[i] = nextC[i];
      }
      fcArr[b] = fc;
      qArr[b] = q;
      gArr[b] = g;
    }

    double stepLogF = 0.09;
    double stepQ = 0.55;
    double stepG = 1.5;
    for (int iter = 0; iter < 12; iter++) {
      for (int b = 0; b < m; b++) {
        final spec = filterSpecs[b];
        double fc = fcArr[b];
        double q = qArr[b];
        double g = gArr[b];
        double bestMse = evalMse(b, fc, q, g);

        if (spec.fixedFc == null && spec.maxFc > spec.minFc) {
          final logF = math.log(fc) / math.ln10;
          for (final dir in const [-1.0, 1.0]) {
            final candF = math.pow(10.0, logF + dir * stepLogF).toDouble().clamp(spec.minFc, spec.maxFc);
            final mse = evalMse(b, candF, q, g);
            if (mse < bestMse) {
              bestMse = mse;
              fc = candF;
            }
          }
        }
        for (final dir in const [-1.0, 1.0]) {
          final candG = (g + dir * stepG).clamp(spec.minGain, spec.maxGain);
          final mse = evalMse(b, fc, q, candG);
          if (mse < bestMse) {
            bestMse = mse;
            g = candG;
          }
        }
        if (spec.fixedQ == null && spec.maxQ > spec.minQ) {
          for (final dir in const [-1.0, 1.0]) {
            final candQ = (q + dir * stepQ).clamp(spec.minQ, spec.maxQ);
            final mse = evalMse(b, fc, candQ, g);
            if (mse < bestMse) {
              bestMse = mse;
              q = candQ;
            }
          }
        }
        commit(b, fc, q, g);
      }
      stepLogF *= 0.78;
      stepQ *= 0.78;
      stepG *= 0.78;
    }

    final points = List<DdcCalibrationPoint>.generate(m, (b) {
      return DdcCalibrationPoint(
        type: filterSpecs[b].type,
        freqHz: (fcArr[b] * 10.0).round() / 10.0,
        bandwidth: DdcCalibrationPoint.qToBandwidth(qArr[b]),
        gainDb: (gArr[b] * 10.0).round() / 10.0,
      );
    });

    // Sort peaking filters by ascending Fc while keeping shelves in natural order (LS first, HS last)
    points.sort((a, b) {
      int rank(DdcFilterType t) => switch (t) {
            DdcFilterType.lowShelf => 0,
            DdcFilterType.highShelf => 2,
            _ => 1,
          };
      final r = rank(a.type).compareTo(rank(b.type));
      if (r != 0) return r;
      return a.freqHz.compareTo(b.freqHz);
    });

    double sumSq = 0.0;
    double maxBoost = 0.0;
    for (int i = 0; i < nGrid; i++) {
      final d = totalCurve[i] - target[i];
      sumSq += d * d;
      if (totalCurve[i] > maxBoost) maxBoost = totalCurve[i];
    }
    final rmse = math.sqrt(sumSq / nGrid);
    final preamp = maxBoost > 0.0 ? -((maxBoost * 10.0).ceil() / 10.0) : 0.0;
    return (points: points, preampDb: preamp, rmseDb: rmse);
  }

  /// Dense Gaussian elimination with partial pivoting for small ridge systems (m <= 31).
  static List<double> _solveLinearSystem(List<List<double>> aIn, List<double> bIn) {
    final n = bIn.length;
    final a = List<List<double>>.generate(n, (i) => List<double>.of(aIn[i]));
    final b = List<double>.of(bIn);

    for (int col = 0; col < n; col++) {
      int pivot = col;
      double maxAbs = a[col][col].abs();
      for (int row = col + 1; row < n; row++) {
        final v = a[row][col].abs();
        if (v > maxAbs) {
          maxAbs = v;
          pivot = row;
        }
      }
      if (maxAbs < 1e-12) continue;
      if (pivot != col) {
        final tmpRow = a[col];
        a[col] = a[pivot];
        a[pivot] = tmpRow;
        final tmpB = b[col];
        b[col] = b[pivot];
        b[pivot] = tmpB;
      }
      final diag = a[col][col];
      for (int row = col + 1; row < n; row++) {
        final factor = a[row][col] / diag;
        if (factor.abs() < 1e-15) continue;
        for (int k = col; k < n; k++) {
          a[row][k] -= factor * a[col][k];
        }
        b[row] -= factor * b[col];
      }
    }

    final x = List<double>.filled(n, 0.0);
    for (int row = n - 1; row >= 0; row--) {
      double sum = b[row];
      for (int k = row + 1; k < n; k++) {
        sum -= a[row][k] * x[k];
      }
      final diag = a[row][row];
      x[row] = diag.abs() > 1e-12 ? sum / diag : 0.0;
    }
    return x;
  }
}

/// Filter specification entry for [DdcCurveFitter.fitParametricPreset].
class DdcParametricFilterSpec {
  final DdcFilterType type;
  final double? fixedFc;
  final double minFc;
  final double maxFc;
  final double? fixedQ;
  final double minQ;
  final double maxQ;
  final double minGain;
  final double maxGain;

  const DdcParametricFilterSpec({
    this.type = DdcFilterType.peaking,
    this.fixedFc,
    this.minFc = 20.0,
    this.maxFc = 10000.0,
    this.fixedQ,
    this.minQ = 0.4,
    this.maxQ = 6.0,
    this.minGain = -20.0,
    this.maxGain = 20.0,
  });
}

/// Single filter entry in a dual-rate (`44.1 kHz` + `48 kHz`) + float32 stability report.
class DdcFilterStabilityReportEntry {
  final int index;
  final DdcCalibrationPoint point;
  final double poleRadius441;
  final double poleRadius48;
  final DdcStability stability441;
  final DdcStability stability48;
  final double float32PoleRadius441;
  final double float32PoleRadius48;
  final bool float32Unstable;
  final bool nearUnitCircle;
  final DdcStability worstStability;

  const DdcFilterStabilityReportEntry({
    required this.index,
    required this.point,
    required this.poleRadius441,
    required this.poleRadius48,
    required this.stability441,
    required this.stability48,
    required this.float32PoleRadius441,
    required this.float32PoleRadius48,
    required this.float32Unstable,
    required this.nearUnitCircle,
    required this.worstStability,
  });

  bool get hasWarning =>
      worstStability != DdcStability.stable || float32Unstable || nearUnitCircle;
}

/// Complete dual-rate stability audit across all points in a DDCToolbox project.
class DdcDualRateStabilityReport {
  final List<DdcFilterStabilityReportEntry> entries;

  const DdcDualRateStabilityReport({required this.entries});

  Iterable<DdcFilterStabilityReportEntry> get _enabledEntries =>
      entries.where((e) => e.point.enabled);

  int get unstableCount => _enabledEntries
      .where((e) => e.worstStability == DdcStability.unstable || e.float32Unstable)
      .length;

  int get warningCount => _enabledEntries.where((e) => e.hasWarning).length;

  bool get allStable => warningCount == 0;

  double get worstPoleRadius => _enabledEntries.isEmpty
      ? 0.0
      : _enabledEntries
          .map((e) => math.max(
                math.max(e.poleRadius441, e.poleRadius48),
                math.max(e.float32PoleRadius441, e.float32PoleRadius48),
              ))
          .reduce(math.max);
}
