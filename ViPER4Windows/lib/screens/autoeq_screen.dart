import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/utils/db_format.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/autoeq_engine.dart';
import 'package:viper4windows/utils/convolver_analyzer.dart';
import 'package:viper4windows/utils/ddc_math.dart';
import 'package:viper4windows/widgets/autoeq_app_panel.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/number_input_dialog.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/studio_slider.dart';
import 'package:viper4windows/widgets/studio_text_cache.dart';

class AutoEqProfile {
  final String name;
  final String source;
  final String path;
  final String formFactor; // 'Over-Ear', 'In-Ear', 'Earbud', 'Other'
  final AutoEqBuiltinEntry? builtin;

  const AutoEqProfile({
    required this.name,
    required this.source,
    required this.path,
    this.formFactor = 'Other',
    this.builtin,
  });

  bool get isBuiltin => builtin != null;

  static String inferFormFactor(String path) {
    final p = path.toLowerCase();
    if (p.contains('over-ear') || p.contains('on-ear')) return 'Over-Ear';
    if (p.contains('in-ear') || p.contains('iem')) return 'In-Ear';
    if (p.contains('earbud')) return 'Earbud';
    return 'Other';
  }

  factory AutoEqProfile.fromJson(Map<String, dynamic> j) {
    final path = j['path'] as String;
    return AutoEqProfile(
      name: j['name'] as String,
      source: j['source'] as String,
      path: path,
      formFactor: (j['ff'] as String?) ?? inferFormFactor(path),
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'source': source,
        'path': path,
        'ff': formFactor,
      };
}

enum _GraphViewMode { dfCompensated, rawSpl, eqDelta }

enum _GraphZoomBand { full, bass, mids, treble }

/// Hangout.Audio / CrinGraph (B&K Type 5128) AutoEQ Studio.
///
/// Matches `graph.hangout.audio` workflow end-to-end:
/// - **DF-Compensated View** (default): plots Target Curve (dashed), Raw Measured
///   FR (blue), Post-EQ Predicted FR (green), optional Preference Bounds shaded
///   envelope, and sub-band regions on a calibrated `40 dB` (`-20..+20 dB`) grid.
/// - All 46 built-in offline studio profiles across all 3 Hangout.Audio measurement
///   rigs (B&K 5128, IEC 711, GRAS 43AG-7) include calibrated Raw FR curves +
///   verified PEQ, plus 6,310+ online Jaakko Pasanen AutoEq GitHub profiles.
/// - Safe `Target - RawFR` IIR AutoEQ optimizer (NEVER fits uncompensated raw
///   pinna ear-gain humps when no Raw FR is loaded) with Undo/Restore.
/// - Bidirectional Hangout.Audio / Squig.link Share URL importer & generator,
///   EqualizerAPO / Oratory / Wavelet parser, and 4 live apply targets
///   (Parametric EQ ±24 dB, ArbEQ 8192-tap FIR, ViPER-DDC .vdc, Convolver WAV).
class AutoEqScreen extends StatefulWidget {
  const AutoEqScreen({super.key});

  @override
  State<AutoEqScreen> createState() => _AutoEqScreenState();
}

class _AutoEqScreenState extends State<AutoEqScreen> {
  static const String _indexUrl =
      'https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/INDEX.md';
  static const String _rawBaseUrl =
      'https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/';

  // Database state
  List<AutoEqProfile> _allProfiles = [];
  List<AutoEqProfile> _filteredProfiles = [];
  bool _loadingDb = false;
  bool _busyFetch = false;
  String? _dbError;
  String _selectedSourceFilter = 'All';
  String _selectedFormFilter = 'All';

  static const List<String> _sourceFilters = [
    'All',
    'Offline',
    'oratory1990',
    'crinacle',
    'rtings',
    'Innerfidelity',
    'Headphone.com',
    'RAA',
    'Other',
  ];

  static const List<String> _formFilters = [
    'All',
    'Over-Ear',
    'In-Ear',
    'Earbud',
  ];

  // Controllers
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _urlCtrl = TextEditingController();
  final TextEditingController _profileNameCtrl = TextEditingController(
    text: 'CrinEar Daybreak (Shortwide tips)',
  );

  // Active Hangout.Audio 4-Tool Suite Rig & EQ Tool Mode
  HangoutRigTool _activeRig = HangoutRigTool.iem5128;
  bool _autoEqAppMode = false;
  AutoEqAppParams _appParams = AutoEqAppParams.forTarget('JM-1 with Harman filters');
  AutoEqAppEqApp _appSelectedEq = AutoEqAppEqApp.equalizerApoParametric;
  List<DdcParametricFilterSpec> _appCustomSpecs =
      AutoEqAppEngine.defaultCustomParametricSpecs();
  AutoEqAppConvolutionOptions _appConvOptions =
      const AutoEqAppConvolutionOptions();
  AutoEqAppProcessResult? _appProcessResult;
  AutoEqAppOptimizationResult? _appOptResult;
  List<AutoEqAppSoundProfile> _appSoundProfiles = [];
  String _appSelectedSoundProfile = 'Default';
  bool _eqToolEasyMode = true;
  double _easyBassDb = 0.0;
  double _easyBrightnessDb = 0.0;
  double _easyBassThicknessHz = 105.0;
  List<DdcCalibrationPoint>? _easyFlattenBase;
  int? _selectedSubBandIdx;

  // Graph & CrinGraph Display State (matching Hangout.Audio!)
  _GraphViewMode _viewMode = _GraphViewMode.dfCompensated;
  double _ySpanDb = 20.0; // 20 => 40 dB (-20..+20), 25 => 50 dB, 30 => 60 dB
  double _normHz = HangoutRigTool.iem5128.defaultNormHz; // 500 Hz, 800 Hz (5128), or 1000 Hz
  double _smoothOctave = 0.0; // 0 = Off, 1/12, 1/6, 1/3
  _GraphZoomBand _zoomBand = _GraphZoomBand.full;
  bool _showTarget = true;
  bool _showPrefBounds = false;
  bool _showEqDelta = false;
  bool _applyPreampToOutput = true;

  // Active Target & Preference Adjustments
  String _targetName = 'PopAvg-DF (Headphones.com)';
  double _bassDb = 8.0;
  double _tiltDb = -0.4;
  double _trebleDb = 0.0;
  double _earDb = 0.0;
  double _preampDb = -1.9;
  bool _autoPreamp = false;

  // Custom uploaded target curve (optional, overrides targetName anchors when set)
  List<({double freqHz, double db})>? _customTargetFr;
  String _customTargetName = '';

  // AutoEQ optimizer bounds (editable like Hangout.Audio!)
  double _optMinFreq = 20.0;
  double _optMaxFreq = 15000.0;
  double _optMinGain = -12.0;
  double _optMaxGain = 12.0;
  double _optMinQ = 0.5;
  double _optMaxQ = 2.0;
  int _optBands = 9;

  // Loaded Headphone Raw FR (in canonical Raw SPL space, 0 dB @ 1 kHz) + its source measurement rig
  List<({double freqHz, double db})>? _loadedFr;
  String _loadedFrName = '';
  HangoutRigTool _loadedFrRig = HangoutRigTool.iem5128;

  // Active PEQ filters + Undo buffer
  final List<DdcCalibrationPoint> _filters = [];
  List<DdcCalibrationPoint>? _undoFilters;
  double? _undoPreamp;

  String? _statusMsg;
  bool _statusErr = false;
  final ValueNotifier<Offset?> _graphHover = ValueNotifier<Offset?>(null);
  ViperState? _backupSubState;

  @override
  void initState() {
    super.initState();
    final first = AutoEqBuiltinCatalog.entries.first;
    _applyBuiltinEntryFields(first);
    _allProfiles = _buildBuiltinProfiles();
    _applySearch('');
    final viper = context.read<ViperState>();
    _backupSubState = viper;
    viper.backupRestoreRevision.addListener(_onBackupRestored);
    if (!viper.isHeadlessTestMode) {
      _loadDatabase();
      if (!viper.fileManager.isInMemory) {
        _loadAutoEqSoundProfiles();
      }
    }
  }

  void _onBackupRestored() {
    if (!mounted) return;
    _loadAutoEqSoundProfiles();
  }

  void _resetEasyEqControls() {
    _easyBassDb = 0.0;
    _easyBrightnessDb = 0.0;
    _easyBassThicknessHz = 105.0;
    _easyFlattenBase = null;
  }

  HangoutRigTool get _effectiveDfRig =>
      _activeRig == HangoutRigTool.eqTool ? _loadedFrRig : _activeRig;

  void _applyBuiltinEntryFields(AutoEqBuiltinEntry entry) {
    _profileNameCtrl.text = entry.name;
    _customTargetFr = null;
    _customTargetName = '';
    _loadedFrRig = entry.rig;
    if (_activeRig != HangoutRigTool.eqTool) {
      _activeRig = entry.rig;
      _normHz = entry.rig.defaultNormHz;
    }
    _targetName = AutoEqTargetLibrary.resolveTargetAlias(
      entry.targetName,
      rig: entry.rig,
    );
    _bassDb = entry.defaultBassDb;
    _tiltDb = entry.defaultTiltDb;
    _trebleDb = entry.defaultTrebleDb;
    _earDb = entry.defaultEarDb;
    _preampDb = entry.preampDb;
    _autoPreamp = false;
    _resetEasyEqControls();
    _loadedFr = entry.rawFr;
    _loadedFrName = entry.name;
    _undoFilters = null;
    _undoPreamp = null;
    _filters
      ..clear()
      ..addAll(entry.toCalibrationPoints());
    _appOptResult = null;
    if (_autoEqAppMode) {
      _recomputeAutoEqAppProcess(syncDefaultTarget: false);
    }
  }

  Future<File?> _autoEqSoundProfilesFile() async {
    final viper = context.read<ViperState>();
    if (viper.isHeadlessTestMode || viper.fileManager.isInMemory) return null;
    try {
      final dir = await getApplicationSupportDirectory();
      return File('${dir.path}${Platform.pathSeparator}autoeq_sound_profiles.json');
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadAutoEqSoundProfiles() async {
    try {
      final file = await _autoEqSoundProfilesFile();
      if (file == null || !await file.exists()) return;
      final raw = jsonDecode(await file.readAsString());
      if (raw is! List) return;
      final loaded = <AutoEqAppSoundProfile>[];
      for (final item in raw) {
        if (item is Map<String, dynamic>) {
          final p = AutoEqAppSoundProfile.fromJson(item);
          if (p.name.isNotEmpty && p.name != 'Default') loaded.add(p);
        }
      }
      if (!mounted) return;
      setState(() => _appSoundProfiles = loaded);
    } catch (_) {}
  }

  Future<void> _persistAutoEqSoundProfiles() async {
    try {
      final file = await _autoEqSoundProfilesFile();
      if (file == null) return;
      await file.parent.create(recursive: true);
      final encoded = const JsonEncoder.withIndent('  ')
          .convert(_appSoundProfiles.map((p) => p.toJson()).toList());
      await file.writeAsString(encoded);
    } catch (_) {}
  }

  void _enterAutoEqAppMode() {
    final defaultTarget = switch (_loadedFrRig) {
      HangoutRigTool.headphones43ag7 => 'Harman over-ear 2018',
      HangoutRigTool.iem5128 => 'JM-1 with Harman filters',
      _ => 'AutoEq in-ear',
    };
    setState(() {
      _autoEqAppMode = true;
      _appOptResult = null;
      if (_appProcessResult == null) {
        _appParams = AutoEqAppParams.forTarget(defaultTarget);
      }
      _recomputeAutoEqAppProcess(syncDefaultTarget: false);
    });
    _setStatus(
      'Switched to AutoEq.app Studio (12 official targets • ${AutoEqAppEqApp.values.length} Equalizer Apps • Harman Preference Rating).',
    );
  }

  void _recomputeAutoEqAppProcess({bool syncDefaultTarget = false}) {
    if (syncDefaultTarget) {
      final defaultTarget = switch (_loadedFrRig) {
        HangoutRigTool.headphones43ag7 => 'Harman over-ear 2018',
        HangoutRigTool.iem5128 => 'JM-1 with Harman filters',
        _ => 'AutoEq in-ear',
      };
      _appParams = AutoEqAppParams.forTarget(defaultTarget, fs: _appParams.fs);
    }
    final fr = _loadedFr;
    final rawMeas = (fr != null && fr.length >= 2)
        ? fr
        : <({double freqHz, double db})>[
            (freqHz: 20.0, db: 0.0),
            (freqHz: 20000.0, db: 0.0),
          ];
    _appProcessResult = AutoEqAppEngine.process(
      rawMeasurement: rawMeas,
      params: _appParams,
      isOverEar: _loadedFrRig == HangoutRigTool.headphones43ag7,
    );
  }

  void _runAutoEqAppOptimize() {
    _recomputeAutoEqAppProcess();
    final proc = _appProcessResult;
    if (proc == null) return;
    _snapshotUndo();
    final opt = AutoEqAppEngine.optimizeForApp(
      processed: proc,
      app: _appSelectedEq,
      headphoneName: _profileNameCtrl.text.trim(),
      customSpecs: _appCustomSpecs,
      convolutionOptions: _appConvOptions,
    );
    setState(() {
      _appOptResult = opt;
      _preampDb = opt.preampDb;
      _autoPreamp = false;
      if (opt.filters.isNotEmpty) {
        _filters
          ..clear()
          ..addAll(opt.filters);
      }
    });
    _setStatus(
      'AutoEq.app optimized for ${opt.app.label}: '
      '${opt.filters.isEmpty ? "127-band / FIR curve" : "${opt.filters.length} bands"}, '
      'Preamp ${opt.preampDb.toStringAsFixed(1)} dB'
      '${opt.rmseDb > 0 ? ", RMSE ${opt.rmseDb.toStringAsFixed(2)} dB" : ""}.',
    );
  }

  double _computeAutoEqAppHeadroomPreamp(AutoEqAppProcessResult proc) {
    final maxPos = proc.equalizationDb.fold<double>(0.0, (m, v) => v > m ? v : m);
    final raw = (maxPos > 0.0 ? -maxPos : 0.0) - AutoEqAppEngine.preampHeadroomDb + proc.params.preampOffset;
    return (raw * 10.0).floor() / 10.0;
  }

  Future<void> _saveAutoEqAppExport() async {
    final opt = _appOptResult;
    if (opt == null) return;
    try {
      final outPath = await FilePicker.saveFile(
        dialogTitle: 'Save ${opt.app.label} Preset',
        fileName: opt.suggestedFileName,
        allowedExtensions: [opt.app.fileExtension],
        type: FileType.custom,
      );
      if (!mounted || outPath == null) return;
      if (opt.app == AutoEqAppEqApp.convolutionWav) {
        final proc = _appProcessResult;
        if (proc == null) return;
        final pairs = proc.equalizationPairs;
        final ir = ConvolverIrEngine.synthesizeEqIr(
          gainDbAt: (f) => _interpCurve(pairs, f),
          sampleRate: proc.params.fs.clamp(44100, 192000),
          taps: _appConvOptions.taps,
          minimumPhase: _appConvOptions.minimumPhase,
          preampDb: _computeAutoEqAppHeadroomPreamp(proc),
          stereo: true,
        );
        final wavBytes = _appConvOptions.bitDepth == 16
            ? ConvolverIrEngine.encodeWavPcm16(ir)
            : ConvolverIrEngine.encodeWavFloat32(ir);
        await File(outPath).writeAsBytes(wavBytes);
        final phaseLbl = _appConvOptions.minimumPhase ? 'Min-Phase' : 'Linear-Phase';
        final fmtLbl = _appConvOptions.bitDepth == 16 ? '16-bit PCM' : '32-bit Float';
        _setStatus('Exported $phaseLbl $fmtLbl (${_appConvOptions.taps} taps) WAV to $outPath');
        return;
      }
      await File(outPath).writeAsString(opt.exportText);
      _setStatus('Saved ${opt.app.label} preset to $outPath');
    } catch (e) {
      _setStatus('Failed saving export: $e', error: true);
    }
  }

  void _selectRigTool(HangoutRigTool rig) {
    setState(() {
      _autoEqAppMode = false;
      _activeRig = rig;
      _customTargetFr = null;
      _customTargetName = '';
      if (rig == HangoutRigTool.eqTool) {
        _eqToolEasyMode = true;
      } else {
        if (_loadedFr != null && _loadedFrRig != rig) {
          final rigEntries = AutoEqBuiltinCatalog.entriesForRig(rig);
          if (rigEntries.isNotEmpty) {
            _applyBuiltinEntryFields(rigEntries.first);
          } else {
            _loadedFr = null;
            _loadedFrName = '';
            _loadedFrRig = rig;
            _resetEasyEqControls();
          }
        }
        _targetName = rig.defaultTarget;
        _bassDb = rig.defaultBassDb;
        _tiltDb = rig.defaultTiltDb;
        _trebleDb = 0.0;
        _earDb = 0.0;
        _normHz = rig.defaultNormHz;
        _selectedFormFilter = rig.defaultFormFilter;
        _applySearch(_searchCtrl.text);
      }
    });
    _setStatus(
      'Switched to Hangout.Audio ${rig.shortLabel} (${rig.subtitle})',
    );
  }

  void _rebuildEasyEq() {
    final res = HangoutEqTool.buildEasyEqFilters(
      bassDb: _easyBassDb,
      brightnessDb: _easyBrightnessDb,
      bassThicknessHz: _easyBassThicknessHz,
      flattenBase: _easyFlattenBase,
    );
    setState(() {
      _filters
        ..clear()
        ..addAll(res.filters);
      _preampDb = res.preampDb;
      _autoPreamp = false;
    });
  }

  void _flattenHeadphonesForEasyEq() {
    final fr = _loadedFr;
    if (fr == null || fr.length < 2) {
      _setStatus(
        'Load a headphone/IEM from the DB or Upload FR first before flattening.',
        error: true,
      );
      return;
    }
    _snapshotUndo();
    final flatRig = _loadedFrRig == HangoutRigTool.eqTool
        ? HangoutRigTool.iem5128
        : _loadedFrRig;
    final flatTarget = switch (flatRig) {
      HangoutRigTool.headphones43ag7 => 'Diffuse Field (KEMAR-KB50XX)',
      HangoutRigTool.iem711 => 'PopAvg-DF (JM-1 Delta)',
      _ => 'PopAvg-DF (JM-1)',
    };
    final freqs =
        DdcAnalysisResult.logFreqGrid(points: 96, fMin: 20.0, fMax: 15000.0);
    final correction = freqs
        .map((f) => (
              freqHz: f,
              db: AutoEqTargetLibrary.evaluateTarget(
                    flatTarget,
                    f,
                    tiltDbPerOct: -0.8,
                    dfCompensated: false,
                    rig: flatRig,
                  ) -
                  _interpCurve(fr, f),
            ))
        .toList();
    final fit = DdcCurveFitter.fitPeakingFilters(
      correction,
      bandCount: HangoutEqTool.easyEqFlattenBands,
      minFreq: 20.0,
      maxFreq: 15000.0,
      minGain: -12.0,
      maxGain: 12.0,
      minQ: 0.5,
      maxQ: 2.5,
    );
    _easyFlattenBase = fit.points;
    _rebuildEasyEq();
    _setStatus(
      'Flattened "${_loadedFrName.isNotEmpty ? _loadedFrName : _profileNameCtrl.text}" to $flatTarget (-0.8 dB/Oct tilt, ${fit.points.length} bands, RMSE ${fit.rmseDb.toStringAsFixed(2)} dB).',
    );
  }

  void _resetEqToHangoutDefault() {
    _snapshotUndo();
    setState(() {
      _easyBassDb = 0.0;
      _easyBrightnessDb = 0.0;
      _easyBassThicknessHz = 105.0;
      _easyFlattenBase = null;
      _filters
        ..clear()
        ..addAll(HangoutEqTool.defaultEqBands());
      _preampDb = 0.0;
      _autoPreamp = false;
    });
    _setStatus('Reset EQ to Hangout.Audio 10-band neutral default (50 Hz – 19 kHz).');
  }

  List<AutoEqProfile> _buildBuiltinProfiles() => AutoEqBuiltinCatalog.entries
      .map((e) => AutoEqProfile(
            name: e.name,
            source: e.source,
            path: 'builtin/${e.name}',
            formFactor: e.formFactor,
            builtin: e,
          ))
      .toList();

  void _loadBuiltinEntry(AutoEqBuiltinEntry entry, {bool announce = true}) {
    setState(() => _applyBuiltinEntryFields(entry));
    if (announce) {
      _setStatus(
        'Loaded "${entry.name}" (${entry.source}, ${entry.bands.length} PEQ + Raw FR, Preamp ${entry.preampDb.toStringAsFixed(1)} dB)',
      );
    }
  }

  @override
  void dispose() {
    _backupSubState?.backupRestoreRevision.removeListener(_onBackupRestored);
    _searchCtrl.dispose();
    _urlCtrl.dispose();
    _profileNameCtrl.dispose();
    _graphHover.dispose();
    super.dispose();
  }

  void _setStatus(String msg, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _statusMsg = msg;
      _statusErr = error;
    });
  }

  void _snapshotUndo() {
    _undoFilters = _filters.map((f) => f.copy()).toList();
    _undoPreamp = _preampDb;
  }

  void _restoreUndo() {
    if (_undoFilters == null) return;
    setState(() {
      _filters
        ..clear()
        ..addAll(_undoFilters!.map((f) => f.copy()));
      _preampDb = _undoPreamp ?? _preampDb;
      _undoFilters = null;
      _undoPreamp = null;
    });
    _setStatus('Restored previous Parametric EQ bands.');
  }

  void _recalcAutoPreamp() {
    if (!_autoPreamp) return;
    final analysis = DdcAnalysisResult.analyzePoints(_filters, fs: 48000.0);
    _preampDb = analysis.peakBoostDb > 0.0
        ? -((analysis.peakBoostDb * 10.0).ceil() / 10.0)
        : 0.0;
  }

  String _matchTargetName(String hint, {HangoutRigTool? rig}) =>
      AutoEqTargetLibrary.resolveTargetAlias(hint, rig: rig);

  void _applyParsedHangout(HangoutShareProfile p, {bool announce = true}) {
    _snapshotUndo();
    // Try matching a built-in entry's Raw FR by name so the graph stays rich;
    // require >= 3 chars so short/empty tokens never falsely bind to CrinEar Daybreak.
    final lowerName = p.phoneName.trim().toLowerCase();
    AutoEqBuiltinEntry? matchedBuiltin;
    if (lowerName.length >= 3) {
      for (final entry in AutoEqBuiltinCatalog.entries) {
        final baseEntry = entry.name.toLowerCase().split('(').first.trim();
        if (entry.name.toLowerCase().contains(lowerName) ||
            (baseEntry.length >= 3 && lowerName.contains(baseEntry))) {
          matchedBuiltin = entry;
          break;
        }
      }
    }

    setState(() {
      _activeRig = p.detectedRig;
      if (p.detectedRig != HangoutRigTool.eqTool) {
        _normHz = p.detectedRig.defaultNormHz;
      }
      _profileNameCtrl.text = p.phoneName;
      _customTargetFr = null;
      _customTargetName = '';
      _targetName = _matchTargetName(p.targetHint, rig: p.detectedRig);
      _bassDb = p.bassDb;
      _tiltDb = p.tiltDbPerOct;
      _trebleDb = p.trebleDb;
      _earDb = p.earGainDb;
      _preampDb = p.preampDb;
      _autoPreamp = false;
      _resetEasyEqControls();
      if (p.detectedRig == HangoutRigTool.eqTool && p.filters.isNotEmpty) {
        _eqToolEasyMode = false;
      }
      if (p.filters.isNotEmpty) {
        _filters
          ..clear()
          ..addAll(p.filters);
      } else if (matchedBuiltin != null) {
        _filters
          ..clear()
          ..addAll(matchedBuiltin.toCalibrationPoints());
        _preampDb = matchedBuiltin.preampDb;
      } else {
        _filters.clear();
      }
      if (matchedBuiltin != null) {
        _loadedFr = matchedBuiltin.rawFr;
        _loadedFrName = matchedBuiltin.name;
        _loadedFrRig = matchedBuiltin.rig;
      } else {
        // Clear any previous headphone's Raw FR so we never optimize/plot against a stale profile!
        _loadedFr = null;
        _loadedFrName = '';
        _loadedFrRig = p.detectedRig == HangoutRigTool.eqTool
            ? HangoutRigTool.iem5128
            : p.detectedRig;
      }
      _appOptResult = null;
      if (_autoEqAppMode) {
        _recomputeAutoEqAppProcess(syncDefaultTarget: false);
      }
    });
    if (announce) {
      _setStatus(
        'Imported "${p.phoneName}" (${_filters.length} PEQ bands, Target: $_targetName, Tilt ${_tiltDb.toStringAsFixed(1)}, Bass ${formatSignedDb(_bassDb)})',
      );
    }
  }

  Future<void> _importHangoutUrl() async {
    String raw = _urlCtrl.text.trim();
    if (raw.isEmpty) {
      // Smart fallback: check clipboard if input box is empty!
      try {
        final clip = await Clipboard.getData(Clipboard.kTextPlain);
        if (!mounted) return;
        raw = (clip?.text ?? '').trim();
        if (raw.isNotEmpty) {
          _urlCtrl.text = raw;
        }
      } catch (_) {}
    }
    if (!mounted) return;
    if (raw.isEmpty) {
      _setStatus(
        'Paste a Hangout.Audio / Squig.link share URL, EqualizerAPO ParametricEQ, or Wavelet GraphicEQ string first.',
        error: true,
      );
      return;
    }
    final parsed = AutoEqTextParser.parseAny(raw);
    if (parsed == null) {
      _setStatus(
        'Unrecognized input. Supported: Hangout.Audio / Squig.link URL, EqualizerAPO Filter lines, Tabular PEQ (PK Freq Gain Q), Wavelet GraphicEQ, or FR CSV.',
        error: true,
      );
      return;
    }
    if (parsed.shareMeta != null) {
      _applyParsedHangout(parsed.shareMeta!);
      return;
    }
    _snapshotUndo();
    setState(() {
      if (parsed.suggestedName != 'Imported AutoEQ') {
        _profileNameCtrl.text = parsed.suggestedName;
      }
      _resetEasyEqControls();
      if (parsed.filters.isNotEmpty) {
        _preampDb = parsed.preampDb;
        _autoPreamp = false;
        _filters
          ..clear()
          ..addAll(parsed.filters);
      }
      if (parsed.measuredFr != null && parsed.measuredFr!.isNotEmpty) {
        _loadedFr = parsed.measuredFr;
        _loadedFrName = parsed.suggestedName;
        _loadedFrRig = _effectiveDfRig;
      } else {
        _loadedFr = null;
        _loadedFrName = '';
      }
      _appOptResult = null;
      if (_autoEqAppMode) {
        _recomputeAutoEqAppProcess(syncDefaultTarget: false);
      }
    });
    _setStatus('Imported ${parsed.formatLabel} (${parsed.filters.length} bands)');
  }

  void _copyShareUrl() {
    final url = HangoutShareParser.buildShareUrl(
      phoneName: _profileNameCtrl.text,
      targetName: _customTargetName.isNotEmpty ? _customTargetName : _targetName,
      preampDb: _preampDb,
      bassDb: _bassDb,
      tiltDbPerOct: _tiltDb,
      trebleDb: _trebleDb,
      earGainDb: _earDb,
      filters: _filters,
      rig: _activeRig,
    );
    _urlCtrl.text = url;
    Clipboard.setData(ClipboardData(text: url));
    _setStatus('Generated & copied Hangout.Audio (${_activeRig.shortLabel}) Share URL to clipboard.');
  }

  Future<void> _showPasteEqDialog() async {
    final pasted = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (_) => const _PasteEqDialog(),
    );
    if (!mounted || pasted == null) return;
    final res = AutoEqTextParser.parseAny(pasted, nameHint: 'Pasted AutoEQ');
    if (res == null) {
      _setStatus(
        'Could not parse pasted text. Check EqualizerAPO / GraphicEQ / URL / CSV syntax.',
        error: true,
      );
      return;
    }
    if (res.shareMeta != null) {
      _applyParsedHangout(res.shareMeta!);
      return;
    }
    _snapshotUndo();
    setState(() {
      _resetEasyEqControls();
      if (res.filters.isNotEmpty) {
        _preampDb = res.preampDb;
        _autoPreamp = false;
        _filters
          ..clear()
          ..addAll(res.filters);
      }
      if (res.measuredFr != null && res.measuredFr!.isNotEmpty) {
        _loadedFr = res.measuredFr;
        _loadedFrName = 'Pasted FR';
        _loadedFrRig = _effectiveDfRig;
      } else {
        _loadedFr = null;
        _loadedFrName = '';
      }
      _appOptResult = null;
      if (_autoEqAppMode) {
        _recomputeAutoEqAppProcess(syncDefaultTarget: false);
      }
    });
    _setStatus(
      'Parsed ${res.formatLabel} (${res.filters.length} PEQ bands, Preamp ${res.preampDb.toStringAsFixed(1)} dB)',
    );
  }

  Future<void> _loadDatabase({bool forceRefresh = false}) async {
    setState(() {
      _loadingDb = true;
      _dbError = null;
    });
    try {
      final dir = await getApplicationSupportDirectory();
      final cacheFile = File('${dir.path}\\autoeq_index_v2.json');
      if (!forceRefresh && await cacheFile.exists()) {
        final age = DateTime.now().difference(await cacheFile.lastModified());
        if (age.inDays < 7) {
          final raw = jsonDecode(await cacheFile.readAsString()) as List<dynamic>;
          final list = [
            ..._buildBuiltinProfiles(),
            ...raw.map((e) => AutoEqProfile.fromJson(e as Map<String, dynamic>)),
          ];
          if (mounted) {
            setState(() {
              _allProfiles = list;
              _applySearch(_searchCtrl.text);
              _loadingDb = false;
            });
          }
          return;
        }
      }

      final resp = await http
          .get(Uri.parse(_indexUrl))
          .timeout(const Duration(seconds: 25));
      if (resp.statusCode != 200) {
        throw Exception('GitHub AutoEq HTTP ${resp.statusCode}');
      }

      final parsed = <AutoEqProfile>[];
      final rx = RegExp(r'-\s+\[([^\]]+)\]\(\./([^\)]+)\)\s+by\s+([^\r\n]+)');
      for (final line in resp.body.split('\n')) {
        final m = rx.firstMatch(line);
        if (m != null) {
          final name = m.group(1)!.trim();
          final path = Uri.decodeComponent(m.group(2)!.trim());
          final source = m.group(3)!.trim();
          parsed.add(AutoEqProfile(
            name: name,
            source: source,
            path: path,
            formFactor: AutoEqProfile.inferFormFactor(path),
          ));
        }
      }
      await cacheFile.writeAsString(jsonEncode(parsed.map((e) => e.toJson()).toList()));
      if (mounted) {
        setState(() {
          _allProfiles = [..._buildBuiltinProfiles(), ...parsed];
          _applySearch(_searchCtrl.text);
          _loadingDb = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _allProfiles = _buildBuiltinProfiles();
          _applySearch(_searchCtrl.text);
          _dbError =
              'Online DB unreachable; using ${AutoEqBuiltinCatalog.entries.length} built-in offline profiles';
          _loadingDb = false;
        });
      }
    }
  }

  bool _matchesSourceFilter(AutoEqProfile p) {
    if (_selectedSourceFilter == 'All') return true;
    if (_selectedSourceFilter == 'Offline') return p.isBuiltin;
    final s = p.source.toLowerCase();
    switch (_selectedSourceFilter) {
      case 'oratory1990':
        return s.contains('oratory');
      case 'crinacle':
        return s.contains('crinacle') || s.contains('hangout');
      case 'rtings':
        return s.contains('rtings');
      case 'Innerfidelity':
        return s.contains('innerfidelity');
      case 'Headphone.com':
        return s.contains('headphone.com');
      case 'RAA':
        return s.contains('reference audio analyzer');
      case 'Other':
        return !p.isBuiltin &&
            !s.contains('oratory') &&
            !s.contains('crinacle') &&
            !s.contains('rtings') &&
            !s.contains('innerfidelity') &&
            !s.contains('headphone.com') &&
            !s.contains('reference audio analyzer');
      default:
        return true;
    }
  }

  void _applySearch(String query) {
    final q = query.trim().toLowerCase();
    final words = q.isEmpty ? const <String>[] : q.split(RegExp(r'\s+'));
    _filteredProfiles = _allProfiles
        .where((p) {
          if (!_matchesSourceFilter(p)) return false;
          if (_selectedFormFilter != 'All' && p.formFactor != _selectedFormFilter) {
            return false;
          }
          if (words.isEmpty) return true;
          final hay = '${p.name} ${p.source} ${p.formFactor}'.toLowerCase();
          return words.every((w) => hay.contains(w));
        })
        .take(200)
        .toList();
  }

  String _encodeAutoEqPath(String path) {
    final segments = path.split('/');
    for (final seg in segments) {
      if (seg.isEmpty ||
          seg == '.' ||
          seg == '..' ||
          seg.contains('\\') ||
          seg.contains(':') ||
          seg.contains('?') ||
          seg.contains('#')) {
        throw const FormatException('Invalid AutoEq profile path segment');
      }
    }
    return segments.map(Uri.encodeComponent).join('/');
  }

  Future<void> _loadAutoEqProfile(AutoEqProfile profile) async {
    if (profile.builtin != null) {
      _loadBuiltinEntry(profile.builtin!);
      return;
    }
    setState(() => _busyFetch = true);
    try {
      final peqFile = '${profile.name} ParametricEQ.txt';
      final csvFile = '${profile.name}.csv';
      final base = '$_rawBaseUrl${_encodeAutoEqPath(profile.path)}';
      final peqUri = Uri.parse('$base/${Uri.encodeComponent(peqFile)}').normalizePath();
      final csvUri = Uri.parse('$base/${Uri.encodeComponent(csvFile)}').normalizePath();
      const allowedPrefix = '/jaakkopasanen/AutoEq/master/results/';
      if (peqUri.host != 'raw.githubusercontent.com' ||
          !peqUri.path.startsWith(allowedPrefix) ||
          csvUri.host != 'raw.githubusercontent.com' ||
          !csvUri.path.startsWith(allowedPrefix)) {
        throw const FormatException('Blocked unexpected AutoEq download URI');
      }

      final responses = await Future.wait([
        http.get(peqUri).timeout(const Duration(seconds: 20)),
        http
            .get(csvUri)
            .timeout(const Duration(seconds: 15))
            .catchError((_) => http.Response('', 404)),
      ]);

      final peqResp = responses[0];
      final csvResp = responses[1];
      if (peqResp.statusCode != 200) {
        throw Exception('HTTP ${peqResp.statusCode} fetching $peqFile');
      }
      final parsed = DdcCodec.parseParametricEqText(peqResp.body);
      if (parsed.points.isEmpty) {
        throw Exception('No ParametricEQ filters found in profile');
      }

      List<({double freqHz, double db})>? measuredFr;
      if (csvResp.statusCode == 200 && csvResp.body.isNotEmpty) {
        final fr = AutoEqTextParser.parseMeasuredFrCsv(csvResp.body);
        if (fr.length >= 5) measuredFr = fr;
      }

      if (!mounted) return;
      _snapshotUndo();
      final inferredRig = profile.formFactor == 'Over-Ear'
          ? HangoutRigTool.headphones43ag7
          : (profile.source.toLowerCase().contains('5128')
              ? HangoutRigTool.iem5128
              : HangoutRigTool.iem711);
      setState(() {
        _profileNameCtrl.text = '${profile.name} (${profile.source})';
        _customTargetFr = null;
        _customTargetName = '';
        _loadedFrRig = inferredRig;
        if (_activeRig != HangoutRigTool.eqTool) {
          _activeRig = inferredRig;
          _normHz = inferredRig.defaultNormHz;
        }
        _bassDb = 0.0;
        _tiltDb = 0.0;
        _trebleDb = 0.0;
        _earDb = 0.0;
        _preampDb = parsed.preampDb;
        _autoPreamp = false;
        _resetEasyEqControls();
        _loadedFr = measuredFr;
        _loadedFrName = measuredFr != null ? profile.name : '';
        if (inferredRig == HangoutRigTool.headphones43ag7) {
          _targetName = 'Harman AE/OE 2018';
        } else if (inferredRig == HangoutRigTool.iem5128) {
          _targetName = 'Harman IE 2019 (B&K 5128)';
        } else {
          _targetName = 'Harman IE 2019 (711)';
        }
        _filters
          ..clear()
          ..addAll(parsed.points);
        _busyFetch = false;
        if (_autoEqAppMode) {
          _appOptResult = null;
          _recomputeAutoEqAppProcess();
        }
      });
      _setStatus(
        'Loaded "${profile.name}" by ${profile.source} (${parsed.points.length} PEQ${measuredFr != null ? " + ${measuredFr.length}-pt Raw FR" : ""}, Preamp ${parsed.preampDb.toStringAsFixed(1)} dB)',
      );
    } catch (e) {
      if (mounted) {
        setState(() => _busyFetch = false);
        _setStatus('Failed loading AutoEq profile: $e', error: true);
      }
    }
  }

  /// Imports a local Headphone Raw FR (`.txt`/`.csv`) OR `ParametricEQ.txt`.
  Future<void> _importLocalFile({bool asTarget = false}) async {
    try {
      final res = await FilePicker.pickFiles(
        dialogTitle: asTarget
            ? 'Upload Custom Target Curve (.txt/.csv)'
            : 'Upload Headphone FR (.txt/.csv) or ParametricEQ.txt',
        type: FileType.custom,
        allowedExtensions: ['txt', 'csv'],
      );
      if (!mounted || res?.files.single.path == null) return;
      final path = res!.files.single.path!;
      final bytes = await File(path).readAsBytes();
      if (!mounted) return;
      final text = utf8.decode(bytes, allowMalformed: true);
      final base = path.split(RegExp(r'[/\\]')).last;

      if (!asTarget) {
        final peq = DdcCodec.parseParametricEqText(text);
        if (peq.points.isNotEmpty) {
          _snapshotUndo();
          setState(() {
            _profileNameCtrl.text =
                base.replaceAll(RegExp(r'\.(txt|csv)$', caseSensitive: false), '');
            _preampDb = peq.preampDb;
            _autoPreamp = false;
            _resetEasyEqControls();
            _loadedFr = null;
            _loadedFrName = '';
            _filters
              ..clear()
              ..addAll(peq.points);
            _appOptResult = null;
            if (_autoEqAppMode) {
              _recomputeAutoEqAppProcess(syncDefaultTarget: false);
            }
          });
          _setStatus('Imported ${peq.points.length} PEQ filters from "$base"');
          return;
        }
      }

      final fr = AutoEqTextParser.parseMeasuredFrCsv(text);
      if (fr.length >= 5) {
        final cleanBase =
            base.replaceAll(RegExp(r'\.(txt|csv)$', caseSensitive: false), '');
        if (asTarget) {
          setState(() {
            _customTargetFr = fr;
            _customTargetName = cleanBase;
          });
          _setStatus('Loaded custom Target curve "$cleanBase" (${fr.length} pts).');
        } else {
          setState(() {
            _resetEasyEqControls();
            _loadedFr = fr;
            _loadedFrName = cleanBase;
            _loadedFrRig = _effectiveDfRig;
            _profileNameCtrl.text = cleanBase;
            if (_autoEqAppMode) {
              _appOptResult = null;
              _recomputeAutoEqAppProcess();
            }
          });
          _setStatus(
            'Loaded Raw FR "$cleanBase" (${fr.length} pts). Click "AutoEQ" to optimize PEQ to target.',
          );
        }
      } else {
        _setStatus('Unrecognized file format in "$base"', error: true);
      }
    } catch (e) {
      _setStatus('Failed importing file: $e', error: true);
    }
  }

  double _interpCurve(List<({double freqHz, double db})> curve, double f) {
    if (f <= curve.first.freqHz) return curve.first.db;
    if (f >= curve.last.freqHz) return curve.last.db;
    int lo = 0, hi = curve.length - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (curve[mid].freqHz <= f) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final t = (math.log(f) - math.log(curve[lo].freqHz)) /
        math.max(1e-9, math.log(curve[hi].freqHz) - math.log(curve[lo].freqHz));
    return curve[lo].db + t * (curve[hi].db - curve[lo].db);
  }

  double _evaluateActiveTargetRaw(double f) {
    if (_customTargetFr != null && _customTargetFr!.length >= 2) {
      return _interpCurve(_customTargetFr!, f) +
          AutoEqTargetLibrary.evaluatePreferenceDelta(
            f,
            bassDb: _bassDb,
            tiltDbPerOct: _tiltDb,
            trebleDb: _trebleDb,
            earGainDb: _earDb,
          );
    }
    return AutoEqTargetLibrary.evaluateTarget(
      _targetName,
      f,
      bassDb: _bassDb,
      tiltDbPerOct: _tiltDb,
      trebleDb: _trebleDb,
      earGainDb: _earDb,
      dfCompensated: false,
      rig: _effectiveDfRig,
    );
  }

  /// Safe Hangout.Audio-style AutoEQ Optimizer:
  /// - With Raw FR loaded: optimizes `Target_Raw(f) - RawFR_Raw(f)` (DF baseline
  ///   cancels identically; produces surgical correction with ZERO pinna-hump bug!).
  /// - Without Raw FR: NEVER fits raw uncompensated DF/pinna target! Only fits
  ///   pure preference delta (`Bass/Tilt/Treble/Ear` relative to 0 dB).
  void _runAutoEqOptimizer() {
    final fr = _loadedFr;
    final fLo = _optMinFreq.clamp(20.0, 2000.0);
    final fHi = math.max(fLo + 100.0, _optMaxFreq.clamp(500.0, 20000.0));
    final freqs = DdcAnalysisResult.logFreqGrid(points: 96, fMin: fLo, fMax: fHi);

    List<({double freqHz, double db})> correctionTarget;
    if (fr != null && fr.length >= 2) {
      final normOffset = (_normHz - 1000.0).abs() > 1.0
          ? (_evaluateActiveTargetRaw(_normHz) - _interpCurve(fr, _normHz))
          : 0.0;
      correctionTarget = freqs
          .map((f) => (
                freqHz: f,
                db: (_evaluateActiveTargetRaw(f) - _interpCurve(fr, f)) - normOffset,
              ))
          .toList();
    } else {
      final hasPref = _bassDb.abs() > 0.05 ||
          _tiltDb.abs() > 0.02 ||
          _trebleDb.abs() > 0.05 ||
          _earDb.abs() > 0.05;
      if (!hasPref) {
        _setStatus(
          'No Raw FR loaded. Upload a headphone FR (.csv/.txt) or pick a DB profile, or adjust Bass/Tilt/Treble/Ear to fit a tone curve.',
          error: true,
        );
        return;
      }
      // Safe tone-delta fit ONLY (never fits uncompensated raw ear-gain pinna hump!)
      correctionTarget = freqs
          .map((f) => (
                freqHz: f,
                db: AutoEqTargetLibrary.evaluatePreferenceDelta(
                  f,
                  bassDb: _bassDb,
                  tiltDbPerOct: _tiltDb,
                  trebleDb: _trebleDb,
                  earGainDb: _earDb,
                ),
              ))
          .toList();
    }

    _snapshotUndo();
    final minG = math.min(_optMinGain, _optMaxGain);
    final maxG = math.max(_optMinGain, _optMaxGain);
    final safeMinG = (maxG - minG) < 0.5 ? (minG - 0.5).clamp(-24.0, 24.0) : minG;
    final safeMaxG = (maxG - minG) < 0.5 ? (maxG + 0.5).clamp(-24.0, 24.0) : maxG;
    final minQ = math.min(_optMinQ, _optMaxQ).clamp(0.2, 10.0);
    final maxQ = math.max(minQ + 0.05, math.max(_optMinQ, _optMaxQ)).clamp(0.25, 10.0);
    final fit = DdcCurveFitter.fitPeakingFilters(
      correctionTarget,
      bandCount: _optBands.clamp(1, 10),
      minFreq: fLo,
      maxFreq: fHi,
      minGain: safeMinG,
      maxGain: safeMaxG,
      minQ: minQ,
      maxQ: maxQ,
    );

    setState(() {
      _resetEasyEqControls();
      _filters
        ..clear()
        ..addAll(fit.points);
      _preampDb = fit.preampDb;
    });
    _setStatus(
      fr != null
          ? 'AutoEQ optimized ${fit.points.length} PEQ bands to $_activeTargetDisplay (RMSE ${fit.rmseDb.toStringAsFixed(2)} dB, Preamp ${fit.preampDb.toStringAsFixed(1)} dB)'
          : 'AutoEQ fitted ${fit.points.length} preference-delta bands (RMSE ${fit.rmseDb.toStringAsFixed(2)} dB, Preamp ${fit.preampDb.toStringAsFixed(1)} dB)',
    );
  }

  String get _activeTargetDisplay =>
      _customTargetName.isNotEmpty ? _customTargetName : _targetName;

  // --- 4 ONE-CLICK APPLY TARGETS ---

  void _applyToParametricEq() {
    List<DdcCalibrationPoint> allEnabled;
    double effectivePreamp = _preampDb;
    if (_autoEqAppMode) {
      final opt = _appOptResult;
      if (opt == null || opt.filters.isEmpty) {
        _setStatus(
          'Click "Optimize EQ" with a ≤10-band Parametric/Fixed-Band Equalizer App first (or use Apply to ArbEQ / Convolver WAV for Graphic/FIR curves).',
          error: true,
        );
        return;
      }
      allEnabled = opt.filters.where((f) => f.enabled).toList();
      effectivePreamp = opt.preampDb;
    } else {
      allEnabled = _filters.where((f) => f.enabled).toList();
    }
    if (allEnabled.isEmpty) {
      _setStatus('No enabled EQ bands to apply.', error: true);
      return;
    }
    if (allEnabled.length > 10) {
      _setStatus(
        '${allEnabled.length} bands exceed ViPER Parametric EQ\'s 10-band limit. Use Apply to ArbEQ, Apply to ViPER-DDC (.vdc), or Convolver WAV for full-spectrum accuracy (or select a ≤10-band Equalizer App).',
        error: true,
      );
      return;
    }
    final active = allEnabled;
    final viper = context.read<ViperState>();
    viper.setEqSoloBand(-1);
    viper.update((s) {
      s.eq.enabled = true;
      s.eq.gainScalePct = 100;
      s.eq.invertCurve = false;
      s.eq.peqBands = active.map((f) {
        final typeIdx = switch (f.type) {
          DdcFilterType.lowPass => 0,
          DdcFilterType.highPass => 1,
          DdcFilterType.bandPass1 || DdcFilterType.bandPass2 => 2,
          DdcFilterType.notch => 3,
          DdcFilterType.allPass => 4,
          DdcFilterType.lowShelf => 6,
          DdcFilterType.highShelf => 7,
          _ => 5,
        };
        return PeqBand(
          frequency: f.freqHz.clamp(20.0, 20000.0),
          gain: f.gainDb.clamp(-24.0, 24.0),
          q: f.qFactor.clamp(0.1, 10.0),
          typeIndex: typeIdx,
        );
      }).toList();
      if (_applyPreampToOutput && effectivePreamp < -0.1) {
        final lin = math.pow(10.0, effectivePreamp / 20.0).toDouble();
        s.out.volume = (lin * 100.0).round().clamp(10, 100);
      }
    });
    _setStatus(
      _applyPreampToOutput && effectivePreamp < -0.1
          ? 'Applied ${active.length} bands to ViPER Parametric EQ (Preamp ${effectivePreamp.toStringAsFixed(1)} dB to Output Gain ${viper.active.out.volume}%).'
          : 'Applied ${active.length} bands to ViPER Parametric EQ (Output Gain unchanged).',
    );
  }

  void _applyToArbEq() {
    String graphicStr;
    if (_autoEqAppMode) {
      final opt = _appOptResult;
      if (opt != null && opt.filters.isNotEmpty) {
        graphicStr = AutoEqTargetLibrary.filtersToGraphicEqString(
          opt.filters.where((f) => f.enabled).toList(),
          preampDb: opt.preampDb,
          points: 64,
        );
      } else {
        final proc = _appProcessResult;
        if (proc == null || proc.freqsHz.isEmpty) {
          _setStatus('No AutoEq.app equalization curve ready.', error: true);
          return;
        }
        final preamp = _computeAutoEqAppHeadroomPreamp(proc);
        final pairs = proc.equalizationPairs;
        final grid = DdcAnalysisResult.logFreqGrid(points: 64, fMin: 20.0, fMax: 20000.0);
        final body = grid
            .map((f) => '${f.toStringAsFixed(1)} ${(_interpCurve(pairs, f) + preamp).toStringAsFixed(2)}')
            .join('; ');
        graphicStr = 'GraphicEQ: $body';
      }
    } else {
      final active = _filters.where((f) => f.enabled).toList();
      if (active.isEmpty) {
        _setStatus('No enabled EQ bands to convert.', error: true);
        return;
      }
      graphicStr = AutoEqTargetLibrary.filtersToGraphicEqString(
        active,
        preampDb: _preampDb,
        points: 64,
      );
    }
    final viper = context.read<ViperState>();
    viper.setArbEqKernel(graphicStr);
    viper.setArbEqEnabled(true);
    _setStatus('Synthesized 64-node GraphicEQ and applied live to 8192-tap ArbEQ.');
  }

  Future<void> _applyAsViperDdc() async {
    List<DdcCalibrationPoint> active;
    double effectivePreamp = _preampDb;
    if (_autoEqAppMode) {
      final opt = _appOptResult;
      if (opt == null || opt.filters.isEmpty) {
        _setStatus(
          'Click "Optimize EQ" with a Parametric / Fixed-Band / ViPER-DDC Equalizer App before compiling .vdc.',
          error: true,
        );
        return;
      }
      active = opt.filters.where((f) => f.enabled).toList();
      effectivePreamp = opt.preampDb;
    } else {
      active = _filters.where((f) => f.enabled).toList();
    }
    if (active.isEmpty) {
      _setStatus('No enabled EQ bands to compile to .vdc.', error: true);
      return;
    }
    final toExport = <DdcCalibrationPoint>[];
    if (effectivePreamp.abs() > 0.05) {
      toExport.add(DdcCalibrationPoint(
        type: DdcFilterType.unityGain,
        freqHz: 1000,
        bandwidth: 1.0,
        gainDb: effectivePreamp,
      ));
    }
    toExport.addAll(active);

    final stabReport = DdcCodec.buildDualRateStabilityReport(toExport);
    if (stabReport.unstableCount > 0) {
      _setStatus(
        'Unstable filter poles detected (44.1k / 48k / float32 APO). Lower Q or gain before compiling .vdc.',
        error: true,
      );
      return;
    }

    final safeBase = (_profileNameCtrl.text.trim().isEmpty
            ? 'AutoEQ_DDC'
            : _profileNameCtrl.text.trim())
        .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    final fileName = '$safeBase.vdc';
    final viper = context.read<ViperState>();
    if (viper.isHeadlessTestMode || viper.fileManager.isInMemory) {
      _setStatus(
        'Compiled "$fileName" (${toExport.length} SOS sections, in-memory preview mode, disk write skipped).',
      );
      return;
    }
    final path = viper.fileManager.filePath(fileName, ProfileFileType.ddc);
    try {
      await File(path).parent.create(recursive: true);
      await File(path).writeAsString(DdcCodec.serializeVdc(toExport));
      if (!mounted) return;
      viper.registerFile(fileName, ProfileFileType.ddc);
      unawaited(viper.refreshFileListsAsync(onlyType: ProfileFileType.ddc));
      viper.loadDdcByName(fileName, forceReload: true);
      _setStatus(
        'Compiled and applied live as ViPER-DDC "$fileName" (${toExport.length} SOS sections).',
      );
    } catch (e) {
      _setStatus('Failed compiling .vdc: $e', error: true);
    }
  }

  Future<void> _applyAsConvolverIr({required bool minimumPhase}) async {
    final viper = context.read<ViperState>();
    final sr = (viper.apoSampleRate >= 44100 && viper.apoSampleRate <= 192000)
        ? viper.apoSampleRate
        : 48000;

    double Function(double) gainFn;
    double effectivePreamp = _preampDb;
    if (_autoEqAppMode) {
      final opt = _appOptResult;
      if (opt != null && opt.filters.isNotEmpty) {
        final sections = opt.filters.where((p) => p.enabled).map((p) => p.toSos(sr.toDouble())).toList();
        effectivePreamp = opt.preampDb;
        gainFn = (f) {
          double g = 0.0;
          for (final s in sections) {
            g += s.magnitudeDbAt(f, sr.toDouble());
          }
          return g;
        };
      } else {
        final proc = _appProcessResult;
        if (proc == null || proc.freqsHz.isEmpty) {
          _setStatus('No AutoEq.app equalization curve ready.', error: true);
          return;
        }
        final pairs = proc.equalizationPairs;
        effectivePreamp = _computeAutoEqAppHeadroomPreamp(proc);
        gainFn = (f) => _interpCurve(pairs, f);
      }
    } else {
      final active = _filters.where((f) => f.enabled).toList();
      if (active.isEmpty) {
        _setStatus('No enabled EQ bands to synthesize into IR.', error: true);
        return;
      }
      final sections = active.map((p) => p.toSos(sr.toDouble())).toList();
      gainFn = (f) {
        double g = 0.0;
        for (final s in sections) {
          g += s.magnitudeDbAt(f, sr.toDouble());
        }
        return g;
      };
    }

    final ir = ConvolverIrEngine.synthesizeEqIr(
      gainDbAt: gainFn,
      sampleRate: sr,
      taps: _autoEqAppMode ? _appConvOptions.taps : 8192,
      minimumPhase: minimumPhase,
      preampDb: effectivePreamp,
      stereo: true,
    );

    final safeBase = (_profileNameCtrl.text.trim().isEmpty
            ? 'AutoEQ_IR'
            : _profileNameCtrl.text.trim())
        .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    final fileName =
        '${safeBase}_${minimumPhase ? "MinPhase" : "LinPhase"}_${sr}Hz.wav';
    if (viper.isHeadlessTestMode || viper.fileManager.isInMemory) {
      _setStatus(
        'Synthesized "$fileName" (${minimumPhase ? "Minimum-Phase" : "Linear-Phase"}, in-memory preview mode, disk write skipped).',
      );
      return;
    }
    final path = viper.fileManager.filePath(fileName, ProfileFileType.kernel);
    try {
      await File(path).parent.create(recursive: true);
      await File(path).writeAsBytes(ConvolverIrEngine.encodeWavFloat32(ir));
      if (!mounted) return;
      viper.registerFile(fileName, ProfileFileType.kernel);
      unawaited(viper.refreshFileListsAsync(onlyType: ProfileFileType.kernel));
      await viper.setConvolverKernel(fileName, forceReload: true);
      await viper.setConvolverEnabled(true);
      _setStatus(
        'Synthesized and applied live as ${minimumPhase ? "Minimum-Phase" : "Linear-Phase"} Convolver IR "$fileName".',
      );
    } catch (e) {
      _setStatus('Failed saving Convolver IR: $e', error: true);
    }
  }

  Future<void> _saveEqToFile() async {
    try {
      final safeBase = (_profileNameCtrl.text.trim().isEmpty
              ? 'AutoEQ_PEQ'
              : _profileNameCtrl.text.trim())
          .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
      final outPath = await FilePicker.saveFile(
        dialogTitle: 'Save Parametric EQ (.txt)',
        fileName: '$safeBase ParametricEQ.txt',
        allowedExtensions: ['txt'],
        type: FileType.custom,
      );
      if (!mounted || outPath == null) return;
      await File(outPath).writeAsString(
        DdcCodec.serializeEqualizerApo(_filters, preampDb: _preampDb),
      );
      _setStatus('Saved Parametric EQ to $outPath');
    } catch (e) {
      _setStatus('Failed saving Parametric EQ: $e', error: true);
    }
  }

  Future<void> _editNumberValue({
    required String title,
    required double current,
    required double min,
    required double max,
    required int decimals,
    required String unit,
    required ValueChanged<double> onSaved,
  }) async {
    await NumberInputDialog.show(
      context,
      label: title,
      value: current,
      min: min,
      max: max,
      decimals: decimals,
      unit: unit,
      onCommit: (next) {
        if (mounted) {
          setState(() => onSaved(next.clamp(min, max)));
        }
      },
    );
  }

  (double, double) _zoomBounds() => switch (_zoomBand) {
        _GraphZoomBand.bass => (20.0, 250.0),
        _GraphZoomBand.mids => (200.0, 3000.0),
        _GraphZoomBand.treble => (2000.0, 20000.0),
        _GraphZoomBand.full => (20.0, 20000.0),
      };

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final analysis =
        DdcAnalysisResult.analyzePoints(_filters, fs: 48000.0, gridPoints: 220);
    final freqs = analysis.freqsHz;
    final dfComp = _viewMode == _GraphViewMode.dfCompensated;

    // 1. Evaluate Target Curve in active display domain (DF-Compensated or Raw SPL)
    final dfRig = _effectiveDfRig;
    List<double> targetCurve = List<double>.generate(freqs.length, (i) {
      final f = freqs[i];
      double val = _evaluateActiveTargetRaw(f);
      if (dfComp) {
        val -= AutoEqTargetLibrary.evaluateDfBaseline(f, rig: dfRig);
      }
      return val;
    });
    if ((_normHz - 1000.0).abs() > 1.0) {
      targetCurve = AutoEqTargetLibrary.normalizeGrid(
        freqs,
        targetCurve,
        normHz: _normHz,
      );
    }

    // 2. Compute Original Measured FR & Post-EQ Predicted FR in active display domain
    List<double>? origFrGrid;
    List<double>? postEqFrGrid;
    if (_loadedFr != null && _loadedFr!.length >= 2) {
      final fr = _loadedFr!;
      origFrGrid = List<double>.generate(freqs.length, (i) {
        final f = freqs[i];
        double val = _interpCurve(fr, f);
        if (dfComp) {
          val -= AutoEqTargetLibrary.evaluateDfBaseline(f, rig: dfRig);
        }
        return val;
      });
      postEqFrGrid = List<double>.generate(
        freqs.length,
        (i) => origFrGrid![i] + analysis.magnitudeDb[i],
      );

      // Apply user Smoothing (1/12, 1/6, 1/3 oct)
      if (_smoothOctave > 0.0) {
        origFrGrid = AutoEqTargetLibrary.smoothGrid(
          freqs,
          origFrGrid,
          octaveFraction: _smoothOctave,
        );
        postEqFrGrid = AutoEqTargetLibrary.smoothGrid(
          freqs,
          postEqFrGrid,
          octaveFraction: _smoothOctave,
        );
      }

      // Normalize both Orig FR & Post-EQ by Orig FR's offset at _normHz so the
      // visible EQ delta (Post-EQ - Raw FR) remains 100% faithful at every frequency!
      if ((_normHz - 1000.0).abs() > 1.0) {
        int bestIdx = 0;
        double bestDist = double.infinity;
        for (int i = 0; i < freqs.length; i++) {
          final d = (freqs[i] - _normHz).abs();
          if (d < bestDist) {
            bestDist = d;
            bestIdx = i;
          }
        }
        final origOffset = origFrGrid[bestIdx];
        origFrGrid = origFrGrid.map((v) => v - origOffset).toList();
        postEqFrGrid = postEqFrGrid.map((v) => v - origOffset).toList();
      }
    }

    final prefBounds = (_showTarget &&
            _showPrefBounds &&
            _viewMode != _GraphViewMode.eqDelta)
        ? AutoEqTargetLibrary.evaluatePreferenceBounds(freqs, targetCurve)
        : null;

    final (fMinZoom, fMaxZoom) = _zoomBounds();
    final anyBandEnabled = _filters.any((f) => f.enabled);
    final phoneDisplay = _profileNameCtrl.text.trim().isEmpty
        ? 'Headphone'
        : _profileNameCtrl.text.trim();

    List<double> plotFreqs = freqs;
    List<double> plotTarget = targetCurve;
    List<double>? plotOrigFr = origFrGrid;
    List<double>? plotPostEqFr = postEqFrGrid;
    List<double> plotEqMag = analysis.magnitudeDb;
    if (_autoEqAppMode) {
      final proc = _appProcessResult ??
          AutoEqAppEngine.process(
            rawMeasurement: (_loadedFr != null && _loadedFr!.length >= 2)
                ? _loadedFr!
                : const [(freqHz: 20.0, db: 0.0), (freqHz: 20000.0, db: 0.0)],
            params: _appParams,
            isOverEar: _loadedFrRig == HangoutRigTool.headphones43ag7,
          );
      plotFreqs = proc.freqsHz;
      plotTarget = proc.targetDb;
      plotOrigFr = _loadedFr != null ? proc.smoothedDb : null;
      plotEqMag = _appOptResult != null && _appOptResult!.eqCurveDb.length == proc.freqsHz.length
          ? _appOptResult!.eqCurveDb
          : proc.equalizationDb;
      plotPostEqFr = _loadedFr != null
          ? List<double>.generate(
              proc.freqsHz.length,
              (i) => proc.smoothedDb[i] + plotEqMag[i],
            )
          : null;
    }

    final targetLegend = _autoEqAppMode
        ? '${_appParams.targetName} (AutoEq.app • Bass +${_appParams.bassBoostGain.toStringAsFixed(1)} dB)'
        : '$_activeTargetDisplay${(_tiltDb.abs() > 0.01 || _bassDb.abs() > 0.05) ? " (Tilt: ${_tiltDb.toStringAsFixed(1)}dB/Oct, Bass: ${formatSignedDb(_bassDb, suffix: "dB")})" : ""}';

    return LayoutBuilder(
      builder: (context, constraints) {
        final compactLayout =
            constraints.maxWidth < 1080 || constraints.maxHeight < 700;

        // Suite switcher, source import/export, and live apply command bar (2 rows)
        Widget rigTab(HangoutRigTool rig, Key key) {
          final active = !_autoEqAppMode && _activeRig == rig;
          return StudioPressable(
            key: key,
            semanticLabel: rig.shortLabel,
            selected: active,
            borderRadius: const BorderRadius.all(Radius.circular(2.5)),
            onPressed: () => _selectRigTool(rig),
            builder: (context, hovered, pressed, focused) {
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: active
                      ? AppColors.warning.withValues(alpha: 0.22)
                      : (hovered ? AppColors.surfaceHover : AppColors.recessedSurface),
                  borderRadius: BorderRadius.circular(2.5),
                  border: Border.all(
                    color: focused
                        ? AppColors.accent
                        : (active
                              ? AppColors.warning
                              : (hovered ? AppColors.hairlineHover : AppColors.hairline)),
                  ),
                ),
                child: Text(
                  rig.shortLabel,
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: active ? AppColors.enabledText : AppColors.subtitleText,
                  ),
                ),
              );
            },
          );
        }

        void copyEqualizerApoToClipboard() {
          if (_autoEqAppMode) {
            final opt = _appOptResult;
            if (opt != null && opt.filters.isNotEmpty) {
              Clipboard.setData(ClipboardData(
                text: DdcCodec.serializeEqualizerApo(
                  opt.filters,
                  preampDb: opt.preampDb,
                ),
              ));
              _setStatus('Copied AutoEq.app EqualizerAPO ParametricEQ.txt to clipboard.');
              return;
            }
            final proc = _appProcessResult;
            if (proc != null) {
              Clipboard.setData(ClipboardData(
                text: AutoEqAppEngine.exportForApp(
                  app: AutoEqAppEqApp.equalizerApoGraphic,
                  headphoneName: _profileNameCtrl.text.trim(),
                  preampDb: _computeAutoEqAppHeadroomPreamp(proc),
                  filters: const [],
                  processed: proc,
                ),
              ));
              _setStatus('Copied AutoEq.app EqualizerAPO GraphicEQ.txt to clipboard.');
              return;
            }
          }
          Clipboard.setData(ClipboardData(
            text: DdcCodec.serializeEqualizerApo(
              _filters,
              preampDb: _preampDb,
            ),
          ));
          _setStatus('Copied EqualizerAPO ParametricEQ.txt to clipboard.');
        }

        void copyWaveletToClipboard() {
          if (_autoEqAppMode && _appProcessResult != null) {
            final proc = _appProcessResult!;
            Clipboard.setData(ClipboardData(
              text: AutoEqAppEngine.exportForApp(
                app: AutoEqAppEqApp.wavelet,
                headphoneName: _profileNameCtrl.text.trim(),
                preampDb: _computeAutoEqAppHeadroomPreamp(proc),
                filters: const [],
                processed: proc,
              ),
            ));
            _setStatus('Copied AutoEq.app Wavelet 127-band GraphicEQ.txt to clipboard.');
            return;
          }
          Clipboard.setData(ClipboardData(
            text: AutoEqTargetLibrary.filtersToGraphicEqString(
              _filters,
              preampDb: _preampDb,
              wavelet127: true,
            ),
          ));
          _setStatus('Copied Wavelet 127-band GraphicEQ.txt to clipboard.');
        }

        final topBar = Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
          decoration: BoxDecoration(
            color: AppColors.cardBackground,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(color: AppColors.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Row 1: Measurement Rig / Mode Switcher + Profile Name + URL Import + Import/Export menu
              Wrap(
                spacing: 6,
                runSpacing: 5,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _labelTag('RIG'),
                  rigTab(HangoutRigTool.eqTool, const ValueKey('hangout_tool_eq')),
                  rigTab(HangoutRigTool.iem5128, const ValueKey('hangout_tool_5128')),
                  rigTab(HangoutRigTool.iem711, const ValueKey('hangout_tool_711')),
                  rigTab(HangoutRigTool.headphones43ag7, const ValueKey('hangout_tool_hp')),
                  StudioPressable(
                    key: const ValueKey('autoeq_app_mode_btn'),
                    semanticLabel: 'AutoEq.app mode',
                    selected: _autoEqAppMode,
                    borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                    onPressed: _enterAutoEqAppMode,
                    builder: (context, hovered, pressed, focused) {
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(
                          color: _autoEqAppMode
                              ? AppColors.accent.withValues(alpha: 0.24)
                              : (hovered ? AppColors.surfaceHover : AppColors.recessedSurface),
                          borderRadius: BorderRadius.circular(2.5),
                          border: Border.all(
                            color: focused || _autoEqAppMode
                                ? AppColors.accent
                                : (hovered ? AppColors.hairlineHover : AppColors.hairline),
                          ),
                        ),
                        child: Text(
                          'AutoEq.app',
                          style: TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: _autoEqAppMode
                                ? AppColors.enabledText
                                : AppColors.subtitleText,
                          ),
                        ),
                      );
                    },
                  ),
                  SizedBox(
                    width: 145,
                    child: TextBox(
                      controller: _profileNameCtrl,
                      placeholder: 'Headphone / IEM Name',
                    ),
                  ),
                  SizedBox(
                    width: compactLayout ? 180 : 210,
                    child: TextBox(
                      key: const ValueKey('autoeq_url_box'),
                      controller: _urlCtrl,
                      placeholder: 'Hangout.Audio / Squig.link URL or EQ...',
                      onSubmitted: (_) => _importHangoutUrl(),
                    ),
                  ),
                  Button(
                    onPressed: _importHangoutUrl,
                    child: const Text('Parse URL'),
                  ),
                  DropDownButton(
                    key: const ValueKey('autoeq_import_export_menu'),
                    title: const Text('Import / Export', style: TextStyle(fontSize: 11)),
                    items: [
                      MenuFlyoutItem(
                        leading: const Icon(FluentIcons.paste, size: 12),
                        text: const Text('Paste EQ Text...'),
                        onPressed: _showPasteEqDialog,
                      ),
                      MenuFlyoutItem(
                        leading: const Icon(FluentIcons.upload, size: 12),
                        text: const Text('Upload Headphone FR (.csv / .txt)'),
                        onPressed: () => _importLocalFile(asTarget: false),
                      ),
                      MenuFlyoutItem(
                        leading: const Icon(FluentIcons.upload, size: 12),
                        text: const Text('Upload Custom Target (.csv / .txt)'),
                        onPressed: () => _importLocalFile(asTarget: true),
                      ),
                      const MenuFlyoutSeparator(),
                      MenuFlyoutItem(
                        leading: const Icon(FluentIcons.share, size: 12),
                        text: const Text('Copy Hangout.Audio Share URL'),
                        onPressed: _copyShareUrl,
                      ),
                      MenuFlyoutItem(
                        leading: const Icon(FluentIcons.copy, size: 12),
                        text: const Text('Copy EqualizerAPO ParametricEQ.txt'),
                        onPressed: copyEqualizerApoToClipboard,
                      ),
                      MenuFlyoutItem(
                        leading: const Icon(FluentIcons.copy, size: 12),
                        text: const Text('Copy Wavelet 127-Band GraphicEQ.txt'),
                        onPressed: copyWaveletToClipboard,
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 5),
              // Row 2: Live DSP Apply targets + Preamp option
              Wrap(
                spacing: 6,
                runSpacing: 5,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'APPLY LIVE:',
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: AppColors.subtitleText,
                    ),
                  ),
                  FilledButton(
                    key: const ValueKey('autoeq_apply_peq'),
                    onPressed: _applyToParametricEq,
                    child: const Text('Apply to Parametric EQ'),
                  ),
                  Button(
                    key: const ValueKey('autoeq_apply_arbeq'),
                    onPressed: _applyToArbEq,
                    child: const Text('Apply to ArbEQ'),
                  ),
                  Button(
                    onPressed: _applyAsViperDdc,
                    child: const Text('Apply to ViPER-DDC (.vdc)'),
                  ),
                  Button(
                    onPressed: () => _applyAsConvolverIr(minimumPhase: true),
                    child: const Text('Convolver Min-Phase WAV'),
                  ),
                  Button(
                    onPressed: () => _applyAsConvolverIr(minimumPhase: false),
                    child: const Text('Linear-Phase WAV'),
                  ),
                  Checkbox(
                    checked: _applyPreampToOutput,
                    content: Text(
                      'Preamp to Out',
                      style: TextStyle(fontSize: 10.5, color: AppColors.subtitleText),
                    ),
                    onChanged: (v) =>
                        setState(() => _applyPreampToOutput = v ?? true),
                  ),
                ],
              ),
            ],
          ),
        );

        // Graph Toolbar + Frequency Response Canvas + Target Chips Strip
        final graphSection = Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: AppColors.cardBackground,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(color: AppColors.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Hangout.Audio-style top graph toolbar (single crisp horizontal strip)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    if (!_autoEqAppMode) ...[
                      _miniChip(
                        'DF-Comp',
                        _viewMode == _GraphViewMode.dfCompensated,
                        () => setState(
                            () => _viewMode = _GraphViewMode.dfCompensated),
                      ),
                      const SizedBox(width: 4),
                      _miniChip(
                        'Raw SPL',
                        _viewMode == _GraphViewMode.rawSpl,
                        () => setState(() => _viewMode = _GraphViewMode.rawSpl),
                      ),
                      const SizedBox(width: 4),
                    ],
                    _miniChip(
                      'EQ Δ',
                      _viewMode == _GraphViewMode.eqDelta,
                      () => setState(() => _viewMode =
                          _viewMode == _GraphViewMode.eqDelta
                              ? _GraphViewMode.dfCompensated
                              : _GraphViewMode.eqDelta),
                    ),
                    const SizedBox(width: 8),
                    _labelTag('SCALE'),
                    const SizedBox(width: 4),
                    for (final sc in const [(20.0, '40dB'), (25.0, '50dB'), (30.0, '60dB')]) ...[
                      _miniChip(
                        sc.$2,
                        (_ySpanDb - sc.$1).abs() < 0.5,
                        () => setState(() => _ySpanDb = sc.$1),
                      ),
                      const SizedBox(width: 4),
                    ],
                    if (!_autoEqAppMode) ...[
                      const SizedBox(width: 4),
                      _labelTag('NORM'),
                      const SizedBox(width: 4),
                      _miniChip(
                        '500Hz',
                        (_normHz - 500.0).abs() < 1.0,
                        () => setState(() => _normHz = 500.0),
                      ),
                      const SizedBox(width: 4),
                      _miniChip(
                        '800Hz',
                        (_normHz - 800.0).abs() < 1.0,
                        () => setState(() => _normHz = 800.0),
                      ),
                      const SizedBox(width: 4),
                      _miniChip(
                        '1kHz',
                        (_normHz - 1000.0).abs() < 1.0,
                        () => setState(() => _normHz = 1000.0),
                      ),
                      const SizedBox(width: 8),
                      _labelTag('SMOOTH'),
                      const SizedBox(width: 4),
                      for (final sm in const [(0.0, 'Off'), (1.0 / 12.0, '1/12'), (1.0 / 6.0, '1/6'), (1.0 / 3.0, '1/3')]) ...[
                        _miniChip(
                          sm.$2,
                          (_smoothOctave - sm.$1).abs() < 0.005,
                          () => setState(() => _smoothOctave = sm.$1),
                        ),
                        const SizedBox(width: 4),
                      ],
                    ],
                    const SizedBox(width: 6),
                    _labelTag('ZOOM'),
                    const SizedBox(width: 4),
                    _miniChip(
                      'Full',
                      _zoomBand == _GraphZoomBand.full,
                      () => setState(() => _zoomBand = _GraphZoomBand.full),
                    ),
                    const SizedBox(width: 4),
                    _miniChip(
                      'Bass',
                      _zoomBand == _GraphZoomBand.bass,
                      () => setState(() => _zoomBand = _GraphZoomBand.bass),
                    ),
                    const SizedBox(width: 4),
                    _miniChip(
                      'Mids',
                      _zoomBand == _GraphZoomBand.mids,
                      () => setState(() => _zoomBand = _GraphZoomBand.mids),
                    ),
                    const SizedBox(width: 4),
                    _miniChip(
                      'Treble',
                      _zoomBand == _GraphZoomBand.treble,
                      () => setState(() => _zoomBand = _GraphZoomBand.treble),
                    ),
                    const SizedBox(width: 8),
                    if (!_autoEqAppMode) ...[
                      _miniChip(
                        'Bounds',
                        _showPrefBounds,
                        () => setState(() => _showPrefBounds = !_showPrefBounds),
                        activeColor: const Color(0xFFF59E0B),
                      ),
                      const SizedBox(width: 4),
                    ],
                    _miniChip(
                      'EQ Curve',
                      _showEqDelta,
                      () => setState(() => _showEqDelta = !_showEqDelta),
                      activeColor: AppColors.accent,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 5),
              // Interactive CrinGraph Canvas
              Container(
                height: compactLayout ? 185 : 194,
                decoration: BoxDecoration(
                  color: AppColors.meterWell,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: AppColors.hairline),
                ),
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: RepaintBoundary(
                        child: MouseRegion(
                          onHover: (e) => _graphHover.value = e.localPosition,
                          onExit: (_) => _graphHover.value = null,
                          child: CustomPaint(
                            painter: _CrinGraphPainter(
                              freqsHz: plotFreqs,
                              fMin: fMinZoom,
                              fMax: fMaxZoom,
                              ySpanDb: _ySpanDb,
                              eqCurveDb: (_viewMode == _GraphViewMode.eqDelta ||
                                      _showEqDelta ||
                                      plotOrigFr == null)
                                  ? plotEqMag
                                  : null,
                              targetCurveDb: (_showTarget &&
                                      _viewMode != _GraphViewMode.eqDelta)
                                  ? plotTarget
                                  : null,
                              prefUpperDb: _autoEqAppMode ? null : prefBounds?.upper,
                              prefLowerDb: _autoEqAppMode ? null : prefBounds?.lower,
                              origFrDb: _viewMode == _GraphViewMode.eqDelta
                                  ? null
                                  : plotOrigFr,
                              postEqFrDb: _viewMode == _GraphViewMode.eqDelta
                                  ? null
                                  : plotPostEqFr,
                              eqColor: AppColors.accent,
                              hoverListenable: _graphHover,
                            ),
                            size: Size.infinite,
                          ),
                        ),
                      ),
                    ),
                    // Hangout.Audio-style stacked legend in bottom-right corner
                    Positioned(
                      left: 44,
                      right: 10,
                      bottom: 24,
                      child: Align(
                        alignment: Alignment.bottomRight,
                        child: IgnorePointer(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xC8090C11),
                              borderRadius: BorderRadius.circular(5),
                              border: Border.all(color: AppColors.hairline),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_showTarget &&
                                    _viewMode != _GraphViewMode.eqDelta)
                                  _legendLine(
                                    targetLegend,
                                    const Color(0xFF94A3B8),
                                    dashed: true,
                                  ),
                                if (plotOrigFr != null &&
                                    _viewMode != _GraphViewMode.eqDelta) ...[
                                  _legendLine(
                                    '$phoneDisplay (AVG)',
                                    const Color(0xFF38BDF8),
                                  ),
                                  _legendLine(
                                    '$phoneDisplay EQ (AVG)',
                                    const Color(0xFF22C55E),
                                  ),
                                ],
                                if (_viewMode == _GraphViewMode.eqDelta ||
                                    _showEqDelta ||
                                    plotOrigFr == null)
                                  _legendLine(
                                    _autoEqAppMode ? 'Equalization' : 'PEQ Delta',
                                    AppColors.accent,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (!_autoEqAppMode) ...[
                const SizedBox(height: 5),
                // Hangout.Audio Rig-Aware Bottom Target Preset Chips (single crisp horizontal strip)
                if (_activeRig == HangoutRigTool.eqTool)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            _labelTag('ACOUSTIC GUIDE'),
                            const SizedBox(width: 6),
                            for (int idx = 0; idx < HangoutEqTool.subBandGuides.length; idx++) ...[
                              _miniChip(
                                HangoutEqTool.subBandGuides[idx].label,
                                _selectedSubBandIdx == idx,
                                () => setState(() {
                                  _selectedSubBandIdx =
                                      _selectedSubBandIdx == idx ? null : idx;
                                }),
                                activeColor: const Color(0xFFF59E0B),
                              ),
                              const SizedBox(width: 5),
                            ],
                          ],
                        ),
                      ),
                      if (_selectedSubBandIdx != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            '${HangoutEqTool.subBandGuides[_selectedSubBandIdx!].label} '
                            '(${HangoutEqTool.subBandGuides[_selectedSubBandIdx!].minHz.round()}–'
                            '${HangoutEqTool.subBandGuides[_selectedSubBandIdx!].maxHz >= 1000 ? "${(HangoutEqTool.subBandGuides[_selectedSubBandIdx!].maxHz / 1000).toStringAsFixed(1)}k" : HangoutEqTool.subBandGuides[_selectedSubBandIdx!].maxHz.round()} Hz): '
                            '${HangoutEqTool.subBandGuides[_selectedSubBandIdx!].description}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              color: AppColors.subtitleText,
                            ),
                          ),
                        ),
                    ],
                  )
                else
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _labelTag(
                          _activeRig == HangoutRigTool.iem5128
                              ? 'DIFFUSE FIELD'
                              : 'NEUTRAL',
                        ),
                        const SizedBox(width: 5),
                        for (final t in AutoEqTargetLibrary.dfTargetsForRig(_activeRig)) ...[
                          _miniChip(
                            t,
                            _customTargetName.isEmpty && _targetName == t,
                            () => setState(() {
                              _customTargetFr = null;
                              _customTargetName = '';
                              _targetName = t;
                            }),
                            activeColor: const Color(0xFFF59E0B),
                          ),
                          const SizedBox(width: 5),
                        ],
                        const SizedBox(width: 6),
                        _labelTag('PREFERENCE'),
                        const SizedBox(width: 5),
                        for (final t in AutoEqTargetLibrary.prefTargetsForRig(_activeRig)) ...[
                          _miniChip(
                            t.replaceAll(' (B&K 5128)', ''),
                            _customTargetName.isEmpty && _targetName == t,
                            () => setState(() {
                              _customTargetFr = null;
                              _customTargetName = '';
                              _targetName = t;
                            }),
                            activeColor: AppColors.accent,
                          ),
                          const SizedBox(width: 5),
                        ],
                      ],
                    ),
                  ),
              ],
            ],
          ),
        );

        // Left Panel: AutoEq DB Browser
        final dbPanel = Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppColors.cardBackground,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(color: AppColors.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'AutoEq DB (${_allProfiles.length})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.enabledText,
                      ),
                    ),
                  ),
                  Tooltip(
                    message: 'Refresh AutoEq GitHub Index',
                    child: IconButton(
                      icon: const Icon(FluentIcons.refresh, size: 12),
                      onPressed: _loadingDb
                          ? null
                          : () => _loadDatabase(forceRefresh: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              TextBox(
                key: const ValueKey('autoeq_search_box'),
                controller: _searchCtrl,
                placeholder:
                    'Search 8,855+ IEM / Over-Ear (Daybreak, HD600, Blessing)...',
                onChanged: (v) => setState(() => _applySearch(v)),
              ),
              const SizedBox(height: 6),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final src in _sourceFilters)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: _miniChip(
                          src,
                          _selectedSourceFilter == src,
                          () => setState(() {
                            _selectedSourceFilter = src;
                            _applySearch(_searchCtrl.text);
                          }),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final ff in _formFilters) ...[
                      _miniChip(
                        ff,
                        _selectedFormFilter == ff,
                        () => setState(() {
                          _selectedFormFilter = ff;
                          _applySearch(_searchCtrl.text);
                        }),
                      ),
                      const SizedBox(width: 4),
                    ],
                    Text(
                      '${_filteredProfiles.length} shown',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 9,
                        color: AppColors.disabledText,
                      ),
                    ),
                  ],
                ),
              ),
              if (_dbError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    _dbError!,
                    style: TextStyle(fontSize: 9.5, color: AppColors.warning),
                  ),
                ),
              const SizedBox(height: 6),
              if (_busyFetch)
                const Padding(
                  padding: EdgeInsets.only(bottom: 6),
                  child: ProgressBar(),
                ),
              Expanded(
                child: _loadingDb
                    ? const Center(child: ProgressRing())
                    : ListView.builder(
                        itemCount: _filteredProfiles.length,
                        itemExtent: 42,
                        itemBuilder: (ctx, i) {
                          final p = _filteredProfiles[i];
                          return HoverButton(
                            onPressed: _busyFetch
                                ? null
                                : () => _loadAutoEqProfile(p),
                            builder: (ctx, states) => Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: states.isHovered
                                    ? Colors.white.withValues(alpha: 0.05)
                                    : Colors.transparent,
                                border: Border(
                                  bottom: BorderSide(
                                    color: AppColors.hairline
                                        .withValues(alpha: 0.4),
                                  ),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Text(
                                          p.name,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                            color: AppColors.enabledText,
                                          ),
                                        ),
                                        Text(
                                          '${p.source} • ${p.formFactor}',
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 9.5,
                                            color: p.isBuiltin
                                                ? AppColors.accentText
                                                : AppColors.subtitleText,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Text(
                                    'Load',
                                    style: TextStyle(
                                      fontFamily: 'Consolas',
                                      fontSize: 10,
                                      color: AppColors.accentText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        );

        // Center Panel: Hangout.Audio Easy EQ / Parametric Equalizer Table
        final showEasyEqConsole =
            _activeRig == HangoutRigTool.eqTool && _eqToolEasyMode;

        final easyEqBody = Expanded(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Hangout.Audio Easy EQ (Bass LSQ @ ${_easyBassThicknessHz.round()} Hz • Brightness HSQ @ 1400 Hz • Q 0.7)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10, color: AppColors.subtitleText),
                ),
                const SizedBox(height: 6),
                _prefSlider(
                  'Bass',
                  formatSignedDb(_easyBassDb),
                  _easyBassDb,
                  -15.0,
                  15.0,
                  (v) {
                    _easyBassDb = (v * 2.0).round() / 2.0;
                    _rebuildEasyEq();
                  },
                ),
                _prefSlider(
                  'Bright',
                  formatSignedDb(_easyBrightnessDb),
                  _easyBrightnessDb,
                  -15.0,
                  15.0,
                  (v) {
                    _easyBrightnessDb = (v * 2.0).round() / 2.0;
                    _rebuildEasyEq();
                  },
                ),
                _prefSlider(
                  'Thick',
                  '${_easyBassThicknessHz.round()} Hz',
                  _easyBassThicknessHz,
                  20.0,
                  400.0,
                  (v) {
                    _easyBassThicknessHz = v.roundToDouble();
                    _rebuildEasyEq();
                  },
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 48, right: 54, bottom: 5),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '20Hz (Thin)',
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 9,
                          color: AppColors.disabledText,
                        ),
                      ),
                      Text(
                        '400Hz (Thick)',
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 9,
                          color: AppColors.disabledText,
                        ),
                      ),
                    ],
                  ),
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    FilledButton(
                      key: const ValueKey('hangout_flatten_btn'),
                      onPressed: _flattenHeadphonesForEasyEq,
                      child: const Text('Flatten my headphones'),
                    ),
                    Button(
                      key: const ValueKey('hangout_eq_reset_btn'),
                      onPressed: _resetEqToHangoutDefault,
                      child: const Text('EQ Reset'),
                    ),
                    Button(
                      onPressed: _filters.isEmpty ? null : _saveEqToFile,
                      child: const Text('Save EQ'),
                    ),
                    if (_undoFilters != null)
                      Button(
                        onPressed: _restoreUndo,
                        child: const Text('Undo'),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.recessedSurface,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: AppColors.hairline),
                  ),
                  child: Text(
                    '${_filters.length} active filter(s) • '
                    '${_easyFlattenBase != null ? "Flattened (${_easyFlattenBase!.length} bands) + Easy Shelves" : "Easy Bass/Brightness Shelves"} '
                    '• Switch to "Advanced EQ" to inspect or fine-tune individual bands.',
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 9.5,
                      color: AppColors.subtitleText,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );

        final peqPanel = Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppColors.cardBackground,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(color: AppColors.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (_activeRig == HangoutRigTool.eqTool) ...[
                        _miniChip(
                          'Easy EQ',
                          _eqToolEasyMode,
                          () => setState(() => _eqToolEasyMode = true),
                          activeColor: const Color(0xFFF59E0B),
                          key: const ValueKey('hangout_easy_eq_tab'),
                        ),
                        _miniChip(
                          'Advanced EQ (${_filters.length})',
                          !_eqToolEasyMode,
                          () => setState(() => _eqToolEasyMode = false),
                          activeColor: AppColors.accent,
                          key: const ValueKey('hangout_adv_eq_tab'),
                        ),
                      ] else
                        Text(
                          'Parametric EQ (${_filters.length})',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppColors.enabledText,
                          ),
                        ),
                      StudioPressable(
                        semanticLabel: 'Edit Pre-amp Gain ${_preampDb.toStringAsFixed(1)} dB',
                        borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                        onPressed: () => _editNumberValue(
                          title: 'Pre-amp Gain (dB)',
                          current: _preampDb,
                          min: -24.0,
                          max: 12.0,
                          decimals: 2,
                          unit: 'dB',
                          onSaved: (v) {
                            _autoPreamp = false;
                            _preampDb = v;
                          },
                        ),
                        builder: (context, hovered, pressed, focused) {
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: hovered
                                  ? AppColors.surfaceHover
                                  : AppColors.recessedSurface,
                              borderRadius: BorderRadius.circular(2.5),
                              border: Border.all(
                                color: focused
                                    ? AppColors.accent
                                    : (hovered ? AppColors.hairlineHover : AppColors.hairline),
                              ),
                            ),
                            child: LockedTextWidth(
                              sizerSamples: const ['Pre-amp: -24.0 dB'],
                              style: const TextStyle(
                                fontFamily: 'Consolas',
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                              child: Text(
                                'Pre-amp: ${_preampDb.toStringAsFixed(1)} dB',
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  fontFamily: 'Consolas',
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                  color: _preampDb < 0
                                      ? AppColors.warning
                                      : AppColors.enabledText,
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                  if (!showEasyEqConsole)
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        Button(
                          onPressed: _filters.length >= 10
                              ? null
                              : () => setState(() {
                                    _filters.add(DdcCalibrationPoint(
                                      type: DdcFilterType.peaking,
                                      freqHz: 1000,
                                      bandwidth:
                                          DdcCalibrationPoint.qToBandwidth(1.4),
                                      gainDb: 0.0,
                                    ));
                                  }),
                          child: const Text('+ Band', style: TextStyle(fontSize: 11)),
                        ),
                        Button(
                          onPressed: _filters.length < 2
                              ? null
                              : () => setState(() {
                                    _filters.sort(
                                        (a, b) => a.freqHz.compareTo(b.freqHz));
                                  }),
                          child: const Text('Sort', style: TextStyle(fontSize: 11)),
                        ),
                        Button(
                          onPressed: _filters.isEmpty
                              ? null
                              : () => setState(() {
                                    final next = !anyBandEnabled;
                                    for (final f in _filters) {
                                      f.enabled = next;
                                    }
                                    _recalcAutoPreamp();
                                  }),
                          child: LockedTextWidth(
                            sizerSamples: const ['Disable', 'Enable'],
                            style: const TextStyle(fontSize: 11),
                            child: Text(
                              anyBandEnabled ? 'Disable' : 'Enable',
                              maxLines: 1,
                              softWrap: false,
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                        ),
                        Button(
                          onPressed: _filters.isEmpty ? null : _saveEqToFile,
                          child: const Text('Save EQ', style: TextStyle(fontSize: 11)),
                        ),
                        if (_undoFilters != null)
                          Button(
                            onPressed: _restoreUndo,
                            child: const Text('Undo', style: TextStyle(fontSize: 11)),
                          ),
                        Button(
                          onPressed: _filters.isEmpty
                              ? null
                              : () {
                                  _snapshotUndo();
                                  setState(() {
                                    _filters.clear();
                                    _preampDb = 0.0;
                                  });
                                },
                          child: const Text('Clear', style: TextStyle(fontSize: 11)),
                        ),
                      ],
                    ),
                ],
              ),
              const SizedBox(height: 6),
              if (showEasyEqConsole)
                easyEqBody
              else ...[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Row(
                    children: [
                      const SizedBox(width: 24),
                      Expanded(flex: 2, child: _colHdr('Type')),
                      Expanded(flex: 3, child: _colHdr('Freq (Hz)')),
                      Expanded(flex: 3, child: _colHdr('Gain (dB)')),
                      Expanded(flex: 2, child: _colHdr('Q')),
                      const SizedBox(width: 28),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                  itemCount: _filters.length,
                  itemExtent: 34,
                  itemBuilder: (ctx, i) {
                    final f = _filters[i];
                    return Row(
                      children: [
                        Checkbox(
                          checked: f.enabled,
                          onChanged: (v) => setState(() {
                            f.enabled = v ?? true;
                            _recalcAutoPreamp();
                          }),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          flex: 2,
                          child: StudioPressable(
                            semanticLabel: 'Cycle band ${i + 1} filter type ${f.type.shortCode}',
                            borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                            onPressed: () {
                              const cycle = [
                                DdcFilterType.peaking,
                                DdcFilterType.lowShelf,
                                DdcFilterType.highShelf,
                                DdcFilterType.lowPass,
                                DdcFilterType.highPass,
                              ];
                              final cur = cycle.indexOf(f.type);
                              setState(() {
                                f.type = cycle[(cur + 1) % cycle.length];
                                _recalcAutoPreamp();
                              });
                            },
                            builder: (context, hovered, pressed, focused) {
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: hovered
                                      ? AppColors.surfaceHover
                                      : AppColors.recessedSurface,
                                  borderRadius: BorderRadius.circular(2.5),
                                  border: Border.all(
                                    color: focused
                                        ? AppColors.accent
                                        : (hovered ? AppColors.hairlineHover : AppColors.hairline),
                                  ),
                                ),
                                child: Text(
                                  f.type.shortCode,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontFamily: 'Consolas',
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.accentText,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          flex: 3,
                          child: _inlineNumChip(
                            '${f.freqHz.round()}',
                            onTapValue: () => _editNumberValue(
                              title: 'Band ${i + 1} Frequency (Hz)',
                              current: f.freqHz,
                              min: 20.0,
                              max: 20000.0,
                              decimals: 1,
                              unit: 'Hz',
                              onSaved: (v) {
                                f.freqHz = v;
                                _recalcAutoPreamp();
                              },
                            ),
                            onStep: (delta) => setState(() {
                              final step = f.freqHz >= 1000
                                  ? 100.0
                                  : (f.freqHz >= 200 ? 10.0 : 5.0);
                              f.freqHz =
                                  (f.freqHz + delta * step).clamp(20.0, 20000.0);
                              _recalcAutoPreamp();
                            }),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          flex: 3,
                          child: _inlineNumChip(
                            formatSignedDb(f.gainDb, suffix: ''),
                            valueColor: f.gainDb > 0
                                ? const Color(0xFF34D399)
                                : (f.gainDb < 0
                                    ? const Color(0xFFF87171)
                                    : AppColors.enabledText),
                            onTapValue: () => _editNumberValue(
                              title: 'Band ${i + 1} Gain (dB)',
                              current: f.gainDb,
                              min: -24.0,
                              max: 24.0,
                              decimals: 1,
                              unit: 'dB',
                              onSaved: (v) {
                                f.gainDb = v;
                                _recalcAutoPreamp();
                              },
                            ),
                            onStep: (delta) => setState(() {
                              f.gainDb = ((f.gainDb + delta * 0.5) * 10)
                                      .round()
                                      .clamp(-240, 240) /
                                  10.0;
                              _recalcAutoPreamp();
                            }),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          flex: 2,
                          child: _inlineNumChip(
                            f.qFactor.toStringAsFixed(2),
                            onTapValue: () => _editNumberValue(
                              title: 'Band ${i + 1} Q Factor',
                              current: f.qFactor,
                              min: 0.1,
                              max: 12.0,
                              decimals: 2,
                              unit: '',
                              onSaved: (v) {
                                f.qFactor = v;
                                _recalcAutoPreamp();
                              },
                            ),
                            onStep: (delta) => setState(() {
                              f.qFactor =
                                  (f.qFactor + delta * 0.1).clamp(0.1, 12.0);
                              _recalcAutoPreamp();
                            }),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(FluentIcons.delete, size: 11),
                          onPressed: () => setState(() {
                            _filters.removeAt(i);
                            _recalcAutoPreamp();
                          }),
                        ),
                      ],
                    );
                  },
                ),
              ),
              ],
            ],
          ),
        );

        // Right Panel: Target Adjustments & Hangout.Audio AutoEQ Bounds Optimizer
        final targetScrollBody = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Target & AutoEQ',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppColors.enabledText,
                    ),
                  ),
                ),
                Checkbox(
                  checked: _showTarget,
                  content: const Text(
                    'Show',
                    style: TextStyle(fontSize: 10.5),
                  ),
                  onChanged: (v) => setState(() => _showTarget = v ?? true),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ComboBox<String>(
              isExpanded: true,
              value: AutoEqTargetLibrary.targetNames.contains(_targetName)
                  ? _targetName
                  : AutoEqTargetLibrary.targetNames.first,
              items: AutoEqTargetLibrary.targetNames
                  .map((t) => ComboBoxItem(
                        value: t,
                        child: Text(
                          t,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11),
                        ),
                      ))
                  .toList(),
              onChanged: (v) {
                if (v != null) {
                  setState(() {
                    _customTargetFr = null;
                    _customTargetName = '';
                    _targetName = v;
                  });
                }
              },
            ),
            const SizedBox(height: 6),
            _prefSlider(
              'Tilt',
              '${_tiltDb.toStringAsFixed(1)} dB/o',
              _tiltDb,
              -1.5,
              1.5,
              (v) => setState(() => _tiltDb = (v * 10).round() / 10.0),
            ),
            _prefSlider(
              'Bass',
              formatSignedDb(_bassDb),
              _bassDb,
              -6,
              15,
              (v) => setState(() => _bassDb = (v * 2).round() / 2.0),
            ),
            _prefSlider(
              'Treble',
              formatSignedDb(_trebleDb),
              _trebleDb,
              -6,
              6,
              (v) => setState(() => _trebleDb = (v * 2).round() / 2.0),
            ),
            _prefSlider(
              'Ear',
              formatSignedDb(_earDb),
              _earDb,
              -6,
              6,
              (v) => setState(() => _earDb = (v * 2).round() / 2.0),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Button(
                onPressed: () => setState(() {
                  _tiltDb = 0.0;
                  _bassDb = 0.0;
                  _trebleDb = 0.0;
                  _earDb = 0.0;
                }),
                child: const Text(
                  'Remove Adjustments',
                  style: TextStyle(fontSize: 10),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Container(height: 1, color: AppColors.hairline),
            const SizedBox(height: 6),
            // Editable Freq / Gain / Q range bounds (matching Hangout.Audio!)
            _rangeRow(
              'Freq Range',
              '${_optMinFreq.round()}',
              '${_optMaxFreq.round()}',
              onTapMin: () => _editNumberValue(
                title: 'AutoEQ Min Frequency (Hz)',
                current: _optMinFreq,
                min: 20,
                max: 2000,
                decimals: 0,
                unit: 'Hz',
                onSaved: (v) {
                  _optMinFreq = v;
                  if (_optMaxFreq < _optMinFreq + 100) {
                    _optMaxFreq = (_optMinFreq + 100).clamp(1000, 20000);
                  }
                },
              ),
              onTapMax: () => _editNumberValue(
                title: 'AutoEQ Max Frequency (Hz)',
                current: _optMaxFreq,
                min: 1000,
                max: 20000,
                decimals: 0,
                unit: 'Hz',
                onSaved: (v) {
                  _optMaxFreq = v;
                  if (_optMinFreq > _optMaxFreq - 100) {
                    _optMinFreq = (_optMaxFreq - 100).clamp(20, 2000);
                  }
                },
              ),
            ),
            _rangeRow(
              'Gain Range',
              '${_optMinGain.round()}',
              '${_optMaxGain.round()}',
              onTapMin: () => _editNumberValue(
                title: 'AutoEQ Min Gain (dB)',
                current: _optMinGain,
                min: -24,
                max: 0,
                decimals: 1,
                unit: 'dB',
                onSaved: (v) {
                  _optMinGain = v;
                  if (_optMaxGain < _optMinGain + 1.0) {
                    _optMaxGain = (_optMinGain + 1.0).clamp(0, 24);
                  }
                },
              ),
              onTapMax: () => _editNumberValue(
                title: 'AutoEQ Max Gain (dB)',
                current: _optMaxGain,
                min: 0,
                max: 24,
                decimals: 1,
                unit: 'dB',
                onSaved: (v) {
                  _optMaxGain = v;
                  if (_optMinGain > _optMaxGain - 1.0) {
                    _optMinGain = (_optMaxGain - 1.0).clamp(-24, 0);
                  }
                },
              ),
            ),
            _rangeRow(
              'Q Range',
              _optMinQ.toStringAsFixed(1),
              _optMaxQ.toStringAsFixed(1),
              onTapMin: () => _editNumberValue(
                title: 'AutoEQ Min Q',
                current: _optMinQ,
                min: 0.2,
                max: 4.0,
                decimals: 2,
                unit: '',
                onSaved: (v) {
                  _optMinQ = v;
                  if (_optMaxQ < _optMinQ + 0.1) {
                    _optMaxQ = (_optMinQ + 0.1).clamp(0.5, 10.0);
                  }
                },
              ),
              onTapMax: () => _editNumberValue(
                title: 'AutoEQ Max Q',
                current: _optMaxQ,
                min: 0.5,
                max: 10.0,
                decimals: 2,
                unit: '',
                onSaved: (v) {
                  _optMaxQ = v;
                  if (_optMinQ > _optMaxQ - 0.1) {
                    _optMinQ = (_optMaxQ - 0.1).clamp(0.2, 4.0);
                  }
                },
              ),
            ),
            _prefSlider(
              'Bands',
              '$_optBands',
              _optBands.toDouble(),
              3,
              10,
              (v) => setState(() => _optBands = v.round()),
            ),
            if (_loadedFrName.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  'Measured FR: $_loadedFrName',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 9.5, color: AppColors.accentText),
                ),
              ),
          ],
        );

        final optimizerButton = FilledButton(
          key: const ValueKey('autoeq_run_optimizer'),
          onPressed: _runAutoEqOptimizer,
          child: Text(
            _loadedFr != null
                ? 'AutoEQ (Optimize FR to Target)'
                : 'Fit Tone Adjustments Only',
          ),
        );

        final targetPanel = Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppColors.cardBackground,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(color: AppColors.hairline),
          ),
          child: compactLayout
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    targetScrollBody,
                    const SizedBox(height: 6),
                    optimizerButton,
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: SingleChildScrollView(child: targetScrollBody),
                    ),
                    const SizedBox(height: 6),
                    optimizerButton,
                  ],
                ),
        );

        final statusLine = _statusMsg == null
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Text(
                  _statusMsg!,
                  style: TextStyle(
                    fontSize: 11,
                    color: _statusErr ? AppColors.danger : AppColors.success,
                  ),
                ),
              );

        final autoEqAppCard = Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppColors.cardBackground,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(color: AppColors.hairline),
          ),
          child: AutoEqAppPanel(
            params: _appParams,
            selectedApp: _appSelectedEq,
            processed: _appProcessResult,
            optimization: _appOptResult,
            soundProfiles: _appSoundProfiles,
            selectedSoundProfileName: _appSelectedSoundProfile,
            onParamsChanged: (next) {
              setState(() {
                _appParams = next;
                _appOptResult = null;
                _recomputeAutoEqAppProcess();
              });
            },
            onAppChanged: (nextApp) {
              setState(() {
                _appSelectedEq = nextApp;
                _appOptResult = null;
              });
            },
            customParametricSpecs: _appCustomSpecs,
            onCustomParametricSpecsChanged: (nextSpecs) {
              setState(() {
                _appCustomSpecs = nextSpecs;
                _appOptResult = null;
              });
            },
            convolutionOptions: _appConvOptions,
            onConvolutionOptionsChanged: (nextConv) {
              setState(() {
                _appConvOptions = nextConv;
                _appOptResult = null;
              });
            },
            onOptimize: _runAutoEqAppOptimize,
            onCopyExport: () {
              final opt = _appOptResult;
              if (opt == null) return;
              Clipboard.setData(ClipboardData(text: opt.exportText));
              _setStatus('Copied ${opt.app.label} preset to clipboard.');
            },
            onSaveExport: _saveAutoEqAppExport,
            onSelectSoundProfile: (name) {
              setState(() {
                _appSelectedSoundProfile = name;
                if (name == 'Default') {
                  _appParams = AutoEqAppParams.forTarget(_appParams.targetName);
                } else {
                  final match = _appSoundProfiles.where((p) => p.name == name);
                  if (match.isNotEmpty) {
                    _appParams = match.first.params;
                  }
                }
                _appOptResult = null;
                _recomputeAutoEqAppProcess();
              });
            },
            onSaveSoundProfile: (name) async {
              if (name == 'Default') return;
              setState(() {
                _appSoundProfiles.removeWhere((p) => p.name == name);
                _appSoundProfiles.add(
                  AutoEqAppSoundProfile(name: name, params: _appParams),
                );
                _appSelectedSoundProfile = name;
              });
              await _persistAutoEqSoundProfiles();
              _setStatus('Saved AutoEq.app Sound Profile "$name".');
            },
            onDeleteSoundProfile: (name) async {
              setState(() {
                _appSoundProfiles.removeWhere((p) => p.name == name);
                if (_appSelectedSoundProfile == name) {
                  _appSelectedSoundProfile = 'Default';
                }
              });
              await _persistAutoEqSoundProfiles();
              _setStatus('Deleted Sound Profile "$name".');
            },
          ),
        );

        if (compactLayout) {
          return ScaffoldPage.scrollable(
            padding: const EdgeInsets.all(10),
            children: [
              topBar,
              statusLine,
              const SizedBox(height: 8),
              graphSection,
              const SizedBox(height: 8),
              if (_autoEqAppMode) ...[
                autoEqAppCard,
                const SizedBox(height: 8),
                SizedBox(height: 240, child: dbPanel),
              ] else ...[
                SizedBox(height: 260, child: peqPanel),
                const SizedBox(height: 8),
                SizedBox(height: 240, child: dbPanel),
                const SizedBox(height: 8),
                targetPanel,
              ],
            ],
          );
        }

        return ScaffoldPage(
          padding: const EdgeInsets.all(8),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              topBar,
              statusLine,
              const SizedBox(height: 6),
              graphSection,
              const SizedBox(height: 6),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 4, child: dbPanel),
                    const SizedBox(width: 8),
                    if (_autoEqAppMode)
                      Expanded(flex: 10, child: autoEqAppCard)
                    else ...[
                      Expanded(flex: 6, child: peqPanel),
                      const SizedBox(width: 8),
                      Expanded(flex: 4, child: targetPanel),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _labelTag(String text) => Text(
        text,
        style: TextStyle(
          fontFamily: 'Consolas',
          fontSize: 8.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
          color: AppColors.disabledText,
        ),
      );

  Widget _miniChip(
    String label,
    bool active,
    VoidCallback onTap, {
    Color? activeColor,
    Key? key,
  }) {
    final col = activeColor ?? AppColors.accent;
    return StudioPressable(
      key: key,
      semanticLabel: label,
      selected: active,
      borderRadius: const BorderRadius.all(Radius.circular(2.5)),
      onPressed: onTap,
      builder: (context, hovered, pressed, focused) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: active
                ? col.withValues(alpha: 0.22)
                : (hovered ? AppColors.surfaceHover : AppColors.recessedSurface),
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(
              color: focused
                  ? AppColors.accent
                  : (active
                        ? col
                        : (hovered ? AppColors.hairlineHover : AppColors.hairline)),
              width: 0.8,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 9.0,
              fontWeight: FontWeight.w600,
              color: active ? AppColors.enabledText : AppColors.subtitleText,
            ),
          ),
        );
      },
    );
  }

  Widget _legendLine(String text, Color col, {bool dashed = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 12,
            height: dashed ? 1.5 : 2.5,
            decoration: BoxDecoration(
              color: col,
              borderRadius: BorderRadius.circular(1),
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 9.0,
                fontWeight: FontWeight.w700,
                color: col,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _colHdr(String text) => Text(
        text,
        style: TextStyle(
          fontFamily: 'Consolas',
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          color: AppColors.disabledText,
        ),
      );

  Widget _rangeRow(
    String label,
    String minText,
    String maxText, {
    required VoidCallback onTapMin,
    required VoidCallback onTapMax,
  }) {
    Widget box(String txt, String bound, VoidCallback onTap) => Expanded(
          child: StudioPressable(
            semanticLabel: '$label $bound $txt',
            borderRadius: const BorderRadius.all(Radius.circular(2.5)),
            onPressed: onTap,
            builder: (context, hovered, pressed, focused) {
              return Container(
                height: 22,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: hovered ? AppColors.surfaceHover : AppColors.recessedSurface,
                  borderRadius: BorderRadius.circular(2.5),
                  border: Border.all(
                    color: focused
                        ? AppColors.accent
                        : (hovered ? AppColors.hairlineHover : AppColors.hairline),
                  ),
                ),
                child: Text(
                  txt,
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.enabledText,
                  ),
                ),
              );
            },
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        children: [
          SizedBox(
            width: 68,
            child: Text(
              label,
              style: TextStyle(fontSize: 10, color: AppColors.subtitleText),
            ),
          ),
          box(minText, 'min', onTapMin),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text('–', style: TextStyle(color: AppColors.disabledText)),
          ),
          box(maxText, 'max', onTapMax),
        ],
      ),
    );
  }

  Widget _inlineNumChip(
    String label, {
    Color? valueColor,
    required VoidCallback onTapValue,
    required ValueChanged<int> onStep,
  }) {
    return Container(
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: 3),
      decoration: BoxDecoration(
        color: AppColors.recessedSurface,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Row(
        children: [
          StudioPressable(
            semanticLabel: 'Decrease value $label',
            onPressed: () => onStep(-1),
            builder: (c, h, p, f) => Icon(
              FluentIcons.chevron_left,
              size: 9,
              color: h ? AppColors.enabledText : AppColors.subtitleText,
            ),
          ),
          Expanded(
            child: Tooltip(
              message: 'Click to type exact value',
              child: StudioPressable(
                semanticLabel: 'Edit value $label',
                cursor: SystemMouseCursors.text,
                onPressed: onTapValue,
                builder: (c, h, p, f) => Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    decoration: f ? TextDecoration.underline : null,
                    color: valueColor ?? AppColors.enabledText,
                  ),
                ),
              ),
            ),
          ),
          StudioPressable(
            semanticLabel: 'Increase value $label',
            onPressed: () => onStep(1),
            builder: (c, h, p, f) => Icon(
              FluentIcons.chevron_right,
              size: 9,
              color: h ? AppColors.enabledText : AppColors.subtitleText,
            ),
          ),
        ],
      ),
    );
  }

  Widget _prefSlider(
    String label,
    String readout,
    double val,
    double min,
    double max,
    ValueChanged<double> onChanged,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          SizedBox(
            width: 44,
            child: Text(
              label,
              style: TextStyle(fontSize: 10.5, color: AppColors.subtitleText),
            ),
          ),
          Expanded(
            child: StudioSlider(
              value: val.clamp(min, max),
              min: min,
              max: max,
              height: 20,
              thumbRadius: 5.5,
              showCenterTick: min < 0 && max > 0,
              onChanged: onChanged,
            ),
          ),
          const SizedBox(width: 4),
          SizedBox(
            width: 50,
            child: Text(
              readout,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 9.5,
                color: AppColors.enabledText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CrinGraphPainter extends CustomPainter {
  final List<double> freqsHz;
  final double fMin;
  final double fMax;
  final double ySpanDb;
  final List<double>? eqCurveDb;
  final List<double>? targetCurveDb;
  final List<double>? prefUpperDb;
  final List<double>? prefLowerDb;
  final List<double>? origFrDb;
  final List<double>? postEqFrDb;
  final Color eqColor;
  final ValueNotifier<Offset?> hoverListenable;

  _CrinGraphPainter({
    required this.freqsHz,
    required this.fMin,
    required this.fMax,
    required this.ySpanDb,
    this.eqCurveDb,
    this.targetCurveDb,
    this.prefUpperDb,
    this.prefLowerDb,
    this.origFrDb,
    this.postEqFrDb,
    required this.eqColor,
    required this.hoverListenable,
  }) : super(repaint: hoverListenable);

  static void _drawCached(
    Canvas canvas,
    String text,
    TextStyle style,
    Offset Function(TextPainter tp) pos,
  ) {
    final tp = StudioTextCache.get(text, style);
    tp.paint(canvas, pos(tp));
  }

  static void _drawEphemeral(
    Canvas canvas,
    String text,
    TextStyle style,
    Offset Function(TextPainter tp) pos,
  ) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    try {
      tp.paint(canvas, pos(tp));
    } finally {
      tp.dispose();
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    const double leftPad = 36.0;
    const double rightPad = 12.0;
    const double topPad = 10.0;
    const double bottomPad = 32.0; // Space for freq ticks + Hangout sub-band labels
    final double minDb = -ySpanDb;
    final double maxDb = ySpanDb;

    final double plotL = leftPad;
    final double plotR = math.max(plotL + 60.0, size.width - rightPad);
    final double plotT = topPad;
    final double plotB = math.max(plotT + 40.0, size.height - bottomPad);
    final double plotW = plotR - plotL;
    final double plotH = plotB - plotT;
    final double logRatio = math.log(math.max(fMin + 1.0, fMax) / fMin);

    double freqToX(double f) {
      final safeF = (f.isFinite && f > 1.0) ? f : 1.0;
      return plotL + (math.log(safeF / fMin) / logRatio) * plotW;
    }

    double dbToY(double db) {
      final safe = db.isFinite ? db : 0.0;
      return plotB - ((safe.clamp(minDb, maxDb) - minDb) / (maxDb - minDb)) * plotH;
    }

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.07)
      ..strokeWidth = 0.7;

    // Horizontal 5 dB grid lines (-ySpan..+ySpan)
    final stepDb = ySpanDb >= 30 ? 10 : 5;
    for (int db = -ySpanDb.round(); db <= ySpanDb.round(); db += stepDb) {
      final y = dbToY(db.toDouble());
      canvas.drawLine(
        Offset(plotL, y),
        Offset(plotR, y),
        db == 0
            ? (Paint()
              ..color = Colors.white.withValues(alpha: 0.24)
              ..strokeWidth = 1.0)
            : gridPaint,
      );
      _drawCached(
        canvas,
        db == 0 ? '0' : '${db > 0 ? "+" : ""}$db',
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 8.5,
          color: db == 0
              ? Colors.white.withValues(alpha: 0.80)
              : Colors.white.withValues(alpha: 0.45),
        ),
        (tp) => Offset(plotL - tp.width - 5.0, y - tp.height * 0.5),
      );
    }

    // Vertical log frequency ticks
    const allTicks = [
      20.0, 30.0, 40.0, 50.0, 60.0, 80.0, 100.0, 150.0, 200.0, 300.0, 400.0,
      500.0, 600.0, 800.0, 1000.0, 1500.0, 2000.0, 3000.0, 4000.0, 5000.0,
      6000.0, 8000.0, 10000.0, 15000.0, 20000.0,
    ];
    double? lastTickX;
    for (final hz in allTicks) {
      if (hz < fMin * 0.99 || hz > fMax * 1.01) continue;
      final x = freqToX(hz);
      canvas.drawLine(Offset(x, plotT), Offset(x, plotB), gridPaint);
      if (lastTickX == null || (x - lastTickX).abs() >= 28.0) {
        lastTickX = x;
        final lbl = hz >= 1000
            ? (hz % 1000 == 0
                ? '${(hz / 1000).round()}k'
                : '${(hz / 1000).toStringAsFixed(1)}k')
            : '${hz.round()}';
        _drawCached(
          canvas,
          lbl,
          TextStyle(
            fontFamily: 'Consolas',
            fontSize: 8.0,
            color: Colors.white.withValues(alpha: 0.48),
          ),
          (tp) => Offset(
              (x - tp.width * 0.5).clamp(plotL, plotR - tp.width), plotB + 2.0),
        );
      }
    }

    // Hangout.Audio sub-band acoustic labels below X-axis
    const bands = [
      (20.0, 60.0, 'Sub-bass'),
      (60.0, 250.0, 'Mid-bass'),
      (250.0, 800.0, 'Lower mids'),
      (800.0, 2500.0, 'Upper mids'),
      (2500.0, 8000.0, 'Treble'),
      (8000.0, 20000.0, 'Air'),
    ];
    for (final b in bands) {
      if (b.$2 < fMin || b.$1 > fMax) continue;
      final x1 = freqToX(math.max(b.$1, fMin));
      final x2 = freqToX(math.min(b.$2, fMax));
      if (x2 - x1 < 42.0) continue;
      final cx = (x1 + x2) * 0.5;
      _drawCached(
        canvas,
        b.$3,
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 7.5,
          color: Colors.white.withValues(alpha: 0.34),
        ),
        (tp) => Offset(
            (cx - tp.width * 0.5).clamp(plotL, plotR - tp.width), plotB + 16.0),
      );
    }

    void drawTrace(
      List<double> vals,
      Color col, {
      double width = 1.6,
      bool fill = false,
      bool dashed = false,
    }) {
      if (vals.length != freqsHz.length || vals.length < 2) return;
      final path = Path();
      final fillPath = Path();
      final zeroY = dbToY(0.0);
      bool started = false;
      double lastX = plotL;
      for (int i = 0; i < freqsHz.length; i++) {
        final f = freqsHz[i];
        final x = freqToX(f);
        final y = dbToY(vals[i]);
        lastX = x;
        if (!started) {
          path.moveTo(x, y);
          fillPath.moveTo(x, zeroY);
          fillPath.lineTo(x, y);
          started = true;
        } else {
          if (!dashed || i.isEven) {
            path.lineTo(x, y);
          } else {
            path.moveTo(x, y);
          }
          fillPath.lineTo(x, y);
        }
      }
      if (!started) return;
      if (fill) {
        fillPath.lineTo(lastX, zeroY);
        fillPath.close();
        canvas.drawPath(fillPath, Paint()..color = col.withValues(alpha: 0.12));
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = col
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeJoin = StrokeJoin.round,
      );
    }

    canvas.save();
    canvas.clipRect(Rect.fromLTRB(plotL, plotT, plotR, plotB));

    // Shaded Preference Bounds envelope (like Hangout.Audio!)
    if (prefUpperDb != null &&
        prefLowerDb != null &&
        prefUpperDb!.length == freqsHz.length &&
        prefLowerDb!.length == freqsHz.length) {
      final bandPath = Path();
      bool started = false;
      for (int i = 0; i < freqsHz.length; i++) {
        final x = freqToX(freqsHz[i]);
        final y = dbToY(prefUpperDb![i]);
        if (!started) {
          bandPath.moveTo(x, y);
          started = true;
        } else {
          bandPath.lineTo(x, y);
        }
      }
      for (int i = freqsHz.length - 1; i >= 0; i--) {
        bandPath.lineTo(freqToX(freqsHz[i]), dbToY(prefLowerDb![i]));
      }
      bandPath.close();
      canvas.drawPath(
        bandPath,
        Paint()..color = const Color(0xFFF59E0B).withValues(alpha: 0.10),
      );
    }

    if (targetCurveDb != null) {
      drawTrace(
        targetCurveDb!,
        const Color(0xFF94A3B8).withValues(alpha: 0.85),
        width: 1.4,
        dashed: true,
      );
    }
    if (origFrDb != null) {
      drawTrace(
        origFrDb!,
        const Color(0xFF38BDF8),
        width: 1.8,
      );
    }
    if (postEqFrDb != null) {
      drawTrace(
        postEqFrDb!,
        const Color(0xFF22C55E),
        width: 2.1,
      );
    }
    if (eqCurveDb != null) {
      drawTrace(
        eqCurveDb!,
        eqColor,
        width: 1.65,
        fill: true,
      );
    }

    canvas.restore();

    // Hover crosshair with full readout
    final hover = hoverListenable.value;
    if (hover != null &&
        hover.dx >= plotL &&
        hover.dx <= plotR &&
        hover.dy >= plotT &&
        hover.dy <= plotB &&
        freqsHz.length >= 2) {
      final hx = hover.dx;
      final t = ((hx - plotL) / plotW).clamp(0.0, 1.0);
      final targetHz = fMin * math.exp(t * logRatio);
      int idx = 0;
      double bestD = 1e9;
      for (int i = 0; i < freqsHz.length; i++) {
        final d = (freqsHz[i] - targetHz).abs();
        if (d < bestD) {
          bestD = d;
          idx = i;
        }
      }
      final hz = freqsHz[idx];
      final parts = <String>[
        hz >= 1000 ? '${(hz / 1000).toStringAsFixed(2)} kHz' : '${hz.round()} Hz',
      ];
      if (origFrDb != null) {
        final v = origFrDb![idx];
        parts.add('Raw ${formatSignedDb(v, suffix: "")}');
        canvas.drawCircle(
          Offset(hx, dbToY(v)),
          3.2,
          Paint()..color = const Color(0xFF38BDF8),
        );
      }
      if (postEqFrDb != null) {
        final v = postEqFrDb![idx];
        parts.add('EQ ${formatSignedDb(v, suffix: "")}');
        canvas.drawCircle(
          Offset(hx, dbToY(v)),
          3.5,
          Paint()..color = const Color(0xFF22C55E),
        );
      }
      if (targetCurveDb != null) {
        final v = targetCurveDb![idx];
        parts.add('Tgt ${formatSignedDb(v, suffix: "")}');
      }
      if (eqCurveDb != null) {
        final v = eqCurveDb![idx];
        parts.add('Δ ${formatSignedDb(v)}');
      }

      canvas.drawLine(
        Offset(hx, plotT),
        Offset(hx, plotB),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.28)
          ..strokeWidth = 0.8,
      );

      _drawEphemeral(
        canvas,
        parts.join('  •  '),
        const TextStyle(
          fontFamily: 'Consolas',
          fontSize: 9.0,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
        (tp) {
          final maxBx = math.max(plotL + 4, plotR - tp.width - 8);
          final bx = (hx + 10 + tp.width + 12 > plotR)
              ? (hx - tp.width - 16).clamp(plotL + 4, maxBx)
              : (hx + 10);
          final by = plotT + 6.0;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(bx - 5, by - 3, tp.width + 10, tp.height + 6),
              const Radius.circular(4),
            ),
            Paint()..color = const Color(0xEB080A0F),
          );
          return Offset(bx, by);
        },
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CrinGraphPainter old) =>
      old.freqsHz != freqsHz ||
      old.fMin != fMin ||
      old.fMax != fMax ||
      old.ySpanDb != ySpanDb ||
      old.eqCurveDb != eqCurveDb ||
      old.targetCurveDb != targetCurveDb ||
      old.prefUpperDb != prefUpperDb ||
      old.prefLowerDb != prefLowerDb ||
      old.origFrDb != origFrDb ||
      old.postEqFrDb != postEqFrDb ||
      old.eqColor != eqColor ||
      old.hoverListenable != hoverListenable;
}

class _PasteEqDialog extends StatefulWidget {
  const _PasteEqDialog();

  @override
  State<_PasteEqDialog> createState() => _PasteEqDialogState();
}

class _PasteEqDialogState extends State<_PasteEqDialog> {
  final TextEditingController _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ContentDialog(
      constraints: const BoxConstraints(maxWidth: 560, maxHeight: 420),
      title: const Text('Import / Paste EQ (APO, Oratory, Hangout, Wavelet, FR)'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Supports: EqualizerAPO ParametricEQ.txt, unnumbered Filter: lines, Hangout.Audio/Oratory tables (PK 26 -1.1 1.1), Wavelet GraphicEQ, Squig.link/Hangout URLs, or FR CSV.',
            style: TextStyle(fontSize: 11, color: AppColors.subtitleText),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: TextBox(
              controller: _ctrl,
              maxLines: null,
              expands: true,
              placeholder:
                  'Preamp: -1.9 dB\nFilter 1: ON PK Fc 26 Hz Gain -1.1 dB Q 1.1\nFilter 2: ON PK Fc 100 Hz Gain 1.4 dB Q 0.9\n... or GraphicEQ: 20 -1.2; ...',
              style: const TextStyle(fontFamily: 'Consolas', fontSize: 11),
            ),
          ),
        ],
      ),
      actions: [
        Button(
          child: const Text('Cancel'),
          onPressed: () => Navigator.pop(context),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _ctrl.text),
          child: const Text('Parse & Load'),
        ),
      ],
    );
  }
}
