import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:viper4windows/models/device_settings.dart';
import 'package:viper4windows/models/dynamic_system_preset.dart';
import 'package:viper4windows/models/shared_params.dart';
import 'package:viper4windows/services/bulk_data_service.dart';
import 'package:viper4windows/services/ddc_database_service.dart';
import 'package:viper4windows/services/device_detection_service.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/liveprog_console_service.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/services/settings_service.dart';
import 'package:viper4windows/services/shared_memory_service.dart';
import 'package:viper4windows/services/apo_registration_service.dart';
import 'package:viper4windows/services/audio_meter_service.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/services/studio_automation_service.dart';
import 'package:viper4windows/services/v4a_preset_converter.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/eel_parser.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

int _safeInt(dynamic v, int fallback, {int? min, int? max}) {
  if (v is! num || !v.isFinite) return fallback;
  final i = v.round();
  if (min != null && max != null) return i.clamp(min, max);
  return i;
}

double _safeDouble(dynamic v, double fallback, {double? min, double? max}) {
  if (v is! num || !v.isFinite) return fallback;
  final d = v.toDouble();
  if (min != null && max != null) return d.clamp(min, max).toDouble();
  return d;
}

List<int> _safeFixedIntList(
  dynamic raw,
  List<int> defaults, {
  int? min,
  int? max,
}) {
  final out = List<int>.from(defaults);
  if (raw is! List) return out;
  final count = raw.length < out.length ? raw.length : out.length;
  for (int i = 0; i < count; i++) {
    out[i] = _safeInt(raw[i], out[i], min: min, max: max);
  }
  return out;
}

List<bool> _safeFixedBoolList(dynamic raw, List<bool> defaults) {
  final out = List<bool>.from(defaults);
  if (raw is! List) return out;
  final count = raw.length < out.length ? raw.length : out.length;
  for (int i = 0; i < count; i++) {
    if (raw[i] is bool) out[i] = raw[i] as bool;
  }
  return out;
}


final _log = AppLogger('ViperState');

// Verbose per-push parameter dump (~100 log lines per push). Off by default:
// pushParams runs on every slider tick and the synchronous file write causes
// UI jank and fills the 2MB log rotation. Flip on only when debugging the
// SHM serialization.
const bool _kVerboseParamsLog = false;

class AgcState {
  bool enabled = false;
  int strength = 50;
  int maxGain = 100;
  int outputThreshold = 100;

  void copyFrom(AgcState other) {
    enabled = other.enabled;
    strength = other.strength;
    maxGain = other.maxGain;
    outputThreshold = other.outputThreshold;
  }

  Map<String, dynamic> toJson() => {
    'playbackGainEnabled': enabled,
    'playbackGainStrength': strength,
    'playbackGainMaxGain': maxGain,
    'playbackGainOutputThreshold': outputThreshold,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['playbackGainEnabled'] as bool? ?? enabled;
    strength = j['playbackGainStrength'] as int? ?? strength;
    maxGain = j['playbackGainMaxGain'] as int? ?? maxGain;
    outputThreshold =
        j['playbackGainOutputThreshold'] as int? ?? outputThreshold;
  }
}

class FetState {
  bool enabled = false;
  int threshold = -18;
  int ratio = 100;
  bool autoKnee = true;
  int knee = 0;
  int kneeMulti = 0;
  bool autoGain = true;
  int gain = 0;
  bool autoAttack = true;
  int attack = 1;
  int maxAttack = 44;
  bool autoRelease = true;
  int release = 100;
  int maxRelease = 200;
  int crest = 100;
  int adapt = 50;
  bool noClip = true;

  void copyFrom(FetState other) {
    enabled = other.enabled;
    threshold = other.threshold;
    ratio = other.ratio;
    autoKnee = other.autoKnee;
    knee = other.knee;
    kneeMulti = other.kneeMulti;
    autoGain = other.autoGain;
    gain = other.gain;
    autoAttack = other.autoAttack;
    attack = other.attack;
    maxAttack = other.maxAttack;
    autoRelease = other.autoRelease;
    release = other.release;
    maxRelease = other.maxRelease;
    crest = other.crest;
    adapt = other.adapt;
    noClip = other.noClip;
  }

  Map<String, dynamic> toJson() => {
    'fetCompressorEnabled': enabled,
    'fetCompressorThreshold': threshold,
    'fetCompressorRatio': ratio,
    'fetCompressorAutoKnee': autoKnee,
    'fetCompressorKnee': knee,
    'fetCompressorKneeMulti': kneeMulti,
    'fetCompressorAutoGain': autoGain,
    'fetCompressorGain': gain,
    'fetCompressorAutoAttack': autoAttack,
    'fetCompressorAttack': attack,
    'fetCompressorMaxAttack': maxAttack,
    'fetCompressorAutoRelease': autoRelease,
    'fetCompressorRelease': release,
    'fetCompressorMaxRelease': maxRelease,
    'fetCompressorCrest': crest,
    'fetCompressorAdapt': adapt,
    'fetCompressorNoClip': noClip,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['fetCompressorEnabled'] as bool? ?? enabled;
    threshold = j['fetCompressorThreshold'] as int? ?? threshold;
    ratio = j['fetCompressorRatio'] as int? ?? ratio;
    autoKnee = j['fetCompressorAutoKnee'] as bool? ?? autoKnee;
    knee = j['fetCompressorKnee'] as int? ?? knee;
    kneeMulti = j['fetCompressorKneeMulti'] as int? ?? kneeMulti;
    autoGain = j['fetCompressorAutoGain'] as bool? ?? autoGain;
    gain = j['fetCompressorGain'] as int? ?? gain;
    autoAttack = j['fetCompressorAutoAttack'] as bool? ?? autoAttack;
    attack = j['fetCompressorAttack'] as int? ?? attack;
    maxAttack = j['fetCompressorMaxAttack'] as int? ?? maxAttack;
    autoRelease = j['fetCompressorAutoRelease'] as bool? ?? autoRelease;
    release = j['fetCompressorRelease'] as int? ?? release;
    maxRelease = j['fetCompressorMaxRelease'] as int? ?? maxRelease;
    crest = j['fetCompressorCrest'] as int? ?? crest;
    adapt = j['fetCompressorAdapt'] as int? ?? adapt;
    noClip = j['fetCompressorNoClip'] as bool? ?? noClip;
  }
}

class DdcState {
  bool enabled = false;
  String device = '';
  // 4 user-assignable quick-select slots (store .vdc filenames).
  List<String> slots = List<String>.filled(4, '');

  void copyFrom(DdcState other) {
    enabled = other.enabled;
    device = other.device;
    slots = List<String>.from(other.slots);
  }

  Map<String, dynamic> toJson() => {
    'ddcEnabled': enabled,
    'ddcFilePath': device,
    'ddcSlots': slots,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['ddcEnabled'] as bool? ?? enabled;
    device = j['ddcFilePath'] as String? ?? device;
    final rawSlots = j['ddcSlots'];
    if (rawSlots is List && rawSlots.length == 4) {
      slots = rawSlots.map((e) => e.toString()).toList();
    }
  }
}

class VseState {
  bool enabled = false;
  int strength = 7600;
  int exciter = 0;

  void copyFrom(VseState other) {
    enabled = other.enabled;
    strength = other.strength;
    exciter = other.exciter;
  }

  Map<String, dynamic> toJson() => {
    'spectrumExtensionEnabled': enabled,
    'spectrumExtensionBark': strength,
    'spectrumExtensionExciter': exciter,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['spectrumExtensionEnabled'] as bool? ?? enabled;
    strength = j['spectrumExtensionBark'] as int? ?? strength;
    exciter = j['spectrumExtensionExciter'] as int? ?? exciter;
  }
}

class PeqBand {
  double frequency;
  double gain;
  double q;
  int typeIndex; // 0..7 MultiBiquad, 8 = Baxandall Tilt Shelf
  int channelMode; // #2: 0=Stereo, 1=Mid, 2=Side, 3=Left, 4=Right
  bool enabled; // High-Grade EQ: per-band mute/bypass
  int slope; // High-Grade EQ: 0=12dB, 1=6dB, 2=24dB, 3=36dB, 4=48dB/oct

  PeqBand({
    required this.frequency,
    required this.gain,
    required this.q,
    required this.typeIndex,
    this.channelMode = 0,
    this.enabled = true,
    this.slope = 0,
  });

  Map<String, dynamic> toJson() => {
        'f': frequency,
        'g': gain,
        'q': q,
        't': typeIndex,
        'cm': channelMode,
        'en': enabled,
        'sl': slope,
      };

  factory PeqBand.fromJson(Map<String, dynamic> j) => PeqBand(
        frequency: _safeDouble(j['f'], 1000.0, min: 10.0, max: 24000.0),
        gain: _safeDouble(j['g'], 0.0, min: -36.0, max: 36.0),
        q: _safeDouble(j['q'], 1.0, min: 0.1, max: 30.0),
        typeIndex: _safeInt(j['t'], 5, min: 0, max: 8),
        channelMode: _safeInt(j['cm'], 0, min: 0, max: 4),
        enabled: j['en'] is bool ? j['en'] as bool : true,
        slope: _safeInt(j['sl'], 0, min: 0, max: 4),
      );
}

class EqState {
  bool enabled = false;
  int phaseMode = 0; // #5: 0=Zero-Latency, 1=Natural 2x OS, 2=Linear-Phase FIR
  int gainScalePct = 100; // High-Grade EQ: -200..+200 master EQ scale %
  bool autoGain = false; // High-Grade EQ: perceptual pink-weighted Auto-Gain
  bool invertCurve = false; // High-Grade EQ: instant curve inversion (x -1)
  List<PeqBand> peqBands = [
    PeqBand(frequency: 60.0, gain: 0.0, q: 0.707, typeIndex: 6),
    PeqBand(frequency: 1000.0, gain: 0.0, q: 1.0, typeIndex: 5),
    PeqBand(frequency: 8000.0, gain: 0.0, q: 0.707, typeIndex: 7),
  ];

  void copyFrom(EqState other) {
    enabled = other.enabled;
    phaseMode = other.phaseMode;
    gainScalePct = other.gainScalePct;
    autoGain = other.autoGain;
    invertCurve = other.invertCurve;
    peqBands = other.peqBands
        .map((b) => PeqBand(
              frequency: b.frequency,
              gain: b.gain,
              q: b.q,
              typeIndex: b.typeIndex,
              channelMode: b.channelMode,
              enabled: b.enabled,
              slope: b.slope,
            ))
        .toList();
  }

  Map<String, dynamic> toJson() => {
        'peqEnabled': enabled,
        'peqPhaseMode': phaseMode,
        'peqGainScalePct': gainScalePct,
        'peqAutoGain': autoGain,
        'peqInvertCurve': invertCurve,
        'peqBands': peqBands.map((b) => b.toJson()).toList(),
      };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['peqEnabled'] is bool ? j['peqEnabled'] as bool : enabled;
    phaseMode = _safeInt(j['peqPhaseMode'], phaseMode, min: 0, max: 2);
    gainScalePct = _safeInt(
      j['peqGainScalePct'],
      gainScalePct,
      min: -200,
      max: 200,
    );
    autoGain = j['peqAutoGain'] is bool ? j['peqAutoGain'] as bool : autoGain;
    invertCurve =
        j['peqInvertCurve'] is bool ? j['peqInvertCurve'] as bool : invertCurve;
    if (j['peqBands'] is List) {
      peqBands = (j['peqBands'] as List)
          .whereType<Map<String, dynamic>>()
          .take(10)
          .map(PeqBand.fromJson)
          .toList();
    }
  }
}

class ArbEqState {
  bool enabled = false;
  String kernel = '';
  bool linearPhase = false;

  void copyFrom(ArbEqState other) {
    enabled = other.enabled;
    kernel = other.kernel;
    linearPhase = other.linearPhase;
  }

  Map<String, dynamic> toJson() => {
    'arbEqEnabled': enabled,
    'arbEqKernel': kernel,
    'arbEqLinearPhase': linearPhase,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['arbEqEnabled'] as bool? ?? enabled;
    kernel = j['arbEqKernel'] as String? ?? kernel;
    linearPhase = j['arbEqLinearPhase'] as bool? ?? linearPhase;
  }
}

class ConvolverState {
  bool enabled = false;
  String kernel = '';
  int crossChannel = 0;
  double gainDb = 0.0; // -24.0 .. +12.0 dB
  int irOptMode = 0; // 0=Original, 1=Auto-Trim Silence, 2=Trim + Normalize Peak

  void copyFrom(ConvolverState other) {
    enabled = other.enabled;
    kernel = other.kernel;
    crossChannel = other.crossChannel;
    gainDb = other.gainDb;
    irOptMode = other.irOptMode;
  }

  Map<String, dynamic> toJson() => {
    'convolutionEnabled': enabled,
    'convolutionKernelPath': kernel,
    'convolutionCrossChannel': crossChannel,
    'convolutionGainDb': gainDb,
    'convolutionIrOptMode': irOptMode,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['convolutionEnabled'] as bool? ?? enabled;
    kernel = j['convolutionKernelPath'] as String? ?? kernel;
    crossChannel = (j['convolutionCrossChannel'] as int? ?? crossChannel).clamp(0, 100);
    gainDb = ((j['convolutionGainDb'] as num?)?.toDouble() ?? gainDb).clamp(-24.0, 12.0);
    irOptMode = (j['convolutionIrOptMode'] as int? ?? irOptMode).clamp(0, 2);
  }
}

class FieldSurroundState {
  bool enabled = false;
  int widening = 0;
  int midImage = 5;
  int depth = 0;

  void copyFrom(FieldSurroundState other) {
    enabled = other.enabled;
    widening = other.widening;
    midImage = other.midImage;
    depth = other.depth;
  }

  Map<String, dynamic> toJson() => {
    'fieldSurroundEnabled': enabled,
    'fieldSurroundWidening': widening,
    'fieldSurroundMidImage': midImage,
    'fieldSurroundDepth': depth,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['fieldSurroundEnabled'] as bool? ?? enabled;
    widening = j['fieldSurroundWidening'] as int? ?? widening;
    midImage = j['fieldSurroundMidImage'] as int? ?? midImage;
    depth = j['fieldSurroundDepth'] as int? ?? depth;
  }
}

class DiffSurroundState {
  bool enabled = false;
  int delay = 5;
  bool reverse = false;
  int wetDryMix = 100;
  int lpCutoff = 0;

  void copyFrom(DiffSurroundState other) {
    enabled = other.enabled;
    delay = other.delay;
    reverse = other.reverse;
    wetDryMix = other.wetDryMix;
    lpCutoff = other.lpCutoff;
  }

  Map<String, dynamic> toJson() => {
    'diffSurroundEnabled': enabled,
    'diffSurroundDelay': delay,
    'diffSurroundReverse': reverse,
    'diffSurroundWetDryMix': wetDryMix,
    'diffSurroundLpCutoff': lpCutoff,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['diffSurroundEnabled'] as bool? ?? enabled;
    delay = j['diffSurroundDelay'] as int? ?? delay;
    reverse = j['diffSurroundReverse'] as bool? ?? reverse;
    wetDryMix = j['diffSurroundWetDryMix'] as int? ?? wetDryMix;
    lpCutoff = j['diffSurroundLpCutoff'] as int? ?? lpCutoff;
  }
}

class VheState {
  bool enabled = false;
  int quality = 0;

  void copyFrom(VheState other) {
    enabled = other.enabled;
    quality = other.quality;
  }

  Map<String, dynamic> toJson() => {
    'vheEnabled': enabled,
    'vheQuality': quality,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['vheEnabled'] as bool? ?? enabled;
    quality = j['vheQuality'] as int? ?? quality;
  }
}

class ReverbState {
  bool enabled = false;
  int roomSize = 0;
  int width = 0;
  int roomDampening = 0;
  int wet = 0;
  int dry = 50;

  void copyFrom(ReverbState other) {
    enabled = other.enabled;
    roomSize = other.roomSize;
    width = other.width;
    roomDampening = other.roomDampening;
    wet = other.wet;
    dry = other.dry;
  }

  Map<String, dynamic> toJson() => {
    'reverberationEnabled': enabled,
    'reverberationRoomSize': roomSize,
    'reverberationRoomWidth': width,
    'reverberationRoomDampening': roomDampening,
    'reverberationWetSignal': wet,
    'reverberationDrySignal': dry,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['reverberationEnabled'] as bool? ?? enabled;
    roomSize = j['reverberationRoomSize'] as int? ?? roomSize;
    width = j['reverberationRoomWidth'] as int? ?? width;
    roomDampening = j['reverberationRoomDampening'] as int? ?? roomDampening;
    wet = j['reverberationWetSignal'] as int? ?? wet;
    dry = j['reverberationDrySignal'] as int? ?? dry;
  }
}

class DynamicSystemState {
  bool enabled = false;
  int device = 0;
  int strength = 50;
  int xLow = 100;
  int xHigh = 5600;
  int yLow = 40;
  int yHigh = 80;
  int sideGainLow = 50;
  int sideGainHigh = 50;

  void copyFrom(DynamicSystemState other) {
    enabled = other.enabled;
    device = other.device;
    strength = other.strength;
    xLow = other.xLow;
    xHigh = other.xHigh;
    yLow = other.yLow;
    yHigh = other.yHigh;
    sideGainLow = other.sideGainLow;
    sideGainHigh = other.sideGainHigh;
  }

  Map<String, dynamic> toJson() => {
    'dynamicSystemEnabled': enabled,
    'dynamicSystemDevice': device,
    'dynamicSystemStrength': strength,
    'dsXLow': xLow,
    'dsXHigh': xHigh,
    'dsYLow': yLow,
    'dsYHigh': yHigh,
    'dsSideGainLow': sideGainLow,
    'dsSideGainHigh': sideGainHigh,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['dynamicSystemEnabled'] as bool? ?? enabled;
    device = j['dynamicSystemDevice'] as int? ?? device;
    strength = j['dynamicSystemStrength'] as int? ?? strength;
    xLow = j['dsXLow'] as int? ?? xLow;
    xHigh = j['dsXHigh'] as int? ?? xHigh;
    yLow = j['dsYLow'] as int? ?? yLow;
    yHigh = j['dsYHigh'] as int? ?? yHigh;
    sideGainLow = j['dsSideGainLow'] as int? ?? sideGainLow;
    sideGainHigh = j['dsSideGainHigh'] as int? ?? sideGainHigh;
  }
}

class BassState {
  bool enabled = false;
  int mode = 0;
  int frequency = 55;
  int gain = 50;
  bool antiPop = true;

  void copyFrom(BassState other) {
    enabled = other.enabled;
    mode = other.mode;
    frequency = other.frequency;
    gain = other.gain;
    antiPop = other.antiPop;
  }

  Map<String, dynamic> toJson() => {
    'viperBassEnabled': enabled,
    'viperBassMode': mode,
    'viperBassFrequency': frequency,
    'viperBassGain': gain,
    'viperBassAntiPop': antiPop,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['viperBassEnabled'] as bool? ?? enabled;
    mode = j['viperBassMode'] as int? ?? mode;
    frequency = j['viperBassFrequency'] as int? ?? frequency;
    gain = j['viperBassGain'] as int? ?? gain;
    antiPop = j['viperBassAntiPop'] as bool? ?? antiPop;
  }
}

class BassMonoState {
  bool enabled = false;
  int mode = 0;
  int frequency = 55;
  int gain = 50;
  bool antiPop = true;

  void copyFrom(BassMonoState other) {
    enabled = other.enabled;
    mode = other.mode;
    frequency = other.frequency;
    gain = other.gain;
    antiPop = other.antiPop;
  }

  Map<String, dynamic> toJson() => {
    'viperBassMonoEnabled': enabled,
    'viperBassMonoMode': mode,
    'viperBassMonoFrequency': frequency,
    'viperBassMonoGain': gain,
    'viperBassMonoAntiPop': antiPop,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['viperBassMonoEnabled'] as bool? ?? enabled;
    mode = j['viperBassMonoMode'] as int? ?? mode;
    frequency = j['viperBassMonoFrequency'] as int? ?? frequency;
    gain = j['viperBassMonoGain'] as int? ?? gain;
    antiPop = j['viperBassMonoAntiPop'] as bool? ?? antiPop;
  }
}

class ClarityState {
  bool enabled = false;
  int mode = 0;
  int gain = 50;

  void copyFrom(ClarityState other) {
    enabled = other.enabled;
    mode = other.mode;
    gain = other.gain;
  }

  Map<String, dynamic> toJson() => {
    'viperClarityEnabled': enabled,
    'viperClarityMode': mode,
    'viperClarityGain': gain,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['viperClarityEnabled'] as bool? ?? enabled;
    mode = j['viperClarityMode'] as int? ?? mode;
    gain = j['viperClarityGain'] as int? ?? gain;
  }
}

class CureState {
  bool enabled = false;
  int strength = 0;

  void copyFrom(CureState other) {
    enabled = other.enabled;
    strength = other.strength;
  }

  Map<String, dynamic> toJson() => {
    'cureEnabled': enabled,
    'cureCrossfeedStrength': strength,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['cureEnabled'] as bool? ?? enabled;
    strength = j['cureCrossfeedStrength'] as int? ?? strength;
  }
}

/// BS2B crossfeed. Ported concept from JDSP4Linux (bs2b.c, Boris Mikhaylov).
class Bs2bState {
  bool enabled = false;
  int fcut = 700; // Hz, 300..2000
  int feed = 60; // x10 dB, 10..150

  void copyFrom(Bs2bState other) {
    enabled = other.enabled;
    fcut = other.fcut;
    feed = other.feed;
  }

  Map<String, dynamic> toJson() => {
    'bs2bEnabled': enabled,
    'bs2bFcut': fcut,
    'bs2bFeed': feed,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['bs2bEnabled'] as bool? ?? enabled;
    fcut = (j['bs2bFcut'] as int? ?? fcut).clamp(300, 2000);
    feed = (j['bs2bFeed'] as int? ?? feed).clamp(10, 150);
  }
}

class AnalogXState {
  bool enabled = false;
  int mode = 0;

  void copyFrom(AnalogXState other) {
    enabled = other.enabled;
    mode = other.mode;
  }

  Map<String, dynamic> toJson() => {
    'analogXEnabled': enabled,
    'analogXMode': mode,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['analogXEnabled'] as bool? ?? enabled;
    mode = j['analogXMode'] as int? ?? mode;
  }
}

class MultibandCompressorState {
  static const bandCount = 5;
  bool enabled = false;
  List<int> thresholds = List.filled(5, -18);
  List<int> ratios = List.filled(5, 50);
  List<int> knees = List.filled(5, 0);
  List<bool> autoKnees = List.filled(5, true);
  List<int> gains = List.filled(5, 24);
  List<bool> autoGains = List.filled(5, true);
  List<int> attacks = List.filled(5, 1);
  List<bool> autoAttacks = List.filled(5, true);
  List<int> releases = List.filled(5, 100);
  List<bool> autoReleases = List.filled(5, true);
  List<int> kneeMultis = List.filled(5, 0);
  List<int> maxAttacks = List.filled(5, 44);
  List<int> maxReleases = List.filled(5, 200);
  List<int> crests = List.filled(5, 100);
  List<int> adapts = List.filled(5, 50);
  List<bool> noClips = List.filled(5, true);
  List<bool> bandEnables = List.filled(5, true);
  List<int> crossovers = [120, 500, 4000, 8000];

  void copyFrom(MultibandCompressorState other) {
    enabled = other.enabled;
    thresholds = List<int>.from(other.thresholds);
    ratios = List<int>.from(other.ratios);
    knees = List<int>.from(other.knees);
    autoKnees = List<bool>.from(other.autoKnees);
    gains = List<int>.from(other.gains);
    autoGains = List<bool>.from(other.autoGains);
    attacks = List<int>.from(other.attacks);
    autoAttacks = List<bool>.from(other.autoAttacks);
    releases = List<int>.from(other.releases);
    autoReleases = List<bool>.from(other.autoReleases);
    kneeMultis = List<int>.from(other.kneeMultis);
    maxAttacks = List<int>.from(other.maxAttacks);
    maxReleases = List<int>.from(other.maxReleases);
    crests = List<int>.from(other.crests);
    adapts = List<int>.from(other.adapts);
    noClips = List<bool>.from(other.noClips);
    bandEnables = List<bool>.from(other.bandEnables);
    crossovers = List<int>.from(other.crossovers);
  }

  Map<String, dynamic> toJson() => {
    'mbcEnabled': enabled,
    'mbcThresholds': thresholds,
    'mbcRatios': ratios,
    'mbcKnees': knees,
    'mbcAutoKnees': autoKnees,
    'mbcGains': gains,
    'mbcAutoGains': autoGains,
    'mbcAttacks': attacks,
    'mbcAutoAttacks': autoAttacks,
    'mbcReleases': releases,
    'mbcAutoReleases': autoReleases,
    'mbcKneeMultis': kneeMultis,
    'mbcMaxAttacks': maxAttacks,
    'mbcMaxReleases': maxReleases,
    'mbcCrests': crests,
    'mbcAdapts': adapts,
    'mbcNoClips': noClips,
    'mbcBandEnables': bandEnables,
    'mbcCrossovers': crossovers,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['mbcEnabled'] is bool ? j['mbcEnabled'] as bool : enabled;
    thresholds = _safeFixedIntList(j['mbcThresholds'], thresholds, min: -60, max: 0);
    ratios = _safeFixedIntList(j['mbcRatios'], ratios, min: 0, max: 100);
    knees = _safeFixedIntList(j['mbcKnees'], knees, min: 0, max: 100);
    autoKnees = _safeFixedBoolList(j['mbcAutoKnees'], autoKnees);
    gains = _safeFixedIntList(j['mbcGains'], gains, min: 0, max: 100);
    autoGains = _safeFixedBoolList(j['mbcAutoGains'], autoGains);
    attacks = _safeFixedIntList(j['mbcAttacks'], attacks, min: 0, max: 100);
    autoAttacks = _safeFixedBoolList(j['mbcAutoAttacks'], autoAttacks);
    releases = _safeFixedIntList(j['mbcReleases'], releases, min: 0, max: 100);
    autoReleases = _safeFixedBoolList(j['mbcAutoReleases'], autoReleases);
    kneeMultis = _safeFixedIntList(j['mbcKneeMultis'], kneeMultis, min: 0, max: 100);
    maxAttacks = _safeFixedIntList(j['mbcMaxAttacks'], maxAttacks, min: 0, max: 100);
    maxReleases = _safeFixedIntList(j['mbcMaxReleases'], maxReleases, min: 0, max: 200);
    crests = _safeFixedIntList(j['mbcCrests'], crests, min: 0, max: 100);
    adapts = _safeFixedIntList(j['mbcAdapts'], adapts, min: 0, max: 100);
    noClips = _safeFixedBoolList(j['mbcNoClips'], noClips);
    bandEnables = _safeFixedBoolList(j['mbcBandEnables'], bandEnables);
    crossovers = _safeFixedIntList(j['mbcCrossovers'], crossovers, min: 20, max: 20000);
  }
}

class DynamicEqState {
  bool enabled = false;
  int bandCount = 3;
  List<int> freqs = [60, 150, 400, 1000, 2500, 5000, 8000, 12000];
  List<int> qs = [100, 100, 150, 150, 150, 200, 200, 200];
  List<int> gains = List.filled(8, 0);
  List<int> thresholds = [-300, -300, -250, -250, -200, -200, -200, -200];
  List<int> attacks = List.filled(8, 10);
  List<int> releases = List.filled(8, 100);
  List<int> filterTypes = List.filled(8, 0);

  void copyFrom(DynamicEqState other) {
    enabled = other.enabled;
    bandCount = other.bandCount;
    freqs = List<int>.from(other.freqs);
    qs = List<int>.from(other.qs);
    gains = List<int>.from(other.gains);
    thresholds = List<int>.from(other.thresholds);
    attacks = List<int>.from(other.attacks);
    releases = List<int>.from(other.releases);
    filterTypes = List<int>.from(other.filterTypes);
  }

  Map<String, dynamic> toJson() => {
    'dynEqEnabled': enabled,
    'dynEqBandCount': bandCount,
    'dynEqFreqs': freqs,
    'dynEqQs': qs,
    'dynEqGains': gains,
    'dynEqThresholds': thresholds,
    'dynEqAttacks': attacks,
    'dynEqReleases': releases,
    'dynEqFilterTypes': filterTypes,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['dynEqEnabled'] is bool ? j['dynEqEnabled'] as bool : enabled;
    bandCount = _safeInt(j['dynEqBandCount'], bandCount, min: 1, max: 8);
    freqs = _safeFixedIntList(j['dynEqFreqs'], freqs, min: 20, max: 20000);
    qs = _safeFixedIntList(j['dynEqQs'], qs, min: 10, max: 1000);
    gains = _safeFixedIntList(j['dynEqGains'], gains, min: -240, max: 240);
    thresholds = _safeFixedIntList(j['dynEqThresholds'], thresholds, min: -600, max: 0);
    attacks = _safeFixedIntList(j['dynEqAttacks'], attacks, min: 1, max: 500);
    releases = _safeFixedIntList(j['dynEqReleases'], releases, min: 5, max: 2000);
    filterTypes = _safeFixedIntList(j['dynEqFilterTypes'], filterTypes, min: 0, max: 7);
  }
}

class StereoImagerState {
  bool enabled = false;
  int lowWidth = 100;
  int midWidth = 100;
  int highWidth = 100;
  int lowCrossover = 200;
  int highCrossover = 4000;
  // #5b Studio Utility Bass Mono < X Hz (LR4 phase-coherent crossover)
  bool bassMonoEnabled = false;
  int bassMonoCutoffHz = 120;

  void copyFrom(StereoImagerState other) {
    enabled = other.enabled;
    lowWidth = other.lowWidth;
    midWidth = other.midWidth;
    highWidth = other.highWidth;
    lowCrossover = other.lowCrossover;
    highCrossover = other.highCrossover;
    bassMonoEnabled = other.bassMonoEnabled;
    bassMonoCutoffHz = other.bassMonoCutoffHz;
  }

  Map<String, dynamic> toJson() => {
    'stereoImagerEnabled': enabled,
    'stereoImagerLowWidth': lowWidth,
    'stereoImagerMidWidth': midWidth,
    'stereoImagerHighWidth': highWidth,
    'stereoImagerLowCrossover': lowCrossover,
    'stereoImagerHighCrossover': highCrossover,
    'bassMonoEnabled': bassMonoEnabled,
    'bassMonoCutoffHz': bassMonoCutoffHz,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['stereoImagerEnabled'] as bool? ?? enabled;
    lowWidth = j['stereoImagerLowWidth'] as int? ?? lowWidth;
    midWidth = j['stereoImagerMidWidth'] as int? ?? midWidth;
    highWidth = j['stereoImagerHighWidth'] as int? ?? highWidth;
    lowCrossover = j['stereoImagerLowCrossover'] as int? ?? lowCrossover;
    highCrossover = j['stereoImagerHighCrossover'] as int? ?? highCrossover;
    bassMonoEnabled = j['bassMonoEnabled'] as bool? ?? bassMonoEnabled;
    bassMonoCutoffHz = (j['bassMonoCutoffHz'] as int? ?? bassMonoCutoffHz).clamp(40, 300);
  }
}

class FletcherMunsonState {
  bool enabled = false;
  int strength = 65; // 0..100 %

  void copyFrom(FletcherMunsonState other) {
    enabled = other.enabled;
    strength = other.strength;
  }

  Map<String, dynamic> toJson() => {
    'fletcherMunsonEnabled': enabled,
    'fletcherMunsonStrength': strength,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['fletcherMunsonEnabled'] as bool? ?? enabled;
    strength = (j['fletcherMunsonStrength'] as int? ?? strength).clamp(0, 100);
  }
}

class LufsState {
  bool enabled = false;
  int target = 140;
  int maxGain = 60;
  int speed = 1;

  void copyFrom(LufsState other) {
    enabled = other.enabled;
    target = other.target;
    maxGain = other.maxGain;
    speed = other.speed;
  }

  Map<String, dynamic> toJson() => {
    'lufsEnabled': enabled,
    'lufsTarget': target,
    'lufsMaxGain': maxGain,
    'lufsSpeed': speed,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['lufsEnabled'] as bool? ?? enabled;
    target = j['lufsTarget'] as int? ?? target;
    maxGain = j['lufsMaxGain'] as int? ?? maxGain;
    speed = j['lufsSpeed'] as int? ?? speed;
  }
}

class PsychoBassState {
  bool enabled = false;
  int cutoff = 80;
  int intensity = 50;
  int harmonicOrder = 3;
  int originalLevel = 100;

  void copyFrom(PsychoBassState other) {
    enabled = other.enabled;
    cutoff = other.cutoff;
    intensity = other.intensity;
    harmonicOrder = other.harmonicOrder;
    originalLevel = other.originalLevel;
  }

  Map<String, dynamic> toJson() => {
    'psychoBassEnabled': enabled,
    'psychoBassCutoff': cutoff,
    'psychoBassIntensity': intensity,
    'psychoBassHarmonicOrder': harmonicOrder,
    'psychoBassOriginalLevel': originalLevel,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['psychoBassEnabled'] as bool? ?? enabled;
    cutoff = j['psychoBassCutoff'] as int? ?? cutoff;
    intensity = j['psychoBassIntensity'] as int? ?? intensity;
    harmonicOrder = j['psychoBassHarmonicOrder'] as int? ?? harmonicOrder;
    originalLevel = j['psychoBassOriginalLevel'] as int? ?? originalLevel;
  }
}

class LiveprogState {
  bool enabled = false;
  String selectedScriptPath = '';
  Map<String, double> paramValues = {};

  void copyFrom(LiveprogState other) {
    enabled = other.enabled;
    selectedScriptPath = other.selectedScriptPath;
    paramValues = Map<String, double>.from(other.paramValues);
  }

  Map<String, dynamic> toJson() => {
    'liveprogEnabled': enabled,
    'selectedScriptPath': selectedScriptPath,
    'paramValues': paramValues,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['liveprogEnabled'] is bool ? j['liveprogEnabled'] as bool : enabled;
    selectedScriptPath =
        j['selectedScriptPath'] is String ? j['selectedScriptPath'] as String : '';
    if (j['paramValues'] is Map) {
      final cleaned = <String, double>{};
      for (final entry in (j['paramValues'] as Map).entries) {
        final v = entry.value;
        if (entry.key is String && v is num && v.isFinite) {
          cleaned[entry.key as String] = v.toDouble();
        }
      }
      paramValues = cleaned;
    } else {
      paramValues = {};
    }
  }
}

class TubeSimulatorState {
  bool enabled = false;
  int model = 0; // 0=12AX7, 1=12AU7, 2=6N1P
  int drive = 50; // 0..100 -> 0.0..1.0
  int mix = 30; // 0..100 -> 0.0..1.0

  void copyFrom(TubeSimulatorState other) {
    enabled = other.enabled;
    model = other.model;
    drive = other.drive;
    mix = other.mix;
  }

  Map<String, dynamic> toJson() => {
    'tubeSimulatorEnabled': enabled,
    'tubeSimulatorModel': model,
    'tubeSimulatorDrive': drive,
    'tubeSimulatorMix': mix,
  };

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['tubeSimulatorEnabled'] as bool? ?? enabled;
    model = (j['tubeSimulatorModel'] as int? ?? model).clamp(0, 2);
    drive = (j['tubeSimulatorDrive'] as int? ?? drive).clamp(0, 100);
    mix = (j['tubeSimulatorMix'] as int? ?? mix).clamp(0, 100);
  }
}

class SpeakerCorrectionState {
  bool enabled = false;

  void copyFrom(SpeakerCorrectionState other) {
    enabled = other.enabled;
  }

  Map<String, dynamic> toJson() => {'speakerCorrectionEnabled': enabled};

  void loadFromJson(Map<String, dynamic> j) {
    enabled = j['speakerCorrectionEnabled'] as bool? ?? enabled;
  }
}

class OutputState {
  int volume = 100;
  int channelPan = 0;
  int limiter = 100;
  bool truePeakLimiter = false; // #1: 4x Oversampled True-Peak ISP limiter
  int ditherMode = 0; // #1: 0=Off, 1=TPDF24, 2=TPDF16, 3=Shaped16

  void copyFrom(OutputState other) {
    volume = other.volume;
    channelPan = other.channelPan;
    limiter = other.limiter;
    truePeakLimiter = other.truePeakLimiter;
    ditherMode = other.ditherMode;
  }

  Map<String, dynamic> toJson() => {
    'outputVolume': volume,
    'channelPan': channelPan,
    'limiter': limiter,
    'truePeakLimiter': truePeakLimiter,
    'ditherMode': ditherMode,
  };

  void loadFromJson(Map<String, dynamic> j) {
    volume = _safeInt(j['outputVolume'], volume, min: 0, max: 200);
    channelPan = _safeInt(j['channelPan'], channelPan, min: -100, max: 100);
    // Clamp to the GUI slider range (30..100): limiter=0 from a hand-edited
    // or corrupt profile causes a 0/0 NaN in the APO SoftwareLimiter.
    limiter = _safeInt(j['limiter'], limiter, min: 30, max: 100);
    truePeakLimiter = j['truePeakLimiter'] is bool
        ? j['truePeakLimiter'] as bool
        : truePeakLimiter;
    ditherMode = _safeInt(j['ditherMode'], ditherMode, min: 0, max: 3);
  }
}

class ModeState {
  int mode = 0;
  final out = OutputState();
  final agc = AgcState();
  final fet = FetState();
  final ddc = DdcState();
  final vse = VseState();
  final eq = EqState();
  final arbEq = ArbEqState();
  final convolver = ConvolverState();
  final fieldSurround = FieldSurroundState();
  final diffSurround = DiffSurroundState();
  final vhe = VheState();
  final reverb = ReverbState();
  final dynamicSystem = DynamicSystemState();
  final tube = TubeSimulatorState();
  final bass = BassState();
  final bassMono = BassMonoState();
  final clarity = ClarityState();
  final cure = CureState();
  final bs2b = Bs2bState();
  final analog = AnalogXState();
  final speakerCorrection = SpeakerCorrectionState();
  final mbc = MultibandCompressorState();
  final dynamicEq = DynamicEqState();
  final stereoImager = StereoImagerState();
  final lufs = LufsState();
  final fletcherMunson = FletcherMunsonState();
  final psychoBass = PsychoBassState();
  final liveprog = LiveprogState();
  List<int> dspChainOrder = [0, 1, 2, 3, 4, 5, 6, 7]; // #6 Configurable DSP order

  void copyFrom(ModeState other) {
    mode = other.mode;
    out.copyFrom(other.out);
    agc.copyFrom(other.agc);
    fet.copyFrom(other.fet);
    ddc.copyFrom(other.ddc);
    vse.copyFrom(other.vse);
    eq.copyFrom(other.eq);
    arbEq.copyFrom(other.arbEq);
    convolver.copyFrom(other.convolver);
    fieldSurround.copyFrom(other.fieldSurround);
    diffSurround.copyFrom(other.diffSurround);
    vhe.copyFrom(other.vhe);
    reverb.copyFrom(other.reverb);
    dynamicSystem.copyFrom(other.dynamicSystem);
    tube.copyFrom(other.tube);
    bass.copyFrom(other.bass);
    bassMono.copyFrom(other.bassMono);
    clarity.copyFrom(other.clarity);
    cure.copyFrom(other.cure);
    bs2b.copyFrom(other.bs2b);
    analog.copyFrom(other.analog);
    speakerCorrection.copyFrom(other.speakerCorrection);
    mbc.copyFrom(other.mbc);
    dynamicEq.copyFrom(other.dynamicEq);
    stereoImager.copyFrom(other.stereoImager);
    lufs.copyFrom(other.lufs);
    fletcherMunson.copyFrom(other.fletcherMunson);
    psychoBass.copyFrom(other.psychoBass);
    liveprog.copyFrom(other.liveprog);
    dspChainOrder = List<int>.from(other.dspChainOrder);
  }

  ModeState clone() {
    final c = ModeState();
    c.copyFrom(this);
    return c;
  }

  Map<String, dynamic> toJson() => {
    'mode': mode,
    ...out.toJson(),
    ...agc.toJson(),
    ...fet.toJson(),
    ...ddc.toJson(),
    ...vse.toJson(),
    ...eq.toJson(),
    ...arbEq.toJson(),
    ...convolver.toJson(),
    ...fieldSurround.toJson(),
    ...diffSurround.toJson(),
    ...vhe.toJson(),
    ...reverb.toJson(),
    ...dynamicSystem.toJson(),
    ...tube.toJson(),
    ...bass.toJson(),
    ...bassMono.toJson(),
    ...clarity.toJson(),
    ...cure.toJson(),
    ...bs2b.toJson(),
    ...analog.toJson(),
    ...speakerCorrection.toJson(),
    ...mbc.toJson(),
    ...dynamicEq.toJson(),
    ...stereoImager.toJson(),
    ...lufs.toJson(),
    ...fletcherMunson.toJson(),
    ...psychoBass.toJson(),
    ...liveprog.toJson(),
    'dspChainOrder': dspChainOrder,
  };

  void loadFromJson(Map<String, dynamic> j) {
    mode = j['mode'] as int? ?? mode;
    out.loadFromJson(j);
    agc.loadFromJson(j);
    fet.loadFromJson(j);
    ddc.loadFromJson(j);
    vse.loadFromJson(j);
    eq.loadFromJson(j);
    arbEq.loadFromJson(j);
    convolver.loadFromJson(j);
    fieldSurround.loadFromJson(j);
    diffSurround.loadFromJson(j);
    vhe.loadFromJson(j);
    reverb.loadFromJson(j);
    dynamicSystem.loadFromJson(j);
    tube.loadFromJson(j);
    speakerCorrection.loadFromJson(j);
    bass.loadFromJson(j);
    bassMono.loadFromJson(j);
    clarity.loadFromJson(j);
    cure.loadFromJson(j);
    bs2b.loadFromJson(j);
    analog.loadFromJson(j);
    mbc.loadFromJson(j);
    dynamicEq.loadFromJson(j);
    stereoImager.loadFromJson(j);
    lufs.loadFromJson(j);
    fletcherMunson.loadFromJson(j);
    psychoBass.loadFromJson(j);
    liveprog.loadFromJson(j);
    if (j['dspChainOrder'] is List && (j['dspChainOrder'] as List).length == 8) {
      final parsed = (j['dspChainOrder'] as List)
          .map((e) => (e as num).toInt().clamp(0, 7))
          .toList();
      if (parsed.toSet().length == 8) {
        dspChainOrder = parsed;
      }
    }
  }
}

/// Lightweight preset metadata (`createdAt` / `updatedAt` / mode) matching
/// upstream `likelikeslike/ViPER4Windows` `be797fa` Preset Info support.
class PresetFileInfo {
  final String name;
  final bool isHeadphone;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const PresetFileInfo({
    required this.name,
    required this.isHeadphone,
    this.createdAt,
    this.updatedAt,
  });

  static String _fmt(DateTime dt) {
    final l = dt.toLocal();
    final y = l.year.toString().padLeft(4, '0');
    final mo = l.month.toString().padLeft(2, '0');
    final d = l.day.toString().padLeft(2, '0');
    final h = l.hour.toString().padLeft(2, '0');
    final mi = l.minute.toString().padLeft(2, '0');
    return '$y-$mo-$d $h:$mi';
  }

  String get formattedUpdated {
    final dt = updatedAt ?? createdAt;
    return dt == null ? '' : _fmt(dt);
  }

  String get tooltipText {
    final modeStr = isHeadphone ? 'Headphone' : 'Speaker';
    final parts = <String>['Mode: $modeStr'];
    if (createdAt != null) parts.add('Created: ${_fmt(createdAt!)}');
    if (updatedAt != null) parts.add('Updated: ${_fmt(updatedAt!)}');
    return parts.join('  •  ');
  }
}

class ViperState extends ChangeNotifier {
  final SharedMemoryService _shm;
  final SettingsService _settings;
  Timer? _statusTimer;
  Timer? _statsPaceTimer;
  int? _statsFrameCallbackId;
  int _lastStatsFrameUs = 0;
  static const int _statsFrameMinIntervalUs = 12500; // VSync-paced: 60 Hz on 60/120/180/240 Hz, 72 Hz on 144 Hz, 75 Hz on 75 Hz
  int _inactiveTicks = 0;
  int _deviceDetectTicks = 0;
  Timer? _saveTimer;
  Timer? _liveprogDebounceTimer;
  String? _pendingLiveprogScript;
  bool _suppressPush = false;
  final DeviceDetectionService _deviceDetection = DeviceDetectionService();
  int _activeDeviceType = 0;
  final ProfileFileManager _fileManager;
  final BulkDataService _bulk = BulkDataService();
  final LiveprogConsoleService _liveprogConsole = LiveprogConsoleService();
  final AudioMeterService _audioMeter = AudioMeterService();
  final SharedStatsService _sharedStats = SharedStatsService();
  final ValueNotifier<SharedStats> statsNotifier = ValueNotifier(SharedStats());
  static final RegExp _jsonExtRe = RegExp(r'\.json$', caseSensitive: false);
  bool _disposed = false;
  bool _uiVisible = true;
  bool _isLoadingFileLists = false;
  final Map<ProfileFileType, int> _fileListGen = {
    for (final t in ProfileFileType.values) t: 0,
  };
  int _fullRefreshGen = 0;
  int _presetPrefetchGen = 0;
  String? _loadedDdcKey;
  String? _loadedKernelKey;
  String? _loadedArbEqKey;
  String? _loadedLiveprogKey;

  List<String> _ddcFiles = [];
  List<String> _kernelFiles = [];
  List<String> _presetFiles = [];
  List<String> _eqPresetFiles = [];
  List<String> _dsPresetFiles = [];
  List<String> _liveprogFiles = [];
  final Map<String, bool> _presetIsHpCache = {};
  final Map<String, PresetFileInfo> _presetInfoCache = {};
  String _lastSentLiveprogScript = '';
  int _ddcLoadGen = 0;
  int _convolverLoadGen = 0;
  String? _lastBulkError;
  ProfileFileType? _lastBulkErrorType;
  int _missingAssetNoticeSeq = 0;
  int lastShownMissingAssetId = 0;
  final ValueNotifier<({int id, String title, String detail})?>
      missingAssetNotifier = ValueNotifier(null);
  final ValueNotifier<int> backupRestoreRevision = ValueNotifier<int>(0);
  Timer? _presetBulkDebounceTimer;
  final Set<int> _pendingDebouncedBulkSlots = <int>{};
  List<Map<String, dynamic>>? _deviceListCache;
  @visibleForTesting
  int bulkReloadDispatchCount = 0;
  bool _autoRememberEndpointProfile = true;
  bool _syncedWithLiveApo = false;
  bool _settingsLoaded = false;

  final ModeState _headphoneState = ModeState();
  final ModeState _speakerState = ModeState();
  final ModeState _active = ModeState();

  // Studio Preview State (ephemeral monitor/bypass + A/B compare)
  int _monitorMode = 0;
  bool _tempBypass = false;
  bool _loudnessMatchBypass = true; // #3 LUFS-Matched Dry/Wet Bypass
  int _systemVolumePct = 80; // #4 Synced from Windows Endpoint Volume for Fletcher-Munson
  int _eqSoloBandIndex = -1; // #7 Real-time EQ Band Solo Audition (-1=Off, 0..9)
  // #10 Built-in Reference Signal & Acoustic Test Generator (ephemeral, always boots OFF)
  int _signalGenMode = 0;
  double _signalGenFreqHz = 1000.0;
  double _signalGenLevelDb = -18.0;
  bool _signalGenReplaceAudio = true;
  // #8 Global Hotkeys (retired in v2.1.4; kept OFF for legacy JSON compatibility)
  bool _globalHotkeysEnabled = false;
  List<String> _quickPresetSlots = List<String>.filled(4, '');
  bool _autoAppProfilesEnabled = false;
  Map<String, String> _appProfileRules = {}; // exeLower -> presetName
  Timer? _appSessionTimer;
  String? _activeAutoAppExe;
  String? _activeAutoAppPreset;
  ModeState? _preAutoAppBackup;
  List<ActiveAudioSession> _liveAudioSessions = const [];
  final ModeState _abSlotA = ModeState();
  final ModeState _abSlotB = ModeState();
  int _abActiveSlot = 0; // 0 = A, 1 = B
  bool _abBInitialized = false;

  bool _masterEnabled = true;
  int _fxType = 0;
  String _currentDeviceId = '';
  String _currentDeviceName = '';
  WiredDeviceInfo _wiredDeviceInfo = const WiredDeviceInfo();

  String _activePresetName = '';
  bool _applyPresetToCurrentMode = true;

  bool _driverInstalled = false;
  bool _apoProcessing = false;
  int _apoSampleRate = 0;
  String _apoVersion = '';
  String _apoArch = '';
  int _lastProcessedFrames = 0;
  final bool _headlessTestMode;

  ViperState({
    required SharedMemoryService shm,
    required SettingsService settings,
    bool initialUiVisible = true,
  }) : _shm = shm,
       _settings = settings,
       _fileManager = ProfileFileManager(),
       _headlessTestMode = false,
       _uiVisible = initialUiVisible {
    _shm.open();
    _bulk.open();
    final device = _deviceDetection.detectActiveDeviceDetailed();
    _wiredDeviceInfo = device;
    _activeDeviceType = device.isHeadphone ? 0 : 1;
    _fxType = _activeDeviceType;
    _currentDeviceId = device.id;
    _currentDeviceName = device.name;
    _log.info(
      'Init: device=${device.isHeadphone ? "headphone" : "speaker"}, name=${device.name}, wired=${device.isWired}, bus=${device.busLabel}, fmt=${device.codecLabel}@${device.sampleRate}Hz',
    );
    _isLoadingFileLists = true;
    unawaited(refreshFileListsAsync());
    _statusTimer = Timer.periodic(
      const Duration(milliseconds: 200),
      (_) => _refreshApoStatus(),
    );
    _refreshApoStatus();
    _syncStatsScheduler();
  }

  /// Headless test constructor: skips real Win32 SHM/BulkData, COM MMDevice,
  /// registry queries, AppData disk writes, and periodic timers so unit and
  /// widget tests remain 100% deterministic with zero side effects on disk.
  @visibleForTesting
  ViperState.forTest({
    SettingsService? settings,
    ProfileFileManager? fileManager,
    WiredDeviceInfo? wiredDeviceInfo,
    List<String>? presetFiles,
    List<String>? ddcFiles,
    List<String>? kernelFiles,
    List<String>? liveprogFiles,
    bool apoConnected = true,
    bool apoProcessing = true,
    int apoSampleRate = 192000,
    String apoVersion = '2.1.4',
  }) : _shm = SharedMemoryService(),
       _settings = settings ?? SettingsService.inMemory(),
       _fileManager = fileManager ?? ProfileFileManager.inMemory(),
       _headlessTestMode = true {
    final device = wiredDeviceInfo ?? const WiredDeviceInfo();
    _wiredDeviceInfo = device;
    _activeDeviceType = device.isHeadphone ? 0 : 1;
    _fxType = _activeDeviceType;
    _currentDeviceId = device.id;
    _currentDeviceName = device.name;
    _driverInstalled = apoConnected;
    _apoProcessing = apoProcessing;
    _apoSampleRate = apoSampleRate;
    _apoVersion = apoVersion;
    if (presetFiles != null) {
      _presetFiles = List<String>.from(presetFiles);
    }
    if (ddcFiles != null) {
      _ddcFiles = List<String>.from(ddcFiles);
    }
    if (kernelFiles != null) {
      _kernelFiles = List<String>.from(kernelFiles);
    }
    if (liveprogFiles != null) {
      _liveprogFiles = List<String>.from(liveprogFiles);
    }
  }

  bool get isHeadlessTestMode => _headlessTestMode;
  bool get uiVisible => _uiVisible;
  bool get isLoadingFileLists => _isLoadingFileLists;

  /// Tells ViperState whether any GUI window is visible on screen. When hidden
  /// to System Tray, minimized, or cold-booted via `--autostart`, the VSync
  /// stats frame callback is cancelled completely (0 wakeups/s) and APO
  /// visualizer heartbeats stop so both Flutter and audiodg.exe drop to near-0% idle CPU.
  void setUiVisible(bool visible) {
    if (_disposed || _uiVisible == visible) return;
    _uiVisible = visible;
    if (_headlessTestMode) return;
    _syncStatsScheduler();
    if (visible && _apoProcessing) {
      _refreshStats();
    }
  }

  /// Idempotent VSync stats scheduler: locks SHM reads to exact DWM VSync
  /// (eliminating Windows 15.625 ms timer quantization -> 31.25 ms ~32 Hz
  /// stalls) while pacing at 12.5 ms so 144/180/240 Hz monitors hit exact
  /// integer divisors (60-75 Hz, zero scroll speedup) and halting with 0
  /// wakeups when hidden to tray or when APO audio is idle.
  void _syncStatsScheduler() {
    if (_disposed || _headlessTestMode) return;
    final bool shouldRun = _uiVisible && _apoProcessing;
    if (!shouldRun) {
      _statsPaceTimer?.cancel();
      _statsPaceTimer = null;
      if (_statsFrameCallbackId != null) {
        try {
          SchedulerBinding.instance.cancelFrameCallbackWithId(_statsFrameCallbackId!);
        } catch (_) {}
        _statsFrameCallbackId = null;
      }
      if (!_apoProcessing && !_statsIdle) {
        _statsIdle = true;
        statsNotifier.value = SharedStats();
      }
      return;
    }
    if (_statsFrameCallbackId != null || _statsPaceTimer != null) return;
    _lastStatsFrameUs = 0;
    _armStatsVsyncFrame();
  }

  void _armStatsVsyncFrame() {
    if (_disposed || _headlessTestMode || !_uiVisible || !_apoProcessing) {
      return;
    }
    if (_statsFrameCallbackId != null) return;
    try {
      _statsFrameCallbackId = SchedulerBinding.instance.scheduleFrameCallback(
        _onStatsVsyncFrame,
      );
    } catch (_) {
      _statsFrameCallbackId = null;
    }
  }

  void _onStatsVsyncFrame(Duration timestamp) {
    _statsFrameCallbackId = null;
    if (_disposed || _headlessTestMode || !_uiVisible || !_apoProcessing) {
      return;
    }
    final int nowUs = timestamp.inMicroseconds;
    final int elapsedUs = _lastStatsFrameUs == 0 ? _statsFrameMinIntervalUs : (nowUs - _lastStatsFrameUs);
    if (_lastStatsFrameUs == 0 || elapsedUs >= _statsFrameMinIntervalUs || nowUs < _lastStatsFrameUs) {
      _lastStatsFrameUs = nowUs;
      _refreshStats();
      if (!_disposed && _uiVisible && _apoProcessing) {
        _armStatsVsyncFrame();
      }
      return;
    }
    // On high-refresh (144-240 Hz) monitors, avoid pumping empty BeginFrame
    // ticks when >4 ms remain until the next 12.5 ms stats slot.
    final int remainingUs = _statsFrameMinIntervalUs - elapsedUs;
    if (remainingUs > 4000) {
      _statsPaceTimer?.cancel();
      _statsPaceTimer = Timer(
        Duration(microseconds: remainingUs - 2000),
        () {
          _statsPaceTimer = null;
          _armStatsVsyncFrame();
        },
      );
    } else if (!_disposed && _uiVisible && _apoProcessing) {
      _armStatsVsyncFrame();
    }
  }
  double get peakVolume => _audioMeter.getPeakVolume();
  SharedStats get stats => statsNotifier.value;

  ModeState get active => _active;

  bool get masterEnabled => _masterEnabled;
  // When LUFS Match is ON, keep C++ masterEnabled=1 while dryBypassActive=1 runs
  // matched dry audition cleanly inside ViPER::process()!
  bool get effectiveMasterEnabled =>
      _masterEnabled && (!_tempBypass || _loudnessMatchBypass);
  bool get tempBypass => _tempBypass;
  bool get loudnessMatchBypass => _loudnessMatchBypass;
  int get systemVolumePct => _systemVolumePct;
  int get eqSoloBandIndex => _eqSoloBandIndex;
  int get signalGenMode => _signalGenMode;
  double get signalGenFreqHz => _signalGenFreqHz;
  double get signalGenLevelDb => _signalGenLevelDb;
  bool get signalGenReplaceAudio => _signalGenReplaceAudio;
  bool get globalHotkeysEnabled => _globalHotkeysEnabled;
  List<String> get quickPresetSlots => _quickPresetSlots;
  bool get autoAppProfilesEnabled => _autoAppProfilesEnabled;
  Map<String, String> get appProfileRules => _appProfileRules;
  String? get activeAutoAppExe => _activeAutoAppExe;
  String? get activeAutoAppPreset => _activeAutoAppPreset;
  List<ActiveAudioSession> get liveAudioSessions => _liveAudioSessions;
  String get activePresetName => _activePresetName;
  bool get applyPresetToCurrentMode => _applyPresetToCurrentMode;

  void setApplyPresetToCurrentMode(bool value) {
    if (_applyPresetToCurrentMode == value) return;
    _applyPresetToCurrentMode = value;
    notifyListeners();
  }

  int get monitorMode => _monitorMode;
  int get abActiveSlot => _abActiveSlot;
  bool get abActiveIsB => _abActiveSlot == 1;
  bool get abBInitialized => _abBInitialized;

  void setLoudnessMatchBypass(bool enabled) {
    if (_loudnessMatchBypass == enabled) return;
    _loudnessMatchBypass = enabled;
    notifyListeners();
    if (!_suppressPush) pushParams();
  }

  void updateSystemVolumePct(int pct) {
    final c = pct.clamp(0, 100);
    if (_systemVolumePct == c) return;
    _systemVolumePct = c;
    if (_active.fletcherMunson.enabled && !_suppressPush) {
      pushParams();
    }
    notifyListeners();
  }

  void setEqSoloBand(int bandIndex) {
    final c = (bandIndex >= 0 && bandIndex < _active.eq.peqBands.length)
        ? bandIndex
        : -1;
    if (_eqSoloBandIndex == c) return;
    _eqSoloBandIndex = c;
    notifyListeners();
    if (!_suppressPush) pushParams();
  }

  void setSignalGenerator({
    int? mode,
    double? freqHz,
    double? levelDb,
    bool? replaceAudio,
  }) {
    if (mode != null) _signalGenMode = mode.clamp(0, 6);
    if (freqHz != null) _signalGenFreqHz = freqHz.clamp(20.0, 20000.0);
    if (levelDb != null) _signalGenLevelDb = levelDb.clamp(-48.0, -3.0);
    if (replaceAudio != null) _signalGenReplaceAudio = replaceAudio;
    notifyListeners();
    if (!_suppressPush) pushParams();
  }

  void setGlobalHotkeysEnabled(bool enabled) {
    // Global Studio Hotkeys were permanently retired in v2.1.4.
    if (_globalHotkeysEnabled) {
      _globalHotkeysEnabled = false;
      notifyListeners();
    }
  }

  void setQuickPresetSlot(int slot, String presetName) {
    if (slot < 0 || slot >= 4) return;
    _quickPresetSlots[slot] = presetName;
    notifyListeners();
    _scheduleSave();
  }

  void setAutoAppProfilesEnabled(bool enabled) {
    if (_autoAppProfilesEnabled == enabled) return;
    _autoAppProfilesEnabled = enabled;
    if (!enabled) {
      _restorePreAutoAppIfNeeded();
    }
    notifyListeners();
    _scheduleSave();
  }

  void setAppProfileRule(String exeName, String presetName) {
    final key = exeName.trim().toLowerCase();
    if (key.isEmpty) return;
    if (presetName.isEmpty) {
      _appProfileRules.remove(key);
    } else {
      _appProfileRules[key] = presetName;
    }
    notifyListeners();
    _scheduleSave();
  }

  void removeAppProfileRule(String exeName) {
    final key = exeName.trim().toLowerCase();
    _appProfileRules.remove(key);
    if (_activeAutoAppExe == key) {
      _restorePreAutoAppIfNeeded();
    }
    notifyListeners();
    _scheduleSave();
  }

  Future<void> refreshLiveAudioSessions() async {
    if (_disposed || _headlessTestMode) return;
    final sessions = await StudioAutomationService.instance.listAudioSessions();
    if (_disposed) return;
    _liveAudioSessions = sessions;
    if (_autoAppProfilesEnabled && _appProfileRules.isNotEmpty) {
      String? matchedExe;
      String? matchedPreset;
      for (final s in sessions) {
        if (!s.active) continue;
        final k = s.exe.toLowerCase();
        final p = _appProfileRules[k];
        if (p != null && p.isNotEmpty) {
          matchedExe = k;
          matchedPreset = p;
          break;
        }
      }
      if (matchedPreset != null && matchedPreset != _activeAutoAppPreset) {
        _preAutoAppBackup ??= _active.clone();
        _activeAutoAppExe = matchedExe;
        _activeAutoAppPreset = matchedPreset;
        _log.info('Auto-Profile matched "$matchedExe" -> loading preset "$matchedPreset"');
        loadPreset(matchedPreset);
      } else if (matchedPreset == null && _activeAutoAppPreset != null) {
        _restorePreAutoAppIfNeeded();
      }
    }
    notifyListeners();
  }

  void _restorePreAutoAppIfNeeded() {
    final backup = _preAutoAppBackup;
    _preAutoAppBackup = null;
    _activeAutoAppExe = null;
    _activeAutoAppPreset = null;
    if (backup != null) {
      _log.info('Auto-Profile app stopped -> restoring previous settings');
      _loadModeToActive(backup);
      pushParams();
      reloadAllBulkData();
    }
  }

  void setTempBypass(bool active) {
    if (_tempBypass == active) return;
    _tempBypass = active;
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
    }
  }

  void setMonitorMode(int mode) {
    final clamped = mode.clamp(0, 10);
    if (_monitorMode == clamped) return;
    _monitorMode = clamped;
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
    }
  }

  void _cancelDebouncedBulkSlot(int slot) {
    _pendingDebouncedBulkSlots.remove(slot);
    if (_pendingDebouncedBulkSlots.isEmpty) {
      _presetBulkDebounceTimer?.cancel();
      _presetBulkDebounceTimer = null;
    }
  }

  /// Cancels pending save/debounce timers prior to overwriting AppData during
  /// a Studio Backup restore so stale pre-restore state cannot race disk writes.
  void cancelPendingTimersForRestore() {
    _saveTimer?.cancel();
    _saveTimer = null;
    _presetBulkDebounceTimer?.cancel();
    _presetBulkDebounceTimer = null;
    _pendingDebouncedBulkSlots.clear();
    _liveprogDebounceTimer?.cancel();
    _liveprogDebounceTimer = null;
    _pendingLiveprogScript = null;
  }

  void switchAbSlot(int targetSlot) {
    final slot = targetSlot == 1 ? 1 : 0;
    if (slot == _abActiveSlot) return;
    _presetBulkDebounceTimer?.cancel();
    _presetBulkDebounceTimer = null;
    _pendingDebouncedBulkSlots.clear();

    // Save current live DSP state into the slot we're leaving.
    if (_abActiveSlot == 0) {
      _abSlotA.copyFrom(_active);
    } else {
      _abSlotB.copyFrom(_active);
    }

    // First time entering B? Clone A -> B so the user starts from their exact chain.
    if (slot == 1 && !_abBInitialized) {
      _abSlotB.copyFrom(_active);
      _abBInitialized = true;
    }

    final prevDdc = _active.ddc.device;
    final prevKernel = _active.convolver.kernel;
    final prevIrOptMode = _active.convolver.irOptMode;
    final prevArbText = _active.arbEq.kernel;
    final prevArbLin = _active.arbEq.linearPhase;
    final prevLiveprogPath = _active.liveprog.selectedScriptPath;

    _abActiveSlot = slot;
    final incoming = slot == 0 ? _abSlotA : _abSlotB;
    _loadModeToActive(incoming);
    if (!_suppressPush) {
      pushParams();
      // Only reload BulkData slots that actually changed between A and B -> instant glitch-free compare!
      if (_active.ddc.device != prevDdc) {
        if (_active.ddc.device.isNotEmpty) {
          unawaited(_pushDdcAsync(_active.ddc.device));
        } else {
          ++_ddcLoadGen;
          final ok = _bulk.clearDdc();
          _loadedDdcKey = ok ? '' : null;
        }
      }
      if (_active.convolver.kernel != prevKernel ||
          _active.convolver.irOptMode != prevIrOptMode) {
        if (_active.convolver.kernel.isNotEmpty) {
          unawaited(_loadConvolverKernel(_active.convolver.kernel));
        } else {
          ++_convolverLoadGen;
          final ok = _bulk.unloadConvolverKernel();
          _loadedKernelKey = ok ? '' : null;
        }
      }
      if (_active.arbEq.kernel != prevArbText ||
          _active.arbEq.linearPhase != prevArbLin) {
        _syncArbEqSlot();
      }
      if (_active.liveprog.selectedScriptPath != prevLiveprogPath ||
          _loadedLiveprogKey !=
              _canonicalLiveprogKey(
                _active.liveprog.selectedScriptPath,
                _active.liveprog.paramValues,
              )) {
        _syncLiveprogSlot();
      }
      _scheduleSave();
    }
  }

  void copyActiveToOtherAbSlot() {
    if (_abActiveSlot == 0) {
      _abSlotB.copyFrom(_active);
    } else {
      _abSlotA.copyFrom(_active);
    }
    _abBInitialized = true;
    notifyListeners();
  }

  int get outputVolume => _active.out.volume;
  set outputVolume(int v) {
    if (_active.out.volume == v) return;
    _active.out.volume = v;
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }

  int get activeDeviceType => _activeDeviceType;
  String get currentDeviceId => _currentDeviceId;
  String get currentDeviceName => _currentDeviceName;
  WiredDeviceInfo get wiredDeviceInfo => _wiredDeviceInfo;

  bool get apoConnected => _driverInstalled;
  bool get apoProcessing => _apoProcessing;
  int get apoSampleRate => _apoSampleRate;
  String get apoVersion => _apoVersion;
  String get apoArch => _apoArch;
  List<String> get ddcFiles => _ddcFiles;
  List<String> get kernelFiles => _kernelFiles;
  List<String> get presetFiles => _presetFiles;
  List<String> get eqPresetFiles => _eqPresetFiles;
  List<String> get dsPresetFiles => _dsPresetFiles;
  List<String> get liveprogFiles => _liveprogFiles;
  ProfileFileManager get fileManager => _fileManager;
  ConvolverKernelMeta? get convolverMeta => _bulk.lastKernelMeta;
  String? get lastBulkError => _lastBulkError;
  ProfileFileType? get lastBulkErrorType => _lastBulkErrorType;
  bool get autoRememberEndpointProfile => _autoRememberEndpointProfile;

  void setAutoRememberEndpointProfile(bool enabled) {
    if (_autoRememberEndpointProfile == enabled) return;
    _autoRememberEndpointProfile = enabled;
    notifyListeners();
    _scheduleSave();
  }

  void _emitMissingAsset(String title, String detail) {
    if (_disposed) return;
    missingAssetNotifier.value = (
      id: ++_missingAssetNoticeSeq,
      title: title,
      detail: detail,
    );
  }

  void clearMissingAssetNotice() {
    if (_disposed) return;
    if (missingAssetNotifier.value != null) {
      missingAssetNotifier.value = null;
    }
  }

  void _setBulkError(ProfileFileType? type, String? message) {
    _lastBulkError = message;
    _lastBulkErrorType = message != null ? type : null;
  }

  void _clearBulkError(ProfileFileType type) {
    if (_lastBulkErrorType == type || _lastBulkErrorType == null) {
      _lastBulkError = null;
      _lastBulkErrorType = null;
    }
  }

  @visibleForTesting
  LiveprogConsoleSnapshot? Function()? debugLiveprogConsoleReader;

  LiveprogConsoleSnapshot? readLiveprogConsole() {
    final override = debugLiveprogConsoleReader;
    if (override != null) return override();
    if (_headlessTestMode) return null;
    return _liveprogConsole.read();
  }

  Future<void> init() async {
    _audioMeter.init();
    _sharedStats.init();
    // Global hotkeys retired in v2.1.4: ensure zero background Win32 RegisterHotKey hooks.
    unawaited(StudioAutomationService.instance.setHotkeysEnabled(false));
    _appSessionTimer?.cancel();
    _appSessionTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) {
        if (_autoAppProfilesEnabled) {
          unawaited(refreshLiveAudioSessions());
        }
      },
    );
    unawaited(_installBundledLiveprogScripts());
  }

  /// Copies bundled JDSP4Linux `.eel` stock scripts into the Liveprog folder
  /// if missing so users have instant access to real EEL2 effects out of the box.
  Future<void> _installBundledLiveprogScripts() async {
    if (_disposed || _headlessTestMode || _fileManager.isInMemory) return;
    try {
      final dirPath = _fileManager.directoryPath(ProfileFileType.liveprog);
      if (dirPath.isEmpty) return;
      final dir = Directory(dirPath);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      if (_disposed) return;
      final eelAssets = manifest
          .listAssets()
          .where((k) {
            final lower = k.toLowerCase();
            return lower.startsWith('assets/liveprog/') &&
                (lower.endsWith('.eel') || lower.endsWith('.eel2'));
          })
          .toList();
      int installed = 0;
      for (final asset in eelAssets) {
        if (_disposed) return;
        try {
          final rawName = asset.split('/').last;
          final name = Uri.decodeComponent(rawName);
          if (name.isEmpty ||
              name == '.' ||
              name == '..' ||
              name.contains('/') ||
              name.contains('\\')) {
            continue;
          }
          final target = File('${dir.path}\\$name');
          if (!await target.exists()) {
            final data = await rootBundle.load(asset);
            final bytes = data.buffer.asUint8List(
              data.offsetInBytes,
              data.lengthInBytes,
            );
            await target.writeAsBytes(bytes, flush: false);
            installed++;
          }
        } catch (e) {
          _log.warning('Skipped installing bundled script "$asset": $e');
        }
      }
      if (installed > 0 && !_disposed) {
        _log.info('Installed $installed bundled JDSP4Linux EEL2 scripts into Liveprog/');
        unawaited(refreshFileListsAsync(onlyType: ProfileFileType.liveprog));
      }
    } catch (e) {
      _log.warning('Skipped installing bundled EEL2 scripts: $e');
    }
  }

  void rememberVisualizerPrefs(Map<String, dynamic> prefs) {
    final s = _settings;
    if (s is ThemeAwareSettingsService) {
      s.rememberAuxKeys(prefs);
    }
  }

  void update(void Function(ModeState s) mutate) {
    mutate(_active);
    if (_eqSoloBandIndex >= _active.eq.peqBands.length) {
      _eqSoloBandIndex = -1;
    }
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }

  /// Removes PEQ band at [index] while keeping `eqSoloBandIndex` synchronized
  /// (clears if deleting the soloed band, shifts left if deleting before it).
  void removePeqBandAt(int index) {
    final bands = _active.eq.peqBands;
    if (index < 0 || index >= bands.length) return;
    bands.removeAt(index);
    if (_eqSoloBandIndex == index) {
      _eqSoloBandIndex = -1;
    } else if (_eqSoloBandIndex > index) {
      _eqSoloBandIndex -= 1;
    }
    if (_eqSoloBandIndex >= bands.length) {
      _eqSoloBandIndex = -1;
    }
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }

  set masterEnabled(bool v) {
    if (_masterEnabled == v) return;
    _log.info('Master ${v ? "enabled" : "disabled"}');
    _masterEnabled = v;
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }

  int get fxType => _fxType;
  set fxType(int value) {
    if (_fxType == value) return;
    _log.info('FX type: $_fxType -> $value');
    _saveActiveToMode();
    _fxType = value;
    final mode = _fxType == 0 ? _headphoneState : _speakerState;
    _loadModeToActive(mode);
    if (_autoRememberEndpointProfile && _currentDeviceId.isNotEmpty) {
      _saveCurrentDeviceSettings();
    }
    pushParams();
    reloadAllBulkData();
    _scheduleSave();
  }

  void setDdcEnabled(bool v) {
    if (_active.ddc.enabled == v) return;
    _active.ddc.enabled = v;
    _clearBulkError(ProfileFileType.ddc);
    if (v && _active.ddc.device.isNotEmpty) {
      unawaited(_pushDdcAsync(_active.ddc.device));
    }
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }

  Future<bool> _pushDdcAsync(String device, {bool force = false}) async {
    if (_disposed || _headlessTestMode || _fileManager.isInMemory) return true;
    if (force) {
      // Clear cached key BEFORE first await so a concurrent non-forced call
      // cannot hit the stale cache and cancel this forced reload!
      _loadedDdcKey = null;
    } else if (_loadedDdcKey == device) {
      ++_ddcLoadGen;
      return true;
    }
    final gen = ++_ddcLoadGen;
    final path = _fileManager.filePath(device, ProfileFileType.ddc);
    try {
      final file = File(path);
      if (!await file.exists()) {
        if (_disposed || gen != _ddcLoadGen) return false;
        _loadedDdcKey = null;
        _setBulkError(ProfileFileType.ddc, 'DDC file not found: $device');
        _log.warning(_lastBulkError!);
        if (_active.ddc.enabled) {
          final presetHint = _activePresetName.isNotEmpty
              ? ' (preset "$_activePresetName")'
              : '';
          _emitMissingAsset(
            'Missing ViPER-DDC',
            'File "$device" was not found in DDC/ folder$presetHint.',
          );
        }
        notifyListeners();
        return false;
      }
      final bytes = await file.readAsBytes();
      if (_disposed || gen != _ddcLoadGen) return false; // superseded by newer selection
      if (bytes.isEmpty) {
        _loadedDdcKey = null;
        _setBulkError(
          ProfileFileType.ddc,
          'DDC file "$device" is empty (0 bytes), skipped',
        );
        _log.warning(_lastBulkError!);
        notifyListeners();
        return false;
      }
      final ok = _bulk.loadDdcFile(Uint8List.fromList(bytes), label: device);
      if (_disposed || gen != _ddcLoadGen) return false;
      _loadedDdcKey = ok ? device : null;
      if (!ok) {
        _setBulkError(
          ProfileFileType.ddc,
          _bulk.lastDdcError ??
              'DDC file "$device" contains no valid SR_ coefficients',
        );
      } else {
        _clearBulkError(ProfileFileType.ddc);
        clearMissingAssetNotice();
      }
      notifyListeners();
      return ok;
    } catch (e) {
      if (_disposed || gen != _ddcLoadGen) return false;
      _loadedDdcKey = null;
      _setBulkError(ProfileFileType.ddc, 'DDC load failed ($device): $e');
      _log.error(_lastBulkError!);
      notifyListeners();
      return false;
    }
  }

  /// Imports a headphone profile from the built-in JDSP4Linux DDC database
  /// into `%APPDATA%\ViPER4Windows\DDC\` and activates it immediately!
  Future<void> applyBuiltInDdc(BuiltInDdcEntry entry) async {
    final safeName = '${entry.displayName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')}.vdc';
    final path = _fileManager.filePath(safeName, ProfileFileType.ddc);
    try {
      if (!_headlessTestMode && !_fileManager.isInMemory) {
        await File(path).writeAsString(entry.vdcText);
        if (_disposed) return;
      }
      registerFile(safeName, ProfileFileType.ddc);
      unawaited(refreshFileListsAsync(onlyType: ProfileFileType.ddc));
      _active.ddc.device = safeName;
      _active.ddc.enabled = true;
      ++_ddcLoadGen;
      _loadedDdcKey = null;
      if (!_headlessTestMode) {
        final ok = _bulk.loadDdcText(entry.vdcText, label: safeName);
        _loadedDdcKey = ok ? safeName : null;
      }
      _clearBulkError(ProfileFileType.ddc);
      notifyListeners();
      if (!_suppressPush) {
        pushParams();
        _scheduleSave();
      }
    } catch (e) {
      _log.error('Failed to apply built-in DDC "${entry.displayName}": $e');
    }
  }

  void setBs2bEnabled(bool v) {
    if (_active.bs2b.enabled == v) return;
    _active.bs2b.enabled = v;
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }

  void setBs2bPreset(int fcut, int feed) {
    final cf = fcut.clamp(300, 2000);
    final cfd = feed.clamp(10, 150);
    if (_active.bs2b.fcut == cf && _active.bs2b.feed == cfd) return;
    _active.bs2b.fcut = cf;
    _active.bs2b.feed = cfd;
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }

  void setBs2bFcut(int v) {
    final clamped = v.clamp(300, 2000);
    if (_active.bs2b.fcut == clamped) return;
    _active.bs2b.fcut = clamped;
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }

  void setBs2bFeed(int v) {
    final clamped = v.clamp(10, 150);
    if (_active.bs2b.feed == clamped) return;
    _active.bs2b.feed = clamped;
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }

  void setDdcDevice(String device, {bool forceReload = false}) {
    if (!forceReload && _active.ddc.device == device) return;
    _cancelDebouncedBulkSlot(0);
    _active.ddc.device = device;
    _clearBulkError(ProfileFileType.ddc);
    if (!_headlessTestMode) {
      if (device.isEmpty) {
        ++_ddcLoadGen;
        final ok = _bulk.clearDdc();
        _loadedDdcKey = ok ? '' : null;
      } else {
        // Always stage into persistent Slot 0 (even if currently OFF) so
        // toggling DDC ON is instant and zero-latency!
        unawaited(_pushDdcAsync(device, force: forceReload));
      }
    }
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }

  /// Assign current DDC device to quick-select slot [0..3].
  void setDdcSlot(int index, String deviceName) {
    if (index < 0 || index >= _active.ddc.slots.length) return;
    if (_active.ddc.slots[index] == deviceName) return;
    _active.ddc.slots[index] = deviceName;
    notifyListeners();
    if (!_suppressPush) {
      _scheduleSave();
    }
  }

  /// Activate the DDC stored in quick-select slot [0..3].
  void activateDdcSlot(int index) {
    if (index < 0 || index >= _active.ddc.slots.length) return;
    final name = _active.ddc.slots[index];
    if (name.isEmpty) return;
    setDdcDevice(name);
  }

  void setArbEqEnabled(bool v) {
    if (_active.arbEq.enabled == v) return;
    _active.arbEq.enabled = v;
    if (!_headlessTestMode && v && _active.arbEq.kernel.isNotEmpty) {
      _syncArbEqSlot();
    }
    update((s) {});
  }

  void setArbEqLinearPhase(bool linearPhase) {
    if (_active.arbEq.linearPhase == linearPhase) return;
    _cancelDebouncedBulkSlot(2);
    _active.arbEq.linearPhase = linearPhase;
    if (!_headlessTestMode && _active.arbEq.kernel.isNotEmpty) {
      _syncArbEqSlot();
    }
    update((s) {});
  }

  void loadArbEqConfig(String config) {
    if (_headlessTestMode) return;
    final ok = _bulk.loadArbEqConfig(config, linearPhase: _active.arbEq.linearPhase);
    _loadedArbEqKey = ok ? '${_active.arbEq.linearPhase ? 1 : 0}|$config' : null;
  }

  @visibleForTesting
  bool Function(String script)? debugLoadLiveprogHandler;

  bool _dispatchLiveprogScript(String script) {
    final override = debugLoadLiveprogHandler;
    if (override != null) return override(script);
    return _bulk.loadLiveprogScript(script);
  }

  void loadLiveprogScript(String script, {bool force = false}) {
    if (_disposed) return;
    if (_headlessTestMode && debugLoadLiveprogHandler == null) return;
    _cancelDebouncedBulkSlot(3);
    // Always cancel any pending stale debounce timer first so A -> B -> A within
    // 120ms cannot let the stale B timer overwrite A in audiodg.exe!
    _liveprogDebounceTimer?.cancel();
    _liveprogDebounceTimer = null;
    _pendingLiveprogScript = null;
    if (!force && script == _lastSentLiveprogScript) return;
    if (force) {
      final ok = _dispatchLiveprogScript(script);
      _lastSentLiveprogScript = ok ? script : '';
      _loadedLiveprogKey = ok
          ? _canonicalLiveprogKey(
              _active.liveprog.selectedScriptPath,
              _active.liveprog.paramValues,
            )
          : null;
      return;
    }
    _pendingLiveprogScript = script;
    _liveprogDebounceTimer = Timer(const Duration(milliseconds: 120), () {
      _liveprogDebounceTimer = null;
      if (_disposed) return;
      final pending = _pendingLiveprogScript;
      _pendingLiveprogScript = null;
      if (pending != null && pending != _lastSentLiveprogScript) {
        final ok = _dispatchLiveprogScript(pending);
        _lastSentLiveprogScript = ok ? pending : '';
        _loadedLiveprogKey = ok
            ? _canonicalLiveprogKey(
                _active.liveprog.selectedScriptPath,
                _active.liveprog.paramValues,
              )
            : null;
      }
    });
  }

  void setArbEqKernel(String v) {
    if (_active.arbEq.kernel == v) return;
    _cancelDebouncedBulkSlot(2);
    _active.arbEq.kernel = v;
    if (!_headlessTestMode) {
      _syncArbEqSlot();
    }
    update((s) {});
  }

  Future<void> setConvolverEnabled(bool v) async {
    if (_active.convolver.enabled == v) return;
    _active.convolver.enabled = v;
    _clearBulkError(ProfileFileType.kernel);
    notifyListeners();
    if (!_headlessTestMode && v && _active.convolver.kernel.isNotEmpty) {
      // Load into persistent Slot 1 off the UI isolate before pushing enable=true.
      final res = await _loadConvolverKernel(_active.convolver.kernel);
      if (_disposed || res.superseded) return;
    }
    if (!_suppressPush && _active.convolver.enabled == v) {
      pushParams();
      _scheduleSave();
    }
  }

  Future<void> setConvolverKernel(String kernel, {bool forceReload = false}) async {
    if (!forceReload && _active.convolver.kernel == kernel) return;
    _cancelDebouncedBulkSlot(1);
    _active.convolver.kernel = kernel;
    _clearBulkError(ProfileFileType.kernel);
    // Notify immediately so pickers/labels update without waiting for 192 kHz IR resample!
    notifyListeners();
    if (!_headlessTestMode) {
      if (kernel.isEmpty) {
        ++_convolverLoadGen;
        final ok = _bulk.unloadConvolverKernel();
        _loadedKernelKey = ok ? '' : null;
      } else {
        // Always stage into persistent Slot 1 off the UI isolate.
        final res = await _loadConvolverKernel(kernel, force: forceReload);
        if (_disposed || res.superseded) return;
      }
    }
    if (!_suppressPush && _active.convolver.kernel == kernel) {
      pushParams();
      _scheduleSave();
    }
  }

  void setConvolverGainDb(double gainDb) {
    final clamped = gainDb.clamp(-24.0, 12.0);
    if ((_active.convolver.gainDb - clamped).abs() < 0.01) return;
    _active.convolver.gainDb = clamped;
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }

  Future<void> setConvolverIrOptMode(int mode) async {
    final clamped = mode.clamp(0, 2);
    if (_active.convolver.irOptMode == clamped) return;
    _active.convolver.irOptMode = clamped;
    notifyListeners();
    if (!_headlessTestMode && _active.convolver.kernel.isNotEmpty) {
      final res = await _loadConvolverKernel(_active.convolver.kernel, force: true);
      if (_disposed || res.superseded) return;
    }
    if (!_suppressPush && _active.convolver.irOptMode == clamped) {
      pushParams();
      _scheduleSave();
    }
  }

  // Non-async static isolate trampolines guarantee zero `this` / _Timer capture!
  static Future<PreparedConvolverPayload> _runPrepareConvolverIsolate(
    String path,
    String kernelName,
    int targetSampleRate,
    int irOptMode,
  ) {
    return Isolate.run(
      () => BulkDataService.prepareConvolverPayloadFromFile(
        path,
        kernelName,
        targetSampleRate: targetSampleRate,
        irOptMode: irOptMode,
      ),
    );
  }

  static Future<List<String>> _runScanV4aCandidatesIsolate(
    String presetDirPath,
  ) {
    return Isolate.run(() {
      final dir = Directory(presetDirPath);
      if (!dir.existsSync()) return <String>[];
      final hits = <String>[];
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final lower = entity.path.toLowerCase();
        if (lower.endsWith('.xml') || lower.endsWith('.txt')) {
          hits.add(entity.path);
        }
      }
      return hits;
    });
  }

  Future<({bool ok, bool superseded})> _loadConvolverKernel(
    String kernelName, {
    bool force = false,
  }) async {
    if (_disposed) return (ok: false, superseded: true);
    if (_headlessTestMode || _fileManager.isInMemory) {
      return (ok: true, superseded: false);
    }
    final targetSr = _apoSampleRate >= 8000 ? _apoSampleRate : 48000;
    final irOptMode = _active.convolver.irOptMode;
    final key = '$kernelName|$targetSr|$irOptMode';
    if (force) {
      // Clear cached key BEFORE first await so a concurrent non-forced call
      // cannot hit the stale cache and cancel this forced resample/upload!
      _loadedKernelKey = null;
    } else if (_loadedKernelKey == key) {
      ++_convolverLoadGen;
      return (ok: true, superseded: false);
    }
    final gen = ++_convolverLoadGen;
    final path = _fileManager.filePath(kernelName, ProfileFileType.kernel);
    try {
      // File read, WAV/IRS decode, silence trim, normalization, and Lanczos-3
      // sinc resampling all execute inside a background isolate so 192 kHz IR
      // switches never drop a single Flutter frame!
      final prepared = await _runPrepareConvolverIsolate(
        path,
        kernelName,
        targetSr,
        irOptMode,
      );
      if (_disposed || gen != _convolverLoadGen) {
        return (ok: false, superseded: true);
      }
      final ok = _bulk.writePreparedConvolverKernel(prepared, kernelName);
      if (_disposed || gen != _convolverLoadGen) {
        return (ok: false, superseded: true);
      }
      _loadedKernelKey = ok ? key : null;
      if (!ok) {
        final errMsg = prepared.error ??
            _bulk.lastConvolverError ??
            'Could not decode IR "$kernelName" (needs 1/2/4-ch WAV or IRS)';
        _setBulkError(ProfileFileType.kernel, errMsg);
        if (_active.convolver.enabled &&
            errMsg.toLowerCase().contains('not found')) {
          final presetHint = _activePresetName.isNotEmpty
              ? ' (preset "$_activePresetName")'
              : '';
          _emitMissingAsset(
            'Missing Convolver IR',
            'File "$kernelName" was not found in Kernel/ folder$presetHint.',
          );
        }
      } else {
        _clearBulkError(ProfileFileType.kernel);
        clearMissingAssetNotice();
      }
      notifyListeners();
      return (ok: ok, superseded: false);
    } catch (e) {
      if (_disposed || gen != _convolverLoadGen) {
        return (ok: false, superseded: true);
      }
      _loadedKernelKey = null;
      _setBulkError(
        ProfileFileType.kernel,
        'Convolver load exception ($kernelName): $e',
      );
      _log.error(_lastBulkError!);
      notifyListeners();
      return (ok: false, superseded: false);
    }
  }


  void setDynamicSystemDevice(int v) {
    if (_active.dynamicSystem.device == v) return;
    _active.dynamicSystem.device = v;
    if (v >= 0 && v < DsDevices.builtins.length) {
      final d = DsDevices.builtins[v];
      _active.dynamicSystem.xLow = d.xLow;
      _active.dynamicSystem.xHigh = d.xHigh;
      _active.dynamicSystem.yLow = d.yLow;
      _active.dynamicSystem.yHigh = d.yHigh;
      _active.dynamicSystem.sideGainLow = d.sideGainLow;
      _active.dynamicSystem.sideGainHigh = d.sideGainHigh;
    }
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }



  void addDynEqBand() {
    if (_active.dynamicEq.bandCount >= 8) return;
    final lastFreq = _active.dynamicEq.bandCount == 0
        ? 20
        : _active.dynamicEq.freqs[_active.dynamicEq.bandCount - 1];
    if (lastFreq >= 19995) return;
    _active.dynamicEq.bandCount++;
    _active.dynamicEq.freqs[_active.dynamicEq.bandCount - 1] = (lastFreq + 1000)
        .clamp(lastFreq + 5, 20000);
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }

  void removeDynEqBand(int band) {
    if (_active.dynamicEq.bandCount <= 1) return;
    for (int i = band; i < _active.dynamicEq.bandCount - 1; i++) {
      _active.dynamicEq.freqs[i] = _active.dynamicEq.freqs[i + 1];
      _active.dynamicEq.qs[i] = _active.dynamicEq.qs[i + 1];
      _active.dynamicEq.gains[i] = _active.dynamicEq.gains[i + 1];
      _active.dynamicEq.thresholds[i] = _active.dynamicEq.thresholds[i + 1];
      _active.dynamicEq.attacks[i] = _active.dynamicEq.attacks[i + 1];
      _active.dynamicEq.releases[i] = _active.dynamicEq.releases[i + 1];
      _active.dynamicEq.filterTypes[i] = _active.dynamicEq.filterTypes[i + 1];
    }
    _active.dynamicEq.bandCount--;
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }

  void _saveActiveToMode() {
    final slot = _fxType == 0 ? _headphoneState : _speakerState;
    slot.copyFrom(_active);
  }

  void _loadModeToActive(ModeState mode, {bool notify = true}) {
    _suppressPush = true;
    _active.copyFrom(mode);
    _suppressPush = false;
    if (notify) notifyListeners();
  }

  void pushParams() {
    if (_suppressPush || _headlessTestMode) return;
    final data = SharedParamsSerializer.serialize(this);
    _shm.writeParams(data);
    if (_kVerboseParamsLog) {
      SharedParamsSerializer.logParams(data);
    }
  }

  void handleDeviceTypeChange(OutputDeviceType newType) {
    final newFxType = newType == OutputDeviceType.headphone ? 0 : 1;
    if (newFxType == _activeDeviceType) return;
    _log.info(
      'Device changed: ${_activeDeviceType == 0 ? "headphone" : "speaker"} -> ${newFxType == 0 ? "headphone" : "speaker"}',
    );
    _saveActiveToMode();
    _activeDeviceType = newFxType;
    _fxType = newFxType;
    final source = _fxType == 0 ? _headphoneState : _speakerState;
    _loadModeToActive(source);
    pushParams();
    reloadAllBulkData();
    _scheduleSave();
  }

  void _refreshApoStatus() {
    if (_disposed) return;
    final status = _shm.readApoStatus();
    final wasInstalled = _driverInstalled;
    final wasProcessing = _apoProcessing;
    final wasSampleRate = _apoSampleRate;
    final wasVersion = _apoVersion;

    _driverInstalled = _checkDriverInstalled();
    _apoSampleRate = status.sampleRate;
    _apoVersion = status.version;
    _apoArch = status.arch;

    if (status.processedFrames > 0 && status.processedFrames != _lastProcessedFrames) {
      _inactiveTicks = 0;
      _apoProcessing = true;
    } else {
      _inactiveTicks++;
      if (_inactiveTicks > 15) { // 3.0s debounce (15 * 200ms)
        _apoProcessing = false;
      }
    }
    
    _lastProcessedFrames = status.processedFrames;

    // Full COM device detection (CoCreateInstance + property store) is heavy,
    // so run it once per second instead of on every 200ms status tick.
    _deviceDetectTicks++;
    bool wiredSpecChanged = false;
    if (_deviceDetectTicks >= 5) {
      _deviceDetectTicks = 0;
      final device = _deviceDetection.detectActiveDeviceDetailed();
      if (device.id.isNotEmpty || device.name.isNotEmpty) {
        if (!_wiredDeviceInfo.sameHardwareSpecAs(device)) {
          _wiredDeviceInfo = device;
          wiredSpecChanged = true;
        }
        final detected = device.isHeadphone
            ? OutputDeviceType.headphone
            : OutputDeviceType.speaker;
        final isNewEndpoint =
            _settingsLoaded &&
            device.id != _currentDeviceId &&
            device.id.isNotEmpty;
        if (isNewEndpoint) {
          _handleEndpointSwitched(device.id, device.name, device.isHeadphone);
        } else if (!_autoRememberEndpointProfile) {
          handleDeviceTypeChange(detected);
        }
      }
    }

    if (wasInstalled != _driverInstalled ||
        wasProcessing != _apoProcessing ||
        wasSampleRate != _apoSampleRate ||
        wasVersion != _apoVersion ||
        wiredSpecChanged) {
      if (wasSampleRate != _apoSampleRate && !wiredSpecChanged) {
        // Re-read PKEY_AudioEngine_DeviceFormat immediately on sample-rate change
        final fresh = _deviceDetection.detectActiveDeviceDetailed();
        if (fresh.id.isNotEmpty || fresh.name.isNotEmpty) {
          _wiredDeviceInfo = fresh;
        }
      }
      if (_settingsLoaded && !wasProcessing && _apoProcessing && !_syncedWithLiveApo) {
        // First time APO comes online after GUI launch (e.g. non-admin boot):
        // ensure SHM + persistent BulkData v2 slots are force-populated immediately!
        _syncedWithLiveApo = true;
        pushParams();
        reloadAllBulkData(force: true);
      } else if (wasSampleRate != _apoSampleRate &&
          _apoSampleRate > 0 &&
          _active.convolver.kernel.isNotEmpty) {
        // Only re-upload Convolver when host sample rate actually changed (so IR
        // resamples cleanly to the new stream rate); persistent BulkData v2 slots
        // already survive APO restarts automatically!
        unawaited(_loadConvolverKernel(_active.convolver.kernel));
      }
      if (wasProcessing != _apoProcessing) {
        _syncStatsScheduler();
      }
      notifyListeners();
    }
  }

  // True once statsNotifier has been reset to an empty SharedStats while the
  // DSP is off/idle: lets _refreshStats short-circuit without notifying at
  // 30fps (a getter check like visualizerBands.isNotEmpty is always true
  // because the getter generates a fixed-length list).
  bool _statsIdle = false;

  void _refreshStats() {
    if (_disposed || !_uiVisible) return;
    if (!_apoProcessing) {
      // Dead-band: publish one empty frame, then stop notifying so the
      // visualizer widgets don't repaint 30x/s with all-zero data.
      if (!_statsIdle) {
        _statsIdle = true;
        statsNotifier.value = SharedStats();
      }
      return;
    }
    _statsIdle = false;
    // Liveness signal: lets the APO skip visualizer FFT work when the GUI
    // is closed or idle (heartbeat stops -> APO powers the visualizer down).
    _sharedStats.writeHeartbeat();
    statsNotifier.value = _sharedStats.read();
  }

  bool _cachedDriverInstalled = false;
  DateTime _lastDriverCheckTime = DateTime.fromMillisecondsSinceEpoch(0);
  bool _driverCheckInFlight = false;

  bool _checkDriverInstalled() {
    final now = DateTime.now();
    // The install state rarely changes, so re-check only every 30s and never
    // spawn reg.exe synchronously on the UI isolate: kick off an async query
    // and keep returning the cached value until it lands.
    if (_driverCheckInFlight ||
        now.difference(_lastDriverCheckTime).inSeconds < 30) {
      return _cachedDriverInstalled;
    }
    _lastDriverCheckTime = now;
    _driverCheckInFlight = true;
    _queryDriverRegistry().then((installed) {
      if (_disposed) return;
      _cachedDriverInstalled = installed;
    }).whenComplete(() {
      _driverCheckInFlight = false;
    });
    return _cachedDriverInstalled;
  }

  Future<bool> _queryDriverRegistry() async {
    return ApoRegistrationService.isDriverRegisteredSync();
  }

  void _scheduleSave() {
    if (_headlessTestMode) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), () {
      saveSettings();
    });
  }

  Future<void> saveSettings() async {
    if (_headlessTestMode && !_settings.isInMemory) return;
    _saveActiveToMode();
    if (_autoRememberEndpointProfile) {
      _saveCurrentDeviceSettings();
    }
    final data = <String, dynamic>{
      'masterEnabled': _masterEnabled,
      'fxType': _fxType,
      'headphonePreset': _headphoneState.toJson(),
      'speakerPreset': _speakerState.toJson(),
      'globalHotkeysEnabled': _globalHotkeysEnabled,
      'quickPresetSlots': _quickPresetSlots,
      'autoAppProfilesEnabled': _autoAppProfilesEnabled,
      'appProfileRules': _appProfileRules,
      'autoRememberEndpointProfile': _autoRememberEndpointProfile,
    };
    await _settings.save(data);
    _log.debug('Settings saved');
  }

  void saveSettingsSync() {
    if (_headlessTestMode) return;
    _saveActiveToMode();
    if (_autoRememberEndpointProfile) {
      _saveCurrentDeviceSettings();
    }
    final data = <String, dynamic>{
      'masterEnabled': _masterEnabled,
      'fxType': _fxType,
      'headphonePreset': _headphoneState.toJson(),
      'speakerPreset': _speakerState.toJson(),
      'globalHotkeysEnabled': _globalHotkeysEnabled,
      'quickPresetSlots': _quickPresetSlots,
      'autoAppProfilesEnabled': _autoAppProfilesEnabled,
      'appProfileRules': _appProfileRules,
      'autoRememberEndpointProfile': _autoRememberEndpointProfile,
    };
    _settings.saveSync(data);
  }

  static String _stripJsonExt(String name) => name.replaceFirst(_jsonExtRe, '');

  static String _canonicalLiveprogKey(String path, Map<String, double> params) {
    if (path.isEmpty) return '';
    if (params.isEmpty) return path;
    final keys = params.keys.toList()..sort();
    final buf = StringBuffer(path);
    for (final k in keys) {
      buf
        ..write('|')
        ..write(k)
        ..write('=')
        ..write(params[k]);
    }
    return buf.toString();
  }

  static List<String> _withInsertedSorted(
    List<String> source,
    String item, {
    bool caseInsensitive = false,
  }) {
    if (item.isEmpty) return source;
    if (source.contains(item)) return List<String>.from(source);
    final next = [...source, item];
    if (caseInsensitive) {
      next.sort(ProfileFileManager.compareNamesCaseInsensitive);
    } else {
      next.sort();
    }
    return next;
  }

  static List<String> _withRemoved(List<String> source, String item) {
    if (!source.contains(item)) return source;
    return source.where((e) => e != item).toList();
  }

  void _commitFileList(ProfileFileType type, List<String> rawFiles) {
    switch (type) {
      case ProfileFileType.ddc:
        _ddcFiles = List<String>.from(rawFiles);
        break;
      case ProfileFileType.kernel:
        _kernelFiles = List<String>.from(rawFiles);
        break;
      case ProfileFileType.preset:
        // Re-sort after stripping `.json` so sort order matches savePreset/registerFile
        // even for names containing spaces, parentheses, or hyphens (< ASCII '.').
        _presetFiles = rawFiles.map(_stripJsonExt).toList()..sort();
        final validSet = _presetFiles.toSet();
        _presetIsHpCache.removeWhere((k, _) => !validSet.contains(k));
        _presetInfoCache.removeWhere((k, _) => !validSet.contains(k));
        if (_activePresetName.isNotEmpty && !validSet.contains(_activePresetName)) {
          _activePresetName = '';
        }
        break;
      case ProfileFileType.eqPreset:
        _eqPresetFiles = rawFiles.map(_stripJsonExt).toList()..sort();
        break;
      case ProfileFileType.dsPreset:
        _dsPresetFiles = rawFiles.map(_stripJsonExt).toList()..sort();
        break;
      case ProfileFileType.liveprog:
        _liveprogFiles = List<String>.from(rawFiles)
          ..sort(ProfileFileManager.compareNamesCaseInsensitive);
        break;
    }
  }

  /// Incrementally registers a newly saved/imported file into the in-memory
  /// list with a fresh immutable list reference so UI widgets update in <0.1 ms
  /// without re-scanning 10,000+ AppData files synchronously.
  void registerFile(String fileName, ProfileFileType type) {
    if (fileName.isEmpty) return;
    _fileListGen[type] = (_fileListGen[type] ?? 0) + 1;
    switch (type) {
      case ProfileFileType.ddc:
        _ddcFiles = _withInsertedSorted(_ddcFiles, fileName);
        if (_loadedDdcKey == fileName) _loadedDdcKey = null;
        break;
      case ProfileFileType.kernel:
        _kernelFiles = _withInsertedSorted(_kernelFiles, fileName);
        if (_loadedKernelKey != null &&
            _loadedKernelKey!.startsWith('$fileName|')) {
          _loadedKernelKey = null;
        }
        break;
      case ProfileFileType.preset:
        final clean = _stripJsonExt(fileName);
        _presetFiles = _withInsertedSorted(_presetFiles, clean);
        break;
      case ProfileFileType.eqPreset:
        final clean = _stripJsonExt(fileName);
        _eqPresetFiles = _withInsertedSorted(_eqPresetFiles, clean);
        break;
      case ProfileFileType.dsPreset:
        final clean = _stripJsonExt(fileName);
        _dsPresetFiles = _withInsertedSorted(_dsPresetFiles, clean);
        break;
      case ProfileFileType.liveprog:
        _liveprogFiles = _withInsertedSorted(
          _liveprogFiles,
          fileName,
          caseInsensitive: true,
        );
        break;
    }
    notifyListeners();
  }

  void refreshFileLists({ProfileFileType? onlyType}) {
    if (onlyType != null) {
      _fileListGen[onlyType] = (_fileListGen[onlyType] ?? 0) + 1;
      _commitFileList(onlyType, _fileManager.listFiles(onlyType));
      notifyListeners();
      return;
    }
    for (final t in ProfileFileType.values) {
      _fileListGen[t] = (_fileListGen[t] ?? 0) + 1;
      _commitFileList(t, _fileManager.listFiles(t));
    }
    notifyListeners();
  }

  /// Asynchronous, isolate-backed directory refresh. When [onlyType] is null,
  /// scans all profile directories in ONE single `Isolate.run` call and
  /// commits each type independently only if no newer scan or local mutation won.
  Future<void> refreshFileListsAsync({ProfileFileType? onlyType}) async {
    if (_disposed || _fileManager.isInMemory) {
      _isLoadingFileLists = false;
      return;
    }
    if (onlyType != null) {
      final capturedGen = (_fileListGen[onlyType] ?? 0) + 1;
      _fileListGen[onlyType] = capturedGen;
      final raw = await _fileManager.listFilesAsync(onlyType);
      if (_disposed || (_fileListGen[onlyType] ?? 0) != capturedGen) return;
      _commitFileList(onlyType, raw);
      notifyListeners();
      return;
    }

    final fullGen = ++_fullRefreshGen;
    final captured = <ProfileFileType, int>{};
    for (final t in ProfileFileType.values) {
      final nextGen = (_fileListGen[t] ?? 0) + 1;
      _fileListGen[t] = nextGen;
      captured[t] = nextGen;
    }
    _isLoadingFileLists = true;
    final all = await _fileManager.listAllFilesAsync();
    if (_disposed) return;
    for (final t in ProfileFileType.values) {
      if ((_fileListGen[t] ?? 0) == captured[t]) {
        _commitFileList(t, all[t] ?? const []);
      }
    }
    if (fullGen == _fullRefreshGen) {
      _isLoadingFileLists = false;
    }
    notifyListeners();
  }

  List<String> importLiveprogFiles(List<String> sourcePaths) {
    final imported = <String>[];
    for (final path in sourcePaths) {
      final name = _fileManager.importFile(path, ProfileFileType.liveprog);
      if (name != null) imported.add(name);
    }
    if (imported.isEmpty) return imported;
    _fileListGen[ProfileFileType.liveprog] =
        (_fileListGen[ProfileFileType.liveprog] ?? 0) + 1;
    final merged = {..._liveprogFiles, ...imported}.toList()
      ..sort(ProfileFileManager.compareNamesCaseInsensitive);
    _liveprogFiles = merged;
    notifyListeners();
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.liveprog));
    return imported;
  }

  void importDdc(String sourcePath) {
    final name = _fileManager.importFile(sourcePath, ProfileFileType.ddc);
    if (name == null) return;
    registerFile(name, ProfileFileType.ddc);
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.ddc));
    loadDdcByName(name, forceReload: true);
  }

  void importDdcFiles(List<String> sourcePaths) {
    final imported = <String>[];
    for (final path in sourcePaths) {
      final name = _fileManager.importFile(path, ProfileFileType.ddc);
      if (name != null) imported.add(name);
    }
    if (imported.isEmpty) return;
    _fileListGen[ProfileFileType.ddc] =
        (_fileListGen[ProfileFileType.ddc] ?? 0) + 1;
    final merged = {..._ddcFiles, ...imported}.toList()..sort();
    _ddcFiles = merged;
    for (final name in imported) {
      if (_loadedDdcKey == name) _loadedDdcKey = null;
    }
    notifyListeners();
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.ddc));
    loadDdcByName(imported.last, forceReload: true);
  }

  void importKernel(String sourcePath) {
    final name = _fileManager.importFile(sourcePath, ProfileFileType.kernel);
    if (name == null) return;
    registerFile(name, ProfileFileType.kernel);
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.kernel));
    unawaited(loadKernelByName(name, forceReload: true));
  }

  void importKernelFiles(List<String> sourcePaths) {
    final imported = <String>[];
    for (final path in sourcePaths) {
      final name = _fileManager.importFile(path, ProfileFileType.kernel);
      if (name != null) imported.add(name);
    }
    if (imported.isEmpty) return;
    _fileListGen[ProfileFileType.kernel] =
        (_fileListGen[ProfileFileType.kernel] ?? 0) + 1;
    final merged = {..._kernelFiles, ...imported}.toList()..sort();
    _kernelFiles = merged;
    if (_loadedKernelKey != null) {
      for (final name in imported) {
        if (_loadedKernelKey!.startsWith('$name|')) {
          _loadedKernelKey = null;
          break;
        }
      }
    }
    notifyListeners();
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.kernel));
    unawaited(loadKernelByName(imported.last, forceReload: true));
  }

  void loadDdcByName(String name, {bool forceReload = false}) {
    _active.ddc.device = name;
    _active.ddc.enabled = true;
    unawaited(_pushDdcAsync(name, force: forceReload));
    notifyListeners();
    if (!_suppressPush) {
      pushParams();
      _scheduleSave();
    }
  }

  Future<void> loadKernelByName(String name, {bool forceReload = false}) async {
    _active.convolver.kernel = name;
    _active.convolver.enabled = true;
    notifyListeners();
    final res = await _loadConvolverKernel(name, force: forceReload);
    if (_disposed || res.superseded) return;
    if (!_suppressPush && _active.convolver.kernel == name) {
      pushParams();
      _scheduleSave();
    }
  }

  void deleteDdc(String name) {
    _fileManager.deleteFile(name, ProfileFileType.ddc);
    _fileListGen[ProfileFileType.ddc] =
        (_fileListGen[ProfileFileType.ddc] ?? 0) + 1;
    _ddcFiles = _withRemoved(_ddcFiles, name);
    if (_loadedDdcKey == name) _loadedDdcKey = null;
    if (_active.ddc.device == name) {
      _active.ddc.device = '';
      _clearBulkError(ProfileFileType.ddc);
      ++_ddcLoadGen;
      if (!_headlessTestMode) {
        final ok = _bulk.clearDdc();
        _loadedDdcKey = ok ? '' : null;
      }
      _active.ddc.enabled = false;
      if (!_suppressPush) {
        pushParams();
        _scheduleSave();
      }
    }
    notifyListeners();
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.ddc));
  }

  void deleteKernel(String name) {
    _fileManager.deleteFile(name, ProfileFileType.kernel);
    _fileListGen[ProfileFileType.kernel] =
        (_fileListGen[ProfileFileType.kernel] ?? 0) + 1;
    _kernelFiles = _withRemoved(_kernelFiles, name);
    if (_loadedKernelKey != null && _loadedKernelKey!.startsWith('$name|')) {
      _loadedKernelKey = null;
    }
    if (_active.convolver.kernel == name) {
      _active.convolver.kernel = '';
      _clearBulkError(ProfileFileType.kernel);
      ++_convolverLoadGen;
      if (!_headlessTestMode) {
        final ok = _bulk.unloadConvolverKernel();
        _loadedKernelKey = ok ? '' : null;
      }
      _active.convolver.enabled = false;
      if (!_suppressPush) {
        pushParams();
        _scheduleSave();
      }
    }
    notifyListeners();
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.kernel));
  }

  void savePreset(String name) {
    final safeName = name.trim().replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    if (safeName.isEmpty) return;
    _saveActiveToMode();
    final current = (_fxType == 0 ? _headphoneState : _speakerState).clone();
    current.mode = _fxType;
    final now = DateTime.now().toUtc();
    final existingInfo = _presetInfoCache[safeName] ??
        ((_headlessTestMode || _fileManager.isInMemory)
            ? null
            : _probePresetInfoFromDisk(safeName));
    final created = existingInfo?.createdAt ?? now;

    if (_headlessTestMode || _fileManager.isInMemory) {
      _activePresetName = safeName;
      _presetIsHpCache[safeName] = _fxType == 0;
      _presetInfoCache[safeName] = PresetFileInfo(
        name: safeName,
        isHeadphone: _fxType == 0,
        createdAt: created,
        updatedAt: now,
      );
      _fileListGen[ProfileFileType.preset] =
          (_fileListGen[ProfileFileType.preset] ?? 0) + 1;
      _presetFiles = _withInsertedSorted(_presetFiles, safeName);
      notifyListeners();
      return;
    }

    final payload = <String, dynamic>{
      'mode': _fxType,
      'createdAt': created.toIso8601String(),
      'updatedAt': now.toIso8601String(),
      ...current.toJson(),
    };
    final json = jsonEncode(payload);
    final path = _fileManager.filePath('$safeName.json', ProfileFileType.preset);
    try {
      File(path).writeAsStringSync(json);
    } catch (e) {
      _log.error('Preset save failed for "$safeName": $e');
      return;
    }
    _activePresetName = safeName;
    _presetIsHpCache[safeName] = _fxType == 0;
    _presetInfoCache[safeName] = PresetFileInfo(
      name: safeName,
      isHeadphone: _fxType == 0,
      createdAt: created,
      updatedAt: now,
    );
    _fileListGen[ProfileFileType.preset] =
        (_fileListGen[ProfileFileType.preset] ?? 0) + 1;
    _presetFiles = _withInsertedSorted(_presetFiles, safeName);
    _log.info('Preset saved: $safeName (mode=$_fxType)');
    notifyListeners();
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.preset));
  }

  int loadPreset(
    String name, {
    bool? forceCurrentMode,
    bool debounceBulk = false,
  }) {
    _presetBulkDebounceTimer?.cancel();
    _presetBulkDebounceTimer = null;
    if (_headlessTestMode || _fileManager.isInMemory) {
      _activePresetName = name;
      if (debounceBulk) {
        _scheduleDebouncedBulkReload();
      } else {
        reloadAllBulkData();
      }
      notifyListeners();
      return _fxType;
    }
    final path = _fileManager.filePath('$name.json', ProfileFileType.preset);
    try {
      final json =
          jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
      final preset = ModeState();
      preset.loadFromJson(json);
      final useCurrent = forceCurrentMode ?? _applyPresetToCurrentMode;
      final targetSpk = useCurrent ? (_fxType == 1) : (preset.mode == 1);
      if (targetSpk) {
        _speakerState.loadFromJson(json);
        _speakerState.mode = 1;
      } else {
        _headphoneState.loadFromJson(json);
        _headphoneState.mode = 0;
      }
      _activePresetName = name;
      clearMissingAssetNotice();
      final viewingTarget =
          (targetSpk && _fxType == 1) || (!targetSpk && _fxType == 0);
      if (viewingTarget) {
        final source = targetSpk ? _speakerState : _headphoneState;
        _loadModeToActive(source, notify: false);
        pushParams();
        if (debounceBulk) {
          _scheduleDebouncedBulkReload();
        } else {
          reloadAllBulkData();
        }
      }
      if (_autoRememberEndpointProfile && _currentDeviceId.isNotEmpty) {
        _saveCurrentDeviceSettings();
      }
      notifyListeners();
      _scheduleSave();
      _log.info(
        'Preset loaded: $name -> ${targetSpk ? "speaker" : "headphone"}',
      );
      return targetSpk ? 1 : 0;
    } catch (e) {
      _log.error('Preset load failed: $e');
      return -1;
    }
  }

  /// Debounces heavy Convolver (192 kHz Lanczos-3 resampling) & DDC BulkData
  /// uploads by 100 ms during rapid Next/Prev preset stepping while cancelling
  /// superseded in-flight loads immediately and leaving manually-edited slots
  /// untouched.
  void _scheduleDebouncedBulkReload() {
    ++_convolverLoadGen;
    ++_ddcLoadGen;
    _pendingDebouncedBulkSlots
      ..clear()
      ..addAll(const [0, 1, 2, 3]);
    _presetBulkDebounceTimer?.cancel();
    _presetBulkDebounceTimer = Timer(const Duration(milliseconds: 100), () {
      _presetBulkDebounceTimer = null;
      if (_disposed || _pendingDebouncedBulkSlots.isEmpty) return;
      final slots = Set<int>.from(_pendingDebouncedBulkSlots);
      _pendingDebouncedBulkSlots.clear();
      _reloadSelectedBulkSlots(slots);
    });
  }

  /// Steps to the previous (-1) or next (+1) preset cleanly with a 100 ms
  /// BulkData debounce so rapid preset browsing never stalls on intermediate
  /// Convolver 192 kHz Lanczos-3 resamples.
  String? stepPreset(int delta) {
    if (_presetFiles.isEmpty) return null;
    final idx = _presetFiles.indexOf(_activePresetName);
    final nextIdx = idx < 0
        ? (delta > 0 ? 0 : _presetFiles.length - 1)
        : (idx + delta) % _presetFiles.length;
    final safeIdx = nextIdx < 0 ? nextIdx + _presetFiles.length : nextIdx;
    final target = _presetFiles[safeIdx];
    loadPreset(target, debounceBulk: true);
    return target;
  }

  void deletePreset(String name) {
    _fileListGen[ProfileFileType.preset] =
        (_fileListGen[ProfileFileType.preset] ?? 0) + 1;
    if (_headlessTestMode || _fileManager.isInMemory) {
      _presetFiles = _withRemoved(_presetFiles, name);
      _presetIsHpCache.remove(name);
      _presetInfoCache.remove(name);
      if (_activePresetName == name) _activePresetName = '';
      notifyListeners();
      return;
    }
    _fileManager.deleteFile('$name.json', ProfileFileType.preset);
    _presetFiles = _withRemoved(_presetFiles, name);
    _presetIsHpCache.remove(name);
    _presetInfoCache.remove(name);
    if (_activePresetName == name) _activePresetName = '';
    notifyListeners();
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.preset));
  }

  /// O(1) cache-only lookup: NEVER touches disk during widget `build()`!
  PresetFileInfo? presetInfoCached(String name) => _presetInfoCache[name];

  /// Batch-probes metadata for ONLY the currently visible preset page inside a
  /// background isolate, notifying once when complete.
  Future<void> prefetchPresetInfo(List<String> names) async {
    if (_disposed || _fileManager.isInMemory || names.isEmpty) {
      return;
    }
    final missing = <String>[];
    for (final name in names) {
      if (!_presetInfoCache.containsKey(name)) {
        missing.add(name);
      }
    }
    if (missing.isEmpty) return;
    final gen = ++_presetPrefetchGen;
    final raw = await _fileManager.probePresetInfoBatchAsync(missing);
    if (_disposed || gen != _presetPrefetchGen || raw.isEmpty) return;
    final validSet = _presetFiles.toSet();
    int added = 0;
    for (final entry in raw.entries) {
      final name = entry.key;
      if (!validSet.contains(name) || _presetInfoCache.containsKey(name)) {
        continue;
      }
      final v = entry.value;
      final info = PresetFileInfo(
        name: name,
        isHeadphone: v.isHeadphone,
        createdAt: v.createdMs != null
            ? DateTime.fromMillisecondsSinceEpoch(v.createdMs!)
            : null,
        updatedAt: v.updatedMs != null
            ? DateTime.fromMillisecondsSinceEpoch(v.updatedMs!)
            : null,
      );
      _presetInfoCache[name] = info;
      _presetIsHpCache[name] = v.isHeadphone;
      added++;
    }
    if (added > 0) {
      notifyListeners();
    }
  }

  PresetFileInfo? _probePresetInfoFromDisk(String name) {
    try {
      final f = File(_fileManager.filePath('$name.json', ProfileFileType.preset));
      if (!f.existsSync()) return null;
      String head = '';
      final raf = f.openSync(mode: FileMode.read);
      try {
        final bytes = raf.readSync(256);
        head = utf8.decode(bytes, allowMalformed: true);
      } finally {
        raf.closeSync();
      }
      // Fallback for externally formatted/reordered JSON where "mode" is past byte 256
      if (!RegExp(r'"mode"\s*:').hasMatch(head)) {
        final fullBytes = f.readAsBytesSync();
        final slice = fullBytes.length > 65536 ? fullBytes.sublist(0, 65536) : fullBytes;
        head = utf8.decode(slice, allowMalformed: true);
      }
      final isHp = !RegExp(r'"mode"\s*:\s*1\b').hasMatch(head);
      final createdM = RegExp(r'"createdAt"\s*:\s*"([^"]+)"').firstMatch(head);
      final updatedM = RegExp(r'"updatedAt"\s*:\s*"([^"]+)"').firstMatch(head);
      DateTime? created =
          createdM != null ? DateTime.tryParse(createdM.group(1)!) : null;
      DateTime? updated =
          updatedM != null ? DateTime.tryParse(updatedM.group(1)!) : null;
      if (created == null && updated == null) {
        final mtime = f.lastModifiedSync();
        created = mtime;
        updated = mtime;
      } else {
        created ??= updated;
        updated ??= created;
      }
      return PresetFileInfo(
        name: name,
        isHeadphone: isHp,
        createdAt: created,
        updatedAt: updated,
      );
    } catch (_) {
      return null;
    }
  }

  PresetFileInfo presetInfo(String name) {
    final cached = _presetInfoCache[name];
    if (cached != null) return cached;
    if (_headlessTestMode || _fileManager.isInMemory) {
      final info = PresetFileInfo(
        name: name,
        isHeadphone: _presetIsHpCache[name] ?? true,
      );
      _presetInfoCache[name] = info;
      return info;
    }
    final probed = _probePresetInfoFromDisk(name) ??
        PresetFileInfo(name: name, isHeadphone: true);
    _presetInfoCache[name] = probed;
    _presetIsHpCache[name] = probed.isHeadphone;
    return probed;
  }

  bool presetIsHeadphone(String name) {
    final cached = _presetIsHpCache[name];
    if (cached != null) return cached;
    return presetInfo(name).isHeadphone;
  }

  void renamePreset(String oldName, String newName) {
    final safeNew = newName.trim().replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    if (safeNew.isEmpty || safeNew == oldName) return;
    _fileListGen[ProfileFileType.preset] =
        (_fileListGen[ProfileFileType.preset] ?? 0) + 1;
    if (_headlessTestMode || _fileManager.isInMemory) {
      final nextList = _presetFiles.where((p) => p != oldName && p != safeNew).toList()
        ..add(safeNew)
        ..sort();
      _presetFiles = nextList;
      final wasHp = _presetIsHpCache.remove(oldName);
      if (wasHp != null) _presetIsHpCache[safeNew] = wasHp;
      final oldInfo = _presetInfoCache.remove(oldName);
      if (oldInfo != null) {
        _presetInfoCache[safeNew] = PresetFileInfo(
          name: safeNew,
          isHeadphone: oldInfo.isHeadphone,
          createdAt: oldInfo.createdAt,
          updatedAt: oldInfo.updatedAt,
        );
      }
      if (_activePresetName == oldName) _activePresetName = safeNew;
      notifyListeners();
      return;
    }
    _fileManager.renameFile(
      '$oldName.json',
      '$safeNew.json',
      ProfileFileType.preset,
    );
    final nextList = _presetFiles.where((p) => p != oldName && p != safeNew).toList()
      ..add(safeNew)
      ..sort();
    _presetFiles = nextList;
    final wasHp = _presetIsHpCache.remove(oldName);
    if (wasHp != null) _presetIsHpCache[safeNew] = wasHp;
    final oldInfo = _presetInfoCache.remove(oldName);
    if (oldInfo != null) {
      _presetInfoCache[safeNew] = PresetFileInfo(
        name: safeNew,
        isHeadphone: oldInfo.isHeadphone,
        createdAt: oldInfo.createdAt,
        updatedAt: oldInfo.updatedAt,
      );
    }
    if (_activePresetName == oldName) _activePresetName = safeNew;
    notifyListeners();
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.preset));
  }

  void saveEqPreset(String name) {
    if (name.trim().isEmpty) return;
    if (!_headlessTestMode && !_fileManager.isInMemory) {
      final preset = {
        'name': name,
        'peqBands': _active.eq.peqBands.map((b) => b.toJson()).toList(),
      };
      final path = _fileManager.filePath('$name.json', ProfileFileType.eqPreset);
      File(path).writeAsStringSync(jsonEncode(preset));
    }
    registerFile(name, ProfileFileType.eqPreset);
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.eqPreset));
  }

  void loadEqPreset(String name) {
    final path = _fileManager.filePath('$name.json', ProfileFileType.eqPreset);
    if (!File(path).existsSync()) return;
    try {
      final json =
          jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
      if (json['peqBands'] is List) {
        _active.eq.peqBands = (json['peqBands'] as List)
            .map((e) => PeqBand.fromJson(e as Map<String, dynamic>))
            .toList();
      }
      notifyListeners();
      if (!_suppressPush) {
        pushParams();
        _scheduleSave();
      }
    } catch (e, st) {
      _log.error('Failed to load EQ preset $name: $e\n$st');
    }
  }



  void deleteEqPreset(String name) {
    _fileManager.deleteFile('$name.json', ProfileFileType.eqPreset);
    _fileListGen[ProfileFileType.eqPreset] =
        (_fileListGen[ProfileFileType.eqPreset] ?? 0) + 1;
    _eqPresetFiles = _withRemoved(_eqPresetFiles, name);
    notifyListeners();
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.eqPreset));
  }

  void saveDsPreset(String name) {
    if (name.trim().isEmpty) return;
    if (!_headlessTestMode && !_fileManager.isInMemory) {
      final preset = {
        'name': name,
        'xLow': _active.dynamicSystem.xLow,
        'xHigh': _active.dynamicSystem.xHigh,
        'yLow': _active.dynamicSystem.yLow,
        'yHigh': _active.dynamicSystem.yHigh,
        'sideGainLow': _active.dynamicSystem.sideGainLow,
        'sideGainHigh': _active.dynamicSystem.sideGainHigh,
      };
      final path = _fileManager.filePath('$name.json', ProfileFileType.dsPreset);
      File(path).writeAsStringSync(jsonEncode(preset));
    }
    registerFile(name, ProfileFileType.dsPreset);
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.dsPreset));
  }

  void loadDsPreset(String name) {
    final path = _fileManager.filePath('$name.json', ProfileFileType.dsPreset);
    try {
      final json =
          jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
      _active.dynamicSystem.xLow =
          json['xLow'] as int? ?? _active.dynamicSystem.xLow;
      _active.dynamicSystem.xHigh =
          json['xHigh'] as int? ?? _active.dynamicSystem.xHigh;
      _active.dynamicSystem.yLow =
          json['yLow'] as int? ?? _active.dynamicSystem.yLow;
      _active.dynamicSystem.yHigh =
          json['yHigh'] as int? ?? _active.dynamicSystem.yHigh;
      _active.dynamicSystem.sideGainLow =
          json['sideGainLow'] as int? ?? _active.dynamicSystem.sideGainLow;
      _active.dynamicSystem.sideGainHigh =
          json['sideGainHigh'] as int? ?? _active.dynamicSystem.sideGainHigh;
      notifyListeners();
      if (!_suppressPush) {
        pushParams();
        _scheduleSave();
      }
    } catch (e) {
      _log.error('DS preset load failed: $e');
    }
  }

  void deleteDsPreset(String name) {
    _fileManager.deleteFile('$name.json', ProfileFileType.dsPreset);
    _fileListGen[ProfileFileType.dsPreset] =
        (_fileListGen[ProfileFileType.dsPreset] ?? 0) + 1;
    _dsPresetFiles = _withRemoved(_dsPresetFiles, name);
    notifyListeners();
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.dsPreset));
  }

  String? importPreset(String sourcePath) {
    final name = _fileManager.importFile(sourcePath, ProfileFileType.preset);
    if (name == null) return null;
    final clean = _stripJsonExt(name);
    registerFile(clean, ProfileFileType.preset);
    unawaited(refreshFileListsAsync(onlyType: ProfileFileType.preset));
    return clean;
  }

  /// Auto-detects and converts any ViPER4Android preset (2.5.0.5 XML/TXT,
  /// 2.7.0.1 Legacy XML, 2.7.2+ XML, JSON v1, JSON v2) or native ViPER4Windows
  /// JSON, automatically saving the result into `%APPDATA%\ViPER4Windows\Preset\`.
  Future<V4aConvertedPreset?> importPresetAutoConvert(String sourcePath) async {
    try {
      final converted = await V4aPresetConverter.convertAndSaveFile(
        sourcePath,
        _fileManager,
      );
      if (_disposed) return converted;
      if (converted.savedPath != null) {
        registerFile(converted.presetName, ProfileFileType.preset);
      }
      unawaited(refreshFileListsAsync(onlyType: ProfileFileType.preset));
      return converted;
    } catch (e) {
      _log.error('Auto-convert preset failed ($sourcePath): $e');
      return null;
    }
  }

  /// Batch-converts a directory of ViPER4Android presets (2.5.0.5 / 2.7.0.1 /
  /// 2.7.2+ / JSON v1 / JSON v2) and saves all translated `.json` presets into
  /// `%APPDATA%\ViPER4Windows\Preset\` (plus optional `.vdc` / `.irs` / `.wav`).
  Future<V4aBatchConversionReport> batchConvertV4aFolder(
    String dirPath, {
    bool importCompanionAssets = true,
  }) async {
    final report = await V4aPresetConverter.convertDirectory(
      dirPath,
      _fileManager,
      importCompanionAssets: importCompanionAssets,
    );
    if (!_disposed) {
      await refreshFileListsAsync(
        onlyType: importCompanionAssets ? null : ProfileFileType.preset,
      );
    }
    return report;
  }

  /// Deep-scans `%APPDATA%\ViPER4Windows\Preset\` and removes all empty stubs
  /// and content-identical duplicates (even with different filenames).
  Future<V4aDedupeReport> deduplicatePresets() async {
    final report = await V4aPresetConverter.deduplicateExistingPresets(
      _fileManager,
    );
    if (!_disposed) {
      _presetIsHpCache.clear();
      _presetInfoCache.clear();
      await refreshFileListsAsync(onlyType: ProfileFileType.preset);
    }
    return report;
  }

  /// Non-destructively scans `%APPDATA%\ViPER4Windows\Preset\` for any dropped
  /// `.xml` / `.txt` ViPER4Android preset files and translates missing `.json`
  /// counterparts automatically.
  ///
  /// Fast-path: scans ONLY for `.xml`/`.txt` filenames inside a background
  /// isolate first (<2 ms even with 3,600+ `.json` presets) and skips reading
  /// existing `.json` files completely unless at least one valid candidate exists!
  Future<int> autoTranslateDroppedV4aPresets() async {
    if (_disposed || _headlessTestMode || _fileManager.isInMemory) return 0;
    try {
      final presetDirPath = _fileManager.directoryPath(ProfileFileType.preset);
      final candidatePaths = await _runScanV4aCandidatesIsolate(presetDirPath);
      if (_disposed || candidatePaths.isEmpty) return 0;

      await V4aPresetConverter.ensureVdcIndexLoaded();
      if (_disposed) return 0;

      // Translate candidates first; only index existing .json fingerprints if at
      // least one valid non-empty candidate actually needs deduplication.
      final validCandidates = <({V4aConvertedPreset preset, String outPath})>[];
      for (final filePath in candidatePaths) {
        try {
          final raw = await EelFileCodec.readFile(filePath);
          if (_disposed) return 0;
          final fmt = V4aPresetConverter.detectFormat(raw);
          if (fmt == V4aPresetFormat.unknown) continue;
          final translated = V4aPresetConverter.translateText(
            raw,
            sourceNameHint: filePath,
          );
          if (V4aPresetConverter.isEmptyNoOpPreset(translated.state)) continue;
          final outPath = _fileManager.filePath(
            '${translated.presetName}.json',
            ProfileFileType.preset,
          );
          if (await File(outPath).exists()) continue;
          validCandidates.add((preset: translated, outPath: outPath));
        } catch (e) {
          _log.warning('Auto-translate skipped $filePath: $e');
        }
      }
      if (_disposed || validCandidates.isEmpty) return 0;

      final existingFps =
          await V4aPresetConverter.loadExistingFingerprints(_fileManager);
      if (_disposed) return 0;

      int convertedCount = 0;
      for (final item in validCandidates) {
        final fp = V4aPresetConverter.computeDspFingerprint(item.preset.state);
        if (existingFps.contains(fp)) continue;
        final pretty = const JsonEncoder.withIndent('  ').convert(
          item.preset.state.toJson(),
        );
        await File(item.outPath).writeAsString(pretty);
        if (_disposed) return convertedCount;
        existingFps.add(fp);
        convertedCount++;
      }
      if (convertedCount > 0) {
        _log.info('Auto-translated $convertedCount dropped V4A preset(s) in Preset/');
        await refreshFileListsAsync(onlyType: ProfileFileType.preset);
      }
      return convertedCount;
    } catch (e) {
      _log.error('autoTranslateDroppedV4aPresets failed: $e');
      return 0;
    }
  }

  Future<void> loadSettings() async {
    try {
      final data = await _settings.load();
      if (data == null) {
        _settingsLoaded = true;
        _log.info('No saved settings found');
        if (_apoProcessing && !_syncedWithLiveApo) {
          _syncedWithLiveApo = true;
          pushParams();
          reloadAllBulkData(force: true);
        }
        return;
      }

      _suppressPush = true;
      _masterEnabled = data['masterEnabled'] as bool? ?? _masterEnabled;
      _globalHotkeysEnabled = false;
      if (data['quickPresetSlots'] is List && (data['quickPresetSlots'] as List).length == 4) {
        _quickPresetSlots = (data['quickPresetSlots'] as List).map((e) => e.toString()).toList();
      }
      _autoAppProfilesEnabled = data['autoAppProfilesEnabled'] as bool? ?? _autoAppProfilesEnabled;
      _autoRememberEndpointProfile =
          data['autoRememberEndpointProfile'] as bool? ??
          _autoRememberEndpointProfile;
      if (data['appProfileRules'] is Map) {
        _appProfileRules = (data['appProfileRules'] as Map).map(
          (k, v) => MapEntry(k.toString().toLowerCase(), v.toString()),
        );
      }
      unawaited(StudioAutomationService.instance.setHotkeysEnabled(false));
      _fxType = _activeDeviceType;

      if (data['headphonePreset'] is Map<String, dynamic>) {
        _headphoneState.loadFromJson(
          data['headphonePreset'] as Map<String, dynamic>,
        );
      }
      if (data['speakerPreset'] is Map<String, dynamic>) {
        _speakerState.loadFromJson(data['speakerPreset'] as Map<String, dynamic>);
      }

      final activeMode = _fxType == 0 ? _headphoneState : _speakerState;
      _loadModeToActive(activeMode);
      _suppressPush = false;
      _settingsLoaded = true;
      if (_autoRememberEndpointProfile) {
        _ensureDeviceEntry(_currentDeviceId, _activeDeviceType == 0);
        _loadDeviceSettings(_currentDeviceId, _activeDeviceType == 0);
      } else {
        pushParams();
        reloadAllBulkData();
        notifyListeners();
      }
      _log.info('Settings restored');
    } catch (e) {
      _suppressPush = false;
      _log.error('loadSettings failed: $e');
    } finally {
      _settingsLoaded = true;
    }
  }

  /// Reloads settings, theme, visualizer prefs, presets, endpoint profiles,
  /// AutoEq profiles, and BulkData after a Studio Backup `.zip` restore completes.
  Future<void> reloadAfterBackupRestore() async {
    if (_disposed) return;
    cancelPendingTimersForRestore();
    _presetIsHpCache.clear();
    _presetInfoCache.clear();
    _deviceListCache = null;
    await ThemeController.instance.init(_settings);
    await VisualizerPrefs.instance.reloadFromSettings();
    await loadSettings();
    await refreshFileListsAsync();
    if (_disposed) return;
    pushParams();
    reloadAllBulkData(force: true);
    backupRestoreRevision.value++;
    notifyListeners();
  }

  void _handleEndpointSwitched(
    String deviceId,
    String deviceName,
    bool isHeadphone,
  ) {
    if (_autoRememberEndpointProfile) {
      if (_preAutoAppBackup != null) {
        // Persist the user's baseline profile rather than a temporary per-app override.
        final savedBaseline = _preAutoAppBackup!;
        _preAutoAppBackup = null;
        _activeAutoAppExe = null;
        _activeAutoAppPreset = null;
        _saveCurrentDeviceSettings(overrideState: savedBaseline);
      } else {
        _saveCurrentDeviceSettings();
      }
    } else if (_preAutoAppBackup != null) {
      _preAutoAppBackup = null;
      _activeAutoAppExe = null;
      _activeAutoAppPreset = null;
    }
    _currentDeviceId = deviceId;
    _currentDeviceName = deviceName;
    if (_autoRememberEndpointProfile) {
      _loadDeviceSettings(deviceId, isHeadphone);
    } else {
      handleDeviceTypeChange(
        isHeadphone ? OutputDeviceType.headphone : OutputDeviceType.speaker,
      );
    }
  }

  @visibleForTesting
  void simulateEndpointSwitchForTest(
    String deviceId,
    String deviceName,
    bool isHeadphone,
  ) {
    _handleEndpointSwitched(deviceId, deviceName, isHeadphone);
  }

  void _saveCurrentDeviceSettings({ModeState? overrideState}) {
    if (_currentDeviceId.isEmpty) return;
    if (_headlessTestMode && !DeviceSettingsManager.hasDirectoryOverride) {
      return;
    }
    _saveActiveToMode();
    final isSpk = _fxType == 1;
    final source = overrideState ?? (isSpk ? _speakerState : _headphoneState);
    DeviceSettingsManager.saveDevice(
      _currentDeviceId,
      _currentDeviceName,
      !isSpk,
      source.toJson(),
      fxType: _fxType,
      activePresetName: _activePresetName,
    );
    _deviceListCache = null;
  }

  void _loadDeviceSettings(String deviceId, bool isHeadphone) {
    if (!_autoRememberEndpointProfile) return;
    if (_headlessTestMode && !DeviceSettingsManager.hasDirectoryOverride) {
      return;
    }
    final data = DeviceSettingsManager.loadDevice(deviceId);
    if (data != null && data['settings'] is Map<String, dynamic>) {
      final settings = data['settings'] as Map<String, dynamic>;
      final rawFx = data['fxType'];
      final savedFx = rawFx is num ? rawFx.toInt() : null;
      final resolvedFx = (savedFx == 0 || savedFx == 1)
          ? savedFx!
          : (isHeadphone ? 0 : 1);
      final rawPreset = data['activePresetName'] is String
          ? data['activePresetName'] as String
          : '';
      final resolvedPreset =
          (!_isLoadingFileLists &&
                  _presetFiles.isNotEmpty &&
                  rawPreset.isNotEmpty &&
                  !_presetFiles.contains(rawPreset))
              ? ''
              : rawPreset;
      _activeDeviceType = resolvedFx;
      _fxType = resolvedFx;
      _activePresetName = resolvedPreset;
      final target = resolvedFx == 0 ? _headphoneState : _speakerState;
      target.loadFromJson(settings);
      _loadModeToActive(target, notify: false);
      _log.info(
        'Restored endpoint profile for "$_currentDeviceName" (mode=${resolvedFx == 0 ? "Headphone" : "Speaker"}, preset="$resolvedPreset")',
      );
    } else {
      final fallbackFx = isHeadphone ? 0 : 1;
      _activeDeviceType = fallbackFx;
      _fxType = fallbackFx;
      final target = fallbackFx == 0 ? _headphoneState : _speakerState;
      _loadModeToActive(target, notify: false);
      _ensureDeviceEntry(deviceId, isHeadphone);
    }
    _deviceListCache = null;
    pushParams();
    reloadAllBulkData();
    _scheduleSave();
    notifyListeners();
  }

  void _ensureDeviceEntry(String deviceId, bool isHeadphone) {
    if (deviceId.isEmpty) return;
    if (_headlessTestMode && !DeviceSettingsManager.hasDirectoryOverride) {
      return;
    }
    if (DeviceSettingsManager.loadDevice(deviceId) != null) return;
    final source = _fxType == 0 ? _headphoneState : _speakerState;
    DeviceSettingsManager.saveDevice(
      deviceId,
      _currentDeviceName,
      _fxType == 0,
      source.toJson(),
      fxType: _fxType,
      activePresetName: _activePresetName,
    );
    _deviceListCache = null;
  }

  void saveDevicePreset(String deviceId) {
    final data = DeviceSettingsManager.loadDevice(deviceId);
    if (data == null) return;
    _saveActiveToMode();
    final source = _fxType == 1 ? _speakerState : _headphoneState;
    DeviceSettingsManager.saveDevice(
      deviceId,
      data['deviceName'] is String ? data['deviceName'] as String : '',
      _fxType == 0,
      source.toJson(),
      fxType: _fxType,
      activePresetName: _activePresetName,
    );
    _deviceListCache = null;
    notifyListeners();
  }

  void loadDevicePreset(String deviceId) {
    final data = DeviceSettingsManager.loadDevice(deviceId);
    if (data == null) return;
    _saveActiveToMode();
    final rawFx = data['fxType'];
    final savedFx = rawFx is num ? rawFx.toInt() : null;
    final isHp = savedFx != null
        ? (savedFx == 0)
        : (data['isHeadphone'] is bool ? data['isHeadphone'] as bool : true);
    final settings = data['settings'];
    if (settings is! Map<String, dynamic>) return;
    final target = isHp ? _headphoneState : _speakerState;
    target.loadFromJson(settings);
    _activeDeviceType = isHp ? 0 : 1;
    _fxType = _activeDeviceType;
    _activePresetName = data['activePresetName'] is String
        ? data['activePresetName'] as String
        : '';
    _loadModeToActive(target, notify: false);
    pushParams();
    reloadAllBulkData();
    _scheduleSave();
    notifyListeners();
  }

  void renameDevice(String deviceId, String newName) {
    DeviceSettingsManager.renameDevice(deviceId, newName);
    if (deviceId == _currentDeviceId) {
      _currentDeviceName = newName;
    }
    _deviceListCache = null;
    notifyListeners();
  }

  void deleteDevice(String deviceId) {
    DeviceSettingsManager.deleteDevice(deviceId);
    _deviceListCache = null;
    notifyListeners();
  }

  List<Map<String, dynamic>> get deviceList {
    if (_headlessTestMode && !DeviceSettingsManager.hasDirectoryOverride) {
      return const [];
    }
    return _deviceListCache ??= DeviceSettingsManager.listDevices();
  }

  void _syncArbEqSlot({bool force = false}) {
    if (_headlessTestMode) return;
    final arbKey = '${_active.arbEq.linearPhase ? 1 : 0}|${_active.arbEq.kernel}';
    if (!force && _loadedArbEqKey == arbKey) return;
    final ok = _bulk.loadArbEqConfig(
      _active.arbEq.kernel,
      linearPhase: _active.arbEq.linearPhase,
    );
    _loadedArbEqKey = ok ? arbKey : null;
  }

  void _syncLiveprogSlot({bool force = false}) {
    if (_headlessTestMode) return;
    final lpPath = _active.liveprog.selectedScriptPath;
    final lpKey = _canonicalLiveprogKey(lpPath, _active.liveprog.paramValues);
    if (!force && _loadedLiveprogKey == lpKey) return;
    _liveprogDebounceTimer?.cancel();
    _pendingLiveprogScript = null;
    if (lpPath.isEmpty) {
      final ok = _bulk.loadLiveprogScript('');
      _lastSentLiveprogScript = '';
      _loadedLiveprogKey = ok ? '' : null;
      return;
    }
    try {
      final resolved = _fileManager.resolveLiveprogPath(lpPath);
      if (resolved != null) {
        final content = EelFileCodec.readFileSync(resolved);
        final finalScript =
            EelParser.injectParameters(content, _active.liveprog.paramValues);
        final ok = _dispatchLiveprogScript(finalScript);
        _lastSentLiveprogScript = ok ? finalScript : '';
        _loadedLiveprogKey = ok ? lpKey : null;
      } else {
        // Unload any previously staged script in Slot 3 so missing/deleted files
        // never leave an old preset's script running in audiodg.exe.
        _dispatchLiveprogScript('');
        _lastSentLiveprogScript = '';
        _loadedLiveprogKey = null;
      }
    } catch (e) {
      _lastSentLiveprogScript = '';
      _loadedLiveprogKey = null;
      _log.error('Liveprog reload failed: $e');
    }
  }

  void _reloadSelectedBulkSlots(Set<int> slots, {bool force = false}) {
    if (_disposed || slots.isEmpty) return;
    bulkReloadDispatchCount++;
    if (_headlessTestMode) return;
    if (_apoProcessing) {
      _syncedWithLiveApo = true;
    }
    _log.info('Syncing persistent BulkData v2 slots $slots (force=$force)');
    if (slots.contains(0)) {
      if (_active.ddc.device.isNotEmpty) {
        unawaited(_pushDdcAsync(_active.ddc.device, force: force));
      } else if (force || _loadedDdcKey != '') {
        ++_ddcLoadGen;
        final ok = _bulk.clearDdc();
        _loadedDdcKey = ok ? '' : null;
      }
    }
    if (slots.contains(1)) {
      if (_active.convolver.kernel.isNotEmpty) {
        unawaited(_loadConvolverKernel(_active.convolver.kernel, force: force));
      } else if (force || _loadedKernelKey != '') {
        ++_convolverLoadGen;
        final ok = _bulk.unloadConvolverKernel();
        _loadedKernelKey = ok ? '' : null;
      }
    }
    if (slots.contains(2)) {
      _syncArbEqSlot(force: force);
    }
    if (slots.contains(3)) {
      _syncLiveprogSlot(force: force);
    }
  }

  void reloadAllBulkData({bool force = false}) {
    _presetBulkDebounceTimer?.cancel();
    _presetBulkDebounceTimer = null;
    _pendingDebouncedBulkSlots.clear();
    _reloadSelectedBulkSlots(const {0, 1, 2, 3}, force: force);
  }

  @override
  void dispose() {
    _disposed = true;
    _statusTimer?.cancel();
    _statsPaceTimer?.cancel();
    _statsPaceTimer = null;
    if (_statsFrameCallbackId != null) {
      try {
        SchedulerBinding.instance.cancelFrameCallbackWithId(_statsFrameCallbackId!);
      } catch (_) {}
      _statsFrameCallbackId = null;
    }
    _saveTimer?.cancel();
    _liveprogDebounceTimer?.cancel();
    _presetBulkDebounceTimer?.cancel();
    _pendingDebouncedBulkSlots.clear();
    _appSessionTimer?.cancel();
    missingAssetNotifier.dispose();
    backupRestoreRevision.dispose();
    if (_headlessTestMode) {
      statsNotifier.dispose();
      super.dispose();
      return;
    }
    _log.info('Disposing');
    saveSettingsSync();
    _deviceDetection.dispose();
    _liveprogConsole.close();
    _bulk.close();
    _shm.close();
    _audioMeter.dispose();
    _sharedStats.dispose();
    statsNotifier.dispose();
    FileLogger.shared.close();
    super.dispose();
  }
}
