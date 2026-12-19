import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/utils/eel_parser.dart';

final _log = AppLogger('V4AConvert');

enum V4aPresetFormat {
  v4a25Xml('ViPER4Android 2.5.0.5 XML'),
  v4a25Txt('ViPER4Android 2.5.0.5 TXT'),
  v4a27LegacyXml('ViPER4Android 2.7.0.1 Legacy XML'),
  v4a27CanonicalXml('ViPER4Android 2.7.2+ XML'),
  v4aJsonV1('ViPER4Android JSON v1'),
  v4aJsonV2('ViPER4Android JSON v2'),
  viper4WindowsNative('ViPER4Windows Native JSON'),
  unknown('Unknown');

  final String label;
  const V4aPresetFormat(this.label);
}

class V4aConvertedPreset {
  final String presetName;
  final V4aPresetFormat sourceFormat;
  final ModeState state;
  final bool masterEnabled;
  final String? savedPath;
  final List<String> activeEffects;
  final List<String> notes;

  const V4aConvertedPreset({
    required this.presetName,
    required this.sourceFormat,
    required this.state,
    required this.masterEnabled,
    this.savedPath,
    this.activeEffects = const [],
    this.notes = const [],
  });
}

class V4aBatchConversionReport {
  final int convertedCount;
  final int skippedCount;
  final int duplicateContentCount;
  final int skippedEmptyCount;
  final int failedCount;
  final int copiedDdcCount;
  final int copiedKernelCount;
  final String destinationDir;
  final Map<V4aPresetFormat, int> formatCounts;
  final List<V4aConvertedPreset> recentConverted;
  final List<String> errors;

  const V4aBatchConversionReport({
    required this.convertedCount,
    required this.skippedCount,
    this.duplicateContentCount = 0,
    this.skippedEmptyCount = 0,
    required this.failedCount,
    required this.copiedDdcCount,
    required this.copiedKernelCount,
    required this.destinationDir,
    required this.formatCounts,
    required this.recentConverted,
    required this.errors,
  });
}

class V4aDedupeReport {
  final int scannedCount;
  final int keptCount;
  final int removedDuplicateCount;
  final int removedEmptyCount;
  final int repairedLegacyPanCount;
  final List<String> sampleRemoved;

  const V4aDedupeReport({
    required this.scannedCount,
    required this.keptCount,
    required this.removedDuplicateCount,
    required this.removedEmptyCount,
    this.repairedLegacyPanCount = 0,
    this.sampleRemoved = const [],
  });
}

/// Universal ViPER4Android -> ViPER4Windows Preset Auto-Translator & Converter.
///
/// Faithfully ports the official reference specs (`Keys.sh`, `update-binary`,
/// `VDCIndex.txt`, `legacy.py`, `parse.py`, `registry.py`) to auto-detect and
/// translate ALL ViPER4Android preset formats:
/// - **V4A 2.5.0.5 Legacy XML** (`com.vipercn.viper4android_v2.*.xml`)
/// - **V4A 2.5.0.5 Legacy TXT** (`headset.txt` / `speaker.txt`)
/// - **V4A 2.7.0.1 / 2.7.1.0 Legacy Numeric XML** (pre-2.7.2 IDs + raw scales)
/// - **V4A 2.7.2+ Canonical Numeric XML** (`32775` / `36868` / `655xx` stepped)
/// - **V4A Re-Engineered JSON v1** (flat JSON including `spk*` speaker prefix)
/// - **V4A Re-Engineered JSON v2** (`schemaVersion: 2` grouped JSON)
/// - **ViPER4Windows Native JSON** (pass-through)
class V4aPresetConverter {
  static const List<double> _v4aEqFreqs10 = [
    31.0,
    62.0,
    125.0,
    250.0,
    500.0,
    1000.0,
    2000.0,
    4000.0,
    8000.0,
    16000.0,
  ];

  static const List<int> _volumeSteps = [
    1, 5, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100,
    110, 120, 130, 140, 150, 160, 170, 180, 190, 200,
  ];
  static const List<int> _thresholdSteps = [30, 50, 70, 80, 90, 100];
  static const List<int> _agcStrengthSteps = [50, 100, 300];
  static const List<int> _agcMaxGainSteps = [
    100, 200, 300, 400, 500, 600, 700, 800, 900, 1000, 3000,
  ];

  static const Set<String> _kernelPlaceholders = {
    'Select impulse response file',
    'Kernel',
    'Choose Impulse Response',
    'Selecione o arquivo de impulso de resposta',
  };

  /// Pre-2.7.2 speaker numeric XML IDs -> canonical 2.7.2+ IDs (`legacy.py`).
  static const Map<String, String> _legacyXmlRenames = {
    '65608': '65586',
    '65609': '65588',
    '65604': '65565',
    '65605': '65566',
    '65606': '65567',
    '65607': '65568',
    '65627': '65610',
    '65628': '65611',
    '65629': '65612',
    '65630': '65613',
    '65631': '65614',
    '65632': '65615',
    '65633': '65616',
    '65634': '65617',
    '65635': '65618',
    '65636': '65619',
    '65637': '65620',
    '65638': '65621',
    '65639': '65622',
    '65640': '65623',
    '65641': '65624',
    '65642': '65625',
    '65643': '65626',
    '65595': '65551',
    '65596': '65552',
    '65589': '65538',
    '65591;65592;65593': '65540;65541;65542',
    '65594': '65543',
    '65597': '65559',
    '65598': '65560',
    '65599': '65561',
    '65600': '65562',
    '65601': '65563',
    '65602': '65564',
  };

  static Map<String, String>? _vdcIndexMap;

  /// Loads the 446-entry V4A 2.5.0.5 numeric hash -> DDC device name table once.
  static Future<void> ensureVdcIndexLoaded() async {
    if (_vdcIndexMap != null) return;
    final map = <String, String>{};
    try {
      final raw = await rootBundle.loadString('assets/VDCIndex.txt');
      for (final line in const LineSplitter().convert(raw)) {
        final m = RegExp(r'^(\d+)="([^"]+)"').firstMatch(line.trim());
        if (m != null) {
          map[m.group(1)!] = m.group(2)!;
        }
      }
    } catch (_) {
      // Headless unit test fallback: load directly from assets/VDCIndex.txt if present
      final f = File('assets/VDCIndex.txt');
      if (f.existsSync()) {
        for (final line in f.readAsLinesSync()) {
          final m = RegExp(r'^(\d+)="([^"]+)"').firstMatch(line.trim());
          if (m != null) {
            map[m.group(1)!] = m.group(2)!;
          }
        }
      }
    }
    _vdcIndexMap = map;
  }

  static String _resolveVdcName(String raw) {
    var clean = raw.trim().replaceFirst(RegExp(r'^FILE:', caseSensitive: false), '');
    clean = clean.split(RegExp(r'[/\\]')).last.trim();
    if (clean.isEmpty) return '';
    if (RegExp(r'^\d+$').hasMatch(clean)) {
      final resolved = _vdcIndexMap?[clean];
      if (resolved != null && resolved.isNotEmpty) {
        return resolved.toLowerCase().endsWith('.vdc')
            ? resolved
            : '$resolved.vdc';
      }
    }
    return clean;
  }

  static String _cleanKernelName(String raw) {
    var clean = raw.trim().replaceFirst(RegExp(r'^FILE:', caseSensitive: false), '');
    clean = clean.split(RegExp(r'[/\\]')).last.trim();
    if (clean.isEmpty || _kernelPlaceholders.contains(clean)) return '';
    return clean;
  }

  static String _repairXmlText(String text) {
    return text
        .replaceAll('>Select impulse response file</string>amp;', '&amp;')
        .replaceAll('></string>amp;', '&amp;');
  }

  static String _unescapeXml(String s) {
    return s
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'");
  }

  /// Auto-detects the ViPER preset format from raw text contents.
  static V4aPresetFormat detectFormat(String text) {
    final trimmed = text.trimLeft();
    if (trimmed.isEmpty) return V4aPresetFormat.unknown;

    if (trimmed.startsWith('<')) {
      if (trimmed.contains('name="viper4android.')) {
        return V4aPresetFormat.v4a25Xml;
      }
      if (trimmed.contains('name="36868"') ||
          RegExp(r'name="655\d\d').hasMatch(trimmed) ||
          RegExp(r'name="656\d\d').hasMatch(trimmed)) {
        final entries = _parseXmlEntries(trimmed);
        final hasLegacyId = entries.keys.any(_legacyXmlRenames.containsKey);
        final hasLegacyScale = _xmlHasLegacyScale(entries);
        return (hasLegacyId || hasLegacyScale)
            ? V4aPresetFormat.v4a27LegacyXml
            : V4aPresetFormat.v4a27CanonicalXml;
      }
      return V4aPresetFormat.unknown;
    }

    if (trimmed.startsWith('{')) {
      try {
        final obj = jsonDecode(trimmed);
        if (obj is! Map<String, dynamic>) return V4aPresetFormat.unknown;
        if (obj.containsKey('schemaVersion') ||
            obj.containsKey('masterEnable') ||
            obj.containsKey('masterLimiter') ||
            obj.containsKey('fetCompressor')) {
          return V4aPresetFormat.v4aJsonV2;
        }
        if (obj.containsKey('peqBands') ||
            obj.containsKey('peqEnabled') ||
            obj.containsKey('viperBassEnabled') ||
            obj.containsKey('convolutionEnabled') ||
            obj.containsKey('playbackGainEnabled')) {
          return V4aPresetFormat.viper4WindowsNative;
        }
        if (obj.containsKey('masterEnabled') ||
            obj.containsKey('spkMasterEnabled') ||
            obj.containsKey('eqBands') ||
            obj.containsKey('spkEqBands') ||
            obj.containsKey('bassGain') ||
            obj.containsKey('spkBassGain')) {
          return V4aPresetFormat.v4aJsonV1;
        }
      } catch (_) {
        return V4aPresetFormat.unknown;
      }
      return V4aPresetFormat.unknown;
    }

    // Check V4A 2.5.0.5 flat key=value .txt format
    if (RegExp(
      r'^(?:viper4android\.|fireq|convolver|fidelity\.|playbackgain|dynamicsystem|outvol|limiter|reverb|fetcompressor|analogx|vhs|vse|colorfulmusic|diffsurr|cure|enable=)',
      multiLine: true,
    ).hasMatch(trimmed)) {
      return V4aPresetFormat.v4a25Txt;
    }
    return V4aPresetFormat.unknown;
  }

  static bool _xmlHasLegacyScale(Map<String, String> entries) {
    int? asInt(String k) {
      final v = entries[k];
      if (v == null) return null;
      return int.tryParse(v.trim());
    }

    bool exceeds(String k, int limit) {
      final v = asInt(k);
      return v != null && v > limit;
    }

    return exceeds('65586', 21) ||
        exceeds('65588', 5) ||
        exceeds('65566', 2) ||
        exceeds('65567', 5) ||
        exceeds('65568', 10) ||
        exceeds('65554;65556', 8) ||
        exceeds('65555', 10) ||
        exceeds('65558', 19) ||
        exceeds('65560', 10) ||
        exceeds('65561', 10) ||
        exceeds('65573', 100) ||
        exceeds('65576', 135) ||
        exceeds('65577', 11) ||
        exceeds('65580', 9);
  }

  static Map<String, String> _parseXmlEntries(String rawText) {
    final text = _repairXmlText(rawText);
    final entries = <String, String>{};

    // Match <int|boolean|float|long name="KEY" value="VAL" />
    final attrRx = RegExp(
      r'<(?:int|boolean|float|long)\s+[^>]*name="([^"]+)"[^>]*value="([^"]*)"[^>]*/?>',
    );
    for (final m in attrRx.allMatches(text)) {
      entries[_unescapeXml(m.group(1)!)] = _unescapeXml(m.group(2)!);
    }

    // Match <string name="KEY">VAL</string> (including multiline or empty)
    final strRx = RegExp(
      r'<string\s+[^>]*name="([^"]+)"[^>]*>([\s\S]*?)</string>',
    );
    for (final m in strRx.allMatches(text)) {
      entries[_unescapeXml(m.group(1)!)] = _unescapeXml(m.group(2)!);
    }
    return entries;
  }

  static int _asInt(dynamic v, [int fallback = 0]) {
    if (v == null) return fallback;
    if (v is int) return v;
    if (v is num) return v.isFinite ? v.round() : fallback;
    if (v is bool) return v ? 1 : 0;
    final s = v.toString().trim();
    if (s.isEmpty) return fallback;
    final i = int.tryParse(s);
    if (i != null) return i;
    final d = double.tryParse(s);
    return (d != null && d.isFinite) ? d.round() : fallback;
  }

  static double _asDouble(dynamic v, [double fallback = 0.0]) {
    if (v == null) return fallback;
    if (v is num) return v.isFinite ? v.toDouble() : fallback;
    final s = v.toString().trim();
    if (s.isEmpty) return fallback;
    final d = double.tryParse(s);
    return (d != null && d.isFinite) ? d : fallback;
  }

  static bool _asBool(dynamic v, [bool fallback = false]) {
    if (v == null) return fallback;
    if (v is bool) return v;
    final s = v.toString().trim().toLowerCase();
    if (s == 'true' || s == '1') return true;
    if (s == 'false' || s == '0') return false;
    return fallback;
  }

  static List<double> _parseDoubleList(dynamic raw) {
    if (raw is List) {
      return raw.map((e) => _asDouble(e)).toList();
    }
    if (raw is String) {
      return raw
          .split(';')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .map((s) => _asDouble(s, 0.0))
          .toList();
    }
    return const [];
  }

  static List<int> _parseIntList(dynamic raw) {
    if (raw is List) {
      return raw.map((e) => _asInt(e)).toList();
    }
    if (raw is String) {
      return raw
          .split(';')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .map((s) => _asInt(s))
          .toList();
    }
    return const [];
  }

  static List<bool> _parseBoolList(dynamic raw) {
    if (raw is List) {
      return raw.map((e) => _asBool(e)).toList();
    }
    if (raw is String) {
      return raw
          .split(';')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .map((s) => _asBool(s))
          .toList();
    }
    return const [];
  }

  static int _nearestStepIndex(List<int> table, int value) {
    int bestIdx = 0;
    int bestDiff = (table[0] - value).abs();
    for (int i = 1; i < table.length; i++) {
      final d = (table[i] - value).abs();
      if (d < bestDiff) {
        bestDiff = d;
        bestIdx = i;
      }
    }
    return bestIdx;
  }

  static int _stepLookup(List<int> table, int index, int fallback) {
    if (index >= 0 && index < table.length) return table[index];
    return fallback;
  }

  static void _applyFireq10ToPeq(ModeState state, bool enabled, List<double> bands) {
    state.eq.enabled = enabled;
    if (bands.isEmpty) return;
    final count = bands.length >= 10 ? 10 : bands.length;
    state.eq.peqBands = [
      for (int i = 0; i < count; i++)
        PeqBand(
          frequency: _v4aEqFreqs10[i],
          gain: bands[i].clamp(-24.0, 24.0),
          q: 1.41,
          typeIndex: 5, // Peak
        ),
    ];
  }

  static bool _isSpeakerFromHint(String nameOrPath) {
    final lower = nameOrPath.toLowerCase();
    return lower.contains('speaker') ||
        lower.endsWith('_m2') ||
        lower.contains('-speaker');
  }

  /// Derives a clean Windows-safe preset name from a source file path
  /// (handles nested V4A `Profile/<PresetName>/com.vipercn.viper4android_v2.headset.xml`
  /// and `Preset/<PresetName>/headset.xml` cleanly!).
  static String derivePresetName(String sourcePath, {bool? isSpeaker}) {
    final base = p.basenameWithoutExtension(sourcePath).trim();
    final rawParent = p.basename(p.dirname(sourcePath)).trim();
    final parent = rawParent.replaceAll(RegExp(r'[\s_\-]+$'), '');
    String name = base;

    final lowerBase = base.toLowerCase();
    final lowerParent = parent.toLowerCase();

    bool parentAlreadyTagged(String devTag) {
      if (lowerParent.endsWith('-$devTag') || lowerParent.endsWith('_$devTag')) {
        return true;
      }
      if (devTag == 'bt_a2dp' &&
          (lowerParent.endsWith('-bluetooth') ||
              lowerParent.endsWith('_bluetooth') ||
              lowerParent.endsWith('-bt'))) {
        return true;
      }
      if (devTag == 'usb_device' &&
          (lowerParent.endsWith('-usb') || lowerParent.endsWith('_usb'))) {
        return true;
      }
      return false;
    }

    if (lowerBase.startsWith('com.vipercn.viper4android_v2.')) {
      final dev = lowerBase.replaceFirst('com.vipercn.viper4android_v2.', '');
      name = parentAlreadyTagged(dev) ? parent : '${parent}_$dev';
    } else if (lowerBase == 'headset' ||
        lowerBase == 'speaker' ||
        lowerBase == 'bt_a2dp' ||
        lowerBase == 'bluetooth' ||
        lowerBase == 'usb_device' ||
        lowerBase == 'usb') {
      if (parent.isNotEmpty &&
          lowerParent != 'preset' &&
          lowerParent != 'xml' &&
          lowerParent != 'profile' &&
          lowerParent != 'json_v1' &&
          lowerParent != 'json_v2') {
        name = parentAlreadyTagged(lowerBase) ? parent : '${parent}_$base';
      }
    }

    // Sanitize illegal Windows filename chars and collapse messy double underscores
    name = name
        .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
        .replaceAll(RegExp(r'__+'), '_')
        .replaceAll(RegExp(r'[\s_\-]+$'), '')
        .trim();
    if (name.isEmpty) name = 'V4A_Converted_Preset';
    return name;
  }

  /// Returns `true` when a preset has zero DSP effects enabled AND completely
  /// neutral output (volume 100, pan 0, limiter 100, no true-peak/dither).
  /// Used to filter out hundreds of empty stub files from multi-mode V4A packs.
  static bool isEmptyNoOpPreset(ModeState s) {
    if (_summarizeActiveEffects(s).isNotEmpty) return false;
    if (s.arbEq.enabled || s.bassMono.enabled || s.bs2b.enabled ||
        s.fletcherMunson.enabled || s.liveprog.enabled) {
      return false;
    }
    return s.out.volume == 100 &&
        s.out.channelPan == 0 &&
        s.out.limiter == 100 &&
        !s.out.truePeakLimiter &&
        s.out.ditherMode == 0;
  }

  /// Computes a deterministic **active-DSP content fingerprint** for [s].
  ///
  /// Only active (`enabled == true`) effects and output stage settings contribute
  /// to the fingerprint; dormant slider positions on disabled effects are omitted.
  /// Thus two files with completely different names (e.g. `BassV1.xml` vs
  /// `MegaBass_copy.json`) that produce identical audio processing will ALWAYS
  /// produce the exact same fingerprint and be deduplicated!
  static String computeDspFingerprint(ModeState s, {bool includeMode = false}) {
    String qNum(double v) => v.toStringAsFixed(2);
    final canon = <String, dynamic>{
      if (includeMode) 'mode': s.mode,
      'out': [
        s.out.volume,
        s.out.channelPan,
        s.out.limiter,
        s.out.truePeakLimiter ? 1 : 0,
        s.out.ditherMode,
      ],
    };

    if (s.agc.enabled) {
      canon['agc'] = [s.agc.strength, s.agc.maxGain, s.agc.outputThreshold];
    }
    if (s.fet.enabled) {
      canon['fet'] = [
        s.fet.threshold, s.fet.ratio, s.fet.autoKnee ? 1 : 0, s.fet.knee,
        s.fet.kneeMulti, s.fet.autoGain ? 1 : 0, s.fet.gain,
        s.fet.autoAttack ? 1 : 0, s.fet.attack, s.fet.maxAttack,
        s.fet.autoRelease ? 1 : 0, s.fet.release, s.fet.maxRelease,
        s.fet.crest, s.fet.adapt, s.fet.noClip ? 1 : 0,
      ];
    }
    if (s.ddc.enabled && s.ddc.device.trim().isNotEmpty) {
      canon['ddc'] = s.ddc.device.trim().toLowerCase();
    }
    if (s.vse.enabled) {
      canon['vse'] = [s.vse.strength, s.vse.exciter];
    }
    if (s.eq.enabled) {
      final activeBands = s.eq.peqBands
          .where((b) => b.enabled && (b.gain.abs() > 0.005 || b.typeIndex <= 4))
          .map((b) => [
                qNum(b.frequency),
                qNum(b.gain),
                qNum(b.q),
                b.typeIndex,
                b.channelMode,
                b.slope,
              ])
          .toList();
      if (activeBands.isNotEmpty) {
        canon['eq'] = [
          s.eq.phaseMode,
          s.eq.gainScalePct,
          s.eq.autoGain ? 1 : 0,
          s.eq.invertCurve ? 1 : 0,
          activeBands,
        ];
      }
    }
    if (s.arbEq.enabled && s.arbEq.kernel.trim().isNotEmpty) {
      canon['arbEq'] = [s.arbEq.linearPhase ? 1 : 0, s.arbEq.kernel.trim()];
    }
    if (s.convolver.enabled && s.convolver.kernel.trim().isNotEmpty) {
      canon['conv'] = [
        s.convolver.kernel.trim().toLowerCase(),
        s.convolver.crossChannel,
        qNum(s.convolver.gainDb),
      ];
    }
    if (s.fieldSurround.enabled) {
      canon['fs'] = [
        s.fieldSurround.widening,
        s.fieldSurround.midImage,
        s.fieldSurround.depth,
      ];
    }
    if (s.diffSurround.enabled) {
      canon['ds'] = [
        s.diffSurround.delay,
        s.diffSurround.reverse ? 1 : 0,
        s.diffSurround.wetDryMix,
        s.diffSurround.lpCutoff,
      ];
    }
    if (s.vhe.enabled) canon['vhe'] = s.vhe.quality;
    if (s.reverb.enabled) {
      canon['rvb'] = [
        s.reverb.roomSize, s.reverb.width, s.reverb.roomDampening,
        s.reverb.wet, s.reverb.dry,
      ];
    }
    if (s.dynamicSystem.enabled) {
      canon['dynsys'] = [
        s.dynamicSystem.xLow, s.dynamicSystem.xHigh,
        s.dynamicSystem.yLow, s.dynamicSystem.yHigh,
        s.dynamicSystem.sideGainLow, s.dynamicSystem.sideGainHigh,
        s.dynamicSystem.strength,
      ];
    }
    if (s.tube.enabled) {
      canon['tube'] = [s.tube.model, s.tube.drive, s.tube.mix];
    }
    if (s.bass.enabled) {
      canon['bass'] = [s.bass.mode, s.bass.frequency, s.bass.gain, s.bass.antiPop ? 1 : 0];
    }
    if (s.bassMono.enabled) {
      canon['bassMono'] = [
        s.bassMono.mode, s.bassMono.frequency, s.bassMono.gain, s.bassMono.antiPop ? 1 : 0,
      ];
    }
    if (s.clarity.enabled) {
      canon['clarity'] = [s.clarity.mode, s.clarity.gain];
    }
    if (s.cure.enabled) canon['cure'] = s.cure.strength;
    if (s.bs2b.enabled) canon['bs2b'] = [s.bs2b.fcut, s.bs2b.feed];
    if (s.analog.enabled) canon['analog'] = s.analog.mode;
    if (s.speakerCorrection.enabled) canon['spk'] = 1;
    if (s.mbc.enabled) {
      canon['mbc'] = [
        s.mbc.thresholds, s.mbc.ratios, s.mbc.knees, s.mbc.gains,
        s.mbc.attacks, s.mbc.releases, s.mbc.crossovers, s.mbc.bandEnables,
      ];
    }
    if (s.dynamicEq.enabled) {
      canon['deq'] = [
        s.dynamicEq.bandCount, s.dynamicEq.freqs, s.dynamicEq.qs,
        s.dynamicEq.gains, s.dynamicEq.thresholds, s.dynamicEq.filterTypes,
      ];
    }
    if (s.stereoImager.enabled) {
      canon['si'] = [
        s.stereoImager.lowWidth, s.stereoImager.midWidth, s.stereoImager.highWidth,
        s.stereoImager.lowCrossover, s.stereoImager.highCrossover,
        s.stereoImager.bassMonoEnabled ? 1 : 0, s.stereoImager.bassMonoCutoffHz,
      ];
    }
    if (s.lufs.enabled) {
      canon['lufs'] = [s.lufs.target, s.lufs.maxGain, s.lufs.speed];
    }
    if (s.fletcherMunson.enabled) canon['fm'] = s.fletcherMunson.strength;
    if (s.psychoBass.enabled) {
      canon['pb'] = [
        s.psychoBass.cutoff, s.psychoBass.intensity,
        s.psychoBass.harmonicOrder, s.psychoBass.originalLevel,
      ];
    }
    if (s.liveprog.enabled && s.liveprog.selectedScriptPath.trim().isNotEmpty) {
      canon['lp'] = s.liveprog.selectedScriptPath.trim().toLowerCase();
    }

    // 128-bit dual FNV-1a hex digest over canonical JSON (fast, zero extra deps)
    final bytes = utf8.encode(jsonEncode(canon));
    int h1 = 0x811c9dc5;
    int h2 = 0x01000193;
    int h3 = 0x9e3779b9;
    int h4 = 0x85ebca6b;
    for (final b in bytes) {
      h1 = ((h1 ^ b) * 0x01000193) & 0xFFFFFFFF;
      h2 = ((h2 ^ (b + 17)) * 0x85ebca6b) & 0xFFFFFFFF;
      h3 = ((h3 ^ (b * 31)) * 0xc2b2ae35) & 0xFFFFFFFF;
      h4 = ((h4 ^ (b ^ 0xA5)) * 0x27d4eb2f) & 0xFFFFFFFF;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}'
        '${h2.toRadixString(16).padLeft(8, '0')}'
        '${h3.toRadixString(16).padLeft(8, '0')}'
        '${h4.toRadixString(16).padLeft(8, '0')}';
  }

  /// Translates raw preset content from ANY supported ViPER4Android / ViPER4Windows
  /// format into a complete native [V4aConvertedPreset] with [ModeState].
  static V4aConvertedPreset translateText(
    String rawText, {
    String sourceNameHint = 'V4A_Preset',
  }) {
    final format = detectFormat(rawText);
    if (format == V4aPresetFormat.unknown) {
      throw const FormatException(
        'Unrecognized preset format (expected ViPER4Android 2.5.0.5 XML/TXT, 2.7.x XML, JSON v1/v2, or ViPER4Windows JSON)',
      );
    }

    final ModeState state = ModeState();
    bool masterEnabled = true;
    final notes = <String>[];

    switch (format) {
      case V4aPresetFormat.viper4WindowsNative:
        final map = jsonDecode(rawText) as Map<String, dynamic>;
        state.loadFromJson(map);
        masterEnabled = _asBool(map['masterEnabled'], true);
        break;

      case V4aPresetFormat.v4a25Xml:
        masterEnabled = _decodeV4a25Xml(rawText, state, sourceNameHint, notes);
        break;

      case V4aPresetFormat.v4a25Txt:
        masterEnabled = _decodeV4a25Txt(rawText, state, sourceNameHint, notes);
        break;

      case V4aPresetFormat.v4a27LegacyXml:
      case V4aPresetFormat.v4a27CanonicalXml:
        masterEnabled = _decodeV4a27Xml(
          rawText,
          state,
          sourceNameHint,
          migrateLegacy: format == V4aPresetFormat.v4a27LegacyXml,
          notes: notes,
        );
        break;

      case V4aPresetFormat.v4aJsonV1:
        masterEnabled = _decodeV4aJsonV1(rawText, state, sourceNameHint);
        break;

      case V4aPresetFormat.v4aJsonV2:
        masterEnabled = _decodeV4aJsonV2(rawText, state, sourceNameHint);
        break;

      case V4aPresetFormat.unknown:
        break;
    }

    return V4aConvertedPreset(
      presetName: derivePresetName(sourceNameHint, isSpeaker: state.mode == 1),
      sourceFormat: format,
      state: state,
      masterEnabled: masterEnabled,
      activeEffects: _summarizeActiveEffects(state),
      notes: notes,
    );
  }

  /// Decodes ViPER4Android 2.5.0.5 Legacy XML (`com.vipercn.viper4android_v2.*.xml`).
  static bool _decodeV4a25Xml(
    String rawText,
    ModeState s,
    String hint,
    List<String> notes,
  ) {
    final rawEntries = _parseXmlEntries(rawText);
    bool isSpk = _isSpeakerFromHint(hint);
    for (final k in rawEntries.keys) {
      if (k.startsWith('viper4android.speakerfx.')) {
        isSpk = true;
        break;
      }
    }
    s.mode = isSpk ? 1 : 0;

    // Normalize keys: strip `viper4android.<devicefx>.` and convert `.` -> `_`, `viperddc` -> `ddc`
    final kv = <String, String>{};
    for (final e in rawEntries.entries) {
      if (e.key.contains('ddcblock')) continue;
      final stripped = e.key
          .replaceFirst(RegExp(r'^viper4android\.[A-Za-z]+\.'), '')
          .replaceAll('viperddc', 'ddc')
          .replaceAll('.', '_');
      kv[stripped] = e.value;
    }

    return _applyV4a25NormalizedKv(kv, s, isTxtFormat: false, notes: notes);
  }

  /// Decodes ViPER4Android 2.5.0.5 Legacy TXT (`headset.txt` / `speaker.txt`).
  static bool _decodeV4a25Txt(
    String rawText,
    ModeState s,
    String hint,
    List<String> notes,
  ) {
    final kv = <String, String>{};
    bool isSpk = _isSpeakerFromHint(hint);
    for (final line in const LineSplitter().convert(rawText)) {
      final t = line.trim();
      if (t.isEmpty || t.startsWith('#') || !t.contains('=')) continue;
      final idx = t.indexOf('=');
      var k = t.substring(0, idx).trim();
      final v = t.substring(idx + 1).trim();
      if (k.contains('ddcblock')) continue;
      if (k.startsWith('speaker_') || k.contains('speakerfx')) isSpk = true;
      k = k
          .replaceFirst(RegExp(r'^viper4android\.[A-Za-z]+\.'), '')
          .replaceAll('viperddc', 'ddc')
          .replaceAll('.', '_');
      if (k.startsWith('speaker_') && k != 'speaker_optimize') {
        k = k.substring('speaker_'.length);
      }
      kv[k] = v;
    }
    s.mode = isSpk ? 1 : 0;
    return _applyV4a25NormalizedKv(kv, s, isTxtFormat: true, notes: notes);
  }

  static bool _applyV4a25NormalizedKv(
    Map<String, String> kv,
    ModeState s, {
    required bool isTxtFormat,
    required List<String> notes,
  }) {
    final master = _asBool(kv['enable'], true);

    // Master Limiter
    if (kv.containsKey('outvol') || kv.containsKey('gate_outputvolume')) {
      s.out.volume = _asInt(kv['outvol'] ?? kv['gate_outputvolume'], 100).clamp(0, 200);
    }
    if (kv.containsKey('limiter') || kv.containsKey('gate_limiter')) {
      s.out.limiter = _asInt(kv['limiter'] ?? kv['gate_limiter'], 100).clamp(30, 100);
    }
    if (kv.containsKey('channelpan') || kv.containsKey('gate_channelpan')) {
      s.out.channelPan = _asInt(kv['channelpan'] ?? kv['gate_channelpan'], 0).clamp(-100, 100);
    }

    // Playback Gain Control (AGC)
    s.agc.enabled = _asBool(kv['playbackgain_enable']);
    if (kv.containsKey('playbackgain_ratio')) {
      s.agc.strength = _asInt(kv['playbackgain_ratio'], 50);
    }
    if (kv.containsKey('playbackgain_maxscaler')) {
      s.agc.maxGain = _asInt(kv['playbackgain_maxscaler'], 400);
    }
    if (kv.containsKey('playbackgain_volume')) {
      s.agc.outputThreshold = _asInt(kv['playbackgain_volume'], 80);
    }

    // FET Compressor (2.5.0.5 uses `fetcompressor_*` or `fet_*`)
    String? fet(String name) => kv['fetcompressor_$name'] ?? kv['fet_$name'];
    s.fet.enabled = _asBool(fet('enable'));
    if (fet('threshold') != null) {
      final raw = _asInt(fet('threshold'), 100);
      s.fet.threshold = (raw >= 0 ? (-0.6 * raw).round() : raw).clamp(-60, 0);
    }
    if (fet('ratio') != null) s.fet.ratio = _asInt(fet('ratio'), 100).clamp(0, 100);
    if (fet('autoknee') != null) s.fet.autoKnee = _asBool(fet('autoknee'), true);
    if (fet('knee') != null) s.fet.knee = (0.6 * _asInt(fet('knee'), 0)).round().clamp(0, 60);
    if (fet('kneemulti') != null) s.fet.kneeMulti = _asInt(fet('kneemulti'), 0).clamp(0, 400);
    if (fet('autogain') != null) s.fet.autoGain = _asBool(fet('autogain'), true);
    if (fet('gain') != null) s.fet.gain = (0.6 * _asInt(fet('gain'), 0)).round().clamp(0, 60);
    if (fet('autoattack') != null) s.fet.autoAttack = _asBool(fet('autoattack'), true);
    if (fet('attack') != null) s.fet.attack = _asInt(fet('attack'), 20).clamp(0, 100);
    if (fet('maxattack') != null) s.fet.maxAttack = _asInt(fet('maxattack'), 80).clamp(0, 100);
    if (fet('autorelease') != null) s.fet.autoRelease = _asBool(fet('autorelease'), true);
    if (fet('release') != null) s.fet.release = _asInt(fet('release'), 50).clamp(0, 100);
    if (fet('maxrelease') != null) s.fet.maxRelease = _asInt(fet('maxrelease'), 100).clamp(0, 100);
    if (fet('crest') != null) s.fet.crest = _asInt(fet('crest'), 20).clamp(0, 100);
    if (fet('adapt') != null) s.fet.adapt = _asInt(fet('adapt'), 50).clamp(0, 100);
    if (fet('noclipenable') != null) s.fet.noClip = _asBool(fet('noclipenable'), true);

    // ViPER-DDC
    s.ddc.enabled = _asBool(kv['ddc_enable']);
    if (kv['ddc_device'] != null) {
      s.ddc.device = _resolveVdcName(kv['ddc_device']!);
    }

    // Spectrum Extension (VSE)
    s.vse.enabled = _asBool(kv['vse_enable']);
    if (kv['vse_value'] != null) {
      final rawStr = kv['vse_value']!.trim();
      int step = 10;
      if (isTxtFormat && rawStr.contains(';')) {
        final first = _asDouble(rawStr.split(';').first, 56.0);
        step = (first / 5.6).round().clamp(0, 100);
      } else {
        final d = _asDouble(rawStr, 0.1);
        step = d <= 1.5 ? (d * 100.0).round().clamp(0, 100) : d.round().clamp(0, 100);
      }
      s.vse.strength = (2200 + 60 * step).clamp(2200, 8200);
    }

    // FIREqualizer -> ViPER4Windows 10-band Parametric EQ
    final eqEn = _asBool(kv['fireq_enable']);
    final eqRaw = kv['fireq_custom'] ?? kv['fireq'];
    if (eqRaw != null && eqRaw.contains(';')) {
      _applyFireq10ToPeq(s, eqEn, _parseDoubleList(eqRaw));
    } else {
      s.eq.enabled = eqEn;
    }

    // Convolver
    s.convolver.enabled = _asBool(kv['convolver_enable']);
    if (kv['convolver_kernel'] != null) {
      s.convolver.kernel = _cleanKernelName(kv['convolver_kernel']!);
    }
    if (kv['convolver_crosschannel'] != null) {
      s.convolver.crossChannel = _asInt(kv['convolver_crosschannel'], 0).clamp(0, 100);
    }

    // Field Surround (colorfulmusic)
    s.fieldSurround.enabled = _asBool(kv['colorfulmusic_enable']);
    if (kv['colorfulmusic_coeffs'] != null) {
      final parts = kv['colorfulmusic_coeffs']!.split(';');
      final wRaw = _asInt(parts.first, 120);
      s.fieldSurround.widening = (wRaw > 8 ? ((wRaw - 120) ~/ 10) : wRaw).clamp(0, 8);
      if (parts.length > 1) {
        final dRaw = _asInt(parts[1], 200);
        s.fieldSurround.depth = (dRaw > 10 ? ((dRaw - 200) ~/ 75) : dRaw).clamp(0, 10);
      }
    }
    if (kv['colorfulmusic_midimage'] != null) {
      final mRaw = _asInt(kv['colorfulmusic_midimage'], 150);
      s.fieldSurround.midImage = (mRaw > 10 ? ((mRaw - 100) ~/ 10) : mRaw).clamp(0, 10);
    }

    // Differential Surround
    s.diffSurround.enabled = _asBool(kv['diffsurr_enable']);
    if (kv['diffsurr_delay'] != null) {
      final dRaw = _asInt(kv['diffsurr_delay'], 500);
      s.diffSurround.delay = (dRaw > 20 ? (dRaw ~/ 100) : dRaw).clamp(1, 20);
    }

    // Headphone Surround+ (VHE)
    s.vhe.enabled = _asBool(kv['vhs_enable']);
    final vhsQ = kv['vhs_qual'] ?? kv['vhs_quality'];
    if (vhsQ != null) s.vhe.quality = _asInt(vhsQ, 0).clamp(0, 4);

    // Reverberation
    s.reverb.enabled = _asBool(kv['reverb_enable'] ?? kv['reverberation_enable']);
    final rSize = kv['reverb_roomsize'] ?? kv['reverberation_roomsize'];
    if (rSize != null) {
      final v = _asInt(rSize, 0);
      s.reverb.roomSize = (v > 10 ? (v / 10.0).round() : v).clamp(0, 10);
    }
    final rWidth = kv['reverb_roomwidth'] ?? kv['reverberation_room_width'];
    if (rWidth != null) {
      final v = _asInt(rWidth, 0);
      s.reverb.width = (v > 10 ? (v / 10.0).round() : v).clamp(0, 10);
    }
    final rDamp = kv['reverb_damp'] ?? kv['reverberation_damp'];
    if (rDamp != null) {
      final v = _asInt(rDamp, 0);
      s.reverb.roomDampening = (v > 10 ? (v / 10.0).round() : v).clamp(0, 10);
    }
    final rWet = kv['reverb_wet'] ?? kv['reverberation_wet'];
    if (rWet != null) s.reverb.wet = _asInt(rWet, 0).clamp(0, 100);
    final rDry = kv['reverb_dry'] ?? kv['reverberation_dry'];
    if (rDry != null) s.reverb.dry = _asInt(rDry, 50).clamp(0, 100);

    // Dynamic System
    s.dynamicSystem.enabled = _asBool(kv['dynamicsystem_enable']);
    final dsCoeffs = kv['dynamicsystem_coeffs'] ?? kv['dynamicsystem_device'];
    if (dsCoeffs != null) {
      final parts = _parseIntList(dsCoeffs);
      if (parts.length >= 6) {
        s.dynamicSystem.xLow = parts[0];
        s.dynamicSystem.xHigh = parts[1];
        s.dynamicSystem.yLow = parts[2];
        s.dynamicSystem.yHigh = parts[3];
        s.dynamicSystem.sideGainLow = parts[4];
        s.dynamicSystem.sideGainHigh = parts[5];
      }
    }
    final dsBass = kv['dynamicsystem_bass'] ?? kv['dynamicsystem_strength'];
    if (dsBass != null) {
      final v = _asInt(dsBass, 50);
      s.dynamicSystem.strength = (v > 100 ? ((v - 100) ~/ 20) : v).clamp(0, 100);
    }

    // ViPER Bass (2.5.0.5 stores freq in Hz 15..150 -> V4W offset 0..135!)
    s.bass.enabled = _asBool(kv['fidelity_bass_enable']);
    if (kv['fidelity_bass_mode'] != null) {
      s.bass.mode = _asInt(kv['fidelity_bass_mode'], 0).clamp(0, 2);
    }
    final bFreq = kv['fidelity_bass_freq'] ?? kv['fidelity_bass_frequency'];
    if (bFreq != null) {
      final hz = _asInt(bFreq, 60);
      s.bass.frequency = (hz >= 15 ? (hz - 15) : hz).clamp(0, 135);
    }
    if (kv['fidelity_bass_gain'] != null) {
      final g = _asInt(kv['fidelity_bass_gain'], 50);
      s.bass.gain = (g < 20 ? (50 * g + 50) : g).clamp(50, 1000);
    }

    // ViPER Clarity
    s.clarity.enabled = _asBool(kv['fidelity_clarity_enable']);
    if (kv['fidelity_clarity_mode'] != null) {
      s.clarity.mode = _asInt(kv['fidelity_clarity_mode'], 0).clamp(0, 2);
    }
    if (kv['fidelity_clarity_gain'] != null) {
      final g = _asInt(kv['fidelity_clarity_gain'], 50);
      s.clarity.gain = (g <= 15 ? (50 * g) : g).clamp(0, 450);
    }

    // Cure+ / Tube / AnalogX / Speaker Optimization
    s.cure.enabled = _asBool(kv['cure_enable']);
    if (kv['cure_crossfeed'] != null) {
      s.cure.strength = _asInt(kv['cure_crossfeed'], 0).clamp(0, 2);
    }
    s.tube.enabled = _asBool(kv['tube_enable'] ?? kv['tube_simulator_enable']);
    s.analog.enabled = _asBool(kv['analogx_enable']);
    if (kv['analogx_mode'] != null) {
      s.analog.mode = _asInt(kv['analogx_mode'], 0).clamp(0, 2);
    }
    s.speakerCorrection.enabled = _asBool(
      kv['spkopt_enable'] ?? kv['speaker_optimize'] ?? kv['speaker_optimization'],
    );

    if (s.ddc.enabled && s.ddc.device.isNotEmpty) {
      notes.add('DDC: ${s.ddc.device}');
    }
    if (s.convolver.enabled && s.convolver.kernel.isNotEmpty) {
      notes.add('Kernel: ${s.convolver.kernel}');
    }
    return master;
  }

  /// Decodes ViPER4Android 2.7.0.1 Legacy XML & 2.7.2+ Canonical XML
  /// (implements `legacy.py` migration + `registry.py` codecs 1:1).
  static bool _decodeV4a27Xml(
    String rawText,
    ModeState s,
    String hint, {
    required bool migrateLegacy,
    required List<String> notes,
  }) {
    final rawEntries = _parseXmlEntries(rawText);
    bool sawLegacySpkKey = false;
    final entries = <String, String>{};

    // Rename pre-2.7.2 speaker numeric IDs -> canonical IDs
    for (final e in rawEntries.entries) {
      final newName = _legacyXmlRenames[e.key] ?? e.key;
      if (_legacyXmlRenames.containsKey(e.key)) {
        sawLegacySpkKey = true;
        if (entries.containsKey(newName)) continue; // canonical wins
      }
      entries[newName] = e.value;
    }

    // Legacy scale migration (2.7.0.1 raw scales -> canonical 2.7.2+ steps)
    // CRITICAL: In 2.7.0.1 legacy XML, `65587` (pan) is stored in -100..+100 (0=center),
    // NOT 0..100 (50=center)! So we decode `65587` directly as -100..+100 when legacy.
    final bool isLegacyPanScale = migrateLegacy &&
        entries.containsKey('65587') &&
        (_asInt(entries['65587'], 0) <= 0 || _xmlHasLegacyScale(entries));

    if (migrateLegacy) {
      void rescale(String key, int limit, int Function(int v) fn) {
        final raw = entries[key];
        if (raw == null) return;
        final v = int.tryParse(raw.trim());
        if (v != null && v > limit) {
          entries[key] = fn(v).toString();
        }
      }

      rescale('65586', 21, (v) => _nearestStepIndex(_volumeSteps, v));
      rescale('65588', 5, (v) => _nearestStepIndex(_thresholdSteps, v));
      rescale('65566', 2, (v) => _nearestStepIndex(_agcStrengthSteps, v));
      rescale('65567', 5, (v) => _nearestStepIndex(_thresholdSteps, v));
      rescale('65568', 10, (v) => _nearestStepIndex(_agcMaxGainSteps, v));
      rescale('65554;65556', 8, (v) => (v - 120) ~/ 10);
      rescale('65555', 10, (v) => (v - 100) ~/ 10);
      rescale('65558', 19, (v) => (v ~/ 100) - 1);
      rescale('65560', 10, (v) => v ~/ 10);
      rescale('65561', 10, (v) => v ~/ 10);
      rescale('65573', 99, (v) => (v - 100) ~/ 20);
      rescale('65576', 135, (v) => v - 15);
      rescale('65577', 11, (v) => (v - 50) ~/ 50);
      rescale('65580', 9, (v) => v ~/ 50);
    }

    // Mode detection
    final modeTag = entries['32775']?.trim();
    if (modeTag == '2') {
      s.mode = 1;
    } else if (modeTag == '1') {
      s.mode = 0;
    } else {
      s.mode = (sawLegacySpkKey || _isSpeakerFromHint(hint)) ? 1 : 0;
    }

    final master = _asBool(entries['36868'], true);

    // Master Limiter
    if (entries.containsKey('65586')) {
      s.out.volume = _stepLookup(_volumeSteps, _asInt(entries['65586'], 11), 100);
    }
    if (entries.containsKey('65587')) {
      final rawPan = _asInt(entries['65587'], isLegacyPanScale ? 0 : 50);
      s.out.channelPan = isLegacyPanScale
          ? rawPan.clamp(-100, 100)
          : (2 * rawPan - 100).clamp(-100, 100);
    }
    if (entries.containsKey('65588')) {
      s.out.limiter = _stepLookup(_thresholdSteps, _asInt(entries['65588'], 5), 100);
    }

    // Playback Gain Control
    s.agc.enabled = _asBool(entries['65565']);
    if (entries.containsKey('65566')) {
      s.agc.strength = _stepLookup(_agcStrengthSteps, _asInt(entries['65566'], 1), 100);
    }
    if (entries.containsKey('65567')) {
      s.agc.outputThreshold = _stepLookup(_thresholdSteps, _asInt(entries['65567'], 5), 100);
    }
    if (entries.containsKey('65568')) {
      s.agc.maxGain = _stepLookup(_agcMaxGainSteps, _asInt(entries['65568'], 0), 100);
    }

    // FET Compressor
    s.fet.enabled = _asBool(entries['65610']);
    if (entries.containsKey('65611')) {
      s.fet.threshold = (-0.6 * _asInt(entries['65611'], 100)).round().clamp(-60, 0);
    }
    if (entries.containsKey('65612')) s.fet.ratio = _asInt(entries['65612'], 100).clamp(0, 100);
    if (entries.containsKey('65613')) {
      s.fet.knee = (0.6 * _asInt(entries['65613'], 0)).round().clamp(0, 60);
    }
    if (entries.containsKey('65614')) s.fet.autoKnee = _asBool(entries['65614'], true);
    if (entries.containsKey('65615')) {
      s.fet.gain = (0.6 * _asInt(entries['65615'], 0)).round().clamp(0, 60);
    }
    if (entries.containsKey('65616')) s.fet.autoGain = _asBool(entries['65616'], true);
    if (entries.containsKey('65617')) s.fet.attack = _asInt(entries['65617'], 20).clamp(0, 100);
    if (entries.containsKey('65618')) s.fet.autoAttack = _asBool(entries['65618'], true);
    if (entries.containsKey('65619')) s.fet.release = _asInt(entries['65619'], 50).clamp(0, 100);
    if (entries.containsKey('65620')) s.fet.autoRelease = _asBool(entries['65620'], true);
    if (entries.containsKey('65621')) s.fet.kneeMulti = _asInt(entries['65621'], 0).clamp(0, 400);
    if (entries.containsKey('65622')) s.fet.maxAttack = _asInt(entries['65622'], 80).clamp(0, 100);
    if (entries.containsKey('65623')) s.fet.maxRelease = _asInt(entries['65623'], 100).clamp(0, 100);
    if (entries.containsKey('65624')) s.fet.crest = _asInt(entries['65624'], 20).clamp(0, 100);
    if (entries.containsKey('65625')) s.fet.adapt = _asInt(entries['65625'], 50).clamp(0, 100);
    if (entries.containsKey('65626')) s.fet.noClip = _asBool(entries['65626'], true);

    // ViPER-DDC
    s.ddc.enabled = _asBool(entries['65546']);
    if (entries['65547'] != null) {
      s.ddc.device = _resolveVdcName(entries['65547']!);
    }

    // Spectrum Extension
    s.vse.enabled = _asBool(entries['65548']);
    if (entries.containsKey('65549;65550')) {
      s.vse.strength = (2200 + 60 * _asInt(entries['65549;65550'], 10)).clamp(2200, 8200);
    }

    // FIREqualizer -> 10-band Parametric EQ
    _applyFireq10ToPeq(
      s,
      _asBool(entries['65551']),
      _parseDoubleList(entries['65552']),
    );

    // Convolver
    s.convolver.enabled = _asBool(entries['65538']);
    if (entries['65540;65541;65542'] != null) {
      s.convolver.kernel = _cleanKernelName(entries['65540;65541;65542']!);
    }
    if (entries.containsKey('65543')) {
      s.convolver.crossChannel = _asInt(entries['65543'], 0).clamp(0, 100);
    }

    // Field Surround
    s.fieldSurround.enabled = _asBool(entries['65553']);
    if (entries.containsKey('65554;65556')) {
      s.fieldSurround.widening = _asInt(entries['65554;65556'], 0).clamp(0, 8);
    }
    if (entries.containsKey('65555')) {
      s.fieldSurround.midImage = _asInt(entries['65555'], 5).clamp(0, 10);
    }

    // Differential Surround (canon delay = raw + 1 ms)
    s.diffSurround.enabled = _asBool(entries['65557']);
    if (entries.containsKey('65558')) {
      s.diffSurround.delay = (_asInt(entries['65558'], 4) + 1).clamp(1, 20);
    }

    // VHE
    s.vhe.enabled = _asBool(entries['65544']);
    if (entries.containsKey('65545')) s.vhe.quality = _asInt(entries['65545'], 0).clamp(0, 4);

    // Reverberation
    s.reverb.enabled = _asBool(entries['65559']);
    if (entries.containsKey('65560')) s.reverb.roomSize = _asInt(entries['65560'], 0).clamp(0, 10);
    if (entries.containsKey('65561')) s.reverb.width = _asInt(entries['65561'], 0).clamp(0, 10);
    if (entries.containsKey('65562')) {
      s.reverb.roomDampening = (_asInt(entries['65562'], 0) * 0.1).round().clamp(0, 10);
    }
    if (entries.containsKey('65563')) s.reverb.wet = _asInt(entries['65563'], 0).clamp(0, 100);
    if (entries.containsKey('65564')) s.reverb.dry = _asInt(entries['65564'], 50).clamp(0, 100);

    // Dynamic System
    s.dynamicSystem.enabled = _asBool(entries['65569']);
    if (entries['65570;65571;65572'] != null) {
      final parts = _parseIntList(entries['65570;65571;65572']);
      if (parts.length >= 6) {
        s.dynamicSystem.xLow = parts[0];
        s.dynamicSystem.xHigh = parts[1];
        s.dynamicSystem.yLow = parts[2];
        s.dynamicSystem.yHigh = parts[3];
        s.dynamicSystem.sideGainLow = parts[4];
        s.dynamicSystem.sideGainHigh = parts[5];
      }
    }
    if (entries.containsKey('65573')) {
      s.dynamicSystem.strength = _asInt(entries['65573'], 50).clamp(0, 100);
    }

    // ViPER Bass
    s.bass.enabled = _asBool(entries['65574']);
    if (entries.containsKey('65575')) s.bass.mode = _asInt(entries['65575'], 0).clamp(0, 2);
    if (entries.containsKey('65576')) s.bass.frequency = _asInt(entries['65576'], 55).clamp(0, 135);
    if (entries.containsKey('65577')) {
      s.bass.gain = (50 * _asInt(entries['65577'], 0) + 50).clamp(50, 1000);
    }

    // ViPER Clarity
    s.clarity.enabled = _asBool(entries['65578']);
    if (entries.containsKey('65579')) s.clarity.mode = _asInt(entries['65579'], 0).clamp(0, 2);
    if (entries.containsKey('65580')) {
      s.clarity.gain = (50 * _asInt(entries['65580'], 0)).clamp(0, 450);
    }

    // Cure / Tube / AnalogX / Speaker Correction
    s.cure.enabled = _asBool(entries['65581']);
    if (entries.containsKey('65582')) s.cure.strength = _asInt(entries['65582'], 0).clamp(0, 2);
    s.tube.enabled = _asBool(entries['65583']);
    s.analog.enabled = _asBool(entries['65584']);
    if (entries.containsKey('65585')) s.analog.mode = _asInt(entries['65585'], 0).clamp(0, 2);
    s.speakerCorrection.enabled = _asBool(entries['65603']);

    if (s.ddc.enabled && s.ddc.device.isNotEmpty) {
      notes.add('DDC: ${s.ddc.device}');
    }
    if (s.convolver.enabled && s.convolver.kernel.isNotEmpty) {
      notes.add('Kernel: ${s.convolver.kernel}');
    }
    return master;
  }

  /// Decodes ViPER4Android Re-Engineered JSON_V1 (flat JSON, headphone or `spk*` speaker).
  static bool _decodeV4aJsonV1(String rawText, ModeState s, String hint) {
    final raw = jsonDecode(rawText) as Map<String, dynamic>;
    final isSpk = raw.keys.any((k) => k.startsWith('spk') && k != 'speakerOptEnabled') ||
        _isSpeakerFromHint(hint);
    s.mode = isSpk ? 1 : 0;

    // Unprefix `spk*` keys cleanly (`spkBassGain` -> `bassGain`)
    final m = <String, dynamic>{};
    for (final e in raw.entries) {
      var k = e.key;
      if (k.startsWith('spk') && k.length > 3 && k != 'speakerOptEnabled') {
        k = k[3].toLowerCase() + k.substring(4);
      }
      m[k] = e.value;
    }

    final master = _asBool(m['masterEnabled'], true);

    s.out.volume = _asInt(m['outputVolume'], 100).clamp(0, 200);
    s.out.channelPan = _asInt(m['channelPan'], 0).clamp(-100, 100);
    s.out.limiter = _asInt(m['limiter'], 100).clamp(30, 100);

    s.agc.enabled = _asBool(m['agcEnabled']);
    s.agc.strength = _asInt(m['agcStrength'], 50);
    s.agc.maxGain = _asInt(m['agcMaxGain'], 100);
    s.agc.outputThreshold = _asInt(m['agcOutputThreshold'], 100);

    s.lufs.enabled = _asBool(m['lufsEnabled']);
    s.lufs.target = _asInt(m['lufsTarget'], 140);
    s.lufs.maxGain = _asInt(m['lufsMaxGain'], 60);
    s.lufs.speed = _asInt(m['lufsSpeed'], 1);

    s.fet.enabled = _asBool(m['fetEnabled']);
    s.fet.threshold = _asInt(m['fetThreshold'], -18).clamp(-60, 0);
    s.fet.ratio = _asInt(m['fetRatio'], 100).clamp(0, 100);
    s.fet.autoKnee = _asBool(m['fetAutoKnee'], true);
    s.fet.knee = _asInt(m['fetKnee'], 0).clamp(0, 60);
    s.fet.kneeMulti = _asInt(m['fetKneeMulti'], 0).clamp(0, 400);
    s.fet.autoGain = _asBool(m['fetAutoGain'], true);
    s.fet.gain = _asInt(m['fetGain'], 0).clamp(0, 60);
    s.fet.autoAttack = _asBool(m['fetAutoAttack'], true);
    s.fet.attack = _asInt(m['fetAttack'], 20).clamp(0, 100);
    s.fet.maxAttack = _asInt(m['fetMaxAttack'], 80).clamp(0, 100);
    s.fet.autoRelease = _asBool(m['fetAutoRelease'], true);
    s.fet.release = _asInt(m['fetRelease'], 50).clamp(0, 100);
    s.fet.maxRelease = _asInt(m['fetMaxRelease'], 100).clamp(0, 100);
    s.fet.crest = _asInt(m['fetCrest'], 20).clamp(0, 100);
    s.fet.adapt = _asInt(m['fetAdapt'], 50).clamp(0, 100);
    s.fet.noClip = _asBool(m['fetNoClip'], true);

    s.mbc.enabled = _asBool(m['mbcEnabled']);
    final mbcEn = _parseBoolList(m['mbcBandEnables']);
    if (mbcEn.length == 5) s.mbc.bandEnables = mbcEn;
    final mbcX = _parseIntList(m['mbcCrossovers']);
    if (mbcX.length == 4) s.mbc.crossovers = mbcX;
    final mbcT = _parseIntList(m['mbcThresholds']);
    if (mbcT.length == 5) s.mbc.thresholds = mbcT;
    final mbcR = _parseIntList(m['mbcRatios']);
    if (mbcR.length == 5) s.mbc.ratios = mbcR;
    final mbcG = _parseIntList(m['mbcGains']);
    if (mbcG.length == 5) s.mbc.gains = mbcG;
    final mbcK = _parseIntList(m['mbcKnees']);
    if (mbcK.length == 5) s.mbc.knees = mbcK;
    final mbcKM = _parseIntList(m['mbcKneeMultis']);
    if (mbcKM.length == 5) s.mbc.kneeMultis = mbcKM;
    final mbcA = _parseIntList(m['mbcAttacks']);
    if (mbcA.length == 5) s.mbc.attacks = mbcA;
    final mbcMA = _parseIntList(m['mbcMaxAttacks']);
    if (mbcMA.length == 5) s.mbc.maxAttacks = mbcMA;
    final mbcRel = _parseIntList(m['mbcReleases']);
    if (mbcRel.length == 5) s.mbc.releases = mbcRel;
    final mbcMR = _parseIntList(m['mbcMaxReleases']);
    if (mbcMR.length == 5) s.mbc.maxReleases = mbcMR;
    final mbcCr = _parseIntList(m['mbcCrests']);
    if (mbcCr.length == 5) s.mbc.crests = mbcCr;
    final mbcAd = _parseIntList(m['mbcAdapts']);
    if (mbcAd.length == 5) s.mbc.adapts = mbcAd;
    final mbcAK = _parseBoolList(m['mbcAutoKnees']);
    if (mbcAK.length == 5) s.mbc.autoKnees = mbcAK;
    final mbcAG = _parseBoolList(m['mbcAutoGains']);
    if (mbcAG.length == 5) s.mbc.autoGains = mbcAG;
    final mbcAA = _parseBoolList(m['mbcAutoAttacks']);
    if (mbcAA.length == 5) s.mbc.autoAttacks = mbcAA;
    final mbcAR = _parseBoolList(m['mbcAutoReleases']);
    if (mbcAR.length == 5) s.mbc.autoReleases = mbcAR;
    final mbcNC = _parseBoolList(m['mbcNoClips']);
    if (mbcNC.length == 5) s.mbc.noClips = mbcNC;

    s.ddc.enabled = _asBool(m['ddcEnabled']);
    s.ddc.device = _resolveVdcName((m['ddcDevice'] ?? '').toString());

    s.vse.enabled = _asBool(m['vseEnabled']);
    s.vse.strength = _asInt(m['vseStrength'], 2800).clamp(2200, 8200);
    s.vse.exciter = _asInt(m['vseExciter'], 0).clamp(0, 100);

    _applyFireq10ToPeq(s, _asBool(m['eqEnabled']), _parseDoubleList(m['eqBands']));

    s.dynamicEq.enabled = _asBool(m['dynamicEqEnabled']);
    s.dynamicEq.bandCount = _asInt(m['dynamicEqBandCount'], 3).clamp(1, 8);
    final deqF = _parseIntList(m['dynamicEqFreqs']);
    if (deqF.length == 8) s.dynamicEq.freqs = deqF;
    final deqQ = _parseIntList(m['dynamicEqQs']);
    if (deqQ.length == 8) s.dynamicEq.qs = deqQ;
    final deqG = _parseIntList(m['dynamicEqGains']);
    if (deqG.length == 8) s.dynamicEq.gains = deqG;
    final deqT = _parseIntList(m['dynamicEqThresholds']);
    if (deqT.length == 8) s.dynamicEq.thresholds = deqT;
    final deqA = _parseIntList(m['dynamicEqAttacks']);
    if (deqA.length == 8) s.dynamicEq.attacks = deqA;
    final deqR = _parseIntList(m['dynamicEqReleases']);
    if (deqR.length == 8) s.dynamicEq.releases = deqR;
    final deqFT = _parseIntList(m['dynamicEqFilterTypes']);
    if (deqFT.length == 8) s.dynamicEq.filterTypes = deqFT;

    s.convolver.enabled = _asBool(m['convolverEnabled']);
    s.convolver.kernel = _cleanKernelName((m['convolverKernel'] ?? '').toString());
    s.convolver.crossChannel = _asInt(m['convolverCrossChannel'], 0).clamp(0, 100);

    s.fieldSurround.enabled = _asBool(m['fieldSurroundEnabled']);
    s.fieldSurround.widening = _asInt(m['fieldSurroundWidening'], 0).clamp(0, 8);
    s.fieldSurround.midImage = _asInt(m['fieldSurroundMidImage'], 5).clamp(0, 10);
    s.fieldSurround.depth = _asInt(m['fieldSurroundDepth'], 0).clamp(0, 10);

    s.diffSurround.enabled = _asBool(m['diffSurroundEnabled']);
    s.diffSurround.delay = _asInt(m['diffSurroundDelay'], 5).clamp(1, 20);
    s.diffSurround.reverse = _asBool(m['diffSurroundReverse']);
    s.diffSurround.wetDryMix = _asInt(m['diffSurroundWetDryMix'], 100).clamp(0, 100);
    s.diffSurround.lpCutoff = _asInt(m['diffSurroundLpCutoff'], 0).clamp(0, 20000);

    s.stereoImager.enabled = _asBool(m['stereoImgEnabled']);
    s.stereoImager.lowWidth = _asInt(m['stereoImgLowWidth'], 100).clamp(0, 200);
    s.stereoImager.midWidth = _asInt(m['stereoImgMidWidth'], 100).clamp(0, 200);
    s.stereoImager.highWidth = _asInt(m['stereoImgHighWidth'], 100).clamp(0, 200);
    s.stereoImager.lowCrossover = _asInt(m['stereoImgLowCrossover'], 200).clamp(80, 400);
    s.stereoImager.highCrossover = _asInt(m['stereoImgHighCrossover'], 4000).clamp(2000, 8000);

    s.vhe.enabled = _asBool(m['vheEnabled']);
    s.vhe.quality = _asInt(m['vheQuality'], 0).clamp(0, 4);

    s.reverb.enabled = _asBool(m['reverbEnabled']);
    s.reverb.roomSize = _asInt(m['reverbRoomSize'], 0).clamp(0, 10);
    s.reverb.width = _asInt(m['reverbWidth'], 0).clamp(0, 10);
    s.reverb.roomDampening = _asInt(m['reverbDampening'], 0).clamp(0, 10);
    s.reverb.wet = _asInt(m['reverbWet'], 0).clamp(0, 100);
    s.reverb.dry = _asInt(m['reverbDry'], 50).clamp(0, 100);

    s.dynamicSystem.enabled = _asBool(m['dynamicSystemEnabled']);
    s.dynamicSystem.device = _asInt(m['dynamicSystemDevice'], 0);
    s.dynamicSystem.strength = _asInt(m['dynamicSystemStrength'], 50).clamp(0, 100);
    s.dynamicSystem.xLow = _asInt(m['dsXLow'], 100);
    s.dynamicSystem.xHigh = _asInt(m['dsXHigh'], 5600);
    s.dynamicSystem.yLow = _asInt(m['dsYLow'], 40);
    s.dynamicSystem.yHigh = _asInt(m['dsYHigh'], 80);
    s.dynamicSystem.sideGainLow = _asInt(m['dsSideGainLow'], 50);
    s.dynamicSystem.sideGainHigh = _asInt(m['dsSideGainHigh'], 50);

    s.tube.enabled = _asBool(m['tubeSimulatorEnabled']);

    s.psychoBass.enabled = _asBool(m['psychoBassEnabled']);
    s.psychoBass.cutoff = _asInt(m['psychoBassCutoff'], 80).clamp(60, 150);
    s.psychoBass.intensity = _asInt(m['psychoBassIntensity'], 50).clamp(0, 100);
    s.psychoBass.harmonicOrder = _asInt(m['psychoBassHarmonicOrder'], 3).clamp(2, 5);
    s.psychoBass.originalLevel = _asInt(m['psychoBassOriginalLevel'], 100).clamp(0, 100);

    s.bass.enabled = _asBool(m['bassEnabled']);
    s.bass.mode = _asInt(m['bassMode'], 0).clamp(0, 2);
    s.bass.frequency = _asInt(m['bassFrequency'], 55).clamp(0, 135);
    s.bass.gain = _asInt(m['bassGain'], 50).clamp(50, 1000);
    s.bass.antiPop = _asBool(m['bassAntiPop'], true);

    s.bassMono.enabled = _asBool(m['bassMonoEnabled']);
    s.bassMono.mode = _asInt(m['bassMonoMode'], 0).clamp(0, 2);
    s.bassMono.frequency = _asInt(m['bassMonoFrequency'], 55).clamp(0, 135);
    s.bassMono.gain = _asInt(m['bassMonoGain'], 50).clamp(50, 1000);
    s.bassMono.antiPop = _asBool(m['bassMonoAntiPop'], true);

    s.clarity.enabled = _asBool(m['clarityEnabled']);
    s.clarity.mode = _asInt(m['clarityMode'], 0).clamp(0, 2);
    s.clarity.gain = _asInt(m['clarityGain'], 50).clamp(0, 450);

    s.cure.enabled = _asBool(m['cureEnabled']);
    s.cure.strength = _asInt(m['cureStrength'], 0).clamp(0, 2);

    s.analog.enabled = _asBool(m['analogxEnabled']);
    s.analog.mode = _asInt(m['analogxMode'], 0).clamp(0, 2);

    s.speakerCorrection.enabled = _asBool(m['speakerOptEnabled']);
    return master;
  }

  /// Decodes ViPER4Android Re-Engineered JSON_V2 (`schemaVersion: 2` grouped JSON).
  static bool _decodeV4aJsonV2(String rawText, ModeState s, String hint) {
    final obj = jsonDecode(rawText) as Map<String, dynamic>;
    s.mode = _isSpeakerFromHint(hint) ? 1 : 0;
    Map<String, dynamic> grp(String k) =>
        obj[k] is Map<String, dynamic> ? obj[k] as Map<String, dynamic> : const {};

    final master = _asBool(obj['masterEnable'], true);

    final lim = grp('masterLimiter');
    s.out.limiter = _asInt(lim['threshold'], 100).clamp(30, 100);
    s.out.volume = _asInt(lim['outputVolume'], 100).clamp(0, 200);
    s.out.channelPan = _asInt(lim['channelPan'], 0).clamp(-100, 100);

    final agc = grp('playbackGainControl');
    s.agc.enabled = _asBool(agc['enable']);
    s.agc.strength = _asInt(agc['strength'], 50);
    s.agc.maxGain = _asInt(agc['maxGain'], 100);
    s.agc.outputThreshold = _asInt(agc['outputThreshold'], 100);

    final lufs = grp('lufs');
    s.lufs.enabled = _asBool(lufs['enable']);
    s.lufs.target = _asInt(lufs['target'], 140);
    s.lufs.maxGain = _asInt(lufs['maxGain'], 60);
    s.lufs.speed = _asInt(lufs['speed'], 1);

    final fet = grp('fetCompressor');
    s.fet.enabled = _asBool(fet['enable']);
    s.fet.threshold = _asInt(fet['threshold'], -18).clamp(-60, 0);
    s.fet.ratio = _asInt(fet['ratio'], 100).clamp(0, 100);
    s.fet.autoKnee = _asBool(fet['kneeAuto'], true);
    s.fet.knee = _asInt(fet['knee'], 0).clamp(0, 60);
    s.fet.kneeMulti = _asInt(fet['kneeMulti'], 0).clamp(0, 400);
    s.fet.autoGain = _asBool(fet['gainAuto'], true);
    s.fet.gain = _asInt(fet['gain'], 0).clamp(0, 60);
    s.fet.autoAttack = _asBool(fet['attackAuto'], true);
    s.fet.attack = _asInt(fet['attack'], 20).clamp(0, 100);
    s.fet.maxAttack = _asInt(fet['maxAttack'], 80).clamp(0, 100);
    s.fet.autoRelease = _asBool(fet['releaseAuto'], true);
    s.fet.release = _asInt(fet['release'], 50).clamp(0, 100);
    s.fet.maxRelease = _asInt(fet['maxRelease'], 100).clamp(0, 100);
    s.fet.crest = _asInt(fet['crest'], 20).clamp(0, 100);
    s.fet.adapt = _asInt(fet['adapt'], 50).clamp(0, 100);
    s.fet.noClip = _asBool(fet['noClip'], true);

    final mbc = grp('multibandCompressor');
    s.mbc.enabled = _asBool(mbc['enable']);
    if (_parseBoolList(mbc['bandEnables']).length == 5) {
      s.mbc.bandEnables = _parseBoolList(mbc['bandEnables']);
    }
    if (_parseIntList(mbc['crossovers']).length == 4) {
      s.mbc.crossovers = _parseIntList(mbc['crossovers']);
    }
    if (_parseIntList(mbc['thresholds']).length == 5) {
      s.mbc.thresholds = _parseIntList(mbc['thresholds']);
    }
    if (_parseIntList(mbc['ratios']).length == 5) {
      s.mbc.ratios = _parseIntList(mbc['ratios']);
    }
    if (_parseIntList(mbc['gains']).length == 5) {
      s.mbc.gains = _parseIntList(mbc['gains']);
    }
    if (_parseIntList(mbc['knees']).length == 5) {
      s.mbc.knees = _parseIntList(mbc['knees']);
    }
    if (_parseIntList(mbc['kneeMultis']).length == 5) {
      s.mbc.kneeMultis = _parseIntList(mbc['kneeMultis']);
    }
    if (_parseIntList(mbc['attacks']).length == 5) {
      s.mbc.attacks = _parseIntList(mbc['attacks']);
    }
    if (_parseIntList(mbc['maxAttacks']).length == 5) {
      s.mbc.maxAttacks = _parseIntList(mbc['maxAttacks']);
    }
    if (_parseIntList(mbc['releases']).length == 5) {
      s.mbc.releases = _parseIntList(mbc['releases']);
    }
    if (_parseIntList(mbc['maxReleases']).length == 5) {
      s.mbc.maxReleases = _parseIntList(mbc['maxReleases']);
    }
    if (_parseIntList(mbc['crests']).length == 5) {
      s.mbc.crests = _parseIntList(mbc['crests']);
    }
    if (_parseIntList(mbc['adapts']).length == 5) {
      s.mbc.adapts = _parseIntList(mbc['adapts']);
    }
    if (_parseBoolList(mbc['kneeAutos']).length == 5) {
      s.mbc.autoKnees = _parseBoolList(mbc['kneeAutos']);
    }
    if (_parseBoolList(mbc['gainAutos']).length == 5) {
      s.mbc.autoGains = _parseBoolList(mbc['gainAutos']);
    }
    if (_parseBoolList(mbc['attackAutos']).length == 5) {
      s.mbc.autoAttacks = _parseBoolList(mbc['attackAutos']);
    }
    if (_parseBoolList(mbc['releaseAutos']).length == 5) {
      s.mbc.autoReleases = _parseBoolList(mbc['releaseAutos']);
    }
    if (_parseBoolList(mbc['noClips']).length == 5) {
      s.mbc.noClips = _parseBoolList(mbc['noClips']);
    }

    final ddc = grp('ddc');
    s.ddc.enabled = _asBool(ddc['enable']);
    s.ddc.device = _resolveVdcName((ddc['device'] ?? '').toString());

    final vse = grp('spectrumExtension');
    s.vse.enabled = _asBool(vse['enable']);
    s.vse.strength = _asInt(vse['strength'], 2800).clamp(2200, 8200);
    s.vse.exciter = _asInt(vse['exciter'], 0).clamp(0, 100);

    final eq = grp('equalizer');
    _applyFireq10ToPeq(s, _asBool(eq['enable']), _parseDoubleList(eq['bands']));

    final deq = grp('dynamicEq');
    s.dynamicEq.enabled = _asBool(deq['enable']);
    s.dynamicEq.bandCount = _asInt(deq['bandCount'], 3).clamp(1, 8);
    if (_parseIntList(deq['freqs']).length == 8) s.dynamicEq.freqs = _parseIntList(deq['freqs']);
    if (_parseIntList(deq['qs']).length == 8) s.dynamicEq.qs = _parseIntList(deq['qs']);
    if (_parseIntList(deq['gains']).length == 8) s.dynamicEq.gains = _parseIntList(deq['gains']);
    if (_parseIntList(deq['thresholds']).length == 8) s.dynamicEq.thresholds = _parseIntList(deq['thresholds']);
    if (_parseIntList(deq['attacks']).length == 8) s.dynamicEq.attacks = _parseIntList(deq['attacks']);
    if (_parseIntList(deq['releases']).length == 8) s.dynamicEq.releases = _parseIntList(deq['releases']);
    if (_parseIntList(deq['filterTypes']).length == 8) s.dynamicEq.filterTypes = _parseIntList(deq['filterTypes']);

    final conv = grp('convolver');
    s.convolver.enabled = _asBool(conv['enable']);
    s.convolver.kernel = _cleanKernelName((conv['kernelFile'] ?? '').toString());
    s.convolver.crossChannel = _asInt(conv['crossChannel'], 0).clamp(0, 100);

    final fs = grp('fieldSurround');
    s.fieldSurround.enabled = _asBool(fs['enable']);
    s.fieldSurround.widening = _asInt(fs['widening'], 0).clamp(0, 8);
    s.fieldSurround.midImage = _asInt(fs['midImage'], 5).clamp(0, 10);
    s.fieldSurround.depth = _asInt(fs['depth'], 0).clamp(0, 10);

    final ds = grp('diffSurround');
    s.diffSurround.enabled = _asBool(ds['enable']);
    s.diffSurround.delay = _asInt(ds['delay'], 5).clamp(1, 20);
    s.diffSurround.reverse = _asBool(ds['reverse']);
    s.diffSurround.wetDryMix = _asInt(ds['wetDryMix'], 100).clamp(0, 100);
    s.diffSurround.lpCutoff = _asInt(ds['lpCutoff'], 0).clamp(0, 20000);

    final si = grp('stereoImager');
    s.stereoImager.enabled = _asBool(si['enable']);
    s.stereoImager.lowWidth = _asInt(si['lowWidth'], 100).clamp(0, 200);
    s.stereoImager.midWidth = _asInt(si['midWidth'], 100).clamp(0, 200);
    s.stereoImager.highWidth = _asInt(si['highWidth'], 100).clamp(0, 200);
    s.stereoImager.lowCrossover = _asInt(si['lowCrossover'], 200).clamp(80, 400);
    s.stereoImager.highCrossover = _asInt(si['highCrossover'], 4000).clamp(2000, 8000);

    final vhe = grp('headphoneSurround');
    s.vhe.enabled = _asBool(vhe['enable']);
    s.vhe.quality = _asInt(vhe['quality'], 0).clamp(0, 4);

    final rev = grp('reverb');
    s.reverb.enabled = _asBool(rev['enable']);
    s.reverb.roomSize = _asInt(rev['roomSize'], 0).clamp(0, 10);
    s.reverb.width = _asInt(rev['width'], 0).clamp(0, 10);
    s.reverb.roomDampening = _asInt(rev['damp'], 0).clamp(0, 10);
    s.reverb.wet = _asInt(rev['wet'], 0).clamp(0, 100);
    s.reverb.dry = _asInt(rev['dry'], 50).clamp(0, 100);

    final dyn = grp('dynamicSystem');
    s.dynamicSystem.enabled = _asBool(dyn['enable']);
    s.dynamicSystem.device = _asInt(dyn['device'], 0);
    s.dynamicSystem.strength = _asInt(dyn['strength'], 50).clamp(0, 100);
    s.dynamicSystem.xLow = _asInt(dyn['xLow'], 100);
    s.dynamicSystem.xHigh = _asInt(dyn['xHigh'], 5600);
    s.dynamicSystem.yLow = _asInt(dyn['yLow'], 40);
    s.dynamicSystem.yHigh = _asInt(dyn['yHigh'], 80);
    s.dynamicSystem.sideGainLow = _asInt(dyn['sideGainLow'], 50);
    s.dynamicSystem.sideGainHigh = _asInt(dyn['sideGainHigh'], 50);

    final pb = grp('psychoacousticBass');
    s.psychoBass.enabled = _asBool(pb['enable']);
    s.psychoBass.cutoff = _asInt(pb['cutoff'], 80).clamp(60, 150);
    s.psychoBass.intensity = _asInt(pb['intensity'], 50).clamp(0, 100);
    s.psychoBass.harmonicOrder = _asInt(pb['harmonicOrder'], 3).clamp(2, 5);
    s.psychoBass.originalLevel = _asInt(pb['originalLevel'], 100).clamp(0, 100);

    final bass = grp('bass');
    s.bass.enabled = _asBool(bass['enable']);
    s.bass.mode = _asInt(bass['mode'], 0).clamp(0, 2);
    s.bass.frequency = _asInt(bass['frequency'], 55).clamp(0, 135);
    s.bass.gain = _asInt(bass['gain'], 50).clamp(50, 1000);
    s.bass.antiPop = _asBool(bass['antiPop'], true);

    final bm = grp('bassMono');
    s.bassMono.enabled = _asBool(bm['enable']);
    s.bassMono.mode = _asInt(bm['mode'], 0).clamp(0, 2);
    s.bassMono.frequency = _asInt(bm['frequency'], 55).clamp(0, 135);
    s.bassMono.gain = _asInt(bm['gain'], 50).clamp(50, 1000);
    s.bassMono.antiPop = _asBool(bm['antiPop'], true);

    final cl = grp('clarity');
    s.clarity.enabled = _asBool(cl['enable']);
    s.clarity.mode = _asInt(cl['mode'], 0).clamp(0, 2);
    s.clarity.gain = _asInt(cl['gain'], 50).clamp(0, 450);

    final cure = grp('cure');
    s.cure.enabled = _asBool(cure['enable']);
    s.cure.strength = _asInt(cure['crossfeedPreset'], 0).clamp(0, 2);

    s.tube.enabled = _asBool(grp('tubeSimulator')['enable']);

    final ax = grp('analogX');
    s.analog.enabled = _asBool(ax['enable']);
    s.analog.mode = _asInt(ax['mode'], 0).clamp(0, 2);

    s.speakerCorrection.enabled = _asBool(grp('speakerCorrection')['enable']);
    return master;
  }

  static List<String> _summarizeActiveEffects(ModeState s) {
    final fx = <String>[];
    if (s.eq.enabled) fx.add('PEQ');
    if (s.ddc.enabled) fx.add('DDC');
    if (s.convolver.enabled) fx.add('Convolver');
    if (s.vse.enabled) fx.add('VSE');
    if (s.bass.enabled) fx.add('Bass');
    if (s.clarity.enabled) fx.add('Clarity');
    if (s.dynamicSystem.enabled) fx.add('DynSys');
    if (s.fieldSurround.enabled) fx.add('FieldSurr');
    if (s.diffSurround.enabled) fx.add('DiffSurr');
    if (s.vhe.enabled) fx.add('VHE');
    if (s.reverb.enabled) fx.add('Reverb');
    if (s.fet.enabled) fx.add('FET');
    if (s.agc.enabled) fx.add('AGC');
    if (s.mbc.enabled) fx.add('MBC');
    if (s.dynamicEq.enabled) fx.add('DynEQ');
    if (s.stereoImager.enabled) fx.add('Imager');
    if (s.lufs.enabled) fx.add('LUFS');
    if (s.psychoBass.enabled) fx.add('PsychoBass');
    if (s.tube.enabled) fx.add('Tube');
    if (s.analog.enabled) fx.add('AnalogX');
    if (s.cure.enabled) fx.add('Cure+');
    if (s.speakerCorrection.enabled) fx.add('SpkOpt');
    return fx;
  }

  /// Pure, logger-free preset directory indexer safe to run in `Isolate.run`.
  static ({Set<String> names, Set<String> fingerprints})
      _indexExistingPresetsInDir(String presetDirPath) {
    final names = <String>{};
    final fingerprints = <String>{};
    if (presetDirPath.isEmpty) return (names: names, fingerprints: fingerprints);
    final presetDir = Directory(presetDirPath);
    if (!presetDir.existsSync()) return (names: names, fingerprints: fingerprints);
    for (final entity in presetDir.listSync(followLinks: false)) {
      if (entity is! File) continue;
      if (!entity.path.toLowerCase().endsWith('.json')) continue;
      final base = p.basenameWithoutExtension(entity.path).toLowerCase();
      names.add(base);
      try {
        final map = jsonDecode(entity.readAsStringSync());
        if (map is Map<String, dynamic>) {
          final st = ModeState();
          st.loadFromJson(map);
          fingerprints.add(computeDspFingerprint(st));
        }
      } catch (_) {}
    }
    return (names: names, fingerprints: fingerprints);
  }

  // Non-async static isolate trampolines guarantee zero closure context capture!
  static Future<({Set<String> names, Set<String> fingerprints})>
      _runIndexExistingPresetsIsolate(String dirPath) {
    return Isolate.run(() => _indexExistingPresetsInDir(dirPath));
  }

  static Future<V4aDedupeReport> _runDeduplicatePresetsIsolate(
    String presetDirPath,
  ) {
    return Isolate.run(() => _deduplicatePresetsInDir(presetDirPath));
  }

  static Future<V4aBatchConversionReport> _runConvertDirectoryIsolate({
    required String rootDirPath,
    required String presetDirPath,
    required String ddcDirPath,
    required String kernelDirPath,
    required bool importCompanionAssets,
    required Map<String, String> vdcIndexSnapshot,
  }) {
    return Isolate.run(
      () => _convertDirectoryWorker(
        rootDirPath: rootDirPath,
        presetDirPath: presetDirPath,
        ddcDirPath: ddcDirPath,
        kernelDirPath: kernelDirPath,
        importCompanionAssets: importCompanionAssets,
        vdcIndexSnapshot: vdcIndexSnapshot,
      ),
    );
  }

  /// Pre-indexes all existing native `.json` presets already on disk in
  /// `%APPDATA%\ViPER4Windows\Preset\` off the UI isolate so neither single-file
  /// imports nor batch conversions freeze Flutter or create content duplicates.
  static Future<({Set<String> names, Set<String> fingerprints})>
      _indexExistingPresets(ProfileFileManager fileManager) async {
    if (fileManager.isInMemory) {
      return (names: <String>{}, fingerprints: <String>{});
    }
    final dirPath = fileManager.directoryPath(ProfileFileType.preset);
    return _runIndexExistingPresetsIsolate(dirPath);
  }

  /// Loads DSP content fingerprints of all existing `.json` presets off the UI
  /// isolate so multi-file imports and auto-translation index disk ONCE instead
  /// of O(N * totalPresets).
  static Future<Set<String>> loadExistingFingerprints(
    ProfileFileManager fileManager,
  ) async {
    final indexed = await _indexExistingPresets(fileManager);
    return indexed.fingerprints;
  }

  /// Scores filename cleanliness (lower is cleaner & preferred when choosing
  /// which duplicate to keep during deduplication).
  static int _nameQualityScore(String baseName) {
    final low = baseName.toLowerCase();
    int score = 0;
    if (low.contains('__')) score += 40;
    if (low.contains('-legacy') || low.contains('_legacy')) score += 35;
    if (low.contains('_bt_a2dp') || low.contains('_usb_device')) score += 30;
    if (low.contains('-headset_headset') || low.contains('-speaker_speaker')) {
      score += 35;
    }
    if (low.endsWith('_') || low.endsWith('-')) score += 20;
    // Slight preference for concise, readable names
    score += baseName.length.clamp(0, 80) ~/ 4;
    return score;
  }

  /// Pure, logger-free preset deduplication worker executed inside `Isolate.run`.
  static V4aDedupeReport _deduplicatePresetsInDir(String presetDirPath) {
    if (presetDirPath.isEmpty) {
      return const V4aDedupeReport(
        scannedCount: 0,
        keptCount: 0,
        removedDuplicateCount: 0,
        removedEmptyCount: 0,
      );
    }
    final presetDir = Directory(presetDirPath);
    if (!presetDir.existsSync()) {
      return const V4aDedupeReport(
        scannedCount: 0,
        keptCount: 0,
        removedDuplicateCount: 0,
        removedEmptyCount: 0,
      );
    }

    final files = presetDir
        .listSync(followLinks: false)
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.json'))
        .toList();

    // Sort cleanest filenames first so we always keep the canonical name!
    files.sort((a, b) {
      final na = p.basenameWithoutExtension(a.path);
      final nb = p.basenameWithoutExtension(b.path);
      final cmp = _nameQualityScore(na).compareTo(_nameQualityScore(nb));
      if (cmp != 0) return cmp;
      return na.toLowerCase().compareTo(nb.toLowerCase());
    });

    final seenFpToKeeper = <String, String>{};
    int kept = 0;
    int removedDup = 0;
    int removedEmpty = 0;
    int repairedPan = 0;
    final sampleRemoved = <String>[];

    for (final f in files) {
      final name = p.basenameWithoutExtension(f.path);
      try {
        final raw = EelFileCodec.readFileSync(f.path);
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) {
          f.deleteSync();
          removedEmpty++;
          continue;
        }
        final st = ModeState();
        st.loadFromJson(decoded);

        // Repair legacy 2.7.0.1 converter bug where centered `65587=0` became
        // `channelPan = -100` (hard-left) on converted presets!
        final bool hadBrokenLegacyPan = st.out.channelPan == -100 &&
            (name.contains('__') ||
                name.toLowerCase().contains('legacy') ||
                name.toLowerCase().endsWith('_headset') ||
                name.toLowerCase().endsWith('_speaker') ||
                name.toLowerCase().endsWith('_bt_a2dp') ||
                name.toLowerCase().endsWith('_usb_device'));
        if (hadBrokenLegacyPan) {
          st.out.channelPan = 0;
          repairedPan++;
        }

        if (isEmptyNoOpPreset(st)) {
          f.deleteSync();
          removedEmpty++;
          if (sampleRemoved.length < 12) {
            sampleRemoved.add('$name (empty/all-OFF)');
          }
          continue;
        }

        final fp = computeDspFingerprint(st);
        final keeper = seenFpToKeeper[fp];
        if (keeper != null) {
          f.deleteSync();
          removedDup++;
          if (sampleRemoved.length < 12) {
            sampleRemoved.add('$name == $keeper');
          }
          continue;
        }

        seenFpToKeeper[fp] = name;
        if (hadBrokenLegacyPan) {
          final pretty = const JsonEncoder.withIndent('  ').convert(st.toJson());
          f.writeAsStringSync(pretty);
        }
        kept++;
      } catch (_) {
        // Corrupt unreadable JSON file
        try {
          f.deleteSync();
          removedEmpty++;
        } catch (_) {}
      }
    }

    return V4aDedupeReport(
      scannedCount: files.length,
      keptCount: kept,
      removedDuplicateCount: removedDup,
      removedEmptyCount: removedEmpty,
      repairedLegacyPanCount: repairedPan,
      sampleRemoved: sampleRemoved,
    );
  }

  /// Deeply scans EVERY `.json` file inside `%APPDATA%\ViPER4Windows\Preset\`
  /// completely off the UI isolate and removes:
  /// 1) Empty / no-op presets (zero active DSP effects & neutral output, including
  ///    legacy 2.7.0.1 blank stubs that previously got `channelPan = -100`).
  /// 2) Content-identical duplicates even when filenames are completely different
  ///    (compares canonical active-DSP fingerprints; keeps the cleanest filename).
  static Future<V4aDedupeReport> deduplicateExistingPresets(
    ProfileFileManager fileManager,
  ) async {
    if (fileManager.isInMemory) {
      return const V4aDedupeReport(
        scannedCount: 0,
        keptCount: 0,
        removedDuplicateCount: 0,
        removedEmptyCount: 0,
      );
    }
    final presetDirPath = fileManager.directoryPath(ProfileFileType.preset);
    final report = await _runDeduplicatePresetsIsolate(presetDirPath);
    _log.info(
      'Preset deep dedupe complete: scanned=${report.scannedCount}, kept=${report.keptCount}, removedDuplicates=${report.removedDuplicateCount}, removedEmpty=${report.removedEmptyCount}, repairedPan=${report.repairedLegacyPanCount}',
    );
    return report;
  }

  /// Auto-converts one preset file (.xml / .txt / .json) and saves the
  /// translated ViPER4Windows `.json` straight into `%APPDATA%\ViPER4Windows\Preset\`.
  static Future<V4aConvertedPreset> convertAndSaveFile(
    String sourcePath,
    ProfileFileManager fileManager, {
    bool skipDuplicateContent = false,
    Set<String>? preloadedFingerprints,
  }) async {
    await ensureVdcIndexLoaded();
    final raw = await EelFileCodec.readFile(sourcePath);
    final converted = translateText(raw, sourceNameHint: sourcePath);
    String? fp;
    if (skipDuplicateContent) {
      final fps =
          preloadedFingerprints ?? (await _indexExistingPresets(fileManager)).fingerprints;
      fp = computeDspFingerprint(converted.state);
      if (fps.contains(fp)) {
        return V4aConvertedPreset(
          presetName: converted.presetName,
          sourceFormat: converted.sourceFormat,
          state: converted.state,
          masterEnabled: converted.masterEnabled,
          savedPath: null,
          activeEffects: converted.activeEffects,
          notes: [...converted.notes, 'Skipped: identical DSP content already exists'],
        );
      }
    }
    final destPath = fileManager.filePath(
      '${converted.presetName}.json',
      ProfileFileType.preset,
    );
    final prettyJson = const JsonEncoder.withIndent('  ').convert(
      converted.state.toJson(),
    );
    await File(destPath).writeAsString(prettyJson);
    if (fp != null) {
      preloadedFingerprints?.add(fp);
    }
    _log.info(
      'Converted ${converted.sourceFormat.label} -> $destPath (mode=${converted.state.mode}, fx=${converted.activeEffects.join(",")})',
    );
    return V4aConvertedPreset(
      presetName: converted.presetName,
      sourceFormat: converted.sourceFormat,
      state: converted.state,
      masterEnabled: converted.masterEnabled,
      savedPath: destPath,
      activeEffects: converted.activeEffects,
      notes: converted.notes,
    );
  }

  /// Pure, logger-free batch converter worker safe to run inside `Isolate.run`.
  static V4aBatchConversionReport _convertDirectoryWorker({
    required String rootDirPath,
    required String presetDirPath,
    required String ddcDirPath,
    required String kernelDirPath,
    required bool importCompanionAssets,
    required Map<String, String> vdcIndexSnapshot,
  }) {
    _vdcIndexMap = vdcIndexSnapshot;
    final root = Directory(rootDirPath);
    if (!root.existsSync()) {
      throw FileSystemException('Directory not found', rootDirPath);
    }

    final existing = _indexExistingPresetsInDir(presetDirPath);
    final seenNames = <String>{...existing.names};
    final seenFingerprints = <String>{...existing.fingerprints};

    int convertedCount = 0;
    int skippedCount = 0;
    int duplicateContentCount = 0;
    int skippedEmptyCount = 0;
    int failedCount = 0;
    int copiedDdc = 0;
    int copiedKernel = 0;
    final formatCounts = <V4aPresetFormat, int>{};
    final recent = <V4aConvertedPreset>[];
    final errors = <String>[];

    final allFiles = root
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        .toList();

    int priorityOf(File f) {
      final pathLower = f.path.toLowerCase();
      int pVal = 50;
      if (pathLower.contains('json_v2')) {
        pVal = 0;
      } else if (pathLower.contains('json_v1')) {
        pVal = 10;
      } else if (pathLower.contains('xml')) {
        pVal = 20;
      } else if (pathLower.contains('legacy')) {
        pVal = 60;
      }
      if (pathLower.contains('recommended')) pVal -= 4;
      if (pathLower.contains('lite')) pVal -= 2;
      if (pathLower.contains('legacy')) pVal += 25;
      return pVal;
    }

    allFiles.sort((a, b) {
      final cmp = priorityOf(a).compareTo(priorityOf(b));
      if (cmp != 0) return cmp;
      return _nameQualityScore(p.basenameWithoutExtension(a.path))
          .compareTo(_nameQualityScore(p.basenameWithoutExtension(b.path)));
    });

    for (final f in allFiles) {
      final ext = p.extension(f.path).toLowerCase();
      if (importCompanionAssets && ext == '.vdc') {
        final target = '$ddcDirPath\\${p.basename(f.path)}';
        if (!File(target).existsSync() && f.lengthSync() > 0) {
          try {
            f.copySync(target);
            copiedDdc++;
          } catch (_) {}
        }
        continue;
      }
      if (importCompanionAssets && (ext == '.irs' || ext == '.wav')) {
        final target = '$kernelDirPath\\${p.basename(f.path)}';
        if (!File(target).existsSync() && f.lengthSync() > 0) {
          try {
            f.copySync(target);
            copiedKernel++;
          } catch (_) {}
        }
        continue;
      }
      if (ext != '.xml' && ext != '.json' && ext != '.txt') continue;
      final baseLower = p.basename(f.path).toLowerCase();
      if (baseLower == 'vdcindex.txt' ||
          baseLower == 'm1_keys.txt' ||
          baseLower == 'm2_keys.txt' ||
          baseLower == 'default.xml' ||
          baseLower == 'default.json' ||
          baseLower == 'readme.txt' ||
          baseLower.startsWith('default_m')) {
        continue;
      }

      try {
        final raw = EelFileCodec.readFileSync(f.path);
        final fmt = detectFormat(raw);
        if (fmt == V4aPresetFormat.unknown) {
          skippedCount++;
          continue;
        }
        final converted = translateText(raw, sourceNameHint: f.path);

        if (isEmptyNoOpPreset(converted.state)) {
          skippedEmptyCount++;
          skippedCount++;
          continue;
        }

        final fp = computeDspFingerprint(converted.state);
        if (seenFingerprints.contains(fp)) {
          duplicateContentCount++;
          skippedCount++;
          continue;
        }

        String finalName = converted.presetName;
        if (seenNames.contains(finalName.toLowerCase())) {
          int suffix = 2;
          while (seenNames.contains('${finalName}_$suffix'.toLowerCase())) {
            suffix++;
          }
          finalName = '${finalName}_$suffix';
        }

        seenFingerprints.add(fp);
        seenNames.add(finalName.toLowerCase());

        final destPath = '$presetDirPath\\$finalName.json';
        final prettyJson = const JsonEncoder.withIndent('  ').convert(
          converted.state.toJson(),
        );
        File(destPath).writeAsStringSync(prettyJson);

        convertedCount++;
        formatCounts[fmt] = (formatCounts[fmt] ?? 0) + 1;
        if (recent.length < 12) {
          recent.add(
            V4aConvertedPreset(
              presetName: finalName,
              sourceFormat: fmt,
              state: converted.state,
              masterEnabled: converted.masterEnabled,
              savedPath: destPath,
              activeEffects: converted.activeEffects,
              notes: converted.notes,
            ),
          );
        }
      } catch (e) {
        failedCount++;
        if (errors.length < 10) {
          errors.add('${p.basename(f.path)}: $e');
        }
      }
    }

    return V4aBatchConversionReport(
      convertedCount: convertedCount,
      skippedCount: skippedCount,
      duplicateContentCount: duplicateContentCount,
      skippedEmptyCount: skippedEmptyCount,
      failedCount: failedCount,
      copiedDdcCount: copiedDdc,
      copiedKernelCount: copiedKernel,
      destinationDir: presetDirPath,
      formatCounts: formatCounts,
      recentConverted: recent,
      errors: errors,
    );
  }

  /// Batch-converts an entire ViPER4Android folder completely off the UI isolate,
  /// saving ONLY unique, non-empty translated presets into `%APPDATA%\ViPER4Windows\Preset\`
  /// and optionally copying companion `.vdc` and `.irs`/`.wav` assets into `DDC\` and `Kernel\`.
  static Future<V4aBatchConversionReport> convertDirectory(
    String rootDirPath,
    ProfileFileManager fileManager, {
    bool importCompanionAssets = true,
  }) async {
    await ensureVdcIndexLoaded();
    if (!await Directory(rootDirPath).exists()) {
      throw FileSystemException('Directory not found', rootDirPath);
    }
    if (fileManager.isInMemory) {
      return V4aBatchConversionReport(
        convertedCount: 0,
        skippedCount: 0,
        duplicateContentCount: 0,
        skippedEmptyCount: 0,
        failedCount: 0,
        copiedDdcCount: 0,
        copiedKernelCount: 0,
        destinationDir: fileManager.directoryPath(ProfileFileType.preset),
        formatCounts: const {},
        recentConverted: const [],
        errors: const [],
      );
    }

    final presetDirPath = fileManager.directoryPath(ProfileFileType.preset);
    final ddcDirPath = fileManager.directoryPath(ProfileFileType.ddc);
    final kernelDirPath = fileManager.directoryPath(ProfileFileType.kernel);
    final vdcSnapshot = Map<String, String>.from(_vdcIndexMap ?? const {});

    final report = await _runConvertDirectoryIsolate(
      rootDirPath: rootDirPath,
      presetDirPath: presetDirPath,
      ddcDirPath: ddcDirPath,
      kernelDirPath: kernelDirPath,
      importCompanionAssets: importCompanionAssets,
      vdcIndexSnapshot: vdcSnapshot,
    );
    _log.info(
      'Batch V4A convert complete: ${report.convertedCount} unique converted, ${report.duplicateContentCount} content-duplicates skipped, ${report.skippedEmptyCount} empty skipped, ${report.failedCount} failed, +${report.copiedDdcCount} DDC, +${report.copiedKernelCount} IR -> ${report.destinationDir}',
    );
    return report;
  }
}
