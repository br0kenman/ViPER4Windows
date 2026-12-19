import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/ddc_math.dart';
import 'package:viper4windows/utils/folder_launcher.dart';
import 'package:viper4windows/widgets/ddc_response_plot.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/number_input_dialog.dart';
import 'package:viper4windows/widgets/searchable_picker.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/studio_slider.dart';

/// Built-in DDCToolbox Studio inside ViPER4Windows.
///
/// Implements the complete biquad calibration workflow with multivariate optimization:
/// - Unlimited cascaded biquad calibration points (all 13 filter types)
/// - Live interactive Magnitude (dB), Phase (deg), & Shpak Group Delay (ms) plots
/// - Quadratic pole-zero stability verifier blocking unstable `.vdc` exports
/// - Built-in IIR Curve Auto-Fitter from target FR CSV / GraphicEQ
/// - Import `.vdc`, `.vdcprj`, REW/AutoEQ `ParametricEQ.txt`
/// - Save `.vdc` directly into `%APPDATA%\ViPER4Windows\DDC\` & 1-click live apply
class DdcToolboxScreen extends StatefulWidget {
  final String? initialVdcPath;
  final List<DdcCalibrationPoint>? initialPoints;
  final String? initialName;

  const DdcToolboxScreen({
    super.key,
    this.initialVdcPath,
    this.initialPoints,
    this.initialName,
  });

  @override
  State<DdcToolboxScreen> createState() => _DdcToolboxScreenState();
}

class _DdcToolboxScreenState extends State<DdcToolboxScreen> {
  final TextEditingController _nameCtrl = TextEditingController(text: 'Custom_DDC');
  final List<DdcCalibrationPoint> _points = [];
  ResponsePlotMode _plotMode = ResponsePlotMode.magnitude;
  int _selectedIdx = -1;
  double _evalFs = 48000.0;

  // Optional loaded Target FR curve for IIR auto-fitting
  List<({double freqHz, double db})>? _targetCurve;
  int _fitBands = 8;
  bool _fitInvert = false;
  double? _lastFitRmse;
  String? _statusMessage;
  bool _statusIsError = false;

  // Bounded Undo / Redo history stack (matching DDCToolbox QUndoStack)
  static const int _maxUndoHistory = 40;
  final List<({List<DdcCalibrationPoint> points, int selectedIdx})> _undoStack = [];
  final List<({List<DdcCalibrationPoint> points, int selectedIdx})> _redoStack = [];
  bool _sliderUndoArmed = true;

  void _recordUndoSnapshot() {
    _undoStack.add((
      points: _points.map((p) => p.copy()).toList(),
      selectedIdx: _selectedIdx,
    ));
    if (_undoStack.length > _maxUndoHistory) {
      _undoStack.removeAt(0);
    }
    _redoStack.clear();
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    _redoStack.add((
      points: _points.map((p) => p.copy()).toList(),
      selectedIdx: _selectedIdx,
    ));
    final prev = _undoStack.removeLast();
    setState(() {
      _points
        ..clear()
        ..addAll(prev.points.map((p) => p.copy()));
      _selectedIdx = _points.isEmpty
          ? -1
          : prev.selectedIdx.clamp(0, _points.length - 1);
      _sliderUndoArmed = true;
    });
    _setStatus('Undo (${_undoStack.length} step(s) left).');
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    _undoStack.add((
      points: _points.map((p) => p.copy()).toList(),
      selectedIdx: _selectedIdx,
    ));
    final next = _redoStack.removeLast();
    setState(() {
      _points
        ..clear()
        ..addAll(next.points.map((p) => p.copy()));
      _selectedIdx = _points.isEmpty
          ? -1
          : next.selectedIdx.clamp(0, _points.length - 1);
      _sliderUndoArmed = true;
    });
    _setStatus('Redo (${_redoStack.length} step(s) left).');
  }

  @override
  void initState() {
    super.initState();
    if (widget.initialName != null && widget.initialName!.isNotEmpty) {
      _nameCtrl.text = widget.initialName!.replaceAll(RegExp(r'\.vdc$', caseSensitive: false), '');
    }
    if (widget.initialPoints != null && widget.initialPoints!.isNotEmpty) {
      _points.addAll(widget.initialPoints!.map((p) => p.copy()));
      _selectedIdx = 0;
    } else if (widget.initialVdcPath != null && widget.initialVdcPath!.isNotEmpty) {
      _loadFromVdcFile(widget.initialVdcPath!);
    } else {
      // Seed with 3 clean studio reference filters (Butterworth Q=0.7071 shelves)
      final butterworthBw = DdcCalibrationPoint.qToBandwidth(0.70710678);
      _points.addAll([
        DdcCalibrationPoint(type: DdcFilterType.lowShelf, freqHz: 105, bandwidth: butterworthBw, gainDb: 2.5),
        DdcCalibrationPoint(type: DdcFilterType.peaking, freqHz: 3000, bandwidth: 0.9, gainDb: -2.0),
        DdcCalibrationPoint(type: DdcFilterType.highShelf, freqHz: 10000, bandwidth: butterworthBw, gainDb: 1.5),
      ]);
      _selectedIdx = 0;
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  int _vdcLoadGen = 0;

  Future<void> _loadFromVdcFile(String path) async {
    final gen = ++_vdcLoadGen;
    try {
      final f = File(path);
      if (!await f.exists()) return;
      final bytes = await f.readAsBytes();
      if (!mounted || gen != _vdcLoadGen) return;
      final text = latin1.decode(bytes, allowInvalid: true);
      final pts = DdcCodec.importVdcToPoints(text);
      if (!mounted || gen != _vdcLoadGen) return;
      final base = path.split(RegExp(r'[/\\]')).last;
      if (_points.isNotEmpty) _recordUndoSnapshot();
      setState(() {
        _points
          ..clear()
          ..addAll(pts);
        _selectedIdx = _points.isNotEmpty ? 0 : -1;
        _nameCtrl.text = base.replaceAll(RegExp(r'\.vdc$', caseSensitive: false), '');
      });
      _setStatus('Loaded ${pts.length} SOS biquad section(s) from $base');
    } catch (e) {
      _setStatus('Failed to load .vdc: $e', isError: true);
    }
  }

  void _setStatus(String msg, {bool isError = false}) {
    if (!mounted) return;
    setState(() {
      _statusMessage = msg;
      _statusIsError = isError;
    });
  }

  Future<void> _importFile() async {
    try {
      final res = await FilePicker.pickFiles(
        dialogTitle: 'Import .vdc, .vdcprj, ParametricEQ.txt, or Target CSV',
        type: FileType.custom,
        allowedExtensions: ['vdc', 'vdcprj', 'txt', 'csv'],
      );
      if (!mounted || res == null || res.files.single.path == null) return;
      final path = res.files.single.path!;
      final lower = path.toLowerCase();
      final bytes = await File(path).readAsBytes();
      if (!mounted) return;
      final text = utf8.decode(bytes, allowMalformed: true);
      final base = path.split(RegExp(r'[/\\]')).last;

      if (lower.endsWith('.vdc')) {
        await _loadFromVdcFile(path);
        return;
      }
      if (lower.endsWith('.vdcprj')) {
        final pts = DdcCodec.parseVdcPrj(text);
        _recordUndoSnapshot();
        setState(() {
          _points
            ..clear()
            ..addAll(pts);
          _selectedIdx = _points.isNotEmpty ? 0 : -1;
          _nameCtrl.text = base.replaceAll(RegExp(r'\.vdcprj$', caseSensitive: false), '');
        });
        _setStatus('Imported ${pts.length} calibration point(s) from $base');
        return;
      }

      // Try ParametricEQ.txt first
      final peq = DdcCodec.parseParametricEqText(text);
      if (peq.points.isNotEmpty) {
        _recordUndoSnapshot();
        setState(() {
          _points
            ..clear()
            ..addAll(peq.points);
          if (peq.preampDb.abs() > 0.05) {
            _points.insert(
              0,
              DdcCalibrationPoint(
                type: DdcFilterType.unityGain,
                freqHz: 1000,
                bandwidth: 1.0,
                gainDb: peq.preampDb,
              ),
            );
          }
          _selectedIdx = 0;
          _nameCtrl.text = base.replaceAll(RegExp(r'\.(txt|csv)$', caseSensitive: false), '');
        });
        _setStatus('Imported ${peq.points.length} PEQ filters (Preamp ${peq.preampDb.toStringAsFixed(1)} dB)');
        return;
      }

      // Otherwise parse as Target FR CSV / GraphicEQ for IIR Auto-Fit
      final fr = DdcCodec.parseFrequencyResponseCsv(text);
      if (fr.length >= 2) {
        setState(() => _targetCurve = fr);
        _setStatus('Loaded target FR curve (${fr.length} pts). Click "Auto-Fit IIR" to optimize biquads.');
      } else {
        _setStatus('Could not recognize format in "$base"', isError: true);
      }
    } catch (e) {
      _setStatus('Import failed: $e', isError: true);
    }
  }

  void _runAutoFit() {
    final target = _targetCurve;
    if (target == null || target.length < 2) {
      _setStatus('Import a Target FR .csv/.txt or GraphicEQ file first.', isError: true);
      return;
    }
    final prepared = _fitInvert
        ? target.map((p) => (freqHz: p.freqHz, db: -p.db)).toList()
        : target;
    final fit = DdcCurveFitter.fitPeakingFilters(
      prepared,
      bandCount: _fitBands,
      fs: _evalFs,
    );
    _recordUndoSnapshot();
    setState(() {
      _points
        ..clear()
        ..addAll(fit.points);
      if (fit.preampDb < -0.05) {
        _points.insert(
          0,
          DdcCalibrationPoint(
            type: DdcFilterType.unityGain,
            freqHz: 1000,
            bandwidth: 1.0,
            gainDb: fit.preampDb,
          ),
        );
      }
      _selectedIdx = _points.isNotEmpty ? 0 : -1;
      _lastFitRmse = fit.rmseDb;
    });
    _setStatus(
      'IIR Auto-Fit complete: ${fit.points.length} peaking sections (RMSE ${fit.rmseDb.toStringAsFixed(2)} dB, rec. preamp ${fit.preampDb.toStringAsFixed(1)} dB)',
    );
  }

  String? _validateBothSampleRatesStable() {
    final enabled = _points.where((p) => p.enabled).toList();
    final report = DdcCodec.buildDualRateStabilityReport(enabled);
    final fail441 = report.entries.where((e) => e.stability441 == DdcStability.unstable).length;
    final fail48 = report.entries.where((e) => e.stability48 == DdcStability.unstable).length;
    final failF32 = report.entries.where((e) => e.float32Unstable).length;
    if (fail441 > 0 || fail48 > 0 || failF32 > 0) {
      final parts = <String>[];
      if (fail441 > 0) parts.add('44.1 kHz ($fail441 unstable)');
      if (fail48 > 0) parts.add('48 kHz ($fail48 unstable)');
      if (failF32 > 0) parts.add('float32 APO ($failF32 unstable)');
      return 'Blocked export: unstable poles (|p| >= 1.0) at ${parts.join(" & ")}. Lower Q/gain or fix custom coeffs.';
    }
    return null;
  }

  Future<void> _saveAndApplyVdc({required bool applyLive}) async {
    final analysis = DdcAnalysisResult.analyzePoints(_points, fs: _evalFs);
    if (_points.where((p) => p.enabled).isEmpty) {
      _setStatus('Add at least one enabled filter before saving.', isError: true);
      return;
    }
    final stabilityErr = _validateBothSampleRatesStable();
    if (stabilityErr != null) {
      _setStatus(stabilityErr, isError: true);
      return;
    }

    final rawName = _nameCtrl.text.trim().isEmpty ? 'Custom_DDC' : _nameCtrl.text.trim();
    final safeName = '${rawName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')}.vdc';
    final vdcText = DdcCodec.serializeVdc(_points);

    final viper = context.read<ViperState>();
    if (viper.isHeadlessTestMode || viper.fileManager.isInMemory) {
      _setStatus(
        'Prepared "$safeName" (${analysis.sectionCount} SOS, in-memory preview mode, disk write skipped).',
      );
      return;
    }
    final path = viper.fileManager.filePath(safeName, ProfileFileType.ddc);
    try {
      final f = File(path);
      await f.parent.create(recursive: true);
      await f.writeAsString(vdcText);
      if (!mounted) return;
      viper.registerFile(safeName, ProfileFileType.ddc);
      unawaited(viper.refreshFileListsAsync(onlyType: ProfileFileType.ddc));
      if (applyLive) {
        viper.loadDdcByName(safeName, forceReload: true);
        _setStatus('Saved "$safeName" (${analysis.sectionCount} SOS) and applied live to ViPER-DDC.');
      } else {
        _setStatus('Saved "$safeName" (${analysis.sectionCount} SOS) to ViPER4Windows DDC folder.');
      }
    } catch (e) {
      _setStatus('Failed saving .vdc: $e', isError: true);
    }
  }

  Future<void> _exportExternal(String format) async {
    if (format == 'vdc') {
      if (_points.where((p) => p.enabled).isEmpty) {
        _setStatus('Add at least one enabled filter before exporting .vdc.', isError: true);
        return;
      }
      final stabilityErr = _validateBothSampleRatesStable();
      if (stabilityErr != null) {
        _setStatus(stabilityErr, isError: true);
        return;
      }
    }
    try {
      final baseName = _nameCtrl.text.trim().isEmpty ? 'Custom_DDC' : _nameCtrl.text.trim();
      final ext = switch (format) {
        'vdc' => 'vdc',
        'vdcprj' => 'vdcprj',
        'csv' => 'csv',
        _ => 'txt',
      };
      final outPath = await FilePicker.saveFile(
        dialogTitle: 'Export $format',
        fileName: '$baseName.$ext',
        allowedExtensions: [ext],
        type: FileType.custom,
      );
      if (!mounted || outPath == null) return;
      final content = switch (format) {
        'vdc' => DdcCodec.serializeVdc(_points),
        'vdcprj' => DdcCodec.serializeVdcPrj(_points),
        'csv' => DdcCodec.serializeAnalysisCsv(
            DdcAnalysisResult.analyzePoints(_points, fs: _evalFs),
          ),
        _ => DdcCodec.serializeEqualizerApo(_points),
      };
      await File(outPath).writeAsString(content);
      _setStatus('Exported to $outPath');
    } catch (e) {
      _setStatus('Export failed: $e', isError: true);
    }
  }

  DdcSosSection? _tryInvertSos(DdcSosSection s) {
    if (!s.b0.isFinite ||
        !s.b1.isFinite ||
        !s.b2.isFinite ||
        !s.negA1.isFinite ||
        !s.negA2.isFinite ||
        s.b0.abs() < 1e-9) {
      return null;
    }
    final inv = DdcSosSection(
      b0: 1.0 / s.b0,
      b1: s.a1 / s.b0,
      b2: s.a2 / s.b0,
      negA1: -(s.b1 / s.b0),
      negA2: -(s.b2 / s.b0),
    );
    final stab = inv.checkStability();
    if (stab.stability != DdcStability.stable || stab.maxPoleRadius >= 0.9999) {
      return null;
    }
    return inv;
  }

  void _invertAllPoints() {
    if (_points.isEmpty) return;
    _recordUndoSnapshot();
    int inverted = 0;
    int skippedNonMinPhase = 0;
    setState(() {
      for (final pt in _points) {
        if (pt.type == DdcFilterType.custom) {
          final inv441 = pt.custom441 != null ? _tryInvertSos(pt.custom441!) : null;
          final inv48 = pt.custom48 != null ? _tryInvertSos(pt.custom48!) : null;
          final ok441 = pt.custom441 == null || inv441 != null;
          final ok48 = pt.custom48 == null || inv48 != null;
          if (ok441 && ok48 && (inv441 != null || inv48 != null)) {
            if (inv441 != null) pt.custom441 = inv441;
            if (inv48 != null) pt.custom48 = inv48;
            inverted++;
          } else {
            skippedNonMinPhase++;
          }
        } else if (pt.type.usesGain) {
          pt.gainDb = -pt.gainDb;
          inverted++;
        }
      }
    });
    if (skippedNonMinPhase > 0) {
      _setStatus(
        'Inverted $inverted filter(s); skipped $skippedNonMinPhase non-minimum-phase custom SOS section(s) to preserve stability.',
        isError: inverted == 0,
      );
    } else {
      _setStatus('Inverted gain of $inverted filter(s).');
    }
  }

  void _convertCustomToPeaking(DdcCalibrationPoint pt) {
    _recordUndoSnapshot();
    final sos = pt.toSos(_evalFs);
    double peakF = 1000.0;
    double peakDb = 0.0;
    for (int i = 0; i < 160; i++) {
      final f = 20.0 * math.pow(1000.0, i / 159.0).toDouble();
      final db = sos.magnitudeDbAt(f, _evalFs);
      if (db.isFinite && db.abs() > peakDb.abs()) {
        peakDb = db;
        peakF = f;
      }
    }
    setState(() {
      pt.type = DdcFilterType.peaking;
      pt.freqHz = peakF.roundToDouble().clamp(20.0, 20000.0);
      pt.gainDb = ((peakDb * 10).round() / 10.0).clamp(-24.0, 24.0);
      pt.qFactor = 1.41;
      pt.custom441 = null;
      pt.custom48 = null;
    });
    _setStatus(
      'Converted custom SOS to editable Peaking (${pt.freqHz.round()} Hz, ${pt.gainDb >= 0 ? "+" : ""}${pt.gainDb.toStringAsFixed(1)} dB).',
    );
  }

  Widget _customSosEditor(DdcCalibrationPoint pt) {
    final is441 = _evalFs <= 44200.0;
    final activeSos = (is441 ? pt.custom441 : pt.custom48) ??
        pt.custom48 ??
        pt.custom441 ??
        const DdcSosSection(b0: 1, b1: 0, b2: 0, negA1: 0, negA2: 0);

    void updateCoeff({
      double? b0,
      double? b1,
      double? b2,
      double? negA1,
      double? negA2,
    }) {
      _recordUndoSnapshot();
      final next = DdcSosSection(
        b0: b0 ?? activeSos.b0,
        b1: b1 ?? activeSos.b1,
        b2: b2 ?? activeSos.b2,
        negA1: negA1 ?? activeSos.negA1,
        negA2: negA2 ?? activeSos.negA2,
      );
      setState(() {
        if (is441) {
          pt.custom441 = next;
          pt.custom48 ??= next;
        } else {
          pt.custom48 = next;
          pt.custom441 ??= next;
        }
      });
    }

    Widget coeffBtn(String name, double val, ValueChanged<double> onSet) {
      return StudioPressable(
        semanticLabel: 'Edit custom SOS coefficient $name',
        borderRadius: const BorderRadius.all(Radius.circular(2.5)),
        onPressed: () => NumberInputDialog.show(
          context,
          label: 'Custom SOS $name @ ${_evalFs.round()} Hz',
          value: val,
          min: -16.0,
          max: 16.0,
          decimals: 6,
          onCommit: onSet,
        ),
        builder: (context, hovered, pressed, focused) {
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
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
              '$name: ${val.toStringAsFixed(5)}',
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 10,
                color: AppColors.enabledText,
              ),
            ),
          );
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Raw .vdc Biquad Coefficients (${is441 ? "44.1 kHz" : "48 kHz"}, click to edit)',
          style: TextStyle(fontSize: 11, color: AppColors.subtitleText),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            coeffBtn('b0', activeSos.b0, (v) => updateCoeff(b0: v)),
            coeffBtn('b1', activeSos.b1, (v) => updateCoeff(b1: v)),
            coeffBtn('b2', activeSos.b2, (v) => updateCoeff(b2: v)),
            coeffBtn('-a1', activeSos.negA1, (v) => updateCoeff(negA1: v)),
            coeffBtn('-a2', activeSos.negA2, (v) => updateCoeff(negA2: v)),
          ],
        ),
        const SizedBox(height: 8),
        Button(
          onPressed: () => _convertCustomToPeaking(pt),
          child: const Text('Convert to Editable Peaking'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final viper = context.watch<ViperState>();
    final ddcEnabled = viper.active.ddc.enabled;
    final analysis = DdcAnalysisResult.analyzePoints(_points, fs: _evalFs);
    final selected = (_selectedIdx >= 0 && _selectedIdx < _points.length)
        ? _points[_selectedIdx]
        : null;

    final stabCol = switch (analysis.stability) {
      DdcStability.stable => AppColors.success,
      DdcStability.partiallyStable => AppColors.warning,
      DdcStability.unstable => AppColors.danger,
    };

    return LayoutBuilder(
      builder: (context, constraints) {
        final compactLayout =
            constraints.maxHeight < 580 || constraints.maxWidth < 860;

        final topBar = Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppColors.cardBackground,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(color: AppColors.hairline),
          ),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Single canonical ViPER-DDC live ON/OFF ToggleSwitch
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: ddcEnabled
                      ? AppColors.accent.withValues(alpha: 0.14)
                      : AppColors.recessedSurface,
                  borderRadius: BorderRadius.circular(2.5),
                  border: Border.all(
                    color: ddcEnabled
                        ? AppColors.accent.withValues(alpha: 0.55)
                        : AppColors.hairline,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'ViPER-DDC',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.enabledText,
                      ),
                    ),
                    const SizedBox(width: 6),
                    LockedTextWidth(
                      sizerSamples: const ['ON', 'OFF'],
                      alignment: Alignment.centerRight,
                      style: const TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                      child: Text(
                        ddcEnabled ? 'ON' : 'OFF',
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: ddcEnabled
                              ? AppColors.accentText
                              : AppColors.disabledText,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    ToggleSwitch(
                      key: const ValueKey('ddc_enable_switch'),
                      checked: ddcEnabled,
                      onChanged: (v) => viper.setDdcEnabled(v),
                    ),
                  ],
                ),
              ),
              SizedBox(
                width: 195,
                child: TextBox(
                  controller: _nameCtrl,
                  placeholder: 'DDC Profile Name',
                  prefix: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(
                      '.vdc',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 10.5,
                        color: AppColors.accentText,
                      ),
                    ),
                  ),
                ),
              ),
              if (viper.ddcFiles.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 230),
                  child: Button(
                    key: const ValueKey('ddc_installed_picker_btn'),
                    onPressed: () {
                      showFilePickerDialog(
                        context,
                        title: 'Installed .vdc Profiles (${viper.ddcFiles.length})',
                        selectedItem: viper.active.ddc.device,
                        items: viper.ddcFiles,
                        showClearAction: false,
                        isLoading: viper.isLoadingFileLists,
                        onOpenFolder: viper.fileManager.isInMemory
                            ? null
                            : () => FolderLauncher.openDirectory(
                                  viper.fileManager.directoryPath(
                                    ProfileFileType.ddc,
                                  ),
                                ),
                        onSelected: (name) {
                          if (name.isEmpty) return;
                          final path = viper.fileManager.filePath(
                            name,
                            ProfileFileType.ddc,
                          );
                          _loadFromVdcFile(path);
                        },
                      );
                    },
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(FluentIcons.search, size: 11),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            viper.active.ddc.device.isNotEmpty
                                ? viper.active.ddc.device
                                : 'Installed .vdc (${viper.ddcFiles.length})',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              Button(
                key: const ValueKey('ddc_toolbox_open_folder_btn'),
                onPressed: viper.fileManager.isInMemory
                    ? null
                    : () => FolderLauncher.openDirectory(
                          viper.fileManager.directoryPath(ProfileFileType.ddc),
                        ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(FluentIcons.folder_open, size: 12),
                    SizedBox(width: 6),
                    Text('DDC Folder'),
                  ],
                ),
              ),
              Button(
                onPressed: _importFile,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(FluentIcons.open_file, size: 12),
                    SizedBox(width: 6),
                    Text('Import (.vdc / PEQ / CSV)'),
                  ],
                ),
              ),
              Button(
                onPressed: _invertAllPoints,
                child: const Text('Invert Gain'),
              ),
              DropDownButton(
                title: const Text('Export'),
                items: [
                  MenuFlyoutItem(
                    text: const Text('Export ViPER .vdc...'),
                    onPressed: () => _exportExternal('vdc'),
                  ),
                  MenuFlyoutItem(
                    text: const Text('Export DDCToolbox .vdcprj...'),
                    onPressed: () => _exportExternal('vdcprj'),
                  ),
                  MenuFlyoutItem(
                    text: const Text('Export EqualizerAPO .txt...'),
                    onPressed: () => _exportExternal('eapo'),
                  ),
                  MenuFlyoutItem(
                    text: const Text('Export Frequency Response CSV (.csv)...'),
                    onPressed: () => _exportExternal('csv'),
                  ),
                ],
              ),
              Button(
                onPressed: () => _saveAndApplyVdc(applyLive: false),
                child: const Text('Save to DDC'),
              ),
              FilledButton(
                onPressed: () => _saveAndApplyVdc(applyLive: true),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(FluentIcons.play, size: 11),
                    SizedBox(width: 6),
                    Text('Save & Apply Live'),
                  ],
                ),
              ),
            ],
          ),
        );

        final statusLine = _statusMessage == null
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  _statusMessage!,
                  style: TextStyle(
                    fontSize: 11,
                    color: _statusIsError ? AppColors.danger : AppColors.success,
                  ),
                ),
              );

        final graphCard = Container(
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
                      _modeBtn('Magnitude (dB)', ResponsePlotMode.magnitude, AppColors.accent),
                      _modeBtn('Phase (°)', ResponsePlotMode.phase, const Color(0xFF38BDF8)),
                      _modeBtn('Group Delay (ms)', ResponsePlotMode.groupDelay, const Color(0xFFF59E0B)),
                      _srChip(44100.0, '44.1k'),
                      _srChip(48000.0, '48k'),
                    ],
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: stabCol.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: stabCol.withValues(alpha: 0.5)),
                    ),
                    child: Text(
                      analysis.stability == DdcStability.unstable
                          ? 'UNSTABLE (${analysis.unstableSectionCount})'
                          : 'STABLE  |p|=${analysis.maxPoleRadius.toStringAsFixed(4)}  •  ${analysis.sectionCount} SOS  •  GD ${analysis.maxGroupDelayMs.toStringAsFixed(2)} ms',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: stabCol,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              DdcResponsePlot(
                freqsHz: analysis.freqsHz,
                magnitudeDb: analysis.magnitudeDb,
                phaseDeg: analysis.phaseDeg,
                groupDelayMs: analysis.groupDelayMs,
                mode: _plotMode,
                height: compactLayout ? 165 : 190,
                overlayTarget: _targetCurve != null
                    ? (_fitInvert
                        ? _targetCurve!.map((p) => (freqHz: p.freqHz, db: -p.db)).toList()
                        : _targetCurve)
                    : null,
              ),
              if (_targetCurve != null) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'IIR Curve Auto-Fit (libMultivariateOpt):',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.enabledText,
                      ),
                    ),
                    LockedTextWidth(
                      sizerSamples: const ['Bands: 14'],
                      alignment: Alignment.centerLeft,
                      style: const TextStyle(
                        fontSize: 11,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                      child: Text(
                        'Bands: $_fitBands',
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontSize: 11,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: AppColors.subtitleText,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 120,
                      child: StudioSlider(
                        value: _fitBands.toDouble(),
                        min: 3,
                        max: 14,
                        divisions: 11,
                        onChanged: (v) => setState(() => _fitBands = v.round()),
                      ),
                    ),
                    Checkbox(
                      checked: _fitInvert,
                      content: const Text('Invert Target', style: TextStyle(fontSize: 11)),
                      onChanged: (v) => setState(() => _fitInvert = v ?? false),
                    ),
                    if (_lastFitRmse != null)
                      Text(
                        'RMSE ${_lastFitRmse!.toStringAsFixed(2)} dB',
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 10.5,
                          color: AppColors.success,
                        ),
                      ),
                    FilledButton(
                      onPressed: _runAutoFit,
                      child: const Text('Auto-Fit IIR'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        );

        final filterListCard = Container(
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
                  Text(
                    'Calibration Points (${_points.length})',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.enabledText,
                    ),
                  ),
                  Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: [
                      Button(
                        key: const ValueKey('ddc_undo_btn'),
                        onPressed: _undoStack.isEmpty ? null : _undo,
                        child: const Text('Undo', style: TextStyle(fontSize: 11)),
                      ),
                      Button(
                        key: const ValueKey('ddc_redo_btn'),
                        onPressed: _redoStack.isEmpty ? null : _redo,
                        child: const Text('Redo', style: TextStyle(fontSize: 11)),
                      ),
                      Button(
                        key: const ValueKey('ddc_add_filter'),
                        onPressed: () {
                          _recordUndoSnapshot();
                          setState(() {
                            _points.add(DdcCalibrationPoint(
                              type: DdcFilterType.peaking,
                              freqHz: 1000,
                              bandwidth: 1.0,
                              gainDb: 0.0,
                            ));
                            _selectedIdx = _points.length - 1;
                          });
                        },
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(FluentIcons.add, size: 11),
                            SizedBox(width: 4),
                            Text('Add', style: TextStyle(fontSize: 11)),
                          ],
                        ),
                      ),
                      Button(
                        key: const ValueKey('ddc_duplicate_filter'),
                        onPressed: _selectedIdx < 0 || _selectedIdx >= _points.length
                            ? null
                            : () {
                                _recordUndoSnapshot();
                                setState(() {
                                  final dup = _points[_selectedIdx].copy();
                                  _points.insert(_selectedIdx + 1, dup);
                                  _selectedIdx = _selectedIdx + 1;
                                });
                              },
                        child: const Text('Duplicate', style: TextStyle(fontSize: 11)),
                      ),
                      Button(
                        key: const ValueKey('ddc_sort_hz'),
                        onPressed: _points.length < 2
                            ? null
                            : () {
                                _recordUndoSnapshot();
                                setState(() {
                                  final sorted = DdcCodec.sortPointsByFrequency(_points);
                                  _points
                                    ..clear()
                                    ..addAll(sorted);
                                  _selectedIdx = _points.isEmpty ? -1 : 0;
                                });
                                _setStatus('Sorted ${_points.length} filters ascending by frequency.');
                              },
                        child: const Text('Sort Hz', style: TextStyle(fontSize: 11)),
                      ),
                      Button(
                        key: const ValueKey('ddc_shift_freq_btn'),
                        onPressed: _points.isEmpty ? null : _showShiftFrequencyDialog,
                        child: const Text('Shift Hz', style: TextStyle(fontSize: 11)),
                      ),
                      Button(
                        key: const ValueKey('ddc_bw_calc_btn'),
                        onPressed: _showBwCalculatorDialog,
                        child: const Text('BW↔Q', style: TextStyle(fontSize: 11)),
                      ),
                      Button(
                        key: const ValueKey('ddc_stability_report_btn'),
                        onPressed: _points.isEmpty ? null : _showStabilityReportDialog,
                        child: const Text('Stability', style: TextStyle(fontSize: 11)),
                      ),
                      Button(
                        onPressed: _points.isEmpty
                            ? null
                            : () {
                                _recordUndoSnapshot();
                                setState(() {
                                  _points.clear();
                                  _selectedIdx = -1;
                                });
                              },
                        child: const Text('Clear', style: TextStyle(fontSize: 11)),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: _points.isEmpty
                    ? Center(
                        child: Text(
                          'No calibration filters. Click "Add Filter" or "Import".',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.disabledText,
                          ),
                        ),
                      )
                    : ListView.builder(
                        itemCount: _points.length,
                        itemExtent: 34,
                        itemBuilder: (ctx, i) {
                          final pt = _points[i];
                          final sel = i == _selectedIdx;
                          final stab441 = pt.toSos(44100.0).checkStability().stability;
                          final stab48 = pt.toSos(48000.0).checkStability().stability;
                          final stab = (stab441 == DdcStability.unstable || stab48 == DdcStability.unstable)
                              ? DdcStability.unstable
                              : (stab441 == DdcStability.partiallyStable || stab48 == DdcStability.partiallyStable
                                  ? DdcStability.partiallyStable
                                  : DdcStability.stable);
                          return Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            decoration: BoxDecoration(
                              color: sel
                                  ? AppColors.accent.withValues(alpha: 0.16)
                                  : Colors.transparent,
                              border: Border(
                                left: BorderSide(
                                  color: sel
                                      ? AppColors.accent
                                      : Colors.transparent,
                                  width: 2.5,
                                ),
                                bottom: BorderSide(
                                  color: AppColors.hairline.withValues(alpha: 0.5),
                                ),
                              ),
                            ),
                            child: Row(
                              children: [
                                Checkbox(
                                  checked: pt.enabled,
                                  onChanged: (v) {
                                    _recordUndoSnapshot();
                                    setState(() => pt.enabled = v ?? true);
                                  },
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: StudioPressable(
                                    semanticLabel: 'Select calibration filter #${i + 1} ${pt.type.shortCode}',
                                    selected: sel,
                                    borderRadius: const BorderRadius.all(Radius.circular(2)),
                                    onPressed: () => setState(() => _selectedIdx = i),
                                    builder: (context, hovered, pressed, focused) {
                                      return Container(
                                        padding: const EdgeInsets.symmetric(vertical: 4),
                                        color: hovered && !sel
                                            ? AppColors.surfaceHover
                                            : Colors.transparent,
                                        child: Row(
                                          children: [
                                            SizedBox(
                                              width: 44,
                                              child: Text(
                                                pt.type.shortCode,
                                                style: TextStyle(
                                                  fontFamily: 'Consolas',
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: stab == DdcStability.unstable
                                                      ? AppColors.danger
                                                      : AppColors.accentText,
                                                ),
                                              ),
                                            ),
                                            SizedBox(
                                              width: 72,
                                              child: Text(
                                                pt.type.usesFrequency
                                                    ? '${pt.freqHz.round()} Hz'
                                                    : 'Wideband',
                                                style: TextStyle(
                                                  fontFamily: 'Consolas',
                                                  fontSize: 11,
                                                  color: AppColors.enabledText,
                                                ),
                                              ),
                                            ),
                                            SizedBox(
                                              width: 66,
                                              child: Text(
                                                pt.type.usesGain
                                                    ? '${pt.gainDb >= 0 ? "+" : ""}${pt.gainDb.toStringAsFixed(1)} dB'
                                                    : '--',
                                                style: TextStyle(
                                                  fontFamily: 'Consolas',
                                                  fontSize: 11,
                                                  color: pt.gainDb >= 0
                                                      ? AppColors.success
                                                      : AppColors.danger,
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              child: Text(
                                                pt.type.usesBandwidth
                                                    ? 'Q ${pt.qFactor.toStringAsFixed(2)}  (BW ${pt.bandwidth.toStringAsFixed(2)})'
                                                    : pt.type.label,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontFamily: 'Consolas',
                                                  fontSize: 10.5,
                                                  color: AppColors.subtitleText,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                ),
                                IconButton(
                                  icon: const Icon(FluentIcons.delete, size: 11),
                                  onPressed: () {
                                    _recordUndoSnapshot();
                                    setState(() {
                                      _points.removeAt(i);
                                      if (_selectedIdx >= _points.length) {
                                        _selectedIdx = _points.length - 1;
                                      }
                                    });
                                  },
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        );

        final inspectorCard = Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.cardBackground,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(color: AppColors.hairline),
          ),
          child: selected == null
              ? Center(
                  child: Text(
                    'Select a filter on the left to edit parameters',
                    style: TextStyle(fontSize: 12, color: AppColors.disabledText),
                  ),
                )
              : SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Filter #${_selectedIdx + 1} Inspector',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.enabledText,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          SizedBox(
                            width: 82,
                            child: Text(
                              'Filter Type',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: AppColors.subtitleText,
                              ),
                            ),
                          ),
                          Expanded(
                            child: ComboBox<DdcFilterType>(
                              isExpanded: true,
                              value: selected.type,
                              items: DdcFilterType.values
                                  .where((t) =>
                                      t != DdcFilterType.custom ||
                                      selected.type == DdcFilterType.custom)
                                  .map((t) =>
                                      ComboBoxItem(value: t, child: Text(t.label)))
                                  .toList(),
                              onChanged: (v) {
                                if (v != null && v != selected.type) {
                                  _recordUndoSnapshot();
                                  setState(() => selected.type = v);
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (selected.type == DdcFilterType.custom)
                        _customSosEditor(selected),
                      if (selected.type.usesFrequency)
                        _paramSlider(
                          'Frequency',
                          '${selected.freqHz.round()} Hz',
                          selected.freqHz.clamp(20.0, 20000.0),
                          20.0,
                          20000.0,
                          (v) => setState(() => selected.freqHz = v.roundToDouble()),
                          logScale: true,
                          decimals: 0,
                          unit: 'Hz',
                        ),
                      if (selected.type.usesGain)
                        _paramSlider(
                          'Gain',
                          '${selected.gainDb >= 0 ? "+" : ""}${selected.gainDb.toStringAsFixed(1)} dB',
                          selected.gainDb.clamp(-24.0, 24.0),
                          -24.0,
                          24.0,
                          (v) => setState(() => selected.gainDb = (v * 10).round() / 10.0),
                          showCenter: true,
                          decimals: 1,
                          unit: 'dB',
                        ),
                      if (selected.type.usesBandwidth) ...[
                        _paramSlider(
                          'Q Factor',
                          selected.qFactor.toStringAsFixed(2),
                          selected.qFactor.clamp(0.1, 16.0),
                          0.1,
                          16.0,
                          (v) => setState(() => selected.qFactor = (v * 100).round() / 100.0),
                          logScale: true,
                          decimals: 2,
                        ),
                        _paramSlider(
                          'Bandwidth',
                          '${selected.bandwidth.toStringAsFixed(2)} oct',
                          selected.bandwidth.clamp(0.05, 6.0),
                          0.05,
                          6.0,
                          (v) => setState(() => selected.bandwidth = (v * 100).round() / 100.0),
                          decimals: 2,
                          unit: 'oct',
                        ),
                      ],
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: AppColors.recessedSurface,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: AppColors.hairline),
                        ),
                        child: Builder(builder: (_) {
                          final sos = selected.toSos(_evalFs);
                          return Text(
                            'SOS @ ${_evalFs.round()} Hz (.vdc signed)\n'
                            'b0=${sos.b0.toStringAsFixed(6)}  b1=${sos.b1.toStringAsFixed(6)}  b2=${sos.b2.toStringAsFixed(6)}\n'
                            '-a1=${sos.negA1.toStringAsFixed(6)}  -a2=${sos.negA2.toStringAsFixed(6)}',
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 9.5,
                              color: AppColors.subtitleText,
                            ),
                          );
                        }),
                      ),
                    ],
                  ),
                ),
        );

        if (compactLayout) {
          return ScaffoldPage.scrollable(
            padding: const EdgeInsets.all(12),
            children: [
              topBar,
              statusLine,
              const SizedBox(height: 10),
              graphCard,
              const SizedBox(height: 10),
              SizedBox(height: 220, child: filterListCard),
              const SizedBox(height: 10),
              inspectorCard,
            ],
          );
        }

        return ScaffoldPage(
          padding: const EdgeInsets.all(14),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              topBar,
              statusLine,
              const SizedBox(height: 10),
              graphCard,
              const SizedBox(height: 10),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 6, child: filterListCard),
                    const SizedBox(width: 10),
                    Expanded(flex: 5, child: inspectorCard),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _paramSlider(
    String label,
    String readout,
    double val,
    double min,
    double max,
    ValueChanged<double> onChanged, {
    bool logScale = false,
    bool showCenter = false,
    int decimals = 1,
    String unit = '',
  }) {
    final sliderVal = logScale
        ? (val.clamp(min, max) > 0 ? (val.clamp(min, max)) : min)
        : val.clamp(min, max);
    final double normVal = logScale
        ? ( ( _log(sliderVal) - _log(min) ) / (_log(max) - _log(min)) ).clamp(0.0, 1.0)
        : sliderVal;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: 82,
            child: Text(label, style: TextStyle(fontSize: 11.5, color: AppColors.subtitleText)),
          ),
          Expanded(
            child: StudioSlider(
              value: normVal,
              min: logScale ? 0.0 : min,
              max: logScale ? 1.0 : max,
              showCenterTick: showCenter,
              onChanged: (v) {
                if (_sliderUndoArmed) {
                  _recordUndoSnapshot();
                  _sliderUndoArmed = false;
                }
                if (logScale) {
                  final mapped = _exp(_log(min) + v * (_log(max) - _log(min)));
                  onChanged(mapped);
                } else {
                  onChanged(v);
                }
              },
              onChangeEnd: (_) => _sliderUndoArmed = true,
            ),
          ),
          const SizedBox(width: 8),
          StudioPressable(
            semanticLabel: 'Edit $label value $readout',
            borderRadius: const BorderRadius.all(Radius.circular(2.5)),
            onPressed: () => NumberInputDialog.show(
              context,
              label: label,
              value: val.clamp(min, max),
              min: min,
              max: max,
              decimals: decimals,
              unit: unit,
              onCommit: (v) {
                _recordUndoSnapshot();
                onChanged(v);
              },
            ),
            builder: (context, hovered, pressed, focused) {
              return Container(
                constraints: const BoxConstraints(minWidth: 76),
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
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
                  readout,
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: AppColors.enabledText,
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  double _log(double x) => x <= 0 ? 0.0 : math.log(x);
  double _exp(double x) => math.exp(x);

  Future<void> _showShiftFrequencyDialog() async {
    final offsetCtrl = TextEditingController(text: '0');
    final scaleCtrl = TextEditingController(text: '1.0');
    try {
      final applied = await showDialog<bool>(
        context: context,
        barrierDismissible: true,
        builder: (ctx) => ContentDialog(
          title: const Text('Shift Filter Frequencies'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Transforms all frequency-bearing filters (f\' = f × Scale + Offset), clamped to 20–20,000 Hz. Unity Gain and Custom Coeffs sections are left untouched.',
                style: TextStyle(fontSize: 11.5, color: AppColors.subtitleText),
              ),
              const SizedBox(height: 12),
              InfoLabel(
                label: 'Frequency Offset (Hz)',
                child: TextBox(
                  key: const ValueKey('ddc_shift_offset_input'),
                  controller: offsetCtrl,
                  placeholder: 'e.g. +50 or -25',
                ),
              ),
              const SizedBox(height: 10),
              InfoLabel(
                label: 'Scale Multiplier (e.g. 1.05 = +5%)',
                child: TextBox(
                  key: const ValueKey('ddc_shift_scale_input'),
                  controller: scaleCtrl,
                  placeholder: '1.0',
                ),
              ),
            ],
          ),
          actions: [
            Button(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('ddc_shift_apply_btn'),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Apply Shift'),
            ),
          ],
        ),
      );
      if (!mounted || applied != true) return;
      final offsetRaw = offsetCtrl.text.trim().replaceAll(',', '.');
      final scaleRaw = scaleCtrl.text.trim().replaceAll(',', '.');
      final offset = offsetRaw.isEmpty ? 0.0 : double.tryParse(offsetRaw);
      final scale = scaleRaw.isEmpty ? 1.0 : double.tryParse(scaleRaw);
      if (offset == null || scale == null || !offset.isFinite || !scale.isFinite || scale <= 0.0) {
        _setStatus('Invalid shift parameters (enter valid numbers; scale must be > 0).', isError: true);
        return;
      }
      _recordUndoSnapshot();
      setState(() {
        final shifted = DdcCodec.shiftFrequencies(
          _points,
          offsetHz: offset,
          scaleFactor: scale,
        );
        _points
          ..clear()
          ..addAll(shifted);
      });
      _setStatus(
        'Shifted filter frequencies (×${scale.toStringAsFixed(3)}, ${offset >= 0 ? "+" : ""}${offset.toStringAsFixed(1)} Hz).',
      );
    } finally {
      offsetCtrl.dispose();
      scaleCtrl.dispose();
    }
  }

  Future<void> _showBwCalculatorDialog() async {
    final selected = (_selectedIdx >= 0 && _selectedIdx < _points.length)
        ? _points[_selectedIdx]
        : null;
    final initialBw = (selected != null && selected.type.usesBandwidth)
        ? selected.bandwidth
        : 1.0;
    final initialQ = DdcCalibrationPoint.bandwidthToQ(initialBw);
    final bwCtrl = TextEditingController(text: initialBw.toStringAsFixed(6));
    final qCtrl = TextEditingController(text: initialQ.toStringAsFixed(6));
    bool syncing = false;
    double currentBw = initialBw;

    try {
      final applyToSelected = await showDialog<bool>(
        context: context,
        barrierDismissible: true,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDlgState) {
            final qVal = DdcCalibrationPoint.bandwidthToQ(currentBw);
            return ContentDialog(
              title: const Text('Bandwidth ↔ Q Factor Calculator'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Converts between DDCToolbox Octave Bandwidth (BW) and Parametric EQ Quality Factor (Q) using exact constant-Q audio formulas.',
                    style: TextStyle(fontSize: 11.5, color: AppColors.subtitleText),
                  ),
                  const SizedBox(height: 12),
                  InfoLabel(
                    label: 'Octave Bandwidth (BW)',
                    child: TextBox(
                      key: const ValueKey('ddc_bw_calc_bw_input'),
                      controller: bwCtrl,
                      onChanged: (text) {
                        if (syncing) return;
                        final parsed = double.tryParse(text.trim().replaceAll(',', '.'));
                        if (parsed == null || !parsed.isFinite || parsed <= 0.001) return;
                        syncing = true;
                        currentBw = parsed.clamp(0.01, 20.0);
                        final q = DdcCalibrationPoint.bandwidthToQ(currentBw);
                        qCtrl.text = q.toStringAsFixed(6);
                        syncing = false;
                        setDlgState(() {});
                      },
                    ),
                  ),
                  const SizedBox(height: 10),
                  InfoLabel(
                    label: 'Quality Factor (Q)',
                    child: TextBox(
                      key: const ValueKey('ddc_bw_calc_q_input'),
                      controller: qCtrl,
                      onChanged: (text) {
                        if (syncing) return;
                        final parsed = double.tryParse(text.trim().replaceAll(',', '.'));
                        if (parsed == null || !parsed.isFinite || parsed <= 0.01) return;
                        syncing = true;
                        currentBw = DdcCalibrationPoint.qToBandwidth(parsed);
                        bwCtrl.text = currentBw.toStringAsFixed(6);
                        syncing = false;
                        setDlgState(() {});
                      },
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppColors.recessedSurface,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: AppColors.hairline),
                    ),
                    child: Text(
                      'BW = ${currentBw.toStringAsFixed(4)} oct   ⇔   Q = ${qVal.toStringAsFixed(4)}\n'
                      'Ref: Q 0.7071 = 1.8999 oct (Butterworth)  •  Q 1.4142 = 1.0000 oct'
                      '${(currentBw < 0.05 || currentBw > 6.0) ? "\nNote: Apply clamps band BW to slider range [0.05, 6.00] oct." : ""}',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 10,
                        color: AppColors.enabledText,
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                Button(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Close'),
                ),
                if (selected != null && selected.type.usesBandwidth)
                  FilledButton(
                    key: const ValueKey('ddc_bw_calc_apply_btn'),
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('Apply to Selected Band'),
                  ),
              ],
            );
          },
        ),
      );

      if (!mounted || applyToSelected != true || selected == null) return;
      if (!selected.type.usesBandwidth) return;
      _recordUndoSnapshot();
      setState(() {
        selected.bandwidth = currentBw.clamp(0.05, 6.0);
      });
      _setStatus(
        'Applied BW ${selected.bandwidth.toStringAsFixed(3)} oct (Q ${selected.qFactor.toStringAsFixed(3)}) to Filter #${_selectedIdx + 1}.',
      );
    } finally {
      bwCtrl.dispose();
      qCtrl.dispose();
    }
  }

  Future<void> _showStabilityReportDialog() async {
    final report = DdcCodec.buildDualRateStabilityReport(_points);
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 660, maxHeight: 520),
        title: Row(
          children: [
            const Expanded(child: Text('Dual-Rate Pole Stability Report')),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: report.allStable
                    ? AppColors.success.withValues(alpha: 0.16)
                    : AppColors.danger.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: report.allStable ? AppColors.success : AppColors.danger,
                ),
              ),
              child: Text(
                report.allStable
                    ? 'ALL STABLE (${report.entries.length})'
                    : '${report.warningCount} WARNING(S)',
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: report.allStable ? AppColors.success : AppColors.danger,
                ),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Checks quadratic pole radius |p| at 44.1 kHz, 48 kHz, and float32 APO quantization (threshold |p| < 1.0, caution ≥ 0.9999).',
              style: TextStyle(fontSize: 11, color: AppColors.subtitleText),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              color: AppColors.recessedSurface,
              child: const Row(
                children: [
                  SizedBox(width: 28, child: Text('#', style: TextStyle(fontFamily: 'Consolas', fontSize: 10.5, fontWeight: FontWeight.w700))),
                  SizedBox(width: 46, child: Text('Type', style: TextStyle(fontFamily: 'Consolas', fontSize: 10.5, fontWeight: FontWeight.w700))),
                  SizedBox(width: 68, child: Text('Freq', style: TextStyle(fontFamily: 'Consolas', fontSize: 10.5, fontWeight: FontWeight.w700))),
                  Expanded(child: Text('|p| 44.1k', style: TextStyle(fontFamily: 'Consolas', fontSize: 10.5, fontWeight: FontWeight.w700))),
                  Expanded(child: Text('|p| 48k', style: TextStyle(fontFamily: 'Consolas', fontSize: 10.5, fontWeight: FontWeight.w700))),
                  Expanded(child: Text('f32 APO', style: TextStyle(fontFamily: 'Consolas', fontSize: 10.5, fontWeight: FontWeight.w700))),
                  SizedBox(width: 78, child: Text('Status', style: TextStyle(fontFamily: 'Consolas', fontSize: 10.5, fontWeight: FontWeight.w700))),
                ],
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: report.entries.length,
                itemBuilder: (_, idx) {
                  final e = report.entries[idx];
                  final maxF32 = math.max(e.float32PoleRadius441, e.float32PoleRadius48);
                  final statusLabel = !e.point.enabled
                      ? 'OFF'
                      : ((e.worstStability == DdcStability.unstable || e.float32Unstable)
                          ? 'UNSTABLE'
                          : (e.nearUnitCircle || e.worstStability == DdcStability.partiallyStable
                              ? 'CAUTION'
                              : 'STABLE'));
                  final statusColor = statusLabel == 'OFF'
                      ? AppColors.disabledText
                      : (statusLabel == 'UNSTABLE'
                          ? AppColors.danger
                          : (statusLabel == 'CAUTION' ? const Color(0xFFF59E0B) : AppColors.success));
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(color: AppColors.hairline.withValues(alpha: 0.5)),
                      ),
                    ),
                    child: Row(
                      children: [
                        SizedBox(width: 28, child: Text('${e.index + 1}', style: const TextStyle(fontFamily: 'Consolas', fontSize: 10.5))),
                        SizedBox(width: 46, child: Text(e.point.type.shortCode, style: TextStyle(fontFamily: 'Consolas', fontSize: 10.5, color: AppColors.accentText))),
                        SizedBox(
                          width: 68,
                          child: Text(
                            e.point.type.usesFrequency ? '${e.point.freqHz.round()} Hz' : 'Wide',
                            style: const TextStyle(fontFamily: 'Consolas', fontSize: 10.5),
                          ),
                        ),
                        Expanded(child: Text(e.poleRadius441.toStringAsFixed(6), style: const TextStyle(fontFamily: 'Consolas', fontSize: 10.5))),
                        Expanded(child: Text(e.poleRadius48.toStringAsFixed(6), style: const TextStyle(fontFamily: 'Consolas', fontSize: 10.5))),
                        Expanded(child: Text(maxF32.toStringAsFixed(6), style: const TextStyle(fontFamily: 'Consolas', fontSize: 10.5))),
                        SizedBox(
                          width: 78,
                          child: Text(
                            statusLabel,
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: statusColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _modeBtn(String label, ResponsePlotMode mode, Color col) {
    final active = _plotMode == mode;
    return StudioPressable(
      semanticLabel: 'Plot mode $label',
      selected: active,
      borderRadius: const BorderRadius.all(Radius.circular(2.5)),
      onPressed: () => setState(() => _plotMode = mode),
      builder: (context, hovered, pressed, focused) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: active
                ? col.withValues(alpha: 0.20)
                : (hovered ? AppColors.surfaceHover : AppColors.recessedSurface),
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(
              color: focused
                  ? AppColors.accent
                  : (active
                        ? col.withValues(alpha: 0.7)
                        : (hovered ? AppColors.hairlineHover : AppColors.hairline)),
            ),
          ),
          child: Text(
            label,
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

  Widget _srChip(double sr, String lbl) {
    final active = (_evalFs - sr).abs() < 10.0;
    return StudioPressable(
      semanticLabel: 'Sample rate $lbl',
      selected: active,
      borderRadius: const BorderRadius.all(Radius.circular(2.5)),
      onPressed: () => setState(() => _evalFs = sr),
      builder: (context, hovered, pressed, focused) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: active
                ? AppColors.surfaceElevated
                : (hovered ? AppColors.surfaceHover : Colors.transparent),
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(
              color: focused
                  ? AppColors.accent
                  : (active
                        ? AppColors.accent.withValues(alpha: 0.55)
                        : (hovered ? AppColors.hairlineHover : AppColors.hairline)),
            ),
          ),
          child: Text(
            lbl,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 9.5,
              color: active ? AppColors.enabledText : AppColors.subtitleText,
            ),
          ),
        );
      },
    );
  }
}
