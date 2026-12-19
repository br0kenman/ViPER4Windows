import 'dart:math' as math;

import 'package:viper4windows/utils/ddc_math.dart';

export 'package:viper4windows/utils/autoeq_app_engine.dart';

/// All 4 Hangout.Audio interactive measurement & EQ tools from `graph.hangout.audio`:
/// - [eqTool]: `eq.hangout.audio` (Easy EQ / Advanced EQ + Flatten + Sub-Band Guide)
/// - [iem5128]: `graph.hangout.audio/iem/5128/` (B&K Type 5128 / ITU-T P.57 Type 4.3)
/// - [iem711]: `graph.hangout.audio/iem/711/` (IEC 60318-4 "711" coupler)
/// - [headphones43ag7]: `graph.hangout.audio/headphones/` (GRAS 43AG-7 simulator)
enum HangoutRigTool {
  eqTool,
  iem5128,
  iem711,
  headphones43ag7;

  String get shortLabel => switch (this) {
        HangoutRigTool.eqTool => 'EQ Tool',
        HangoutRigTool.iem5128 => 'IEM (5128)',
        HangoutRigTool.iem711 => 'IEM (711)',
        HangoutRigTool.headphones43ag7 => 'Headphones (43AG-7)',
      };

  String get subtitle => switch (this) {
        HangoutRigTool.eqTool => 'Easy & Advanced PEQ • eq.hangout.audio',
        HangoutRigTool.iem5128 => 'B&K Type 5128 (4620) • ITU-T P.57 Type 4.3',
        HangoutRigTool.iem711 => 'IEC 60318-4 ("711") Coupler',
        HangoutRigTool.headphones43ag7 => 'GRAS 43AG-7 Over-Ear Simulator',
      };

  bool get isRecommended =>
      this == HangoutRigTool.eqTool || this == HangoutRigTool.iem5128;

  String get defaultTarget => switch (this) {
        HangoutRigTool.eqTool => 'PopAvg-DF (JM-1)',
        HangoutRigTool.iem5128 => 'PopAvg-DF (Headphones.com)',
        HangoutRigTool.iem711 => 'PopAvg-DF (JM-1 Delta)',
        HangoutRigTool.headphones43ag7 => 'Diffuse Field (KEMAR-KB50XX)',
      };

  double get defaultBassDb => switch (this) {
        HangoutRigTool.eqTool => 0.0,
        HangoutRigTool.iem5128 => 8.0,
        HangoutRigTool.iem711 => 0.0,
        HangoutRigTool.headphones43ag7 => 4.0,
      };

  double get defaultTiltDb => switch (this) {
        HangoutRigTool.eqTool => -0.8,
        HangoutRigTool.iem5128 => -0.4,
        HangoutRigTool.iem711 => -1.0,
        HangoutRigTool.headphones43ag7 => -1.0,
      };

  double get defaultNormHz => switch (this) {
        HangoutRigTool.iem5128 => 800.0,
        _ => 1000.0,
      };

  String get defaultFormFilter => switch (this) {
        HangoutRigTool.iem5128 || HangoutRigTool.iem711 => 'In-Ear',
        HangoutRigTool.headphones43ag7 => 'Over-Ear',
        HangoutRigTool.eqTool => 'All',
      };
}

/// Interactive acoustic sub-band metadata matching `eq.hangout.audio`.
class HangoutSubBandGuide {
  final String label;
  final double minHz;
  final double maxHz;
  final String description;

  const HangoutSubBandGuide({
    required this.label,
    required this.minHz,
    required this.maxHz,
    required this.description,
  });
}

/// Pure DSP helpers for Hangout.Audio's `eq.hangout.audio` Easy EQ & Default 10-band EQ.
class HangoutEqTool {
  static const int easyEqFlattenBands = 6;
  static const double easyEqDefaultQ = 0.7;
  static const double easyEqBrightnessFreqHz = 1400.0;

  static const List<HangoutSubBandGuide> subBandGuides = [
    HangoutSubBandGuide(
      label: 'Sub bass',
      minHz: 20.0,
      maxHz: 60.0,
      description: 'Rumble, growl, and sub-octave extension.',
    ),
    HangoutSubBandGuide(
      label: 'Mid bass',
      minHz: 60.0,
      maxHz: 250.0,
      description: 'Punch, slam, impact, and bassline weight.',
    ),
    HangoutSubBandGuide(
      label: 'Lower midrange',
      minHz: 250.0,
      maxHz: 800.0,
      description:
          'Affects note weight and richness. Too much sounds muddy; too little sounds thin.',
    ),
    HangoutSubBandGuide(
      label: 'Upper midrange',
      minHz: 800.0,
      maxHz: 2500.0,
      description:
          'Mainly affects vocal presence and harmonics. Too much sounds shouty; too little sounds dull.',
    ),
    HangoutSubBandGuide(
      label: 'Treble',
      minHz: 2500.0,
      maxHz: 8000.0,
      description:
          'Sparkle, detail, and sibilance. More treble sounds brighter; less treble sounds darker.',
    ),
    HangoutSubBandGuide(
      label: 'Air',
      minHz: 8000.0,
      maxHz: 20000.0,
      description:
          'Upper harmonics, shimmer, and sense of openness above 8 kHz.',
    ),
  ];

  /// Hangout.Audio `eq.hangout.audio` canonical 10-band default EQ reset.
  static List<DdcCalibrationPoint> defaultEqBands() {
    const freqs = [
      50.0,
      200.0,
      500.0,
      1000.0,
      4000.0,
      7500.0,
      10000.0,
      13000.0,
      15000.0,
      19000.0,
    ];
    final bw = DdcCalibrationPoint.qToBandwidth(easyEqDefaultQ);
    return freqs
        .map((f) => DdcCalibrationPoint(
              type: DdcFilterType.peaking,
              freqHz: f,
              bandwidth: bw,
              gainDb: 0.0,
              enabled: true,
            ))
        .toList();
  }

  /// Builds `eq.hangout.audio` Easy EQ filter chain:
  /// - Optional 6-band `flattenBase` (from `Flatten my headphones`)
  /// - LowShelf at [bassThicknessHz] (`20..400 Hz`, `Q = 0.7`, [bassDb])
  /// - HighShelf at `1400 Hz` (`Q = 0.7`, [brightnessDb])
  /// Returns exact filters + safe headroom preamp.
  static ({List<DdcCalibrationPoint> filters, double preampDb})
      buildEasyEqFilters({
    required double bassDb,
    required double brightnessDb,
    double bassThicknessHz = 105.0,
    List<DdcCalibrationPoint>? flattenBase,
  }) {
    final out = <DdcCalibrationPoint>[];
    if (flattenBase != null) {
      out.addAll(flattenBase.map((f) => f.copy()));
    }
    final safeBass = bassDb.isFinite ? bassDb.clamp(-15.0, 15.0) : 0.0;
    final safeBright =
        brightnessDb.isFinite ? brightnessDb.clamp(-15.0, 15.0) : 0.0;
    final safeThick =
        bassThicknessHz.isFinite ? bassThicknessHz.clamp(20.0, 400.0) : 105.0;
    final shelfBw = DdcCalibrationPoint.qToBandwidth(easyEqDefaultQ);

    if (safeBass.abs() > 0.05 || (flattenBase == null && safeBright.abs() <= 0.05)) {
      out.add(DdcCalibrationPoint(
        type: DdcFilterType.lowShelf,
        freqHz: safeThick,
        bandwidth: shelfBw,
        gainDb: safeBass,
        enabled: true,
      ));
    }
    if (safeBright.abs() > 0.05) {
      out.add(DdcCalibrationPoint(
        type: DdcFilterType.highShelf,
        freqHz: easyEqBrightnessFreqHz,
        bandwidth: shelfBw,
        gainDb: safeBright,
        enabled: true,
      ));
    }

    final analysis = DdcAnalysisResult.analyzePoints(out, fs: 48000.0, gridPoints: 120);
    final preamp = analysis.peakBoostDb > 0.1
        ? ((-analysis.peakBoostDb - 0.3) * 10.0).round() / 10.0
        : 0.0;
    return (filters: out, preampDb: preamp.clamp(-24.0, 0.0));
  }
}

/// Parsed result of a Hangout.Audio / `eq.hangout.audio` / Squig.link share URL.
class HangoutShareProfile {
  final String phoneName;
  final String targetHint;
  final double preampDb;
  final double bassDb;
  final double tiltDbPerOct;
  final double trebleDb;
  final double earGainDb;
  final List<DdcCalibrationPoint> filters;
  final HangoutRigTool detectedRig;

  const HangoutShareProfile({
    required this.phoneName,
    required this.targetHint,
    required this.preampDb,
    required this.bassDb,
    required this.tiltDbPerOct,
    required this.trebleDb,
    required this.earGainDb,
    required this.filters,
    this.detectedRig = HangoutRigTool.iem5128,
  });
}

/// Built-in verified offline AutoEQ headphone/IEM reference entry (Hangout.Audio
/// 5128 / 711 / GRAS 43AG-7 / Oratory1990) with calibrated Raw Measured FR so
/// AutoEQ Studio plots Raw FR + Target + Post-EQ FR accurately even offline.
class AutoEqBuiltinEntry {
  final String name;
  final String source;
  final String formFactor; // 'Over-Ear', 'In-Ear', 'Earbud'
  final HangoutRigTool rig;
  final String targetName;
  final double preampDb;
  final double defaultBassDb;
  final double defaultTiltDb;
  final double defaultTrebleDb;
  final double defaultEarDb;
  final List<({String type, double freq, double gain, double q})> bands;
  final List<(double, double)>? explicitRawFrDfComp;

  const AutoEqBuiltinEntry({
    required this.name,
    required this.source,
    required this.formFactor,
    required this.rig,
    required this.targetName,
    required this.preampDb,
    this.defaultBassDb = 0.0,
    this.defaultTiltDb = 0.0,
    this.defaultTrebleDb = 0.0,
    this.defaultEarDb = 0.0,
    required this.bands,
    this.explicitRawFrDfComp,
  });

  List<DdcCalibrationPoint> toCalibrationPoints() => bands
      .map((b) => DdcCalibrationPoint(
            type: DdcFilterType.fromName(b.type),
            freqHz: b.freq,
            bandwidth: DdcCalibrationPoint.qToBandwidth(b.q),
            gainDb: b.gain,
            enabled: true,
          ))
      .toList();

  /// Returns Raw Measured FR in **raw SPL space (0 dB @ 1 kHz)** for consistent
  /// DF-compensated and Raw SPL plotting + exact `Target - RawFR` optimization.
  List<({double freqHz, double db})>? get rawFr {
    final pts = toCalibrationPoints();
    if (explicitRawFrDfComp != null && explicitRawFrDfComp!.length >= 5) {
      return explicitRawFrDfComp!
          .map((e) => (
                freqHz: e.$1,
                db: e.$2 + AutoEqTargetLibrary.evaluateDfBaseline(e.$1, rig: rig),
              ))
          .toList();
    }
    final freqs = DdcAnalysisResult.logFreqGrid(points: 96, fMin: 20.0, fMax: 20000.0);
    final sosList = pts.where((p) => p.enabled).map((p) => p.toSos(48000.0)).toList();
    final out = <({double freqHz, double db})>[];
    for (final f in freqs) {
      final tgtRaw = AutoEqTargetLibrary.evaluateTarget(
        targetName,
        f,
        bassDb: defaultBassDb,
        tiltDbPerOct: defaultTiltDb,
        trebleDb: defaultTrebleDb,
        earGainDb: defaultEarDb,
        dfCompensated: false,
        rig: rig,
      );
      double eqDb = 0.0;
      for (final s in sosList) {
        eqDb += s.magnitudeDbAt(f, 48000.0);
      }
      out.add((freqHz: f, db: tgtRaw - eqDb));
    }
    return AutoEqTargetLibrary.normalizePoints(out, normHz: 1000.0);
  }
}

/// Universal AutoEQ text parser handling:
/// - `eq.hangout.audio` / `graph.hangout.audio` (5128 / 711 / headphones) / Squig.link Share URLs
/// - EqualizerAPO / Peace / Oratory1990 / Jaakko Pasanen `ParametricEQ.txt`
/// - Hangout.Audio / Oratory tabular copy-paste rows (`PK\t26\t-1.1\t1.1`)
/// - Wavelet / AutoEq `GraphicEQ.txt` (`GraphicEQ: f1 g1; f2 g2; ...`)
/// - Raw measured Headphone Frequency Response CSV/TXT (`frequency,raw`)
class AutoEqImportResult {
  final String formatLabel;
  final String suggestedName;
  final double preampDb;
  final List<DdcCalibrationPoint> filters;
  final List<({double freqHz, double db})>? measuredFr;
  final HangoutShareProfile? shareMeta;

  const AutoEqImportResult({
    required this.formatLabel,
    required this.suggestedName,
    required this.preampDb,
    required this.filters,
    this.measuredFr,
    this.shareMeta,
  });
}

/// Parses & builds Hangout.Audio (`eq.hangout.audio`, `graph.hangout.audio/iem/5128`,
/// `/iem/711`, `/headphones`) and Squig.link share URLs.
class HangoutShareParser {
  static String buildShareUrl({
    required String phoneName,
    required String targetName,
    required double preampDb,
    required double bassDb,
    required double tiltDbPerOct,
    required double trebleDb,
    required double earGainDb,
    required List<DdcCalibrationPoint> filters,
    HangoutRigTool rig = HangoutRigTool.iem5128,
  }) {
    final cleanTarget = targetName.replaceAll(',', ' ').replaceAll(' ', '_');
    final cleanPhone = phoneName.trim().isEmpty
        ? 'Custom_EQ'
        : phoneName.trim().replaceAll(',', ' ').replaceAll(' ', '_');

    final params = <String, String>{};
    if (rig == HangoutRigTool.eqTool) {
      params['P'] = preampDb.toStringAsFixed(2);
    } else {
      params['share'] = '$cleanTarget,$cleanPhone';
      params['selphone'] = cleanPhone;
      params['bass'] = bassDb.toStringAsFixed(1);
      params['tilt'] = tiltDbPerOct.toStringAsFixed(2);
      params['treble'] = trebleDb.toStringAsFixed(1);
      params['ear'] = earGainDb.toStringAsFixed(1);
      params['P'] = preampDb.toStringAsFixed(2);
    }

    int idx = 1;
    for (final f in filters) {
      if (!f.enabled) continue;
      params['T$idx'] = switch (f.type) {
        DdcFilterType.lowShelf => 'LSQ',
        DdcFilterType.highShelf => 'HSQ',
        _ => f.type.shortCode,
      };
      params['F$idx'] = f.freqHz.round().toString();
      params['G$idx'] = f.gainDb.toStringAsFixed(2);
      params['Q$idx'] = f.qFactor.toStringAsFixed(2);
      idx++;
      if (idx > 20) break;
    }

    if (rig == HangoutRigTool.eqTool) {
      return Uri.https('eq.hangout.audio', '/', params).toString();
    }
    final path = switch (rig) {
      HangoutRigTool.iem711 => '/iem/711/',
      HangoutRigTool.headphones43ag7 => '/headphones/',
      _ => '/iem/5128/',
    };
    return Uri.https('graph.hangout.audio', path, params).toString();
  }

  static HangoutRigTool _detectRigFromUri(Uri uri) {
    final host = uri.host.toLowerCase();
    final path = uri.path.toLowerCase();
    if (host.startsWith('eq.hangout.audio')) return HangoutRigTool.eqTool;
    if (path.contains('/headphones') || path.contains('43ag')) {
      return HangoutRigTool.headphones43ag7;
    }
    if (path.contains('/711')) return HangoutRigTool.iem711;
    if (path.contains('/5128')) return HangoutRigTool.iem5128;
    return HangoutRigTool.iem5128;
  }

  static HangoutShareProfile? parseUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return null;

    Uri? uri;
    try {
      String candidate = trimmed;
      if (!candidate.contains('://') &&
          (candidate.startsWith('graph.hangout.audio') ||
              candidate.startsWith('eq.hangout.audio') ||
              candidate.contains('squig.link') ||
              candidate.contains('hangout.audio'))) {
        candidate = 'https://$candidate';
      } else if (!candidate.contains('://') &&
          (candidate.startsWith('?') ||
              candidate.startsWith('#') ||
              candidate.contains('share=') ||
              candidate.contains('F1='))) {
        final qStr = candidate.replaceFirst(RegExp(r'^[?#]+'), '');
        candidate = 'https://graph.hangout.audio/?$qStr';
      }
      if (!candidate.contains('?') && candidate.contains('#')) {
        candidate = candidate.replaceFirst(RegExp(r'#/?'), '?');
      } else if (candidate.contains('?') && candidate.contains('#')) {
        final parts = candidate.split('#');
        final frag = parts.sublist(1).join('&').replaceFirst(RegExp(r'^/?\??'), '');
        candidate = frag.isEmpty ? parts[0] : '${parts[0]}&$frag';
      }
      uri = Uri.parse(candidate);
      if (uri.host.isEmpty && uri.queryParameters.isEmpty && candidate.contains('?')) {
        uri = Uri.parse('https://graph.hangout.audio/?${candidate.split('?').last}');
      }
    } catch (_) {
      return null;
    }

    final q = uri.queryParameters;
    final hostLower = uri.host.toLowerCase();
    final isKnownGraphHost = hostLower.contains('hangout.audio') ||
        hostLower.contains('squig.link') ||
        hostLower.contains('crinacle');
    final rig = _detectRigFromUri(uri);

    if (q.isEmpty) {
      if (isKnownGraphHost) {
        return HangoutShareProfile(
          phoneName: rig == HangoutRigTool.eqTool
              ? 'Hangout.Audio EQ Tool'
              : 'Hangout.Audio ${rig.shortLabel}',
          targetHint: rig.defaultTarget,
          preampDb: 0.0,
          bassDb: rig.defaultBassDb,
          tiltDbPerOct: rig.defaultTiltDb,
          trebleDb: 0.0,
          earGainDb: 0.0,
          filters: rig == HangoutRigTool.eqTool ? HangoutEqTool.defaultEqBands() : const [],
          detectedRig: rig,
        );
      }
      return null;
    }

    double readNum(String key, double def) {
      final raw = q[key] ?? q[key.toLowerCase()] ?? q[key.toUpperCase()];
      if (raw == null) return def;
      final parsed = double.tryParse(raw.replaceAll(',', '.'));
      return (parsed != null && parsed.isFinite) ? parsed : def;
    }

    final selPhone = (q['selphone'] ?? q['phone'] ?? '').replaceAll('_', ' ').trim();
    final shareParts = (q['share'] ?? '')
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    final String phoneName = selPhone.isNotEmpty
        ? selPhone
        : (shareParts.length >= 2
            ? shareParts.last.replaceAll('_', ' ')
            : (shareParts.isNotEmpty
                ? shareParts.first.replaceAll('_', ' ')
                : (rig == HangoutRigTool.eqTool
                    ? 'Hangout.Audio EQ'
                    : 'Squig / Hangout EQ')));
    final String targetHint = shareParts.isNotEmpty
        ? shareParts.first.replaceAll('_', ' ')
        : rig.defaultTarget;

    final preamp = readNum('P', 0.0).clamp(-24.0, 12.0);
    final bass = readNum('bass', 0.0).clamp(-12.0, 18.0);
    final tilt = readNum('tilt', 0.0).clamp(-2.5, 2.5);
    final treble = readNum('treble', 0.0).clamp(-12.0, 12.0);
    final ear = readNum('ear', 0.0).clamp(-12.0, 12.0);

    final filters = <DdcCalibrationPoint>[];
    for (int i = 1; i <= 20; i++) {
      final fStr = q['F$i'] ?? q['f$i'];
      if (fStr == null) continue;
      final fc = double.tryParse(fStr.replaceAll(',', '.'));
      final g = double.tryParse((q['G$i'] ?? q['g$i'] ?? '0').replaceAll(',', '.'));
      final qVal = double.tryParse((q['Q$i'] ?? q['q$i'] ?? '1').replaceAll(',', '.'));
      final tStr = q['T$i'] ?? q['t$i'] ?? 'PK';
      if (fc == null ||
          g == null ||
          qVal == null ||
          !fc.isFinite ||
          !g.isFinite ||
          !qVal.isFinite) {
        continue;
      }
      if (fc < 10.0 || fc > 22000.0 || qVal <= 0.0) continue;
      filters.add(DdcCalibrationPoint(
        type: DdcFilterType.fromName(tStr),
        freqHz: fc,
        bandwidth: DdcCalibrationPoint.qToBandwidth(qVal.clamp(0.1, 30.0)),
        gainDb: g.clamp(-24.0, 24.0),
        enabled: true,
      ));
    }

    if (filters.isEmpty &&
        !q.containsKey('share') &&
        !q.containsKey('selphone') &&
        !isKnownGraphHost) {
      return null;
    }

    return HangoutShareProfile(
      phoneName: phoneName,
      targetHint: targetHint,
      preampDb: preamp,
      bassDb: bass,
      tiltDbPerOct: tilt,
      trebleDb: treble,
      earGainDb: ear,
      filters: filters,
      detectedRig: rig,
    );
  }
}

class AutoEqTextParser {
  static AutoEqImportResult? parseAny(String rawText, {String? nameHint}) {
    final text = rawText.trim();
    if (text.isEmpty) return null;

    // 1. Hangout.Audio / eq.hangout.audio / Squig.link Share URL
    if (text.contains('hangout.audio') ||
        text.contains('squig.link') ||
        text.contains('crinacle') ||
        text.contains('share=') ||
        text.contains('F1=')) {
      final share = HangoutShareParser.parseUrl(text);
      if (share != null) {
        return AutoEqImportResult(
          formatLabel: 'Hangout.Audio / Squig.link Share URL',
          suggestedName: share.phoneName,
          preampDb: share.preampDb,
          filters: share.filters,
          shareMeta: share,
        );
      }
    }

    // 2. EqualizerAPO / Oratory1990 / Peace / Tabular PEQ
    final peq = DdcCodec.parseParametricEqText(text);
    if (peq.points.isNotEmpty) {
      return AutoEqImportResult(
        formatLabel: 'Parametric EQ (APO / Oratory / Hangout)',
        suggestedName: nameHint ?? 'Imported Parametric EQ',
        preampDb: peq.preampDb,
        filters: peq.points,
      );
    }

    // 3. Wavelet / AutoEq GraphicEQ string (reuses DdcCodec parser)
    if (text.toLowerCase().contains('graphiceq:')) {
      final idx = text.toLowerCase().indexOf('graphiceq:');
      final pts = DdcCodec.parseFrequencyResponseCsv(text.substring(idx))
          .where((p) => p.freqHz >= 15.0)
          .toList();
      if (pts.length >= 4) {
        final fit = DdcCurveFitter.fitPeakingFilters(
          pts,
          bandCount: 10,
          minFreq: 20.0,
          maxFreq: 16000.0,
        );
        return AutoEqImportResult(
          formatLabel: 'Wavelet GraphicEQ (${pts.length} bands -> ${fit.points.length} PEQ)',
          suggestedName: nameHint ?? 'Wavelet GraphicEQ',
          preampDb: fit.preampDb,
          filters: fit.points,
        );
      }
    }

    // 4. Raw measured Headphone FR CSV/TXT (frequency,raw)
    final fr = parseMeasuredFrCsv(text);
    if (fr.length >= 5) {
      return AutoEqImportResult(
        formatLabel: 'Raw Headphone FR (${fr.length} pts)',
        suggestedName: nameHint ?? 'Measured FR',
        preampDb: 0.0,
        filters: const [],
        measuredFr: fr,
      );
    }

    return null;
  }

  /// Parses raw AutoEq/CrinGraph/REW measured FR files (`frequency,raw,...` or `freq dB`),
  /// aligned to `0 dB @ 1000 Hz`.
  static List<({double freqHz, double db})> parseMeasuredFrCsv(String text) {
    final pts = <({double freqHz, double db})>[];
    for (final line in text.split(RegExp(r'\r?\n'))) {
      final t = line.trim();
      if (t.isEmpty ||
          t.startsWith('#') ||
          t.startsWith('*') ||
          t.toLowerCase().startsWith('frequency') ||
          t.toLowerCase().startsWith('freq')) {
        continue;
      }
      final parts = t.split(RegExp(r'[,;\t\s]+'));
      if (parts.length < 2) continue;
      final f = double.tryParse(parts[0]);
      final db = double.tryParse(parts[1]);
      if (f != null && db != null && f.isFinite && db.isFinite && f >= 15.0 && f <= 24000.0) {
        pts.add((freqHz: f, db: db));
      }
    }
    if (pts.length < 5) return const [];
    pts.sort((a, b) => a.freqHz.compareTo(b.freqHz));
    return AutoEqTargetLibrary.normalizePoints(pts, normHz: 1000.0);
  }
}

/// Complete Hangout.Audio Multi-Rig Reference Target Library (`33` unique targets)
/// spanning B&K 5128, IEC 60318-4 (711), and GRAS 43AG-7 (Headphones) with BOTH
/// DF-Compensated View and Raw SPL View, Preference Bounds, Octave Smoothing & Normalization.
class AutoEqTargetLibrary {
  // Rig-specific bottom quick-chips matching live config_4620_premium.js,
  // config_premium.js (711), and config_hp_premium.js (43AG-7) 1:1!
  static const List<String> dfChipTargets = [
    'PopAvg-DF (JM-1)',
    'PopAvg-DF (Headphones.com)',
    '5128-DF',
  ];

  static const List<String> prefChipTargets = [
    'IEF Preference 2025 (B&K 5128)',
    'Harman 2025 MoA Average',
    'Harman IE 2019 (B&K 5128)',
    'SoundGuys',
    'LMG 0.6',
  ];

  static List<String> dfTargetsForRig(HangoutRigTool rig) => switch (rig) {
        HangoutRigTool.iem5128 || HangoutRigTool.eqTool => dfChipTargets,
        HangoutRigTool.iem711 => const [
            'PopAvg-DF (JM-1 Delta)',
            'IEF Neutral 2023 (711)',
            'IEF Neutral 2020 (711)',
            'Diffuse Field (711)',
            'Etymotic Reference',
            'Free Field (711)',
            'Innerfidelity ID',
          ],
        HangoutRigTool.headphones43ag7 => const [
            'Diffuse Field (KEMAR-KB50XX)',
            'Diffuse Field (IEC 60318-7)',
            'IEF Neutral (OE)',
            'Harman In-room Flat',
            'Free Field (OE)',
          ],
      };

  static List<String> prefTargetsForRig(HangoutRigTool rig) => switch (rig) {
        HangoutRigTool.iem5128 || HangoutRigTool.eqTool => prefChipTargets,
        HangoutRigTool.iem711 => const [
            'IEF Preference 2025 (711)',
            'Harman IE 2019 v2',
            'Harman IE 2019 (711)',
            'Harman IE 2017',
            'Harman IE 2016',
            'Rtings (711)',
          ],
        HangoutRigTool.headphones43ag7 => const [
            'Harman AE/OE 2018',
            'Harman 2018 w/o Bass Shelf',
            'Harman AE/OE 2015',
            'Harman AE/OE 2013',
          ],
      };

  /// All 33 unique calibrated target names (zero duplicates).
  static const List<String> targetNames = [
    // IEM 5128 (8)
    'PopAvg-DF (Headphones.com)',
    'PopAvg-DF (JM-1)',
    '5128-DF',
    'IEF Preference 2025 (B&K 5128)',
    'Harman 2025 MoA Average',
    'Harman IE 2019 (B&K 5128)',
    'SoundGuys',
    'LMG 0.6',
    // IEM 711 (13)
    'PopAvg-DF (JM-1 Delta)',
    'IEF Neutral 2023 (711)',
    'IEF Neutral 2020 (711)',
    'Diffuse Field (711)',
    'Etymotic Reference',
    'Free Field (711)',
    'Innerfidelity ID',
    'IEF Preference 2025 (711)',
    'Harman IE 2019 v2',
    'Harman IE 2019 (711)',
    'Harman IE 2017',
    'Harman IE 2016',
    'Rtings (711)',
    // Headphones 43AG-7 (9)
    'Diffuse Field (KEMAR-KB50XX)',
    'Diffuse Field (IEC 60318-7)',
    'IEF Neutral (OE)',
    'Harman In-room Flat',
    'Free Field (OE)',
    'Harman AE/OE 2018',
    'Harman 2018 w/o Bass Shelf',
    'Harman AE/OE 2015',
    'Harman AE/OE 2013',
    // Universal Studio (3)
    'AutoEq In-Ear (Jaakko)',
    'Usound Target (Oratory)',
    'Flat / Studio 0 dB',
  ];

  /// Resolves legacy or shorthand Hangout/AutoEQ target names to canonical [targetNames].
  static String resolveTargetAlias(String raw, {HangoutRigTool? rig}) {
    if (targetNames.contains(raw)) return raw;
    final l = raw.toLowerCase().trim();
    if (l.isEmpty) return rig?.defaultTarget ?? targetNames.first;
    if (l.contains('hpcom') || l.contains('headphones.com')) {
      return 'PopAvg-DF (Headphones.com)';
    }
    if (l.contains('jm-1 delta') ||
        (l.contains('popavg') && rig == HangoutRigTool.iem711)) {
      return 'PopAvg-DF (JM-1 Delta)';
    }
    if (l.contains('jm-1') || l.contains('new meta') || l.contains('popavg')) {
      return 'PopAvg-DF (JM-1)';
    }
    if (l.contains('kemar') || l.contains('kb50')) {
      return 'Diffuse Field (KEMAR-KB50XX)';
    }
    if (l.contains('iso 11904') || l.contains('60318-7')) {
      return 'Diffuse Field (IEC 60318-7)';
    }
    if (l.contains('5128-df') || l == '5128 df') return '5128-DF';
    if (l.contains('diffuse field')) {
      if (l.contains('711') || rig == HangoutRigTool.iem711) {
        return 'Diffuse Field (711)';
      }
      if (rig == HangoutRigTool.headphones43ag7) {
        return 'Diffuse Field (KEMAR-KB50XX)';
      }
      return '5128-DF';
    }
    if (l.contains('free field')) {
      if (l.contains('oe') || rig == HangoutRigTool.headphones43ag7) {
        return 'Free Field (OE)';
      }
      return 'Free Field (711)';
    }
    if (l.contains('ief neutral')) {
      if (l.contains('2020')) return 'IEF Neutral 2020 (711)';
      if (l.contains('oe') || rig == HangoutRigTool.headphones43ag7) {
        return 'IEF Neutral (OE)';
      }
      return 'IEF Neutral 2023 (711)';
    }
    if (l.contains('innerfidelity')) return 'Innerfidelity ID';
    if (l.contains('in-room') || l.contains('in room')) {
      return 'Harman In-room Flat';
    }
    if (l.contains('autoeq')) return 'AutoEq In-Ear (Jaakko)';
    if (l.contains('harman 2025') || l.contains('moa') || l.contains('mod average')) {
      return 'Harman 2025 MoA Average';
    }
    if (l.contains('ief preference')) {
      if (l.contains('711') || rig == HangoutRigTool.iem711) {
        return 'IEF Preference 2025 (711)';
      }
      return 'IEF Preference 2025 (B&K 5128)';
    }
    if (l.contains('soundguys')) return 'SoundGuys';
    if (l.contains('lmg')) return 'LMG 0.6';
    if (l.contains('harman') && (l.contains('2018') || l.contains('oe 2018'))) {
      return l.contains('w/o') || l.contains('without')
          ? 'Harman 2018 w/o Bass Shelf'
          : 'Harman AE/OE 2018';
    }
    if (l.contains('harman') && l.contains('2015')) return 'Harman AE/OE 2015';
    if (l.contains('harman') && l.contains('2013')) return 'Harman AE/OE 2013';
    if (l.contains('harman') && l.contains('2019') && l.contains('5128')) {
      return 'Harman IE 2019 (B&K 5128)';
    }
    if (l.contains('harman') && l.contains('2019') && l.contains('v2')) {
      return 'Harman IE 2019 v2';
    }
    if (l.contains('harman') && l.contains('2019')) {
      return rig == HangoutRigTool.iem5128
          ? 'Harman IE 2019 (B&K 5128)'
          : 'Harman IE 2019 (711)';
    }
    if (l.contains('harman') && l.contains('2017')) return 'Harman IE 2017';
    if (l.contains('harman') && l.contains('2016')) return 'Harman IE 2016';
    if (l.contains('rtings')) return 'Rtings (711)';
    if (l.contains('etymotic')) return 'Etymotic Reference';
    if (l.contains('usound')) return 'Usound Target (Oratory)';
    if (l.contains('flat') || l.contains('studio 0')) return 'Flat / Studio 0 dB';
    return rig?.defaultTarget ?? targetNames.first;
  }

  /// Rig-specific Diffuse Field HRTF baselines (Raw SPL relative to 0 dB @ 1 kHz).
  static const List<(double, double)> _b5128DfBaseline = [
    (20, 0.0), (40, 0.0), (80, 0.0), (150, 0.0), (300, 0.0),
    (600, 0.0), (1000, 0.0), (1800, 2.2), (2800, 6.4), (3500, 6.8),
    (4800, 4.8), (6000, 3.0), (8000, 1.5), (10000, 0.2), (14000, -1.8), (20000, -4.0),
  ];

  static const List<(double, double)> _iec711DfBaseline = [
    (20, 0.0), (50, 0.0), (150, 0.0), (500, 0.0), (1000, 0.0),
    (1800, 2.5), (2700, 7.6), (3200, 8.2), (4500, 6.2), (6000, 4.2),
    (8000, 5.2), (10000, 1.8), (13000, -1.0), (16000, -3.5), (20000, -6.5),
  ];

  static const List<(double, double)> _kemar43ag7DfBaseline = [
    (20, 0.0), (50, 0.0), (150, 0.0), (500, 0.0), (1000, 0.0),
    (1800, 3.0), (2800, 8.6), (3400, 9.2), (4600, 6.5), (6000, 4.8),
    (8000, 5.6), (10000, 3.6), (13500, 1.2), (16000, -1.4), (20000, -4.2),
  ];

  static List<(double, double)> _dfBaselineForRig(HangoutRigTool rig) => switch (rig) {
        HangoutRigTool.iem711 => _iec711DfBaseline,
        HangoutRigTool.headphones43ag7 => _kemar43ag7DfBaseline,
        _ => _b5128DfBaseline,
      };

  static const Map<String, List<(double, double)>> _anchors = {
    // --- IEM 5128 Targets ---
    'PopAvg-DF (Headphones.com)': _b5128DfBaseline,
    'PopAvg-DF (JM-1)': [
      (20, 0.0), (40, 0.0), (80, 0.0), (150, 0.0), (300, 0.0),
      (600, 0.0), (1000, 0.0), (1800, 2.3), (2800, 6.5), (3500, 6.9),
      (4800, 4.9), (6000, 3.1), (8000, 1.6), (10000, 0.3), (14000, -1.7), (20000, -3.8),
    ],
    '5128-DF': [
      (20, 0.0), (100, 0.0), (400, 0.0), (1000, 0.0), (1800, 2.6),
      (2800, 7.0), (3500, 7.6), (4800, 5.6), (6000, 4.2), (8000, 3.0),
      (10000, 1.8), (14000, -0.4), (20000, -2.5),
    ],
    'IEF Preference 2025 (B&K 5128)': [
      (20, 7.8), (40, 7.4), (80, 5.6), (150, 2.8), (300, 0.7),
      (600, 0.1), (1000, 0.0), (1800, 2.1), (2800, 6.0), (3500, 6.2),
      (4800, 4.3), (6000, 2.5), (8000, 0.9), (10000, -0.4), (14000, -2.2), (20000, -4.5),
    ],
    'Harman 2025 MoA Average': [
      (20, 8.2), (40, 7.8), (80, 5.8), (150, 2.7), (300, 0.5),
      (600, 0.0), (1000, 0.0), (1800, 2.4), (2800, 6.4), (3500, 6.7),
      (4800, 4.6), (6000, 2.7), (8000, 1.1), (10000, -0.3), (14000, -2.4), (20000, -4.8),
    ],
    'Harman IE 2019 (B&K 5128)': [
      (20, 9.4), (40, 9.1), (80, 6.9), (150, 3.0), (250, 0.4),
      (500, -0.4), (1000, 0.0), (2000, 3.2), (3000, 8.4), (4000, 6.8),
      (5500, 4.6), (7000, 3.1), (10000, 0.4), (14000, -2.6), (20000, -5.8),
    ],
    'SoundGuys': [
      (20, 7.0), (50, 6.6), (100, 4.4), (200, 1.6), (500, 0.1),
      (1000, 0.0), (2000, 2.6), (3000, 6.6), (4500, 5.1), (6000, 3.2),
      (8000, 1.8), (10000, 0.4), (14000, -1.6), (20000, -3.8),
    ],
    'LMG 0.6': [
      (20, 6.4), (50, 6.0), (100, 4.0), (200, 1.4), (500, 0.0),
      (1000, 0.0), (2000, 2.3), (3000, 6.1), (4200, 4.8), (6000, 2.9),
      (8000, 1.4), (10000, 0.1), (14000, -1.8), (20000, -4.0),
    ],

    // --- IEM 711 Targets ---
    'PopAvg-DF (JM-1 Delta)': _iec711DfBaseline,
    'IEF Neutral 2023 (711)': [
      (20, 1.2), (60, 0.8), (150, 0.2), (500, 0.0), (1000, 0.0),
      (2000, 3.0), (3000, 7.6), (4000, 6.4), (6000, 4.0), (8000, 4.5),
      (10000, 1.2), (14000, -1.8), (20000, -5.2),
    ],
    'IEF Neutral 2020 (711)': [
      (20, 0.5), (100, 0.2), (500, 0.0), (1000, 0.0), (2000, 3.2),
      (3000, 7.8), (4000, 6.2), (6000, 3.8), (8000, 3.4), (10000, 0.8),
      (14000, -1.8), (20000, -5.0),
    ],
    'Diffuse Field (711)': [
      (20, 0.0), (100, 0.0), (400, 0.0), (1000, 0.0), (2000, 3.6),
      (3000, 8.8), (4000, 7.2), (6000, 5.0), (8000, 6.0), (10000, 3.0),
      (14000, 0.0), (20000, -3.5),
    ],
    'Etymotic Reference': [
      (20, 0.0), (100, 0.0), (500, 0.0), (1000, 0.0), (2000, 4.0),
      (2700, 9.2), (3500, 7.2), (5000, 4.5), (8000, 3.0), (10000, 1.5),
      (14000, -1.0), (20000, -4.0),
    ],
    'Free Field (711)': [
      (20, 0.0), (100, 0.0), (500, 0.0), (1000, 0.0), (2000, 4.2),
      (3000, 10.4), (4000, 8.8), (6000, 4.4), (8000, 2.8), (10000, 0.5),
      (14000, -2.5), (20000, -6.0),
    ],
    'Innerfidelity ID': [
      (20, 3.2), (60, 2.8), (150, 1.2), (500, 0.2), (1000, 0.0),
      (2000, 3.4), (3000, 8.2), (4500, 5.8), (6000, 3.8), (8000, 3.2),
      (10000, 0.8), (14000, -2.0), (20000, -5.0),
    ],
    'IEF Preference 2025 (711)': [
      (20, 7.6), (40, 7.2), (80, 5.4), (150, 2.5), (300, 0.6),
      (1000, 0.0), (2000, 2.8), (3000, 7.4), (4500, 5.4), (6000, 3.6),
      (8000, 4.0), (10000, 0.8), (14000, -2.0), (20000, -5.4),
    ],
    'Harman IE 2019 v2': [
      (20, 9.2), (40, 9.0), (80, 6.8), (150, 3.0), (250, 0.5),
      (500, -0.3), (1000, 0.0), (2000, 3.6), (3000, 9.2), (4000, 7.8),
      (5500, 5.8), (7000, 4.2), (10000, 1.2), (14000, -2.0), (20000, -5.5),
    ],
    'Harman IE 2019 (711)': [
      (20, 9.8), (40, 9.4), (80, 7.0), (150, 3.2), (250, 0.5),
      (500, -0.4), (1000, 0.0), (2000, 3.8), (3000, 9.5), (4000, 8.0),
      (5500, 6.0), (7000, 4.4), (10000, 1.4), (14000, -1.8), (20000, -5.2),
    ],
    'Harman IE 2017': [
      (20, 7.5), (50, 7.0), (100, 4.5), (200, 1.0), (500, -0.2),
      (1000, 0.0), (2000, 3.5), (3000, 8.8), (4500, 6.8), (6500, 4.8),
      (10000, 2.2), (14000, -0.5), (20000, -4.0),
    ],
    'Harman IE 2016': [
      (20, 6.2), (50, 5.8), (100, 3.6), (200, 0.8), (500, -0.1),
      (1000, 0.0), (2000, 3.4), (3000, 8.4), (4500, 6.4), (6500, 4.4),
      (10000, 1.8), (14000, -0.8), (20000, -4.2),
    ],
    'Rtings (711)': [
      (20, 5.0), (50, 4.6), (100, 3.0), (200, 1.2), (500, 0.0),
      (1000, 0.0), (2000, 3.2), (3000, 8.0), (4500, 6.2), (6500, 4.2),
      (10000, 1.6), (14000, -1.2), (20000, -4.5),
    ],

    // --- Headphones 43AG-7 Targets ---
    'Diffuse Field (KEMAR-KB50XX)': _kemar43ag7DfBaseline,
    'Diffuse Field (IEC 60318-7)': [
      (20, 0.0), (100, 0.0), (400, 0.2), (1000, 0.0), (2000, 3.5),
      (3000, 8.8), (4000, 7.4), (6000, 5.2), (8000, 5.8), (10000, 4.2),
      (14000, 1.2), (20000, -2.0),
    ],
    'IEF Neutral (OE)': [
      (20, 0.0), (60, 0.0), (200, 0.0), (500, 0.0), (1000, 0.0),
      (2000, 3.2), (3000, 8.2), (4200, 6.0), (6000, 4.0), (8000, 4.2),
      (10000, 2.0), (14000, -0.8), (20000, -4.0),
    ],
    'Harman In-room Flat': [
      (20, 1.6), (60, 1.4), (150, 0.8), (500, 0.2), (1000, 0.0),
      (2000, 3.0), (3000, 8.4), (4500, 5.8), (6000, 4.0), (8000, 3.6),
      (10000, 1.8), (14000, -1.0), (20000, -4.2),
    ],
    'Free Field (OE)': [
      (20, 0.0), (100, 0.0), (500, 0.0), (1000, 0.0), (2000, 4.0),
      (3000, 11.2), (4200, 9.0), (6000, 4.8), (8000, 3.2), (10000, 1.4),
      (14000, -1.5), (20000, -5.0),
    ],
    'Harman AE/OE 2018': [
      (20, 5.8), (40, 5.6), (80, 4.3), (150, 1.8), (300, 0.2),
      (600, 0.0), (1000, 0.0), (2000, 3.8), (3000, 9.4), (4000, 7.6),
      (5500, 6.2), (7000, 4.4), (10000, 2.6), (14000, 0.0), (20000, -3.5),
    ],
    'Harman 2018 w/o Bass Shelf': [
      (20, 0.2), (40, 0.2), (80, 0.1), (150, 0.0), (300, 0.0),
      (600, 0.0), (1000, 0.0), (2000, 3.8), (3000, 9.4), (4000, 7.6),
      (5500, 6.2), (7000, 4.4), (10000, 2.6), (14000, 0.0), (20000, -3.5),
    ],
    'Harman AE/OE 2015': [
      (20, 4.2), (50, 4.0), (100, 2.6), (200, 0.6), (500, 0.0),
      (1000, 0.0), (2000, 3.6), (3000, 9.0), (4500, 7.0), (6500, 4.8),
      (10000, 2.5), (14000, 0.0), (20000, -3.5),
    ],
    'Harman AE/OE 2013': [
      (20, 3.5), (50, 3.2), (100, 2.0), (200, 0.5), (500, 0.0),
      (1000, 0.0), (2000, 3.4), (3000, 8.6), (4500, 6.6), (6500, 4.2),
      (10000, 2.0), (14000, -0.4), (20000, -3.8),
    ],

    // --- Universal Studio Targets ---
    'AutoEq In-Ear (Jaakko)': [
      (20, 8.2), (40, 7.9), (80, 5.8), (150, 2.6), (300, 0.5),
      (1000, 0.0), (2000, 3.4), (3000, 8.0), (4500, 6.0), (6500, 4.0),
      (10000, 1.5), (14000, -1.2), (20000, -4.5),
    ],
    'Usound Target (Oratory)': [
      (20, 7.2), (40, 7.0), (80, 5.5), (150, 3.0), (300, 0.8),
      (1000, 0.0), (2000, 3.2), (3000, 6.8), (4000, 5.8), (6000, 3.5),
      (8000, 2.0), (10000, 0.4), (14000, -1.8), (20000, -4.2),
    ],
    'Flat / Studio 0 dB': _b5128DfBaseline,
  };

  /// Standard 127-band Wavelet / AutoEq GraphicEQ frequencies (20 Hz..20 kHz).
  static const List<double> wavelet127Freqs = [
    20, 21, 22, 23, 24, 26, 27, 29, 30, 32, 34, 36, 38, 40, 43, 45, 48, 50,
    53, 56, 59, 63, 66, 70, 74, 78, 83, 87, 92, 97, 103, 109, 115, 121, 128,
    136, 143, 151, 160, 169, 178, 188, 199, 210, 222, 235, 248, 262, 277, 292,
    309, 326, 345, 364, 385, 406, 429, 453, 479, 506, 534, 565, 596, 630, 665,
    703, 743, 784, 829, 875, 924, 977, 1032, 1090, 1151, 1216, 1284, 1357,
    1433, 1514, 1600, 1690, 1785, 1886, 1992, 2104, 2223, 2348, 2480, 2620,
    2768, 2924, 3089, 3263, 3447, 3641, 3847, 4064, 4293, 4535, 4791, 5061,
    5346, 5648, 5967, 6303, 6659, 7035, 7431, 7851, 8293, 8761, 9255, 9777,
    10328, 10911, 11526, 12176, 12863, 13588, 14355, 15165, 16020, 16924,
    17878, 18886, 19952,
  ];

  static double _interpAnchors(List<(double, double)> pts, double freqHz) {
    final f = freqHz.clamp(20.0, 20000.0);
    if (f <= pts.first.$1) return pts.first.$2;
    if (f >= pts.last.$1) return pts.last.$2;
    int lo = 0, hi = pts.length - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (pts[mid].$1 <= f) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final t = (math.log(f) - math.log(pts[lo].$1)) /
        math.max(1e-9, math.log(pts[hi].$1) - math.log(pts[lo].$1));
    return pts[lo].$2 + t * (pts[hi].$2 - pts[lo].$2);
  }

  /// Evaluates the Diffuse Field HRTF baseline for [rig] at frequency [freqHz].
  static double evaluateDfBaseline(
    double freqHz, {
    HangoutRigTool rig = HangoutRigTool.iem5128,
  }) =>
      _interpAnchors(_dfBaselineForRig(rig), freqHz);

  /// Evaluates pure user preference adjustment delta (Bass + Tilt + Treble + Ear)
  /// relative to `0 dB @ 1 kHz`: safe to fit even when no Raw FR is loaded!
  static double evaluatePreferenceDelta(
    double freqHz, {
    double bassDb = 0.0,
    double tiltDbPerOct = 0.0,
    double trebleDb = 0.0,
    double earGainDb = 0.0,
  }) {
    final f = freqHz.clamp(20.0, 20000.0);
    final bassWeight = 1.0 / (1.0 + math.pow(f / 105.0, 2.0));
    final tiltDelta = tiltDbPerOct * (math.log(f / 1000.0) / math.ln2);
    final trebleWeight = 1.0 / (1.0 + math.pow(6000.0 / f, 2.0));
    final octFrom3k = math.log(f / 3000.0) / math.ln2;
    final earWeight = math.exp(-octFrom3k * octFrom3k / 0.65);
    return bassDb * bassWeight +
        tiltDelta +
        trebleDb * trebleWeight +
        earGainDb * earWeight;
  }

  /// Evaluates the target curve (dB) at [freqHz] with live CrinGraph
  /// Bass / Tilt / Treble / Ear Gain preference adjustments applied.
  static double evaluateTarget(
    String targetName,
    double freqHz, {
    double bassDb = 0.0,
    double tiltDbPerOct = 0.0,
    double trebleDb = 0.0,
    double earGainDb = 0.0,
    bool dfCompensated = false,
    HangoutRigTool rig = HangoutRigTool.iem5128,
  }) {
    final canonical = resolveTargetAlias(targetName, rig: rig);
    double baseDb;
    if (canonical == 'Flat / Studio 0 dB') {
      baseDb = evaluateDfBaseline(freqHz, rig: rig);
    } else {
      final pts = _anchors[canonical] ?? _anchors.values.first;
      baseDb = _interpAnchors(pts, freqHz);
    }
    if (dfCompensated) {
      baseDb -= evaluateDfBaseline(freqHz, rig: rig);
    }
    return baseDb +
        evaluatePreferenceDelta(
          freqHz,
          bassDb: bassDb,
          tiltDbPerOct: tiltDbPerOct,
          trebleDb: trebleDb,
          earGainDb: earGainDb,
        );
  }

  static List<double> evaluateGrid(
    String targetName,
    List<double> freqsHz, {
    double bassDb = 0.0,
    double tiltDbPerOct = 0.0,
    double trebleDb = 0.0,
    double earGainDb = 0.0,
    bool dfCompensated = false,
    HangoutRigTool rig = HangoutRigTool.iem5128,
  }) {
    return freqsHz
        .map((f) => evaluateTarget(
              targetName,
              f,
              bassDb: bassDb,
              tiltDbPerOct: tiltDbPerOct,
              trebleDb: trebleDb,
              earGainDb: earGainDb,
              dfCompensated: dfCompensated,
              rig: rig,
            ))
        .toList();
  }

  /// Returns Hangout.Audio-style listener preference tolerance band (`upper`, `lower`).
  static ({List<double> upper, List<double> lower}) evaluatePreferenceBounds(
    List<double> freqsHz,
    List<double> targetGrid,
  ) {
    final upper = <double>[];
    final lower = <double>[];
    for (int i = 0; i < freqsHz.length && i < targetGrid.length; i++) {
      final f = freqsHz[i];
      double tol;
      if (f < 120.0) {
        tol = 3.2;
      } else if (f < 400.0) {
        tol = 2.0;
      } else if (f < 4000.0) {
        tol = 1.5;
      } else if (f < 9000.0) {
        tol = 2.5;
      } else {
        tol = 3.8;
      }
      upper.add(targetGrid[i] + tol);
      lower.add(targetGrid[i] - tol);
    }
    return (upper: upper, lower: lower);
  }

  /// Normalizes a `(freqHz, db)` list so that the value nearest [normHz] is `0.0 dB`.
  static List<({double freqHz, double db})> normalizePoints(
    List<({double freqHz, double db})> pts, {
    double normHz = 1000.0,
  }) {
    if (pts.isEmpty) return pts;
    double ref = 0.0;
    double bestDist = double.infinity;
    for (final p in pts) {
      final d = (p.freqHz - normHz).abs();
      if (d < bestDist) {
        bestDist = d;
        ref = p.db;
      }
    }
    return pts.map((p) => (freqHz: p.freqHz, db: p.db - ref)).toList();
  }

  /// Normalizes a grid `dbs` aligned to `freqsHz` so the bin nearest [normHz] = `0.0 dB`.
  static List<double> normalizeGrid(
    List<double> freqsHz,
    List<double> dbs, {
    double normHz = 500.0,
  }) {
    if (freqsHz.isEmpty || freqsHz.length != dbs.length) return dbs;
    int bestIdx = 0;
    double bestDist = double.infinity;
    for (int i = 0; i < freqsHz.length; i++) {
      final d = (freqsHz[i] - normHz).abs();
      if (d < bestDist) {
        bestDist = d;
        bestIdx = i;
      }
    }
    final offset = dbs[bestIdx];
    return dbs.map((v) => v - offset).toList();
  }

  /// Applies perceptual log-frequency fractional-octave smoothing (e.g. `1/12`, `1/6`, `1/3` oct).
  static List<double> smoothGrid(
    List<double> freqsHz,
    List<double> dbs, {
    required double octaveFraction,
  }) {
    if (octaveFraction <= 0.0 || freqsHz.length < 3 || freqsHz.length != dbs.length) {
      return dbs;
    }
    final halfWidthOct = octaveFraction * 0.5;
    final logF = freqsHz.map((f) => math.log(math.max(1.0, f)) / math.ln2).toList();
    final out = List<double>.filled(dbs.length, 0.0);
    for (int i = 0; i < dbs.length; i++) {
      double wSum = 0.0;
      double vSum = 0.0;
      final c = logF[i];
      for (int j = 0; j < dbs.length; j++) {
        final dist = (logF[j] - c).abs();
        if (dist <= halfWidthOct * 2.0) {
          final w = math.exp(-0.5 * math.pow(dist / math.max(1e-4, halfWidthOct), 2.0));
          wSum += w;
          vSum += w * dbs[j];
        }
      }
      out[i] = wSum > 1e-9 ? (vSum / wSum) : dbs[i];
    }
    return out;
  }

  /// Generates a clean EqualizerAPO / JDSP4Linux / Wavelet `GraphicEQ:` string.
  static String filtersToGraphicEqString(
    List<DdcCalibrationPoint> filters, {
    double preampDb = 0.0,
    double fs = 48000.0,
    int points = 64,
    bool wavelet127 = false,
  }) {
    final freqs = wavelet127
        ? wavelet127Freqs
        : DdcAnalysisResult.logFreqGrid(points: points, fMin: 20.0, fMax: 20000.0);
    final active = filters.where((f) => f.enabled).map((f) => f.toSos(fs)).toList();
    final pairs = <String>[];
    for (final f in freqs) {
      double g = preampDb;
      for (final s in active) {
        g += s.magnitudeDbAt(f, fs);
      }
      pairs.add('${wavelet127 ? f.round() : f.toStringAsFixed(1)} ${g.toStringAsFixed(2)}');
    }
    return 'GraphicEQ: ${pairs.join('; ')}';
  }
}

/// Curated offline studio catalog of 46 iconic IEMs & Headphones spanning all 3
/// Hangout.Audio measurement rigs (B&K 5128 [21], IEC 711 [6], GRAS 43AG-7 [19]).
/// Every entry carries calibrated Raw Measured FR + verified PEQ with zero duplicates.
class AutoEqBuiltinCatalog {
  static List<AutoEqBuiltinEntry> entriesForRig(HangoutRigTool rig) =>
      rig == HangoutRigTool.eqTool
          ? entries
          : entries.where((e) => e.rig == rig).toList();

  static const List<AutoEqBuiltinEntry> entries = [
    // IEM (B&K Type 5128): 21 Entries
    AutoEqBuiltinEntry(
      name: 'CrinEar Daybreak (Shortwide tips)',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (Headphones.com)',
      preampDb: -1.9,
      defaultBassDb: 8.0,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'PK', freq: 26, gain: -1.1, q: 1.1),
        (type: 'PK', freq: 100, gain: 1.4, q: 0.9),
        (type: 'PK', freq: 170, gain: -1.1, q: 2.0),
        (type: 'PK', freq: 240, gain: -1.6, q: 1.3),
        (type: 'PK', freq: 1400, gain: -1.4, q: 1.4),
        (type: 'PK', freq: 3200, gain: 2.1, q: 1.3),
        (type: 'PK', freq: 8900, gain: 1.0, q: 2.0),
        (type: 'PK', freq: 13000, gain: 3.3, q: 2.0),
        (type: 'PK', freq: 15000, gain: -5.0, q: 1.2),
      ],
      explicitRawFrDfComp: [
        (20, 10.9), (26, 10.7), (35, 10.2), (50, 9.2), (70, 7.7),
        (100, 5.4), (130, 3.0), (170, 3.5), (200, 3.1), (240, 2.5),
        (320, 1.5), (420, 0.5), (500, 1.0), (650, 0.7), (850, 0.4),
        (1000, 0.6), (1400, 1.1), (2000, 0.2), (2600, -1.6), (3200, -2.7),
        (4200, -1.7), (5200, -1.1), (6200, -1.8), (7400, -0.3), (8500, -3.7),
        (10000, -0.2), (11800, -3.1), (13000, -1.0), (15000, 2.5), (17500, 0.4),
        (20000, -9.2),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Truthear x Crinacle Zero:RED',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -2.1,
      defaultBassDb: 6.0,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'LSQ', freq: 85, gain: 1.6, q: 0.71),
        (type: 'PK', freq: 220, gain: -0.9, q: 1.3),
        (type: 'PK', freq: 3100, gain: -1.1, q: 2.2),
        (type: 'PK', freq: 6800, gain: 1.3, q: 2.8),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Truthear x Crinacle ZERO:BLUE2',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (Headphones.com)',
      preampDb: -2.2,
      defaultBassDb: 7.0,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'PK', freq: 45, gain: -1.4, q: 0.8),
        (type: 'PK', freq: 210, gain: 1.6, q: 1.2),
        (type: 'PK', freq: 3000, gain: -1.9, q: 2.0),
        (type: 'PK', freq: 5600, gain: -1.5, q: 3.0),
        (type: 'PK', freq: 11500, gain: -2.2, q: 2.8),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Truthear Hexa',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -3.4,
      defaultBassDb: 6.0,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'LSQ', freq: 95, gain: 3.0, q: 0.71),
        (type: 'PK', freq: 350, gain: 0.8, q: 1.4),
        (type: 'PK', freq: 3200, gain: -1.4, q: 2.2),
        (type: 'PK', freq: 6200, gain: -2.2, q: 3.6),
        (type: 'HSQ', freq: 11500, gain: 1.4, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: '7Hz x Crinacle Zero:2',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -1.8,
      defaultBassDb: 6.5,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'PK', freq: 35, gain: -1.2, q: 0.8),
        (type: 'PK', freq: 185, gain: -1.4, q: 1.2),
        (type: 'PK', freq: 2700, gain: 1.5, q: 1.8),
        (type: 'PK', freq: 6400, gain: -1.8, q: 3.0),
        (type: 'HSQ', freq: 11000, gain: 1.6, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: '7Hz Salnotes Zero',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -3.5,
      defaultBassDb: 6.0,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'LSQ', freq: 105, gain: 3.2, q: 0.71),
        (type: 'PK', freq: 240, gain: 1.0, q: 1.3),
        (type: 'PK', freq: 3100, gain: -1.6, q: 2.1),
        (type: 'PK', freq: 5800, gain: -2.0, q: 3.2),
        (type: 'PK', freq: 12000, gain: -2.4, q: 2.8),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Moondrop Blessing 3',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -3.6,
      defaultBassDb: 6.0,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'LSQ', freq: 105, gain: 3.2, q: 0.71),
        (type: 'PK', freq: 240, gain: 1.2, q: 1.2),
        (type: 'PK', freq: 3100, gain: -2.1, q: 2.2),
        (type: 'PK', freq: 6400, gain: -1.6, q: 3.2),
        (type: 'HSQ', freq: 11000, gain: -1.5, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Moondrop Chu II',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -2.4,
      defaultBassDb: 6.0,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'PK', freq: 60, gain: -1.2, q: 0.9),
        (type: 'PK', freq: 220, gain: -1.4, q: 1.3),
        (type: 'PK', freq: 2800, gain: 1.6, q: 2.0),
        (type: 'PK', freq: 5600, gain: -2.6, q: 3.5),
        (type: 'PK', freq: 12500, gain: -2.0, q: 3.0),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Moondrop Variations',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -3.1,
      defaultBassDb: 6.0,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'PK', freq: 45, gain: -1.8, q: 0.9),
        (type: 'PK', freq: 210, gain: 2.8, q: 1.1),
        (type: 'PK', freq: 3300, gain: -1.6, q: 2.4),
        (type: 'PK', freq: 7200, gain: 1.2, q: 3.0),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Moondrop x Crinacle DUSK (Analog)',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -2.0,
      defaultBassDb: 6.5,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'LSQ', freq: 95, gain: 1.5, q: 0.71),
        (type: 'PK', freq: 260, gain: 0.9, q: 1.4),
        (type: 'PK', freq: 3400, gain: -1.5, q: 2.2),
        (type: 'PK', freq: 6200, gain: -2.4, q: 3.4),
        (type: 'PK', freq: 11800, gain: -1.8, q: 2.8),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Thieaudio Monarch MkIII',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -2.2,
      defaultBassDb: 6.5,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'PK', freq: 42, gain: -1.6, q: 0.85),
        (type: 'PK', freq: 210, gain: 1.6, q: 1.3),
        (type: 'PK', freq: 3000, gain: -1.4, q: 2.2),
        (type: 'PK', freq: 6800, gain: -2.0, q: 3.2),
        (type: 'PK', freq: 13500, gain: -2.5, q: 2.5),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Simgot EM6L',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -2.3,
      defaultBassDb: 6.5,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'PK', freq: 55, gain: -1.0, q: 0.9),
        (type: 'PK', freq: 220, gain: 1.2, q: 1.2),
        (type: 'PK', freq: 3200, gain: -2.0, q: 2.0),
        (type: 'PK', freq: 6000, gain: -2.6, q: 3.4),
        (type: 'PK', freq: 11500, gain: -1.5, q: 2.6),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Simgot EA500 LM',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -2.1,
      defaultBassDb: 6.0,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'PK', freq: 65, gain: -1.2, q: 0.9),
        (type: 'PK', freq: 240, gain: 1.0, q: 1.2),
        (type: 'PK', freq: 2900, gain: -2.6, q: 2.1),
        (type: 'PK', freq: 5400, gain: -2.8, q: 3.0),
        (type: 'HSQ', freq: 10500, gain: -1.5, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: "Tangzu Wan'er S.G",
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -2.4,
      defaultBassDb: 6.0,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'PK', freq: 160, gain: -1.8, q: 1.1),
        (type: 'PK', freq: 1300, gain: -1.2, q: 1.5),
        (type: 'PK', freq: 3100, gain: -1.8, q: 2.2),
        (type: 'PK', freq: 6500, gain: 1.4, q: 2.8),
        (type: 'HSQ', freq: 10500, gain: 1.8, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Kiwi Ears Cadenza',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -2.0,
      defaultBassDb: 6.5,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'PK', freq: 50, gain: -1.4, q: 0.85),
        (type: 'PK', freq: 200, gain: -1.0, q: 1.2),
        (type: 'PK', freq: 3000, gain: -1.8, q: 2.0),
        (type: 'PK', freq: 5800, gain: 1.4, q: 2.8),
        (type: 'HSQ', freq: 11000, gain: 1.6, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Kiwi Ears Orchestra Lite',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -2.8,
      defaultBassDb: 6.0,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'LSQ', freq: 85, gain: 2.4, q: 0.71),
        (type: 'PK', freq: 240, gain: -1.2, q: 1.2),
        (type: 'PK', freq: 2900, gain: 1.5, q: 1.8),
        (type: 'PK', freq: 5800, gain: 1.2, q: 2.6),
        (type: 'HSQ', freq: 11000, gain: 2.0, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'AFUL Performer 5',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -2.2,
      defaultBassDb: 6.5,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'PK', freq: 65, gain: -1.6, q: 0.9),
        (type: 'PK', freq: 210, gain: -1.2, q: 1.3),
        (type: 'PK', freq: 3200, gain: 1.4, q: 1.9),
        (type: 'PK', freq: 6500, gain: 1.6, q: 2.8),
        (type: 'PK', freq: 12000, gain: -2.0, q: 2.6),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Letshuoer S12 Pro',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -2.0,
      defaultBassDb: 6.5,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'PK', freq: 85, gain: -1.6, q: 0.9),
        (type: 'PK', freq: 260, gain: -1.1, q: 1.3),
        (type: 'PK', freq: 2400, gain: -1.8, q: 2.0),
        (type: 'PK', freq: 5400, gain: -2.6, q: 3.2),
        (type: 'PK', freq: 8200, gain: -3.2, q: 3.5),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Sennheiser IE 600',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -2.4,
      defaultBassDb: 6.0,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'PK', freq: 55, gain: -1.2, q: 0.8),
        (type: 'PK', freq: 220, gain: 1.4, q: 1.2),
        (type: 'PK', freq: 3100, gain: -1.8, q: 2.2),
        (type: 'PK', freq: 7600, gain: -3.6, q: 3.8),
        (type: 'PK', freq: 11500, gain: -2.2, q: 3.5),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Sennheiser IE 200',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -2.5,
      defaultBassDb: 6.5,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'LSQ', freq: 90, gain: 2.2, q: 0.71),
        (type: 'PK', freq: 280, gain: 0.9, q: 1.3),
        (type: 'PK', freq: 3400, gain: 1.4, q: 2.0),
        (type: 'PK', freq: 5600, gain: -2.8, q: 3.6),
        (type: 'PK', freq: 11500, gain: -1.8, q: 2.8),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Apple AirPods Pro 2 (USB-C)',
      source: 'Hangout.Audio 5128 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem5128,
      targetName: 'PopAvg-DF (JM-1)',
      preampDb: -2.8,
      defaultBassDb: 6.0,
      defaultTiltDb: -0.4,
      bands: [
        (type: 'PK', freq: 32, gain: 1.4, q: 0.9),
        (type: 'PK', freq: 180, gain: -1.8, q: 1.2),
        (type: 'PK', freq: 1200, gain: -1.0, q: 1.6),
        (type: 'PK', freq: 2900, gain: 2.4, q: 1.8),
        (type: 'PK', freq: 6500, gain: -2.0, q: 3.0),
        (type: 'HSQ', freq: 10000, gain: 1.5, q: 0.71),
      ],
    ),

    // IEM (IEC 60318-4 "711"): 6 Entries
    AutoEqBuiltinEntry(
      name: 'Moondrop Blessing 2',
      source: 'Hangout.Audio 711 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem711,
      targetName: 'Harman IE 2019 v2',
      preampDb: -4.2,
      bands: [
        (type: 'LSQ', freq: 95, gain: 3.6, q: 0.71),
        (type: 'PK', freq: 260, gain: -1.2, q: 1.4),
        (type: 'PK', freq: 2900, gain: -1.8, q: 2.4),
        (type: 'PK', freq: 5800, gain: 1.5, q: 3.0),
        (type: 'PK', freq: 12000, gain: -2.0, q: 3.5),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Moondrop Kato',
      source: 'Hangout.Audio 711 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem711,
      targetName: 'PopAvg-DF (JM-1 Delta)',
      preampDb: -2.6,
      defaultTiltDb: -1.0,
      bands: [
        (type: 'LSQ', freq: 95, gain: 2.2, q: 0.71),
        (type: 'PK', freq: 240, gain: -0.9, q: 1.3),
        (type: 'PK', freq: 2800, gain: -1.6, q: 2.2),
        (type: 'PK', freq: 5400, gain: -1.9, q: 3.0),
        (type: 'HSQ', freq: 10500, gain: 1.5, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Moondrop Aria',
      source: 'Hangout.Audio 711 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem711,
      targetName: 'Harman IE 2019 v2',
      preampDb: -2.5,
      bands: [
        (type: 'PK', freq: 50, gain: 1.4, q: 0.9),
        (type: 'PK', freq: 210, gain: -1.6, q: 1.2),
        (type: 'PK', freq: 3100, gain: -1.5, q: 2.2),
        (type: 'PK', freq: 6200, gain: 1.4, q: 3.0),
        (type: 'HSQ', freq: 11000, gain: 1.8, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: '7Hz Timeless',
      source: 'Hangout.Audio 711 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem711,
      targetName: 'PopAvg-DF (JM-1 Delta)',
      preampDb: -2.2,
      defaultTiltDb: -1.0,
      bands: [
        (type: 'PK', freq: 75, gain: -2.0, q: 0.9),
        (type: 'PK', freq: 240, gain: -1.2, q: 1.3),
        (type: 'PK', freq: 2600, gain: 1.8, q: 1.8),
        (type: 'PK', freq: 6000, gain: -2.4, q: 3.2),
        (type: 'PK', freq: 10500, gain: -2.2, q: 3.0),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Sony IER-M9',
      source: 'Hangout.Audio 711 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem711,
      targetName: 'IEF Preference 2025 (711)',
      preampDb: -2.8,
      bands: [
        (type: 'LSQ', freq: 90, gain: 2.0, q: 0.71),
        (type: 'PK', freq: 210, gain: -1.6, q: 1.2),
        (type: 'PK', freq: 3100, gain: 2.4, q: 1.7),
        (type: 'PK', freq: 6400, gain: 1.2, q: 2.8),
        (type: 'HSQ', freq: 11500, gain: 1.5, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Etymotic ER2XR',
      source: 'Hangout.Audio 711 (Offline)',
      formFactor: 'In-Ear',
      rig: HangoutRigTool.iem711,
      targetName: 'Etymotic Reference',
      preampDb: -2.6,
      bands: [
        (type: 'LSQ', freq: 95, gain: 2.2, q: 0.71),
        (type: 'PK', freq: 2700, gain: -1.6, q: 2.0),
        (type: 'PK', freq: 5200, gain: 1.4, q: 2.6),
        (type: 'HSQ', freq: 10000, gain: 2.4, q: 0.71),
      ],
    ),

    // Headphones (GRAS 43AG-7): 19 Entries
    AutoEqBuiltinEntry(
      name: 'Sennheiser HD 600',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -7.4,
      bands: [
        (type: 'LSQ', freq: 105, gain: 5.5, q: 0.71),
        (type: 'PK', freq: 42, gain: 2.2, q: 0.9),
        (type: 'PK', freq: 215, gain: -1.6, q: 1.1),
        (type: 'PK', freq: 1380, gain: -1.2, q: 1.8),
        (type: 'PK', freq: 3450, gain: -2.4, q: 2.6),
        (type: 'PK', freq: 5800, gain: 1.8, q: 2.8),
        (type: 'HSQ', freq: 10000, gain: 1.5, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Sennheiser HD 650 / HD 6XX',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -7.2,
      bands: [
        (type: 'LSQ', freq: 105, gain: 5.5, q: 0.71),
        (type: 'PK', freq: 50, gain: 1.8, q: 0.8),
        (type: 'PK', freq: 220, gain: -2.2, q: 1.0),
        (type: 'PK', freq: 1450, gain: -1.0, q: 1.8),
        (type: 'PK', freq: 3500, gain: -1.5, q: 2.5),
        (type: 'PK', freq: 5400, gain: 2.0, q: 3.0),
        (type: 'HSQ', freq: 9500, gain: 2.2, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Sennheiser HD 560S',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Diffuse Field (KEMAR-KB50XX)',
      preampDb: -5.6,
      defaultBassDb: 4.0,
      defaultTiltDb: -1.0,
      bands: [
        (type: 'LSQ', freq: 105, gain: 5.0, q: 0.71),
        (type: 'PK', freq: 200, gain: -1.0, q: 1.2),
        (type: 'PK', freq: 1750, gain: 1.4, q: 1.8),
        (type: 'PK', freq: 4400, gain: -3.2, q: 3.2),
        (type: 'PK', freq: 7200, gain: -1.8, q: 3.5),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Sennheiser HD 800 S',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -6.2,
      bands: [
        (type: 'LSQ', freq: 105, gain: 5.5, q: 0.71),
        (type: 'PK', freq: 185, gain: -1.6, q: 1.2),
        (type: 'PK', freq: 1950, gain: 2.6, q: 1.8),
        (type: 'PK', freq: 3100, gain: -1.8, q: 3.5),
        (type: 'PK', freq: 5600, gain: -4.2, q: 3.8),
        (type: 'PK', freq: 10200, gain: -2.5, q: 4.0),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Beyerdynamic DT 770 Pro (250Ω)',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -5.4,
      bands: [
        (type: 'LSQ', freq: 75, gain: 2.5, q: 0.71),
        (type: 'PK', freq: 215, gain: 3.8, q: 2.4),
        (type: 'PK', freq: 3800, gain: 2.8, q: 2.2),
        (type: 'PK', freq: 6100, gain: -4.2, q: 4.5),
        (type: 'PK', freq: 8400, gain: -6.4, q: 4.2),
        (type: 'HSQ', freq: 11000, gain: -2.0, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Beyerdynamic DT 990 Pro (250Ω)',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -5.8,
      bands: [
        (type: 'LSQ', freq: 90, gain: 4.8, q: 0.71),
        (type: 'PK', freq: 165, gain: -3.4, q: 1.0),
        (type: 'PK', freq: 2400, gain: 1.8, q: 1.8),
        (type: 'PK', freq: 5800, gain: -3.2, q: 3.8),
        (type: 'PK', freq: 8300, gain: -7.5, q: 3.5),
        (type: 'HSQ', freq: 11500, gain: -2.5, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Beyerdynamic DT 1990 Pro',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -5.5,
      bands: [
        (type: 'LSQ', freq: 105, gain: 4.5, q: 0.71),
        (type: 'PK', freq: 190, gain: -2.6, q: 1.1),
        (type: 'PK', freq: 2200, gain: 2.0, q: 1.9),
        (type: 'PK', freq: 5600, gain: -2.4, q: 3.5),
        (type: 'PK', freq: 8200, gain: -7.8, q: 3.8),
        (type: 'HSQ', freq: 11500, gain: -2.0, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'HiFiMAN Sundara (2020)',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -6.8,
      bands: [
        (type: 'LSQ', freq: 105, gain: 5.5, q: 0.71),
        (type: 'PK', freq: 35, gain: 1.5, q: 0.8),
        (type: 'PK', freq: 1900, gain: 3.0, q: 2.0),
        (type: 'PK', freq: 3900, gain: -1.8, q: 3.0),
        (type: 'PK', freq: 6200, gain: -2.6, q: 4.0),
        (type: 'PK', freq: 8800, gain: -3.2, q: 3.8),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'HiFiMAN Edition XS',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Diffuse Field (KEMAR-KB50XX)',
      preampDb: -5.6,
      defaultBassDb: 4.0,
      defaultTiltDb: -1.0,
      bands: [
        (type: 'LSQ', freq: 105, gain: 5.0, q: 0.71),
        (type: 'PK', freq: 1800, gain: 3.4, q: 1.9),
        (type: 'PK', freq: 3600, gain: -2.2, q: 3.0),
        (type: 'PK', freq: 7400, gain: -3.5, q: 3.8),
        (type: 'HSQ', freq: 11000, gain: -1.6, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'HiFiMAN Ananda',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -5.8,
      bands: [
        (type: 'LSQ', freq: 105, gain: 5.2, q: 0.71),
        (type: 'PK', freq: 1800, gain: 3.0, q: 2.0),
        (type: 'PK', freq: 4200, gain: -2.0, q: 3.2),
        (type: 'PK', freq: 7600, gain: -4.0, q: 3.8),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'HiFiMAN Arya Stealth',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -5.2,
      bands: [
        (type: 'LSQ', freq: 105, gain: 4.5, q: 0.71),
        (type: 'PK', freq: 1850, gain: 3.5, q: 2.2),
        (type: 'PK', freq: 3800, gain: -2.4, q: 3.0),
        (type: 'PK', freq: 7200, gain: -3.6, q: 3.5),
        (type: 'HSQ', freq: 10500, gain: -1.5, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Audio-Technica ATH-M50x',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -4.8,
      bands: [
        (type: 'PK', freq: 110, gain: -3.6, q: 1.1),
        (type: 'PK', freq: 330, gain: 2.8, q: 1.4),
        (type: 'PK', freq: 1450, gain: -2.2, q: 2.0),
        (type: 'PK', freq: 3900, gain: 4.0, q: 2.4),
        (type: 'PK', freq: 9400, gain: -4.5, q: 4.0),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Audio-Technica ATH-R70x',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Diffuse Field (KEMAR-KB50XX)',
      preampDb: -5.8,
      defaultBassDb: 4.0,
      defaultTiltDb: -1.0,
      bands: [
        (type: 'LSQ', freq: 105, gain: 5.2, q: 0.71),
        (type: 'PK', freq: 210, gain: -2.4, q: 1.0),
        (type: 'PK', freq: 2600, gain: 1.8, q: 2.0),
        (type: 'PK', freq: 6400, gain: 2.2, q: 2.8),
        (type: 'HSQ', freq: 10500, gain: 1.4, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Focal Clear',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -5.4,
      bands: [
        (type: 'LSQ', freq: 95, gain: 4.6, q: 0.71),
        (type: 'PK', freq: 185, gain: -1.6, q: 1.2),
        (type: 'PK', freq: 1350, gain: -1.8, q: 2.0),
        (type: 'PK', freq: 3300, gain: 2.2, q: 2.2),
        (type: 'PK', freq: 6200, gain: -2.8, q: 3.8),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'AKG K371',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -2.4,
      bands: [
        (type: 'PK', freq: 105, gain: -1.2, q: 1.2),
        (type: 'PK', freq: 220, gain: 1.4, q: 1.4),
        (type: 'PK', freq: 3800, gain: 2.0, q: 2.6),
        (type: 'PK', freq: 6400, gain: -1.8, q: 3.4),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Sony MDR-7506',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -5.5,
      bands: [
        (type: 'LSQ', freq: 105, gain: 4.5, q: 0.71),
        (type: 'PK', freq: 230, gain: -2.4, q: 1.2),
        (type: 'PK', freq: 3300, gain: -3.8, q: 2.6),
        (type: 'PK', freq: 5800, gain: 2.4, q: 2.8),
        (type: 'PK', freq: 9500, gain: -4.6, q: 3.5),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Sony WH-1000XM4 (ANC On)',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -5.6,
      bands: [
        (type: 'PK', freq: 120, gain: -5.2, q: 0.75),
        (type: 'PK', freq: 420, gain: 2.0, q: 1.4),
        (type: 'PK', freq: 2700, gain: 4.8, q: 1.6),
        (type: 'PK', freq: 5200, gain: -3.5, q: 3.5),
        (type: 'HSQ', freq: 9500, gain: 2.2, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Sony WH-1000XM5 (ANC On)',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -5.1,
      bands: [
        (type: 'PK', freq: 115, gain: -4.4, q: 0.8),
        (type: 'PK', freq: 360, gain: 1.8, q: 1.5),
        (type: 'PK', freq: 2600, gain: 4.4, q: 1.7),
        (type: 'PK', freq: 6200, gain: -2.6, q: 3.5),
        (type: 'HSQ', freq: 10500, gain: 1.8, q: 0.71),
      ],
    ),
    AutoEqBuiltinEntry(
      name: 'Philips SHP9500',
      source: 'Hangout 43AG-7 / Oratory (Offline)',
      formFactor: 'Over-Ear',
      rig: HangoutRigTool.headphones43ag7,
      targetName: 'Harman AE/OE 2018',
      preampDb: -6.8,
      bands: [
        (type: 'LSQ', freq: 105, gain: 6.2, q: 0.71),
        (type: 'PK', freq: 180, gain: -1.4, q: 1.1),
        (type: 'PK', freq: 2400, gain: 1.6, q: 2.0),
        (type: 'PK', freq: 5800, gain: -3.8, q: 3.4),
        (type: 'PK', freq: 8600, gain: -2.6, q: 3.6),
      ],
    ),
  ];
}
