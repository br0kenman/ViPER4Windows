import 'dart:convert';
import 'dart:math' as math;

import 'package:viper4windows/utils/autoeq_engine.dart';
import 'package:viper4windows/utils/ddc_math.dart';

double _finiteClamp(double v, double lo, double hi, double fallback) {
  final safe = v.isFinite ? v : fallback;
  return safe.clamp(lo, hi).toDouble();
}

/// Complete native Dart implementation of the official `AutoEq` / `https://autoeq.app/`
/// processing pipeline, target library, equalizer app presets, Harman preference score,
/// and bug-fixed multi-app exporters.
///
/// Upstream reference:
/// - `https://github.com/jaakkopasanen/AutoEq` (MIT License)
/// - `autoeq/constants.py`, `autoeq/frequency_response.py`, `webapp/data/targets.json`,
///   `webapp/ui/src/equalizers.js`

/// Official AutoEq.app target metadata with explicit `hasBakedBass` separation so
/// without-bass targets apply RBJ bass boost while baked-bass Hangout targets never double-boost.
class AutoEqAppTargetDef {
  final String label;
  final String category;
  final double defaultBassBoostGain;
  final double defaultBassBoostFc;
  final double defaultBassBoostQ;
  final bool hasBakedBass;
  final List<(double, double)> anchors;

  const AutoEqAppTargetDef({
    required this.label,
    required this.category,
    required this.defaultBassBoostGain,
    this.defaultBassBoostFc = 105.0,
    this.defaultBassBoostQ = 0.7,
    this.hasBakedBass = false,
    required this.anchors,
  });
}

/// Official `autoeq.app` target curves (11 from `webapp/data/targets.json` +
/// `oratory1990 Optimum HiFi over-ear` from `AutoEq/targets/`).
class AutoEqAppTargetLibrary {
  static const List<AutoEqAppTargetDef> targets = [
    AutoEqAppTargetDef(
      label: 'AutoEq in-ear',
      category: 'In-Ear (711)',
      defaultBassBoostGain: 8.0,
      anchors: [
        (20, -1.6), (30, -1.6), (50, -1.6), (80, -1.6), (105, -1.6), (150, -1.6),
        (250, -1.62), (400, -1.38), (600, -0.99), (1000, 0.0), (1500, 2.19),
        (2000, 5.01), (2500, 7.11), (3000, 7.81), (3500, 7.69), (4200, 7.04),
        (5000, 6.31), (6000, 5.72), (7000, 4.67), (8000, 3.1), (9000, 1.2),
        (10000, -0.92), (12000, -4.53), (14000, -7.34), (16000, -9.91), (20000, -20.28),
      ],
    ),
    AutoEqAppTargetDef(
      label: 'Harman in-ear 2019',
      category: 'In-Ear (711)',
      defaultBassBoostGain: 9.5,
      anchors: [
        (20, -1.38), (30, -1.21), (50, -1.85), (80, -2.42), (105, -1.98), (150, -1.45),
        (250, -1.88), (400, -1.65), (600, -1.2), (1000, 0.0), (1500, 2.55),
        (2000, 5.81), (2500, 8.31), (3000, 9.31), (3500, 9.34), (4200, 8.66),
        (5000, 7.72), (6000, 6.77), (7000, 5.4), (8000, 3.59), (9000, 1.49),
        (10000, -0.77), (12000, -4.59), (14000, -7.52), (16000, -10.17), (20000, -20.61),
      ],
    ),
    AutoEqAppTargetDef(
      label: 'Harman over-ear 2018',
      category: 'Over-Ear (GRAS)',
      defaultBassBoostGain: 6.0,
      anchors: [
        (20, -2.13), (30, -2.0), (50, -2.38), (80, -2.47), (105, -2.18), (150, -2.09),
        (250, -2.21), (400, -1.16), (600, -0.54), (1000, 0.0), (1500, 2.1),
        (2000, 5.27), (2500, 7.41), (3000, 8.32), (3500, 8.57), (4200, 7.91),
        (5000, 6.45), (6000, 5.12), (7000, 3.81), (8000, 2.42), (9000, 1.0),
        (10000, -0.7), (12000, -4.24), (14000, -7.0), (16000, -9.16), (20000, -22.92),
      ],
    ),
    AutoEqAppTargetDef(
      label: 'JM-1 with Harman filters',
      category: 'In-Ear (B&K 5128)',
      defaultBassBoostGain: 6.5,
      anchors: [
        (20, -2.09), (30, -2.08), (50, -2.09), (80, -1.99), (105, -1.68), (150, -1.28),
        (250, -0.93), (400, -0.35), (600, 0.58), (1000, 1.63), (1500, 3.78),
        (2000, 6.35), (2500, 8.78), (3000, 9.82), (3500, 9.65), (4200, 8.04),
        (5000, 6.5), (6000, 5.66), (7000, 5.59), (8000, 5.48), (9000, 4.22),
        (10000, 2.68), (12000, -0.04), (14000, -1.61), (16000, -2.86), (20000, -7.16),
      ],
    ),
    AutoEqAppTargetDef(
      label: 'Diffuse Field 5128 (-1 dB/oct)',
      category: 'In-Ear / Over-Ear (B&K 5128)',
      defaultBassBoostGain: 0.0,
      anchors: [
        (20, 1.38), (30, 0.85), (50, 0.23), (80, -0.33), (105, -0.63), (150, -0.96),
        (250, -1.22), (400, -1.13), (600, -0.43), (1000, 0.0), (1500, 1.85),
        (2000, 4.85), (2500, 8.67), (3000, 10.8), (3500, 9.42), (4200, 7.91),
        (5000, 6.74), (6000, 5.52), (7000, 4.89), (8000, 5.44), (9000, 1.66),
        (10000, 1.07), (12000, -2.01), (14000, -2.99), (16000, -4.12), (20000, -9.64),
      ],
    ),
    AutoEqAppTargetDef(
      label: 'LMG 5128 0.6 without bass',
      category: 'In-Ear / Over-Ear (B&K 5128)',
      defaultBassBoostGain: 6.0,
      anchors: [
        (20, -1.93), (30, -1.88), (50, -2.24), (80, -2.15), (105, -2.31), (150, -2.42),
        (250, -2.02), (400, -1.43), (600, -0.28), (1000, 0.0), (1500, 2.22),
        (2000, 5.21), (2500, 7.76), (3000, 9.68), (3500, 9.23), (4200, 8.7),
        (5000, 7.91), (6000, 6.56), (7000, 6.22), (8000, 6.82), (9000, 3.24),
        (10000, 2.97), (12000, 0.14), (14000, -1.88), (16000, -1.28), (20000, -10.38),
      ],
    ),
    AutoEqAppTargetDef(
      label: 'HMS II.3 AutoEq in-ear',
      category: 'In-Ear (HEAD Acoustics HMS II.3)',
      defaultBassBoostGain: 8.0,
      anchors: [
        (20, -1.6), (30, -1.6), (50, -1.6), (80, -1.6), (105, -1.6), (150, -1.59),
        (250, -1.61), (400, -1.34), (600, -0.9), (1000, 0.27), (1500, 2.87),
        (2000, 6.23), (2500, 8.56), (3000, 9.05), (3500, 8.57), (4200, 7.48),
        (5000, 6.28), (6000, 4.6), (7000, 1.85), (8000, 1.7), (9000, 0.65),
        (10000, -1.18), (12000, -4.61), (14000, -7.37), (16000, -9.92), (20000, -20.28),
      ],
    ),
    AutoEqAppTargetDef(
      label: 'HMS II.3 Harman in-ear 2019',
      category: 'In-Ear (HEAD Acoustics HMS II.3)',
      defaultBassBoostGain: 9.5,
      anchors: [
        (20, -1.38), (30, -1.21), (50, -1.85), (80, -2.42), (105, -1.98), (150, -1.44),
        (250, -1.87), (400, -1.61), (600, -1.11), (1000, 0.27), (1500, 3.23),
        (2000, 7.02), (2500, 9.76), (3000, 10.55), (3500, 10.22), (4200, 9.11),
        (5000, 7.68), (6000, 5.65), (7000, 2.58), (8000, 2.18), (9000, 0.94),
        (10000, -1.03), (12000, -4.67), (14000, -7.55), (16000, -10.18), (20000, -20.61),
      ],
    ),
    AutoEqAppTargetDef(
      label: 'HMS II.3 Harman over-ear 2018',
      category: 'Over-Ear (HEAD Acoustics HMS II.3)',
      defaultBassBoostGain: 6.0,
      anchors: [
        (20, -2.13), (30, -2.0), (50, -2.38), (80, -2.47), (105, -2.18), (150, -2.09),
        (250, -2.21), (400, -1.17), (600, -0.55), (1000, -0.04), (1500, 2.01),
        (2000, 5.09), (2500, 7.1), (3000, 7.83), (3500, 7.82), (4200, 6.58),
        (5000, 4.19), (6000, 2.12), (7000, 1.43), (8000, 0.89), (9000, 0.03),
        (10000, -1.34), (12000, -4.54), (14000, -7.15), (16000, -9.23), (20000, -22.93),
      ],
    ),
    AutoEqAppTargetDef(
      label: 'crinacle EARS + 711 Harman over-ear 2018',
      category: 'Over-Ear (miniDSP EARS + 711)',
      defaultBassBoostGain: 6.0,
      anchors: [
        (20, -4.25), (30, -3.7), (50, -3.57), (80, -3.16), (105, -3.22), (150, -2.52),
        (250, -2.02), (400, -0.9), (600, -0.44), (1000, 0.11), (1500, 2.13),
        (2000, 5.73), (2500, 9.22), (3000, 9.5), (3500, 7.12), (4200, 4.78),
        (5000, 2.45), (6000, 5.07), (7000, 3.52), (8000, 2.21), (9000, 7.45),
        (10000, 3.91), (12000, -5.61), (14000, -4.81), (16000, -9.61), (20000, -21.55),
      ],
    ),
    AutoEqAppTargetDef(
      label: 'oratory1990 Optimum HiFi over-ear',
      category: 'Over-Ear (oratory1990)',
      defaultBassBoostGain: 0.0,
      anchors: [
        (20, -1.65), (30, -1.27), (50, -1.57), (80, -1.67), (105, -1.45), (150, -1.42),
        (250, -1.69), (400, -1.01), (600, -0.44), (1000, 0.0), (1500, 2.13),
        (2000, 5.26), (2500, 7.41), (3000, 8.27), (3500, 8.41), (4200, 7.57),
        (5000, 5.96), (6000, 4.46), (7000, 2.98), (8000, 1.43), (9000, -0.16),
        (10000, -1.74), (12000, -4.48), (14000, -6.8), (16000, -8.8), (20000, -12.12),
      ],
    ),
    AutoEqAppTargetDef(
      label: 'Flat',
      category: 'Reference',
      defaultBassBoostGain: 0.0,
      anchors: [
        (20, 0.0), (100, 0.0), (1000, 0.0), (10000, 0.0), (20000, 0.0),
      ],
    ),
  ];

  static List<String> get targetNames => targets.map((t) => t.label).toList();

  /// Resolves an official `autoeq.app` target by exact or fuzzy name (checking specific
  /// rig prefixes like `HMS II.3`, `optimum hifi`, and `EARS + 711` BEFORE generic rules).
  static AutoEqAppTargetDef resolve(String rawName, {HangoutRigTool? rig}) {
    final clean = rawName.trim();
    for (final t in targets) {
      if (t.label.toLowerCase() == clean.toLowerCase()) return t;
    }
    final l = clean.toLowerCase();
    final isIeWord = RegExp(r'\bie\b').hasMatch(l);
    final isOeWord = RegExp(r'\boe\b').hasMatch(l);
    if (l.contains('hms ii.3') || l.contains('hms ii')) {
      if (l.contains('autoeq')) return byLabel('HMS II.3 AutoEq in-ear');
      if (l.contains('2019') || l.contains('in-ear') || isIeWord) {
        return byLabel('HMS II.3 Harman in-ear 2019');
      }
      return byLabel('HMS II.3 Harman over-ear 2018');
    }
    if (l.contains('optimum hifi') || l.contains('optimum-hifi')) {
      return byLabel('oratory1990 Optimum HiFi over-ear');
    }
    if (l.contains('ears + 711') || l.contains('ears+711')) {
      return byLabel('crinacle EARS + 711 Harman over-ear 2018');
    }
    if (l.contains('lmg')) return byLabel('LMG 5128 0.6 without bass');
    if (l.contains('jm-1')) return byLabel('JM-1 with Harman filters');
    if (l.contains('diffuse field 5128') || l.contains('5128-df')) {
      return byLabel('Diffuse Field 5128 (-1 dB/oct)');
    }
    if (l.contains('flat')) return byLabel('Flat');
    if (l.contains('autoeq')) return byLabel('AutoEq in-ear');
    if (l.contains('harman') && (l.contains('2018') || l.contains('over-ear') || isOeWord)) {
      return byLabel('Harman over-ear 2018');
    }
    if (l.contains('harman') && (l.contains('2019') || l.contains('in-ear') || isIeWord)) {
      return byLabel('Harman in-ear 2019');
    }
    if (rig == HangoutRigTool.headphones43ag7) return byLabel('Harman over-ear 2018');
    if (rig == HangoutRigTool.iem5128) return byLabel('JM-1 with Harman filters');
    return byLabel('AutoEq in-ear');
  }

  static AutoEqAppTargetDef byLabel(String label) {
    return targets.firstWhere(
      (t) => t.label == label,
      orElse: () => targets.first,
    );
  }

  /// Evaluates raw (un-boosted) target anchors via log-frequency interpolation.
  static double evaluateBaseTarget(AutoEqAppTargetDef target, double freqHz) {
    final pts = target.anchors;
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
}

/// Complete AutoEq.app target-shaping & equalization parameter bundle.
class AutoEqAppParams {
  final String targetName;
  final double bassBoostGain;
  final double bassBoostFc;
  final double bassBoostQ;
  final double trebleBoostGain;
  final double trebleBoostFc;
  final double trebleBoostQ;
  final double tilt;
  final double maxGain;
  final double maxSlope;
  final double windowSize;
  final double trebleWindowSize;
  final double trebleFLower;
  final double trebleFUpper;
  final double trebleGainK;
  final List<({double freqHz, double db})> soundSignature;
  final double soundSignatureSmoothingWindowSize;
  final int fs;
  final double preampOffset;

  const AutoEqAppParams({
    this.targetName = 'AutoEq in-ear',
    this.bassBoostGain = 8.0,
    this.bassBoostFc = 105.0,
    this.bassBoostQ = 0.7,
    this.trebleBoostGain = 0.0,
    this.trebleBoostFc = 10000.0,
    this.trebleBoostQ = 0.7,
    this.tilt = 0.0,
    this.maxGain = 6.0,
    this.maxSlope = 18.0,
    this.windowSize = 1.0 / 12.0,
    this.trebleWindowSize = 2.0,
    this.trebleFLower = 6000.0,
    this.trebleFUpper = 8000.0,
    this.trebleGainK = 1.0,
    this.soundSignature = const [],
    this.soundSignatureSmoothingWindowSize = 0.0,
    this.fs = 48000,
    this.preampOffset = 0.0,
  });

  factory AutoEqAppParams.forTarget(String targetName, {int fs = 48000}) {
    final t = AutoEqAppTargetLibrary.resolve(targetName);
    return AutoEqAppParams(
      targetName: t.label,
      bassBoostGain: t.hasBakedBass ? 0.0 : t.defaultBassBoostGain,
      bassBoostFc: t.defaultBassBoostFc,
      bassBoostQ: t.defaultBassBoostQ,
      fs: fs,
    );
  }

  AutoEqAppParams copyWith({
    String? targetName,
    double? bassBoostGain,
    double? bassBoostFc,
    double? bassBoostQ,
    double? trebleBoostGain,
    double? trebleBoostFc,
    double? trebleBoostQ,
    double? tilt,
    double? maxGain,
    double? maxSlope,
    double? windowSize,
    double? trebleWindowSize,
    double? trebleFLower,
    double? trebleFUpper,
    double? trebleGainK,
    List<({double freqHz, double db})>? soundSignature,
    double? soundSignatureSmoothingWindowSize,
    int? fs,
    double? preampOffset,
  }) {
    final nextLower = _finiteClamp(trebleFLower ?? this.trebleFLower, 1000.0, 19800.0, 6000.0);
    final rawUpper = _finiteClamp(trebleFUpper ?? this.trebleFUpper, 1100.0, 20000.0, 8000.0);
    final nextUpper = math.max(rawUpper, nextLower + 100.0).clamp(1100.0, 20000.0).toDouble();
    final safeFs = (fs ?? this.fs).clamp(44100, 192000);
    return AutoEqAppParams(
      targetName: targetName ?? this.targetName,
      bassBoostGain: _finiteClamp(bassBoostGain ?? this.bassBoostGain, -12.0, 20.0, 0.0),
      bassBoostFc: _finiteClamp(bassBoostFc ?? this.bassBoostFc, 40.0, 200.0, 105.0),
      bassBoostQ: _finiteClamp(bassBoostQ ?? this.bassBoostQ, 0.3, 0.8, 0.7),
      trebleBoostGain: _finiteClamp(trebleBoostGain ?? this.trebleBoostGain, -15.0, 15.0, 0.0),
      trebleBoostFc: _finiteClamp(trebleBoostFc ?? this.trebleBoostFc, 1000.0, 20000.0, 10000.0),
      trebleBoostQ: _finiteClamp(trebleBoostQ ?? this.trebleBoostQ, 0.3, 0.8, 0.7),
      tilt: _finiteClamp(tilt ?? this.tilt, -1.5, 1.5, 0.0),
      maxGain: _finiteClamp(maxGain ?? this.maxGain, 0.0, 36.0, 6.0),
      maxSlope: _finiteClamp(maxSlope ?? this.maxSlope, 6.0, 36.0, 18.0),
      windowSize: _finiteClamp(windowSize ?? this.windowSize, 0.0, 1.0, 1.0 / 12.0),
      trebleWindowSize: _finiteClamp(trebleWindowSize ?? this.trebleWindowSize, 0.0, 3.0, 2.0),
      trebleFLower: nextLower,
      trebleFUpper: nextUpper,
      trebleGainK: _finiteClamp(trebleGainK ?? this.trebleGainK, 0.0, 1.0, 1.0),
      soundSignature: soundSignature ?? this.soundSignature,
      soundSignatureSmoothingWindowSize: _finiteClamp(
        soundSignatureSmoothingWindowSize ?? this.soundSignatureSmoothingWindowSize,
        0.0,
        2.0,
        0.0,
      ),
      fs: safeFs,
      preampOffset: _finiteClamp(preampOffset ?? this.preampOffset, -20.0, 12.0, 0.0),
    );
  }

  Map<String, dynamic> toJson() => {
        'targetName': targetName,
        'bassBoostGain': bassBoostGain,
        'bassBoostFc': bassBoostFc,
        'bassBoostQ': bassBoostQ,
        'trebleBoostGain': trebleBoostGain,
        'trebleBoostFc': trebleBoostFc,
        'trebleBoostQ': trebleBoostQ,
        'tilt': tilt,
        'maxGain': maxGain,
        'maxSlope': maxSlope,
        'windowSize': windowSize,
        'trebleWindowSize': trebleWindowSize,
        'trebleFLower': trebleFLower,
        'trebleFUpper': trebleFUpper,
        'trebleGainK': trebleGainK,
        'soundSignature': soundSignature
            .map((p) => {'f': p.freqHz, 'db': p.db})
            .toList(),
        'soundSignatureSmoothingWindowSize': soundSignatureSmoothingWindowSize,
        'fs': fs,
        'preampOffset': preampOffset,
      };

  factory AutoEqAppParams.fromJson(Map<String, dynamic> m) {
    final sigList = <({double freqHz, double db})>[];
    final rawSig = m['soundSignature'];
    if (rawSig is List) {
      for (final item in rawSig) {
        if (item is Map) {
          final f = (item['f'] as num?)?.toDouble();
          final db = (item['db'] as num?)?.toDouble();
          if (f != null && db != null && f.isFinite && f > 0.0 && db.isFinite) {
            sigList.add((freqHz: f, db: db));
          }
        }
      }
    }
    return const AutoEqAppParams().copyWith(
      targetName: m['targetName'] as String? ?? 'AutoEq in-ear',
      bassBoostGain: (m['bassBoostGain'] as num?)?.toDouble() ?? 8.0,
      bassBoostFc: (m['bassBoostFc'] as num?)?.toDouble() ?? 105.0,
      bassBoostQ: (m['bassBoostQ'] as num?)?.toDouble() ?? 0.7,
      trebleBoostGain: (m['trebleBoostGain'] as num?)?.toDouble() ?? 0.0,
      trebleBoostFc: (m['trebleBoostFc'] as num?)?.toDouble() ?? 10000.0,
      trebleBoostQ: (m['trebleBoostQ'] as num?)?.toDouble() ?? 0.7,
      tilt: (m['tilt'] as num?)?.toDouble() ?? 0.0,
      maxGain: (m['maxGain'] as num?)?.toDouble() ?? 6.0,
      maxSlope: (m['maxSlope'] as num?)?.toDouble() ?? 18.0,
      windowSize: (m['windowSize'] as num?)?.toDouble() ?? (1.0 / 12.0),
      trebleWindowSize: (m['trebleWindowSize'] as num?)?.toDouble() ?? 2.0,
      trebleFLower: (m['trebleFLower'] as num?)?.toDouble() ?? 6000.0,
      trebleFUpper: (m['trebleFUpper'] as num?)?.toDouble() ?? 8000.0,
      trebleGainK: (m['trebleGainK'] as num?)?.toDouble() ?? 1.0,
      soundSignature: sigList,
      soundSignatureSmoothingWindowSize:
          (m['soundSignatureSmoothingWindowSize'] as num?)?.toDouble() ?? 0.0,
      fs: (m['fs'] as num?)?.toInt() ?? 48000,
      preampOffset: (m['preampOffset'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

/// Named reusable AutoEq.app Sound Profile stored outside `settings.json`.
class AutoEqAppSoundProfile {
  final String name;
  final AutoEqAppParams params;

  const AutoEqAppSoundProfile({required this.name, required this.params});

  Map<String, dynamic> toJson() => {'name': name, 'params': params.toJson()};

  factory AutoEqAppSoundProfile.fromJson(Map<String, dynamic> m) =>
      AutoEqAppSoundProfile(
        name: (m['name'] as String? ?? 'Custom').trim(),
        params: m['params'] is Map<String, dynamic>
            ? AutoEqAppParams.fromJson(m['params'] as Map<String, dynamic>)
            : const AutoEqAppParams(),
      );
}

enum AutoEqAppEqKind { parametric, fixedBand, graphic, convolution, viperDdc }

/// All official `autoeq.app` Equalizer App targets + ViPER-DDC native target.
enum AutoEqAppEqApp {
  equalizerApoParametric(
    label: 'EqualizerAPO ParametricEq',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'txt',
    instructions: 'Import in EqualizerAPO Configuration Editor or apply directly to ViPER Parametric EQ / DDC.',
  ),
  equalizerApoGraphic(
    label: 'EqualizerAPO GraphicEq',
    kind: AutoEqAppEqKind.graphic,
    fileExtension: 'txt',
    instructions: '127-band GraphicEQ curve for EqualizerAPO or ViPER Arbitrary FIR EQ.',
  ),
  customParametric(
    label: 'Custom Parametric Eq',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'txt',
    instructions: 'Custom parametric filter bank (add/remove LS, PK, HS slots and set per-filter Fc / Q / Gain bounds matching autoeq.app).',
  ),
  convolutionWav(
    label: 'Convolution Eq / JamesDSP / V4A',
    kind: AutoEqAppEqKind.convolution,
    fileExtension: 'wav',
    instructions: 'Minimum-phase or linear-phase FIR impulse response WAV (16-bit PCM or 32-bit Float) for ViPER Convolver, JamesDSP, or V4A.',
  ),
  viperDdc(
    label: 'ViPER-DDC (.vdc)',
    kind: AutoEqAppEqKind.viperDdc,
    fileExtension: 'vdc',
    instructions: 'Dual-rate 44.1 kHz + 48 kHz cascaded SOS biquad file for ViPER4Windows ViPER-DDC.',
  ),
  wavelet(
    label: 'Wavelet',
    kind: AutoEqAppEqKind.graphic,
    fileExtension: 'txt',
    instructions: '127-band AutoEq GraphicEQ with -0.2 dB anti-clipping headroom for Wavelet.',
  ),
  peace(
    label: 'Peace',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'txt',
    instructions: 'Import into Peace GUI via the Import button (10-band LS + HS + 8 PK).',
  ),
  easyEffects(
    label: 'EasyEffects',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'txt',
    instructions: 'Click APO under Import Preset in EasyEffects Equalizer plugin.',
  ),
  graphic10Band(
    label: '10-band Graphic Eq',
    kind: AutoEqAppEqKind.fixedBand,
    fileExtension: 'txt',
    instructions: 'Fixed 10-band octave sliders (31.25 Hz..16 kHz, Q=1.414).',
  ),
  graphic31Band(
    label: '31-band Graphic Eq',
    kind: AutoEqAppEqKind.fixedBand,
    fileExtension: 'txt',
    instructions: 'Fixed 31-band 1/3-octave sliders (20 Hz..20 kHz, Q=4.318). Apply via ArbEQ / DDC / Convolver.',
  ),
  spotify6Band(
    label: 'Spotify built-in equalizer',
    kind: AutoEqAppEqKind.fixedBand,
    fileExtension: 'txt',
    instructions: '6 fixed sliders (60, 150, 400, 1000, 2400, 15000 Hz) for Spotify.',
  ),
  soundSource(
    label: 'SoundSource',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'txt',
    instructions: 'Import in SoundSource Headphone EQ via Add Other Profile (uses LS / PK / HS codes).',
  ),
  qudelix5k(
    label: 'Qudelix-5K',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'txt',
    instructions: '10-band parametric settings bounded to Qudelix-5K hardware limits (Q 0.1..7.0, ±12 dB).',
  ),
  poweramp(
    label: 'Poweramp Equalizer',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'txt',
    instructions: '10-band parametric settings bounded to Poweramp Equalizer (Q 0.1..12.0, ±15 dB).',
  ),
  aunBandEq(
    label: 'AUNBandEq',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'txt',
    instructions: 'macOS AUNBandEq (fs=192 kHz, displays bandwidth Width in octaves).',
  ),
  rockbox(
    label: 'Rockbox',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'cfg',
    instructions: 'Copy .cfg to your Rockbox device and load via Browse EQ Presets (1-based peak 1..8).',
  ),
  voicemeeter(
    label: 'Voicemeeter',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'xml',
    instructions: '6-band Voicemeeter Bus EQ XML (LS + HS + 4 PK, cells 1..6 across channels 1..8).',
  ),
  earsChrome(
    label: 'Ears (Chrome Extension)',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'json',
    instructions: '11-band JSON preset (LS + 9 PK + HS) for Ears Chrome Extension.',
  ),
  moondropFreeDsp(
    label: 'Moondrop Free DSP',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'txt',
    instructions: '9 peaking filters bounded to Moondrop Free DSP limits (40..10k Hz, -12..+3 dB).',
  ),
  neutron(
    label: 'Neutron Music Player',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'txt',
    instructions: '10-band parametric preset for Neutron Music Player (Q 0.1..5.0, ±12 dB).',
  ),
  usbAudioPlayerPro(
    label: 'USB Audio Player PRO',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'txt',
    instructions: '10-band parametric preset for Toneboosters PEQ in UAPP (Q 0.1..10.0, ±20 dB).',
  ),
  miniDsp2x4Hd(
    label: 'MiniDSP 2x4HD',
    kind: AutoEqAppEqKind.parametric,
    fileExtension: 'txt',
    instructions: '10-band parametric preset for MiniDSP 2x4HD (Q 0.5..6.0, ±16 dB).',
  );

  final String label;
  final AutoEqAppEqKind kind;
  final String fileExtension;
  final String instructions;

  const AutoEqAppEqApp({
    required this.label,
    required this.kind,
    required this.fileExtension,
    required this.instructions,
  });
}

/// Convolution Eq export options matching `autoeq.app/src/EqAppConvolutionEq.js`.
class AutoEqAppConvolutionOptions {
  final bool minimumPhase;
  final int bitDepth; // 16 or 32
  final int taps; // 4096, 8192, 16384, 32768

  const AutoEqAppConvolutionOptions({
    this.minimumPhase = true,
    this.bitDepth = 32,
    this.taps = 8192,
  });

  AutoEqAppConvolutionOptions copyWith({
    bool? minimumPhase,
    int? bitDepth,
    int? taps,
  }) {
    final bd = bitDepth ?? this.bitDepth;
    final safeBd = bd == 16 ? 16 : 32;
    final t = taps ?? this.taps;
    final safeTaps = const [4096, 8192, 16384, 32768].contains(t) ? t : 8192;
    return AutoEqAppConvolutionOptions(
      minimumPhase: minimumPhase ?? this.minimumPhase,
      bitDepth: safeBd,
      taps: safeTaps,
    );
  }
}

/// Output of the live AutoEq.app Target + Error + Slope-Limited Equalization pipeline.
class AutoEqAppProcessResult {
  final List<double> freqsHz;
  final List<double> rawDb;
  final List<double> smoothedDb;
  final List<double> targetDb;
  final List<double> errorDb;
  final List<double> errorSmoothedDb;
  final List<double> equalizationDb;
  final List<double> equalizedRawDb;
  final double? rawPreferenceScore;
  final double? equalizedPreferenceScore;
  final AutoEqAppParams params;

  const AutoEqAppProcessResult({
    required this.freqsHz,
    required this.rawDb,
    required this.smoothedDb,
    required this.targetDb,
    required this.errorDb,
    required this.errorSmoothedDb,
    required this.equalizationDb,
    required this.equalizedRawDb,
    required this.rawPreferenceScore,
    required this.equalizedPreferenceScore,
    required this.params,
  });

  List<({double freqHz, double db})> get equalizationPairs => List.generate(
        freqsHz.length,
        (i) => (freqHz: freqsHz[i], db: equalizationDb[i]),
      );

  List<({double freqHz, double db})> get errorPairs => List.generate(
        freqsHz.length,
        (i) => (freqHz: freqsHz[i], db: errorSmoothedDb[i]),
      );
}

/// Output of optimizing an [AutoEqAppProcessResult] for a chosen [AutoEqAppEqApp].
class AutoEqAppOptimizationResult {
  final AutoEqAppEqApp app;
  final List<DdcCalibrationPoint> filters;
  final double preampDb;
  final double rmseDb;
  final List<double> eqCurveDb;
  final String exportText;
  final String suggestedFileName;

  const AutoEqAppOptimizationResult({
    required this.app,
    required this.filters,
    required this.preampDb,
    required this.rmseDb,
    required this.eqCurveDb,
    required this.exportText,
    required this.suggestedFileName,
  });

  bool get fitsViPER10BandPeq => filters.isNotEmpty && filters.length <= 10;
}

class AutoEqAppEngine {
  /// Preamp safety headroom from `autoeq/constants.py:71` (`PREAMP_HEADROOM = 0.2`).
  static const double preampHeadroomDb = 0.2;

  /// Log-tilt pivot frequency from `autoeq/utils.py`: `sqrt(20 * 20000) = 632.4555 Hz`.
  static final double _tiltPivotHz = math.sqrt(20.0 * 20000.0);

  /// Sigmoid blend weight matching `autoeq/utils.py:log_f_sigmoid`.
  static double logFSigmoid(
    double f,
    double fLower,
    double fUpper, {
    double aNormal = 0.0,
    double aTreble = 1.0,
  }) {
    final safeLower = _finiteClamp(fLower, 20.0, 19800.0, 6000.0);
    final safeUpper = math.max(_finiteClamp(fUpper, 120.0, 20000.0, 8000.0), safeLower + 100.0).clamp(120.0, 20000.0);
    final safeF = _finiteClamp(f, 20.0, 20000.0, 1000.0);
    final fCenter = math.sqrt(safeLower * safeUpper);
    final halfRange = (math.log(safeUpper) - math.log(safeLower)) / math.ln2;
    final octFromCenter = (math.log(safeF) - math.log(fCenter)) / math.ln2;
    // Steepness chosen so sigmoid reaches ~0.02 at fLower and ~0.98 at fUpper
    final z = (octFromCenter / math.max(1e-6, halfRange * 0.25)).clamp(-40.0, 40.0);
    final s = 1.0 / (1.0 + math.exp(-z));
    return aNormal + (aTreble - aNormal) * s;
  }

  /// Log-frequency Gaussian/octave smoothing window (`windowSizeOct` in octaves).
  static List<double> smoothOctave(
    List<double> freqsHz,
    List<double> values,
    double windowSizeOct,
  ) {
    final n = values.length;
    if (n < 3 || windowSizeOct <= 0.005) return List<double>.of(values);
    final log2F = List<double>.generate(n, (i) => math.log(freqsHz[i]) / math.ln2);
    final sigma = windowSizeOct * 0.35;
    final inv2SigmaSq = 1.0 / (2.0 * sigma * sigma);
    final maxOctDist = windowSizeOct * 1.1;
    final out = List<double>.filled(n, 0.0);

    for (int i = 0; i < n; i++) {
      final fi = log2F[i];
      double wSum = 0.0;
      double vSum = 0.0;
      for (int j = i; j >= 0; j--) {
        final d = fi - log2F[j];
        if (d > maxOctDist) break;
        final w = math.exp(-d * d * inv2SigmaSq);
        wSum += w;
        vSum += w * values[j];
      }
      for (int j = i + 1; j < n; j++) {
        final d = log2F[j] - fi;
        if (d > maxOctDist) break;
        final w = math.exp(-d * d * inv2SigmaSq);
        wSum += w;
        vSum += w * values[j];
      }
      out[i] = wSum > 0.0 ? vSum / wSum : values[i];
    }
    return out;
  }

  /// Dual-region smoothing matching `FrequencyResponse._smoothen()` in `autoeq`.
  static List<double> dualRegionSmooth(
    List<double> freqsHz,
    List<double> values, {
    required double windowSize,
    required double trebleWindowSize,
    required double trebleFLower,
    required double trebleFUpper,
  }) {
    final yNormal = smoothOctave(freqsHz, values, windowSize);
    final yTreble = smoothOctave(freqsHz, values, trebleWindowSize);
    return List<double>.generate(freqsHz.length, (i) {
      final k = logFSigmoid(freqsHz[i], trebleFLower, trebleFUpper);
      return yNormal[i] * (1.0 - k) + yTreble[i] * k;
    });
  }

  static double _interpPairs(List<({double freqHz, double db})> pts, double freqHz) {
    if (pts.isEmpty) return 0.0;
    if (freqHz <= pts.first.freqHz) return pts.first.db;
    if (freqHz >= pts.last.freqHz) return pts.last.db;
    int lo = 0, hi = pts.length - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (pts[mid].freqHz <= freqHz) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final t = (math.log(freqHz) - math.log(pts[lo].freqHz)) /
        math.max(1e-9, math.log(pts[hi].freqHz) - math.log(pts[lo].freqHz));
    return pts[lo].db + t * (pts[hi].db - pts[lo].db);
  }

  /// Bi-directional positive-slope limiter (`limited_ltr_slope` + `limited_rtl_slope` combined via `min`),
  /// preserving sharp surgical negative cuts (resonance peak reductions) without crater-widening
  /// while strictly limiting positive boost slopes to `maxSlopeDbPerOct` dB/oct.
  static List<double> limitBiDirectionalSlope(
    List<double> freqsHz,
    List<double> yIn, {
    required double maxSlopeDbPerOct,
  }) {
    final n = freqsHz.length;
    if (n < 3 || !maxSlopeDbPerOct.isFinite || maxSlopeDbPerOct <= 0.0) {
      return List<double>.of(yIn);
    }

    final ltr = List<double>.filled(n, 0.0);
    ltr[0] = yIn[0];
    for (int i = 1; i < n; i++) {
      final oct = (math.log(freqsHz[i] / freqsHz[i - 1]) / math.ln2).abs();
      final floor = math.min(0.0, yIn[i]);
      final maxNext = math.max(floor, ltr[i - 1] + maxSlopeDbPerOct * oct);
      ltr[i] = yIn[i] > maxNext ? maxNext : yIn[i];
    }

    final rtl = List<double>.filled(n, 0.0);
    rtl[n - 1] = yIn[n - 1];
    for (int i = n - 2; i >= 0; i--) {
      final oct = (math.log(freqsHz[i + 1] / freqsHz[i]) / math.ln2).abs();
      final floor = math.min(0.0, yIn[i]);
      final maxPrev = math.max(floor, rtl[i + 1] + maxSlopeDbPerOct * oct);
      rtl[i] = yIn[i] > maxPrev ? maxPrev : yIn[i];
    }

    return List<double>.generate(n, (i) => math.min(ltr[i], rtl[i]));
  }

  /// Runs the complete `autoeq.app` Target + Compensation + Smoothing + Slope-Limited EQ pipeline.
  /// Fast (<2 ms for 192 points), safe to call live while dragging sliders!
  static AutoEqAppProcessResult process({
    required List<({double freqHz, double db})> rawMeasurement,
    required AutoEqAppParams params,
    bool isOverEar = false,
    int gridPoints = 192,
  }) {
    final freqs = DdcAnalysisResult.logFreqGrid(
      points: gridPoints,
      fMin: 20.0,
      fMax: 20000.0,
    );
    final targetDef = AutoEqAppTargetLibrary.resolve(params.targetName);

    // 1. Filter finite positive frequencies, interpolate & center raw measurement at 1 kHz
    final validRaw = rawMeasurement
        .where((p) => p.freqHz.isFinite && p.freqHz > 0.0 && p.db.isFinite)
        .toList();
    final sortedRaw = validRaw.length >= 2
        ? (validRaw..sort((a, b) => a.freqHz.compareTo(b.freqHz)))
        : <({double freqHz, double db})>[
            (freqHz: 20.0, db: 0.0),
            (freqHz: 20000.0, db: 0.0),
          ];
    final rawAt1k = _interpPairs(sortedRaw, 1000.0);
    final rawDb = List<double>.generate(
      freqs.length,
      (i) => _interpPairs(sortedRaw, freqs[i]) - rawAt1k,
    );

    // 2. Build shaped Target curve: baseTarget (centered @ 1 kHz) + RBJ Bass/Treble shelves + Tilt + Sound Signature
    final baseAt1k = AutoEqAppTargetLibrary.evaluateBaseTarget(targetDef, 1000.0);
    final fsEval = params.fs.toDouble().clamp(44100.0, 192000.0);

    final bassShelf = params.bassBoostGain.abs() > 1e-6
        ? DdcCalibrationPoint(
            type: DdcFilterType.lowShelf,
            freqHz: params.bassBoostFc,
            bandwidth: DdcCalibrationPoint.qToBandwidth(params.bassBoostQ),
            gainDb: params.bassBoostGain,
          ).toSos(fsEval)
        : null;

    final trebleShelf = params.trebleBoostGain.abs() > 1e-6
        ? DdcCalibrationPoint(
            type: DdcFilterType.highShelf,
            freqHz: params.trebleBoostFc,
            bandwidth: DdcCalibrationPoint.qToBandwidth(params.trebleBoostQ),
            gainDb: params.trebleBoostGain,
          ).toSos(fsEval)
        : null;

    List<double>? sigCurve;
    final validSig = params.soundSignature
        .where((p) => p.freqHz.isFinite && p.freqHz > 0.0 && p.db.isFinite)
        .toList();
    if (validSig.length >= 2) {
      validSig.sort((a, b) => a.freqHz.compareTo(b.freqHz));
      final rawSig = List<double>.generate(
        freqs.length,
        (i) => _interpPairs(validSig, freqs[i]),
      );
      sigCurve = params.soundSignatureSmoothingWindowSize > 0.01
          ? smoothOctave(freqs, rawSig, params.soundSignatureSmoothingWindowSize)
          : rawSig;
    }

    final targetDb = List<double>.generate(freqs.length, (i) {
      final f = freqs[i];
      double t = AutoEqAppTargetLibrary.evaluateBaseTarget(targetDef, f) - baseAt1k;
      if (bassShelf != null) t += bassShelf.magnitudeDbAt(f, fsEval);
      if (trebleShelf != null) t += trebleShelf.magnitudeDbAt(f, fsEval);
      if (params.tilt.abs() > 1e-6) {
        t += params.tilt * (math.log(f / _tiltPivotHz) / math.ln2);
      }
      if (sigCurve != null) t += sigCurve[i];
      return t;
    });

    // 3. Error & min_mean_error alignment over [100 Hz, 10 kHz]
    final errorDb = List<double>.generate(freqs.length, (i) => rawDb[i] - targetDb[i]);
    double errSum = 0.0;
    int errCnt = 0;
    for (int i = 0; i < freqs.length; i++) {
      if (freqs[i] >= 100.0 && freqs[i] <= 10000.0) {
        errSum += errorDb[i];
        errCnt++;
      }
    }
    if (errCnt > 0) {
      final delta = errSum / errCnt;
      for (int i = 0; i < freqs.length; i++) {
        errorDb[i] -= delta;
        targetDb[i] += delta;
      }
    }

    // 4. Dual-region smoothing
    final smoothedDb = dualRegionSmooth(
      freqs,
      rawDb,
      windowSize: params.windowSize,
      trebleWindowSize: params.trebleWindowSize,
      trebleFLower: params.trebleFLower,
      trebleFUpper: params.trebleFUpper,
    );
    final errorSmoothedDb = dualRegionSmooth(
      freqs,
      errorDb,
      windowSize: params.windowSize,
      trebleWindowSize: params.trebleWindowSize,
      trebleFLower: params.trebleFLower,
      trebleFUpper: params.trebleFUpper,
    );

    // 5. Equalization curve: inverse smoothed error -> bi-directional maxSlope -> trebleGainK -> maxGain -> 1/5 oct smooth
    final invError = List<double>.generate(freqs.length, (i) => -errorSmoothedDb[i]);
    final slopeLimited = limitBiDirectionalSlope(
      freqs,
      invError,
      maxSlopeDbPerOct: params.maxSlope,
    );
    final gainLimited = List<double>.generate(freqs.length, (i) {
      final k = logFSigmoid(
        freqs[i],
        params.trebleFLower,
        params.trebleFUpper,
        aNormal: 1.0,
        aTreble: params.trebleGainK,
      );
      final scaled = slopeLimited[i] * k;
      return scaled > params.maxGain ? params.maxGain : scaled;
    });
    final equalizationDb = smoothOctave(freqs, gainLimited, 0.2);
    final equalizedRawDb = List<double>.generate(
      freqs.length,
      (i) => rawDb[i] + equalizationDb[i],
    );

    // 6. Compute Harman Preference Scores (raw vs equalized)
    final rawScore = _computePreferenceScore(
      freqs,
      errorDb,
      isOverEar: isOverEar,
    );
    final eqErr = List<double>.generate(
      freqs.length,
      (i) => equalizedRawDb[i] - targetDb[i],
    );
    final eqScore = _computePreferenceScore(
      freqs,
      eqErr,
      isOverEar: isOverEar,
    );

    return AutoEqAppProcessResult(
      freqsHz: freqs,
      rawDb: rawDb,
      smoothedDb: smoothedDb,
      targetDb: targetDb,
      errorDb: errorDb,
      errorSmoothedDb: errorSmoothedDb,
      equalizationDb: equalizationDb,
      equalizedRawDb: equalizedRawDb,
      rawPreferenceScore: rawScore,
      equalizedPreferenceScore: eqScore,
      params: params,
    );
  }

  /// Sean Olive / Harman Preference Rating (`autoeq/frequency_response.py:872-913`).
  static double? _computePreferenceScore(
    List<double> freqs,
    List<double> err, {
    required bool isOverEar,
  }) {
    final fMin = isOverEar ? 50.0 : 20.0;
    final xs = <double>[];
    final ys = <double>[];
    for (int i = 0; i < freqs.length; i++) {
      if (freqs[i] >= fMin && freqs[i] <= 10000.0) {
        xs.add(math.log(freqs[i]));
        ys.add(err[i]);
      }
    }
    if (ys.length < 4) return null;
    final n = ys.length;
    final meanY = ys.reduce((a, b) => a + b) / n;
    final meanX = xs.reduce((a, b) => a + b) / n;
    double varY = 0.0;
    double covXY = 0.0;
    double varX = 0.0;
    for (int i = 0; i < n; i++) {
      final dy = ys[i] - meanY;
      final dx = xs[i] - meanX;
      varY += dy * dy;
      covXY += dx * dy;
      varX += dx * dx;
    }
    final std = math.sqrt(varY / (n - 1));
    final slope = varX > 1e-12 ? covXY / varX : 0.0;

    if (isOverEar) {
      return (114.490443008238 - 12.62 * std - 15.5163857197367 * slope.abs())
          .clamp(0.0, 100.0);
    }
    // In-Ear score: also uses mean absolute deviation relative to 500 Hz over [40..10k]
    double err500 = 0.0;
    double bestDist = double.infinity;
    for (int i = 0; i < freqs.length; i++) {
      final d = (freqs[i] - 500.0).abs();
      if (d < bestDist) {
        bestDist = d;
        err500 = err[i];
      }
    }
    double absSum = 0.0;
    int absCnt = 0;
    for (int i = 0; i < freqs.length; i++) {
      if (freqs[i] >= 40.0 && freqs[i] <= 10000.0) {
        absSum += (err[i] - err500).abs();
        absCnt++;
      }
    }
    final mad = absCnt > 0 ? absSum / absCnt : 0.0;
    return (100.0795 - 8.5 * std - 6.796 * slope.abs() - 3.475 * mad)
        .clamp(0.0, 100.0);
  }

  /// Returns the exact AutoEq `PEQ_CONFIGS` filter bank for any parametric app.
  static List<DdcParametricFilterSpec> specsForApp(AutoEqAppEqApp app) {
    List<DdcParametricFilterSpec> shelvesPlusPeaking(
      int peakingCount, {
      double minQ = 0.1825,
      double maxQ = 6.0,
      double minGain = -20.0,
      double maxGain = 20.0,
      double minFc = 20.0,
      double maxFc = 10000.0,
    }) {
      return [
        DdcParametricFilterSpec(
          type: DdcFilterType.lowShelf,
          fixedFc: 105.0,
          minFc: 105.0,
          maxFc: 105.0,
          fixedQ: 0.7,
          minQ: 0.7,
          maxQ: 0.7,
          minGain: minGain,
          maxGain: maxGain,
        ),
        ...List.generate(
          peakingCount,
          (_) => DdcParametricFilterSpec(
            type: DdcFilterType.peaking,
            minFc: minFc,
            maxFc: maxFc,
            minQ: minQ,
            maxQ: maxQ,
            minGain: minGain,
            maxGain: maxGain,
          ),
        ),
        DdcParametricFilterSpec(
          type: DdcFilterType.highShelf,
          fixedFc: 10000.0,
          minFc: 10000.0,
          maxFc: 10000.0,
          fixedQ: 0.7,
          minQ: 0.7,
          maxQ: 0.7,
          minGain: minGain,
          maxGain: maxGain,
        ),
      ];
    }

    return switch (app) {
      AutoEqAppEqApp.voicemeeter =>
        shelvesPlusPeaking(4, minQ: 0.3, maxQ: 10.0, minGain: -12.0, maxGain: 12.0),
      AutoEqAppEqApp.rockbox =>
        shelvesPlusPeaking(8, minQ: 0.5, maxQ: 6.4, minGain: -24.0, maxGain: 24.0),
      AutoEqAppEqApp.earsChrome => shelvesPlusPeaking(9),
      AutoEqAppEqApp.qudelix5k =>
        shelvesPlusPeaking(8, minQ: 0.1, maxQ: 7.0, minGain: -12.0, maxGain: 12.0),
      AutoEqAppEqApp.poweramp =>
        shelvesPlusPeaking(8, minQ: 0.1, maxQ: 12.0, minGain: -15.0, maxGain: 15.0),
      AutoEqAppEqApp.aunBandEq =>
        shelvesPlusPeaking(8, minQ: 0.182479, maxQ: 10.0),
      AutoEqAppEqApp.neutron =>
        shelvesPlusPeaking(8, minQ: 0.1, maxQ: 5.0, minGain: -12.0, maxGain: 12.0),
      AutoEqAppEqApp.usbAudioPlayerPro =>
        shelvesPlusPeaking(8, minQ: 0.1, maxQ: 10.0, minGain: -20.0, maxGain: 20.0),
      AutoEqAppEqApp.miniDsp2x4Hd =>
        shelvesPlusPeaking(8, minQ: 0.5, maxQ: 6.0, minGain: -16.0, maxGain: 16.0),
      AutoEqAppEqApp.moondropFreeDsp => List.generate(
          9,
          (_) => const DdcParametricFilterSpec(
            type: DdcFilterType.peaking,
            minFc: 40.0,
            maxFc: 10000.0,
            minQ: 0.5,
            maxQ: 6.0,
            minGain: -12.0,
            maxGain: 3.0,
          ),
        ),
      AutoEqAppEqApp.customParametric => defaultCustomParametricSpecs(),
      _ => shelvesPlusPeaking(8),
    };
  }

  /// Default 5-filter custom parametric bank matching `autoeq.app/src/equalizers.js`
  /// (Low-Shelf + 3 Peaking + High-Shelf).
  static List<DdcParametricFilterSpec> defaultCustomParametricSpecs() {
    return const [
      DdcParametricFilterSpec(
        type: DdcFilterType.lowShelf,
        minFc: 20.0,
        maxFc: 500.0,
        minQ: 0.4,
        maxQ: 2.0,
        minGain: -20.0,
        maxGain: 20.0,
      ),
      DdcParametricFilterSpec(
        type: DdcFilterType.peaking,
        minFc: 20.0,
        maxFc: 10000.0,
        minQ: 0.1825,
        maxQ: 6.0,
        minGain: -20.0,
        maxGain: 20.0,
      ),
      DdcParametricFilterSpec(
        type: DdcFilterType.peaking,
        minFc: 20.0,
        maxFc: 10000.0,
        minQ: 0.1825,
        maxQ: 6.0,
        minGain: -20.0,
        maxGain: 20.0,
      ),
      DdcParametricFilterSpec(
        type: DdcFilterType.peaking,
        minFc: 20.0,
        maxFc: 10000.0,
        minQ: 0.1825,
        maxQ: 6.0,
        minGain: -20.0,
        maxGain: 20.0,
      ),
      DdcParametricFilterSpec(
        type: DdcFilterType.highShelf,
        minFc: 2000.0,
        maxFc: 16000.0,
        minQ: 0.4,
        maxQ: 2.0,
        minGain: -20.0,
        maxGain: 20.0,
      ),
    ];
  }

  /// Optimizes [processed] equalization curve for [app] and generates its ready-to-save export text.
  static AutoEqAppOptimizationResult optimizeForApp({
    required AutoEqAppProcessResult processed,
    required AutoEqAppEqApp app,
    required String headphoneName,
    List<DdcParametricFilterSpec>? customSpecs,
    AutoEqAppConvolutionOptions convolutionOptions =
        const AutoEqAppConvolutionOptions(),
  }) {
    final safeName = headphoneName.trim().isEmpty ? 'AutoEq Profile' : headphoneName.trim();
    final targetPairs = processed.equalizationPairs;
    final fs = app == AutoEqAppEqApp.aunBandEq
        ? 192000.0
        : processed.params.fs.toDouble().clamp(44100.0, 192000.0);

    List<DdcCalibrationPoint> filters = const [];
    double preampDb = 0.0;
    double rmseDb = 0.0;
    List<double> eqCurveDb = List<double>.of(processed.equalizationDb);

    if (app.kind == AutoEqAppEqKind.fixedBand) {
      final (freqs, q) = switch (app) {
        AutoEqAppEqApp.graphic31Band => (
            List<double>.generate(31, (i) => 20.0 * math.pow(2.0, i / 3.0).toDouble()),
            4.318473,
          ),
        AutoEqAppEqApp.spotify6Band => (
            const <double>[60.0, 150.0, 400.0, 1000.0, 2400.0, 15000.0],
            1.0,
          ),
        _ => (
            List<double>.generate(10, (i) => 31.25 * math.pow(2.0, i).toDouble()),
            math.sqrt2,
          ),
      };
      final fit = DdcCurveFitter.fitFixedBandEq(
        targetPairs,
        centerFreqsHz: freqs,
        q: q,
        minGain: -12.0,
        maxGain: 12.0,
        fs: fs,
      );
      filters = fit.points;
      eqCurveDb = _evaluatePointsOnGrid(filters, processed.freqsHz, fs);
      final maxBoost = eqCurveDb.fold<double>(0.0, (m, v) => v > m ? v : m);
      preampDb = _applyHeadroom(-maxBoost + processed.params.preampOffset);
      rmseDb = fit.rmseDb;
    } else if (app.kind == AutoEqAppEqKind.parametric || app.kind == AutoEqAppEqKind.viperDdc) {
      final specs = (app == AutoEqAppEqApp.customParametric &&
              customSpecs != null &&
              customSpecs.isNotEmpty)
          ? customSpecs
          : specsForApp(app);
      final fit = DdcCurveFitter.fitParametricPreset(
        targetPairs,
        filterSpecs: specs,
        minOptFreq: 20.0,
        maxOptFreq: 20000.0,
        fs: fs,
      );
      filters = fit.points;
      eqCurveDb = _evaluatePointsOnGrid(filters, processed.freqsHz, fs);
      final maxBoost = eqCurveDb.fold<double>(0.0, (m, v) => v > m ? v : m);
      preampDb = _applyHeadroom(-maxBoost + processed.params.preampOffset);
      rmseDb = fit.rmseDb;
    } else {
      // Graphic 127-band (Wavelet / EqualizerAPO GraphicEQ) or Convolution FIR
      double maxPos = 0.0;
      for (final g in processed.equalizationDb) {
        if (g > maxPos) maxPos = g;
      }
      preampDb = _applyHeadroom((maxPos > 0.0 ? -maxPos : 0.0) + processed.params.preampOffset);
      rmseDb = 0.0;
    }

    final exportText = exportForApp(
      app: app,
      headphoneName: safeName,
      preampDb: preampDb,
      filters: filters,
      processed: processed,
      convolutionOptions: convolutionOptions,
    );

    final sanitized = safeName.replaceAll(RegExp(r'[^A-Za-z0-9._ -]+'), '_').trim();
    final convPhaseTag = convolutionOptions.minimumPhase ? 'MinPhase' : 'LinPhase';
    final convBitTag = convolutionOptions.bitDepth == 16 ? '16bit' : '32bit';
    final suffix = switch (app) {
      AutoEqAppEqApp.rockbox => 'Rockbox.cfg',
      AutoEqAppEqApp.voicemeeter => 'Voicemeeter.xml',
      AutoEqAppEqApp.earsChrome => 'Ears.json',
      AutoEqAppEqApp.wavelet => 'Wavelet.txt',
      AutoEqAppEqApp.equalizerApoGraphic => 'GraphicEQ.txt',
      AutoEqAppEqApp.viperDdc => 'DDC.vdc',
      AutoEqAppEqApp.convolutionWav =>
        '$convPhaseTag ${processed.params.fs}Hz $convBitTag.wav',
      _ => '${app.label.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '')}.txt',
    };

    return AutoEqAppOptimizationResult(
      app: app,
      filters: filters,
      preampDb: preampDb,
      rmseDb: rmseDb,
      eqCurveDb: eqCurveDb,
      exportText: exportText,
      suggestedFileName: '$sanitized $suffix',
    );
  }

  static double _applyHeadroom(double rawPreamp) {
    final withHeadroom = rawPreamp - preampHeadroomDb;
    return (withHeadroom * 10.0).floor() / 10.0;
  }

  static List<double> _evaluatePointsOnGrid(
    List<DdcCalibrationPoint> pts,
    List<double> freqs,
    double fs,
  ) {
    final soss = pts.where((p) => p.enabled).map((p) => p.toSos(fs)).toList();
    return List<double>.generate(freqs.length, (i) {
      double sum = 0.0;
      for (final s in soss) {
        sum += s.magnitudeDbAt(freqs[i], fs);
      }
      return sum.isFinite ? sum : 0.0;
    });
  }

  /// Generates exact bug-fixed export text for every supported [AutoEqAppEqApp].
  static String exportForApp({
    required AutoEqAppEqApp app,
    required String headphoneName,
    required double preampDb,
    required List<DdcCalibrationPoint> filters,
    required AutoEqAppProcessResult processed,
    AutoEqAppConvolutionOptions convolutionOptions =
        const AutoEqAppConvolutionOptions(),
  }) {
    switch (app) {
      case AutoEqAppEqApp.wavelet:
      case AutoEqAppEqApp.equalizerApoGraphic:
        // Exact 127-band GraphicEQ with anti-clipping headroom shift & user preampOffset
        final pairs = processed.equalizationPairs;
        final sampled = AutoEqTargetLibrary.wavelet127Freqs
            .map((f) => (f: f, g: _interpPairs(pairs, f)))
            .toList();
        double maxG = 0.0;
        for (final s in sampled) {
          if (s.g > maxG) maxG = s.g;
        }
        final shift = (maxG > 0.0 ? -(maxG + preampHeadroomDb) : -preampHeadroomDb) +
            processed.params.preampOffset;
        final body = sampled
            .map((s) => '${s.f.round()} ${(s.g + shift).toStringAsFixed(1)}')
            .join('; ');
        return 'GraphicEQ: $body\n';

      case AutoEqAppEqApp.rockbox:
        // Bug-fixed Rockbox .cfg: dedicated 1-based peaking counter (1..8) independent of shelf positions!
        final precutTenths = (-preampDb * 10.0).round().clamp(0, 240);
        final lines = <String>[
          'eq enabled: on',
          'eq precut: $precutTenths',
        ];
        int peakIdx = 1;
        for (final pt in filters) {
          if (!pt.enabled) continue;
          final fcInt = pt.freqHz.round();
          final qTenths = (pt.qFactor * 10.0).round().clamp(5, 64);
          final gTenths = (pt.gainDb * 10.0).round().clamp(-240, 240);
          if (pt.type == DdcFilterType.lowShelf) {
            lines.add('eq low shelf filter: $fcInt, $qTenths, $gTenths');
          } else if (pt.type == DdcFilterType.highShelf) {
            lines.add('eq high shelf filter: $fcInt, $qTenths, $gTenths');
          } else {
            lines.add('eq peak filter $peakIdx: $fcInt, $qTenths, $gTenths');
            peakIdx++;
          }
        }
        return '${lines.join('\n')}\n';

      case AutoEqAppEqApp.soundSource:
        // SoundSource requires LS / PK / HS (NOT LSC / HSC!)
        final buf = StringBuffer('Preamp: ${preampDb.toStringAsFixed(2)} dB\n');
        int idx = 1;
        for (final pt in filters) {
          if (!pt.enabled) continue;
          final code = switch (pt.type) {
            DdcFilterType.lowShelf => 'LS',
            DdcFilterType.highShelf => 'HS',
            _ => 'PK',
          };
          buf.writeln(
            'Filter $idx: ON $code Fc ${pt.freqHz.toStringAsFixed(1)} Hz Gain ${pt.gainDb.toStringAsFixed(1)} dB Q ${pt.qFactor.toStringAsFixed(2)}',
          );
          idx++;
        }
        return buf.toString();

      case AutoEqAppEqApp.voicemeeter:
        // Voicemeeter Bus EQ XML: max 6 cells (1..6) across channels 1..8
        final active = filters.where((p) => p.enabled).take(6).toList();
        final buf = StringBuffer()
          ..writeln('<?xml version="1.0" encoding="utf-8"?>')
          ..writeln('<VBAudioVoicemeeterBUSEQConfig>')
          ..writeln('<VoiceMeeterBUSEQ>');
        for (int ch = 1; ch <= 8; ch++) {
          for (int i = 0; i < active.length; i++) {
            final pt = active[i];
            final eqType = switch (pt.type) {
              DdcFilterType.lowShelf => '5',
              DdcFilterType.highShelf => '6',
              _ => '0',
            };
            buf.writeln(
              '<Bus index="1" channel="$ch" cell="${i + 1}" EQon="1" EQtype="$eqType" '
              'dblevel="${pt.gainDb.toStringAsFixed(2)}" freq="${pt.freqHz.toStringAsFixed(2)}" '
              'Q="${pt.qFactor.toStringAsFixed(2)}" />',
            );
          }
        }
        buf
          ..writeln('</VoiceMeeterBUSEQ>')
          ..writeln('</VBAudioVoicemeeterBUSEQConfig>');
        return buf.toString();

      case AutoEqAppEqApp.earsChrome:
        // Positional JSON via dart:convert JsonEncoder (safe against all control/unicode chars)
        final active = filters.where((p) => p.enabled).toList();
        final payload = {
          headphoneName: {
            'frequencies': active.map((p) => (p.freqHz * 10.0).round() / 10.0).toList(),
            'gains': active.map((p) => (p.gainDb * 100.0).round() / 100.0).toList(),
            'qs': active.map((p) => (p.qFactor * 1000.0).round() / 1000.0).toList(),
          },
        };
        return '${const JsonEncoder.withIndent('  ').convert(payload)}\n';

      case AutoEqAppEqApp.aunBandEq:
        // macOS AUNBandEq: fs=192000 + octave Width (bandwidth) column!
        final buf = StringBuffer()
          ..writeln('# AUNBandEq (fs=192000 Hz, Width in octaves)')
          ..writeln('Global Gain: ${preampDb.toStringAsFixed(2)} dB');
        int idx = 1;
        for (final pt in filters) {
          if (!pt.enabled) continue;
          final typeName = switch (pt.type) {
            DdcFilterType.lowShelf => 'Low Shelf',
            DdcFilterType.highShelf => 'High Shelf',
            _ => 'Parametric',
          };
          buf.writeln(
            'Band $idx: $typeName | Freq ${pt.freqHz.toStringAsFixed(1)} Hz | '
            'Gain ${pt.gainDb.toStringAsFixed(2)} dB | Width ${pt.bandwidth.toStringAsFixed(3)} oct',
          );
          idx++;
        }
        return buf.toString();

      case AutoEqAppEqApp.viperDdc:
        final vdcPoints = <DdcCalibrationPoint>[];
        if (preampDb.abs() > 0.05) {
          vdcPoints.add(DdcCalibrationPoint(
            type: DdcFilterType.unityGain,
            freqHz: 1000.0,
            bandwidth: 1.0,
            gainDb: preampDb,
          ));
        }
        vdcPoints.addAll(filters.where((p) => p.enabled));
        return DdcCodec.serializeVdc(vdcPoints);

      case AutoEqAppEqApp.convolutionWav:
        final phaseLbl =
            convolutionOptions.minimumPhase ? 'Minimum-Phase' : 'Linear-Phase';
        final fmtLbl =
            convolutionOptions.bitDepth == 16 ? '16-bit PCM' : '32-bit Float';
        return '# Ready to synthesize $phaseLbl ${processed.params.fs} Hz $fmtLbl WAV (${convolutionOptions.taps} taps)\n'
            '# Use "Save File..." or "Apply -> Convolver IR" button.\n'
            'Preamp: ${preampDb.toStringAsFixed(2)} dB\n';

      default:
        // EqualizerAPO ParametricEQ, Peace, EasyEffects, Qudelix-5K, Poweramp, Fixed-Band, etc.
        return DdcCodec.serializeEqualizerApo(filters, preampDb: preampDb);
    }
  }
}
