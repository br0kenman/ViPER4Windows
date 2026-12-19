import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/convolver_analyzer.dart';
import 'package:viper4windows/utils/ddc_math.dart';
import 'package:viper4windows/utils/folder_launcher.dart';
import 'package:viper4windows/widgets/ddc_response_plot.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/searchable_picker.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/studio_slider.dart';

/// Built-in Convolver Impulse Response Studio.
///
/// Two studio workflows:
/// - **Synthesize EQ to IR**: Generate Minimum-Phase (Real-Cepstrum Hilbert
///   Transform) or Linear-Phase (Blackman Windowed IFFT) `.wav` IRs at
///   44.1 / 48 / 96 / 192 kHz from active Parametric EQ, GraphicEQ (ArbEQ),
///   or pasted REW/AutoEQ ParametricEQ.txt / GraphicEQ strings.
/// - **Edit & Transform Existing IR**: Load any `.wav` / `.irs` file, trim
///   silence by start/end dB thresholds, peak-normalize, apply fade-in /
///   fade-out, adjust stereo width, invert polarity, reverse, or convert to
///   Minimum-Phase (MPS) with live waveform, FFT spectrum, and acoustic metrics.
class ConvolverStudioScreen extends StatefulWidget {
  final String? initialIrPath;

  const ConvolverStudioScreen({super.key, this.initialIrPath});

  @override
  State<ConvolverStudioScreen> createState() => _ConvolverStudioScreenState();
}

class _ConvolverStudioScreenState extends State<ConvolverStudioScreen> {
  int _tab = 0; // 0 = Synthesize EQ -> IR, 1 = Edit Existing IR
  final TextEditingController _nameCtrl = TextEditingController(text: 'Custom_IR');
  final TextEditingController _eqInputCtrl = TextEditingController(
    text:
        'Preamp: -3.0 dB\n'
        'Filter 1: ON LSC Fc 105 Hz Gain 3.0 dB Q 0.71\n'
        'Filter 2: ON PK Fc 250 Hz Gain -1.5 dB Q 1.2\n'
        'Filter 3: ON PK Fc 3200 Hz Gain 2.0 dB Q 1.4\n'
        'Filter 4: ON HSC Fc 10000 Hz Gain 1.5 dB Q 0.71',
  );

  // Synthesizer params
  int _synthSr = 48000;
  int _synthTaps = 8192;
  bool _synthMinPhase = true;
  bool _synthAutoPreamp = true;
  double _synthManualPreamp = 0.0;

  // Editor params
  DecodedIrData? _sourceIr;
  String _sourceLabel = '';
  bool _editTrim = false;
  double _editStartCutDb = -80.0;
  double _editEndCutDb = -100.0;
  bool _editNormalize = false;
  double _editTargetPeakDb = -0.5;
  double _editFadeInMs = 0.0;
  double _editFadeOutMs = 0.0;
  double _editStereoWidth = 100.0;
  bool _editInvert = false;
  bool _editReverse = false;
  bool _editConvertMps = false;

  static const List<({String label, String assetPath, String fileName})> _bundledHrtfIrs = [
    (
      label: 'Crossfeed (True-Stereo 4-Ch HRTF)',
      assetPath: 'assets/irs/CorredHRTF_Crossfeed.wav',
      fileName: 'CorredHRTF_Crossfeed.wav',
    ),
    (
      label: 'Surround 1 (True-Stereo 4-Ch HRTF)',
      assetPath: 'assets/irs/CorredHRTF_Surround1.wav',
      fileName: 'CorredHRTF_Surround1.wav',
    ),
    (
      label: 'Surround 2 (True-Stereo 4-Ch HRTF)',
      assetPath: 'assets/irs/CorredHRTF_Surround2.wav',
      fileName: 'CorredHRTF_Surround2.wav',
    ),
    (
      label: 'Surround 2 Wet64 (True-Stereo 4-Ch HRTF)',
      assetPath: 'assets/irs/CorredHRTF_Surround2_Wet64.wav',
      fileName: 'CorredHRTF_Surround2_Wet64.wav',
    ),
  ];

  // Live preview state
  DecodedIrData? _previewIr;
  ConvolverAnalysisResult? _previewAnalysis;
  String? _status;
  bool _statusError = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialIrPath != null && widget.initialIrPath!.isNotEmpty) {
      _tab = 1;
      _loadSourceIr(widget.initialIrPath!);
    } else {
      _rebuildSynthesizedPreview();
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _eqInputCtrl.dispose();
    super.dispose();
  }

  void _setStatus(String msg, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _status = msg;
      _statusError = error;
    });
  }

  int _irLoadGen = 0;

  Future<void> _loadSourceIr(String path) async {
    final gen = ++_irLoadGen;
    try {
      final decoded = await ConvolverIrEngine.decodeFileAsync(path);
      if (!mounted || gen != _irLoadGen) return;
      if (decoded == null) {
        _setStatus('Unsupported WAV/IRS format or missing file.', error: true);
        return;
      }
      final base = path.split(RegExp(r'[/\\]')).last;
      setState(() {
        _sourceIr = decoded;
        _sourceLabel = base;
        _nameCtrl.text =
            '${base.replaceAll(RegExp(r'\.(wav|irs)$', caseSensitive: false), '')}_edited';
      });
      _rebuildEditedPreview();
      _setStatus('Loaded "$base" (${decoded.channels}ch @ ${decoded.sampleRate} Hz, ${decoded.frames} frames)');
    } catch (e) {
      if (mounted && gen == _irLoadGen) _setStatus('Load failed: $e', error: true);
    }
  }

  Future<void> _loadBundledHrtfIr(
    ({String label, String assetPath, String fileName}) item,
  ) async {
    final gen = ++_irLoadGen;
    try {
      final data = await rootBundle.load(item.assetPath);
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final decoded = ConvolverIrEngine.decodeBytes(bytes);
      if (!mounted || gen != _irLoadGen) return;
      if (decoded == null) {
        _setStatus('Failed to decode bundled HRTF "${item.fileName}".', error: true);
        return;
      }
      setState(() {
        _tab = 1;
        _sourceIr = decoded;
        _sourceLabel = '${item.fileName} (Bundled JDSP4Linux HRTF)';
        _nameCtrl.text = item.fileName.replaceAll(RegExp(r'\.wav$', caseSensitive: false), '');
        if (decoded.channels == 4) {
          _editConvertMps = false;
          _editStereoWidth = 100.0;
        }
      });
      _rebuildEditedPreview();
      _setStatus(
        'Loaded bundled "${item.fileName}" (${decoded.channels}ch True-Stereo HRTF @ ${decoded.sampleRate} Hz, ${decoded.frames} frames).',
      );
    } catch (e) {
      _setStatus('Bundled IR load failed: $e', error: true);
    }
  }

  void _pullFromActivePeq() {
    final viper = context.read<ViperState>();
    final eq = viper.active.eq;
    final scale = (eq.gainScalePct / 100.0) * (eq.invertCurve ? -1.0 : 1.0);
    final buf = StringBuffer('Preamp: 0.0 dB\n');
    int emitted = 0;
    for (final b in eq.peqBands) {
      if (!b.enabled) continue;
      final effGain = b.gain * scale;
      if (b.typeIndex == 8) {
        // Tilt Shelf -> complementary LowShelf (-half) + HighShelf (+half)
        // matching C++ ParametricEQ / StudioEqNode Baxandall tilt Q scaling.
        final half = effGain * 0.5;
        final tiltQ = (b.q * 0.55).clamp(0.35, 1.2);
        emitted++;
        buf.writeln(
          'Filter $emitted: ON LSC Fc ${b.frequency.toStringAsFixed(1)} Hz Gain ${(-half).toStringAsFixed(2)} dB Q ${tiltQ.toStringAsFixed(3)}',
        );
        emitted++;
        buf.writeln(
          'Filter $emitted: ON HSC Fc ${b.frequency.toStringAsFixed(1)} Hz Gain ${half.toStringAsFixed(2)} dB Q ${tiltQ.toStringAsFixed(3)}',
        );
        continue;
      }
      final code = switch (b.typeIndex) {
        0 => 'LPQ',
        1 => 'HPQ',
        2 => 'BP2',
        3 => 'NO',
        4 => 'AP',
        6 => 'LSC',
        7 => 'HSC',
        _ => 'PK',
      };
      emitted++;
      buf.writeln(
        'Filter $emitted: ON $code Fc ${b.frequency.toStringAsFixed(1)} Hz Gain ${effGain.toStringAsFixed(2)} dB Q ${b.q.toStringAsFixed(2)}',
      );
    }
    if (emitted == 0) {
      _setStatus('No enabled Parametric EQ bands to import.', error: true);
      return;
    }
    _eqInputCtrl.text = buf.toString().trim();
    _rebuildSynthesizedPreview();
    _setStatus(
      'Imported $emitted active filter(s) from Parametric EQ'
      '${eq.gainScalePct != 100 ? " (Scale ${eq.gainScalePct}%)" : ""}'
      '${eq.invertCurve ? " [Inverted]" : ""}.',
    );
  }

  void _pullFromActiveArbEq() {
    final viper = context.read<ViperState>();
    final k = viper.active.arbEq.kernel.trim();
    if (k.isEmpty) {
      _setStatus('Active ArbEQ GraphicEQ string is empty.', error: true);
      return;
    }
    _eqInputCtrl.text = k;
    _rebuildSynthesizedPreview();
    _setStatus('Imported GraphicEQ string from active ArbEQ.');
  }

  void _rebuildSynthesizedPreview() {
    final raw = _eqInputCtrl.text.trim();
    if (raw.isEmpty) return;

    double Function(double freqHz)? evalFn;
    double parsedPreamp = 0.0;

    final peq = DdcCodec.parseParametricEqText(raw);
    if (peq.points.isNotEmpty) {
      parsedPreamp = peq.preampDb;
      final sections = peq.points
          .where((p) => p.enabled)
          .map((p) => p.toSos(_synthSr.toDouble()))
          .toList();
      evalFn = (f) {
        double sum = 0.0;
        for (final s in sections) {
          sum += s.magnitudeDbAt(f, _synthSr.toDouble());
        }
        return sum;
      };
    } else {
      final fr = DdcCodec.parseFrequencyResponseCsv(raw);
      if (fr.length >= 2) {
        evalFn = (f) {
          if (f <= fr.first.freqHz) return fr.first.db;
          if (f >= fr.last.freqHz) return fr.last.db;
          int lo = 0, hi = fr.length - 1;
          while (hi - lo > 1) {
            final mid = (lo + hi) >> 1;
            if (fr[mid].freqHz <= f) {
              lo = mid;
            } else {
              hi = mid;
            }
          }
          final t = (math.log(f) - math.log(fr[lo].freqHz)) /
              math.max(1e-9, math.log(fr[hi].freqHz) - math.log(fr[lo].freqHz));
          return fr[lo].db + t * (fr[hi].db - fr[lo].db);
        };
      }
    }

    if (evalFn == null) {
      _setStatus('Enter valid ParametricEQ.txt filters or GraphicEQ / CSV pairs.', error: true);
      return;
    }

    double preamp = _synthManualPreamp;
    if (_synthAutoPreamp) {
      // Find peak gain over 20..20k and apply exact headroom preamp so IR never clips
      double maxG = 0.0;
      for (int i = 0; i < 160; i++) {
        final f = 20.0 * math.pow(1000.0, i / 159.0).toDouble();
        final g = evalFn(f);
        if (g > maxG) maxG = g;
      }
      final autoHeadroom = maxG > 0 ? -maxG - 0.5 : 0.0;
      preamp = math.min(parsedPreamp, autoHeadroom);
    }

    final ir = ConvolverIrEngine.synthesizeEqIr(
      gainDbAt: evalFn,
      sampleRate: _synthSr,
      taps: _synthTaps,
      minimumPhase: _synthMinPhase,
      preampDb: preamp,
      stereo: true,
    );
    final analysis = ConvolverIrEngine.analyzeDecoded(
      ir,
      fileName: '${_nameCtrl.text}.wav',
      fileSizeBytes: 44 + ir.samples.length * 4,
    );
    setState(() {
      _previewIr = ir;
      _previewAnalysis = analysis;
    });
  }

  void _rebuildEditedPreview() {
    final src = _sourceIr;
    if (src == null) return;
    final isTrueStereo4Ch = src.channels == 4;
    final edited = ConvolverIrEngine.processIr(
      src,
      trimSilence: _editTrim,
      startCutDb: _editStartCutDb,
      endCutDb: _editEndCutDb,
      normalizePeak: _editNormalize,
      targetPeakDb: _editTargetPeakDb,
      fadeInMs: _editFadeInMs,
      fadeOutMs: _editFadeOutMs,
      stereoWidthPct: isTrueStereo4Ch ? 100.0 : _editStereoWidth,
      invertPolarity: _editInvert,
      reverse: _editReverse,
      convertToMinPhase: isTrueStereo4Ch ? false : _editConvertMps,
    );
    final analysis = ConvolverIrEngine.analyzeDecoded(
      edited,
      fileName: '${_nameCtrl.text}.wav',
      fileSizeBytes: 44 + edited.samples.length * 4,
    );
    setState(() {
      _previewIr = edited;
      _previewAnalysis = analysis;
    });
  }

  Future<void> _saveToKernel({required bool applyLive}) async {
    final ir = _previewIr;
    if (ir == null) {
      _setStatus('Generate or load an impulse response first.', error: true);
      return;
    }
    final rawName = _nameCtrl.text.trim().isEmpty ? 'Custom_IR' : _nameCtrl.text.trim();
    final safeName = '${rawName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')}.wav';
    final wavBytes = ConvolverIrEngine.encodeWavFloat32(ir);

    final viper = context.read<ViperState>();
    if (viper.isHeadlessTestMode || viper.fileManager.isInMemory) {
      _setStatus(
        'Prepared "$safeName" (${(wavBytes.length / 1024).toStringAsFixed(1)} KB, in-memory preview mode, disk write skipped).',
      );
      return;
    }
    final path = viper.fileManager.filePath(safeName, ProfileFileType.kernel);
    try {
      final f = File(path);
      await f.parent.create(recursive: true);
      await f.writeAsBytes(wavBytes);
      if (!mounted) return;
      viper.registerFile(safeName, ProfileFileType.kernel);
      unawaited(viper.refreshFileListsAsync(onlyType: ProfileFileType.kernel));
      if (applyLive) {
        await viper.setConvolverKernel(safeName, forceReload: true);
        await viper.setConvolverEnabled(true);
        _setStatus('Saved "$safeName" (${(wavBytes.length / 1024).toStringAsFixed(1)} KB) and applied live to Convolver.');
      } else {
        _setStatus('Saved "$safeName" to ViPER4Windows Kernel folder.');
      }
    } catch (e) {
      _setStatus('Failed saving WAV IR: $e', error: true);
    }
  }

  Future<void> _exportWavExternal() async {
    final ir = _previewIr;
    if (ir == null) return;
    try {
      final outPath = await FilePicker.saveFile(
        dialogTitle: 'Export Impulse Response (.wav)',
        fileName: '${_nameCtrl.text.trim().isEmpty ? "Custom_IR" : _nameCtrl.text.trim()}.wav',
        allowedExtensions: ['wav'],
        type: FileType.custom,
      );
      if (!mounted || outPath == null) return;
      await File(outPath).writeAsBytes(ConvolverIrEngine.encodeWavFloat32(ir));
      _setStatus('Exported 32-bit Float WAV to $outPath');
    } catch (e) {
      _setStatus('Export WAV failed: $e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final viper = context.watch<ViperState>();
    final convEnabled = viper.active.convolver.enabled;
    final analysis = _previewAnalysis;

    return LayoutBuilder(
      builder: (context, constraints) {
        final compactLayout =
            constraints.maxHeight < 560 || constraints.maxWidth < 860;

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
              // Single canonical Convolver live ON/OFF ToggleSwitch
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: convEnabled
                      ? AppColors.accent.withValues(alpha: 0.14)
                      : AppColors.recessedSurface,
                  borderRadius: BorderRadius.circular(2.5),
                  border: Border.all(
                    color: convEnabled
                        ? AppColors.accent.withValues(alpha: 0.55)
                        : AppColors.hairline,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Convolver',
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
                        convEnabled ? 'ON' : 'OFF',
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: convEnabled
                              ? AppColors.accentText
                              : AppColors.disabledText,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    ToggleSwitch(
                      key: const ValueKey('convolver_enable_switch'),
                      checked: convEnabled,
                      onChanged: (v) => viper.setConvolverEnabled(v),
                    ),
                  ],
                ),
              ),
              _tabBtn('Synthesize EQ to IR', 0),
              _tabBtn('Edit & Transform IR', 1),
              const SizedBox(width: 6),
              SizedBox(
                width: 200,
                child: TextBox(
                  controller: _nameCtrl,
                  placeholder: 'IR File Name',
                  prefix: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(
                      '.wav',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 10.5,
                        color: AppColors.accentText,
                      ),
                    ),
                  ),
                ),
              ),
              Button(
                key: const ValueKey('convolver_studio_open_folder_btn'),
                onPressed: viper.fileManager.isInMemory
                    ? null
                    : () => FolderLauncher.openDirectory(
                          viper.fileManager.directoryPath(
                            ProfileFileType.kernel,
                          ),
                        ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(FluentIcons.folder_open, size: 12),
                    SizedBox(width: 6),
                    Text('Kernel Folder'),
                  ],
                ),
              ),
              Button(
                onPressed: _exportWavExternal,
                child: const Text('Export WAV...'),
              ),
              Button(
                onPressed: () => _saveToKernel(applyLive: false),
                child: const Text('Save to Kernel'),
              ),
              FilledButton(
                onPressed: () => _saveToKernel(applyLive: true),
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

        final statusLine = _status == null
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  _status!,
                  style: TextStyle(
                    fontSize: 11,
                    color: _statusError ? AppColors.danger : AppColors.success,
                  ),
                ),
              );

        final previewCard = (analysis != null && analysis.isValid)
            ? Container(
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
                          flex: 3,
                          child: DdcResponsePlot(
                            freqsHz: analysis.spectrumFreqsHz,
                            magnitudeDb: analysis.spectrumMagDb,
                            phaseDeg: List.filled(analysis.spectrumFreqsHz.length, 0.0),
                            groupDelayMs: List.filled(analysis.spectrumFreqsHz.length, 0.0),
                            mode: ResponsePlotMode.magnitude,
                            height: compactLayout ? 130 : 150,
                            curveColor: const Color(0xFF34D399),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: Container(
                            height: compactLayout ? 130 : 150,
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: AppColors.meterWell,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: AppColors.hairline),
                            ),
                            child: CustomPaint(
                              painter: _StudioWavePainter(
                                peaks: analysis.waveformPeaks,
                                color: AppColors.accent,
                              ),
                              size: Size.infinite,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        _badge('FORMAT', analysis.formatLabel),
                        _badge('RATE', '${analysis.sampleRate} Hz • ${analysis.channelLabel}'),
                        _badge('DURATION', '${analysis.frames} f (${analysis.durationMs.toStringAsFixed(1)} ms)'),
                        _badge('PEAK', '${analysis.peakDbfs.toStringAsFixed(1)} dBFS @ ${analysis.peakTimeMs.toStringAsFixed(1)} ms'),
                        _badge('RMS', '${analysis.rmsDbfs.toStringAsFixed(1)} dBFS'),
                        _badge('CREST', '${analysis.crestFactorDb.toStringAsFixed(1)} dB'),
                        _badge('RT60', '${analysis.estimatedRt60Ms.toStringAsFixed(0)} ms'),
                        _badge('PHASE', analysis.phaseType),
                      ],
                    ),
                  ],
                ),
              )
            : const SizedBox.shrink();

        final bodyCard = Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.cardBackground,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(color: AppColors.hairline),
          ),
          child: _tab == 0
              ? _buildSynthesizerTab(compact: compactLayout)
              : _buildEditorTab(),
        );

        if (compactLayout) {
          return ScaffoldPage.scrollable(
            padding: const EdgeInsets.all(12),
            children: [
              topBar,
              statusLine,
              if (analysis != null && analysis.isValid) ...[
                const SizedBox(height: 10),
                previewCard,
              ],
              const SizedBox(height: 10),
              bodyCard,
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
              if (analysis != null && analysis.isValid) ...[
                previewCard,
                const SizedBox(height: 10),
              ],
              Expanded(child: bodyCard),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSynthesizerTab({bool compact = false}) {
    final sourceHeader = Wrap(
      spacing: 6,
      runSpacing: 6,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          'EQ Source (ParametricEQ.txt / GraphicEQ / CSV)',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: AppColors.enabledText,
          ),
        ),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            Button(
              key: const ValueKey('convolver_pull_peq'),
              onPressed: _pullFromActivePeq,
              child: const Text('Pull Active PEQ'),
            ),
            Button(
              onPressed: _pullFromActiveArbEq,
              child: const Text('Pull Active ArbEQ'),
            ),
          ],
        ),
      ],
    );

    final settingsColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'FIR Synthesis Settings',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: AppColors.enabledText,
          ),
        ),
        const SizedBox(height: 10),
        _comboRow<int>(
          'Sample Rate',
          _synthSr,
          const [44100, 48000, 96000, 192000],
          (v) => '$v Hz',
          (v) {
            setState(() => _synthSr = v);
            _rebuildSynthesizedPreview();
          },
        ),
        _comboRow<int>(
          'Tap Length',
          _synthTaps,
          const [2048, 4096, 8192, 16384, 32768],
          (v) => '$v taps (${(v * 1000.0 / _synthSr).toStringAsFixed(0)} ms)',
          (v) {
            setState(() => _synthTaps = v);
            _rebuildSynthesizedPreview();
          },
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: StudioPressable(
                semanticLabel: 'Minimum-Phase FIR',
                selected: _synthMinPhase,
                borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                onPressed: () {
                  setState(() => _synthMinPhase = true);
                  _rebuildSynthesizedPreview();
                },
                builder: (context, hovered, pressed, focused) {
                  return Container(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: _synthMinPhase
                          ? AppColors.accent.withValues(alpha: 0.22)
                          : (hovered
                                ? AppColors.surfaceHover
                                : AppColors.recessedSurface),
                      borderRadius: BorderRadius.circular(2.5),
                      border: Border.all(
                        color: focused || _synthMinPhase
                            ? AppColors.accent
                            : (hovered
                                  ? AppColors.hairlineHover
                                  : AppColors.hairline),
                      ),
                    ),
                    child: Text(
                      'Minimum-Phase',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: _synthMinPhase
                            ? AppColors.enabledText
                            : AppColors.subtitleText,
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: StudioPressable(
                semanticLabel: 'Linear-Phase FIR',
                selected: !_synthMinPhase,
                borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                onPressed: () {
                  setState(() => _synthMinPhase = false);
                  _rebuildSynthesizedPreview();
                },
                builder: (context, hovered, pressed, focused) {
                  return Container(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: !_synthMinPhase
                          ? AppColors.accent.withValues(alpha: 0.22)
                          : (hovered
                                ? AppColors.surfaceHover
                                : AppColors.recessedSurface),
                      borderRadius: BorderRadius.circular(2.5),
                      border: Border.all(
                        color: focused || !_synthMinPhase
                            ? AppColors.accent
                            : (hovered
                                  ? AppColors.hairlineHover
                                  : AppColors.hairline),
                      ),
                    ),
                    child: Text(
                      'Linear-Phase',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: !_synthMinPhase
                            ? AppColors.enabledText
                            : AppColors.subtitleText,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Checkbox(
          checked: _synthAutoPreamp,
          content: const Flexible(
            child: Text(
              'Auto Headroom Preamp (Prevents Clipping)',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5),
            ),
          ),
          onChanged: (v) {
            setState(() => _synthAutoPreamp = v ?? true);
            _rebuildSynthesizedPreview();
          },
        ),
        if (!_synthAutoPreamp) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              SizedBox(
                width: 80,
                child: Text(
                  'Preamp',
                  style: TextStyle(fontSize: 11, color: AppColors.subtitleText),
                ),
              ),
              Expanded(
                child: StudioSlider(
                  value: _synthManualPreamp,
                  min: -18.0,
                  max: 6.0,
                  showCenterTick: true,
                  onChanged: (v) {
                    setState(() => _synthManualPreamp = (v * 10).round() / 10.0);
                    _rebuildSynthesizedPreview();
                  },
                ),
              ),
              SizedBox(
                width: 56,
                child: Text(
                  '${_synthManualPreamp.toStringAsFixed(1)} dB',
                  textAlign: TextAlign.right,
                  style: const TextStyle(fontFamily: 'Consolas', fontSize: 10.5),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 14),
        FilledButton(
          onPressed: _rebuildSynthesizedPreview,
          child: const Text('Synthesize & Preview IR'),
        ),
      ],
    );

    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          sourceHeader,
          const SizedBox(height: 8),
          SizedBox(
            height: 150,
            child: TextBox(
              key: const ValueKey('convolver_eq_input'),
              controller: _eqInputCtrl,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              style: const TextStyle(fontFamily: 'Consolas', fontSize: 11.5),
            ),
          ),
          const SizedBox(height: 14),
          settingsColumn,
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 3,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              sourceHeader,
              const SizedBox(height: 8),
              Expanded(
                child: TextBox(
                  key: const ValueKey('convolver_eq_input'),
                  controller: _eqInputCtrl,
                  maxLines: null,
                  expands: true,
                  textAlignVertical: TextAlignVertical.top,
                  style: const TextStyle(fontFamily: 'Consolas', fontSize: 11.5),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          flex: 2,
          child: SingleChildScrollView(child: settingsColumn),
        ),
      ],
    );
  }

  Widget _buildEditorTab() {
    final viper = context.watch<ViperState>();
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Button(
                onPressed: () async {
                  try {
                    final res = await FilePicker.pickFiles(
                      dialogTitle: 'Open Impulse Response (.wav / .irs)',
                      type: FileType.custom,
                      allowedExtensions: ['wav', 'irs'],
                    );
                    if (!mounted || res == null || res.files.isEmpty) return;
                    final pickedPath = res.files.first.path;
                    if (pickedPath != null && pickedPath.isNotEmpty) {
                      await _loadSourceIr(pickedPath);
                    }
                  } catch (e) {
                    if (mounted) _setStatus('File picker failed: $e', error: true);
                  }
                },
                child: const Text('Open WAV / IRS...'),
              ),
              DropDownButton(
                key: const ValueKey('convolver_bundled_hrtf_btn'),
                title: Text('Bundled HRTF IR (${_bundledHrtfIrs.length})'),
                items: [
                  for (final item in _bundledHrtfIrs)
                    MenuFlyoutItem(
                      text: Text(item.label),
                      onPressed: () => _loadBundledHrtfIr(item),
                    ),
                ],
              ),
              if (viper.kernelFiles.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 230),
                  child: Button(
                    key: const ValueKey('convolver_installed_picker_btn'),
                    onPressed: () {
                      showFilePickerDialog(
                        context,
                        title: 'Installed IR Kernels (${viper.kernelFiles.length})',
                        selectedItem: viper.active.convolver.kernel,
                        items: viper.kernelFiles,
                        showClearAction: false,
                        isLoading: viper.isLoadingFileLists,
                        onOpenFolder: viper.fileManager.isInMemory
                            ? null
                            : () => FolderLauncher.openDirectory(
                                  viper.fileManager.directoryPath(
                                    ProfileFileType.kernel,
                                  ),
                                ),
                        onSelected: (name) {
                          if (name.isEmpty) return;
                          final path = viper.fileManager.filePath(
                            name,
                            ProfileFileType.kernel,
                          );
                          _loadSourceIr(path);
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
                            'Installed IR (${viper.kernelFiles.length})',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              Text(
                _sourceLabel.isEmpty ? 'No source IR loaded yet.' : 'Source: $_sourceLabel',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: AppColors.subtitleText),
              ),
            ],
          ),
          if (_sourceIr?.channels == 4) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: AppColors.accent.withValues(alpha: 0.45)),
              ),
              child: Text(
                'True-Stereo 4-Channel HRTF Matrix detected (LL / LR / RL / RR). Minimum-Phase conversion and Stereo Width are locked OFF to preserve inter-aural time delay (ITD) & spatial cues.',
                style: TextStyle(fontSize: 11, color: AppColors.enabledText),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 16,
            runSpacing: 8,
            children: [
              Checkbox(
                checked: _editTrim,
                content: const Text('Auto-Trim Silence', style: TextStyle(fontSize: 11.5)),
                onChanged: (v) {
                  setState(() => _editTrim = v ?? false);
                  _rebuildEditedPreview();
                },
              ),
              Checkbox(
                checked: _editNormalize,
                content: const Text('Normalize Peak', style: TextStyle(fontSize: 11.5)),
                onChanged: (v) {
                  setState(() => _editNormalize = v ?? false);
                  _rebuildEditedPreview();
                },
              ),
              Checkbox(
                checked: _sourceIr?.channels == 4 ? false : _editConvertMps,
                content: Text(
                  'Convert to Minimum-Phase (MPS)',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: _sourceIr?.channels == 4
                        ? AppColors.disabledText
                        : AppColors.enabledText,
                  ),
                ),
                onChanged: _sourceIr?.channels == 4
                    ? null
                    : (v) {
                        setState(() => _editConvertMps = v ?? false);
                        _rebuildEditedPreview();
                      },
              ),
              Checkbox(
                checked: _editInvert,
                content: const Text('Invert Polarity', style: TextStyle(fontSize: 11.5)),
                onChanged: (v) {
                  setState(() => _editInvert = v ?? false);
                  _rebuildEditedPreview();
                },
              ),
              Checkbox(
                checked: _editReverse,
                content: const Text('Reverse IR', style: TextStyle(fontSize: 11.5)),
                onChanged: (v) {
                  setState(() => _editReverse = v ?? false);
                  _rebuildEditedPreview();
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_editTrim) ...[
            _editSliderRow('Start Cut dB', _editStartCutDb, -110, -30, '${_editStartCutDb.round()} dB', (v) {
              setState(() => _editStartCutDb = v);
              _rebuildEditedPreview();
            }),
            _editSliderRow('End Cut dB', _editEndCutDb, -120, -40, '${_editEndCutDb.round()} dB', (v) {
              setState(() => _editEndCutDb = v);
              _rebuildEditedPreview();
            }),
          ],
          if (_editNormalize)
            _editSliderRow('Target Peak', _editTargetPeakDb, -12, 0, '${_editTargetPeakDb.toStringAsFixed(1)} dBFS', (v) {
              setState(() => _editTargetPeakDb = (v * 10).round() / 10.0);
              _rebuildEditedPreview();
            }),
          if (_sourceIr?.channels != 4)
            _editSliderRow('Stereo Width', _editStereoWidth, 0, 200, '${_editStereoWidth.round()}%', (v) {
              setState(() => _editStereoWidth = v);
              _rebuildEditedPreview();
            }, center: true),
          _editSliderRow('Fade-In', _editFadeInMs, 0, 150, '${_editFadeInMs.round()} ms', (v) {
            setState(() => _editFadeInMs = v);
            _rebuildEditedPreview();
          }),
          _editSliderRow('Fade-Out', _editFadeOutMs, 0, 300, '${_editFadeOutMs.round()} ms', (v) {
            setState(() => _editFadeOutMs = v);
            _rebuildEditedPreview();
          }),
        ],
      ),
    );
  }

  Widget _editSliderRow(
    String label,
    double value,
    double min,
    double max,
    String readout,
    ValueChanged<double> onChanged, {
    bool center = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          SizedBox(
            width: 100,
            child: Text(label, style: TextStyle(fontSize: 11.5, color: AppColors.subtitleText)),
          ),
          Expanded(
            child: StudioSlider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              showCenterTick: center,
              onChanged: onChanged,
            ),
          ),
          const SizedBox(width: 8),
          LockedTextWidth(
            sizerSamples: const ['-24.0 dBFS', '100.0%'],
            alignment: Alignment.centerRight,
            minWidth: 72,
            style: const TextStyle(
              fontFamily: 'Consolas',
              fontSize: 11,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
            child: Text(
              readout,
              textAlign: TextAlign.right,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 11,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: AppColors.enabledText,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _comboRow<T>(
    String label,
    T value,
    List<T> items,
    String Function(T) fmt,
    ValueChanged<T> onChanged,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: 92,
            child: Text(label, style: TextStyle(fontSize: 11.5, color: AppColors.subtitleText)),
          ),
          Expanded(
            child: ComboBox<T>(
              isExpanded: true,
              value: value,
              items: items
                  .map(
                    (e) => ComboBoxItem<T>(
                      value: e,
                      child: Text(
                        fmt(e),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (v) {
                if (v != null) onChanged(v);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabBtn(String label, int idx) {
    final active = _tab == idx;
    return StudioPressable(
      semanticLabel: label,
      selected: active,
      borderRadius: const BorderRadius.all(Radius.circular(2.5)),
      onPressed: () {
        setState(() => _tab = idx);
        if (idx == 0) {
          _rebuildSynthesizedPreview();
        } else {
          _rebuildEditedPreview();
        }
      },
      builder: (context, hovered, pressed, focused) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: active
                ? AppColors.accent.withValues(alpha: 0.20)
                : (hovered ? AppColors.surfaceHover : AppColors.recessedSurface),
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(
              color: focused || active
                  ? AppColors.accent
                  : (hovered ? AppColors.hairlineHover : AppColors.hairline),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: active ? AppColors.enabledText : AppColors.subtitleText,
            ),
          ),
        );
      },
    );
  }

  Widget _badge(String k, String v) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: AppColors.recessedSurface,
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(color: AppColors.hairline),
        ),
        child: Text(
          '$k: $v',
          style: TextStyle(fontFamily: 'Consolas', fontSize: 9.5, color: AppColors.enabledText),
        ),
      );
}

class _StudioWavePainter extends CustomPainter {
  final List<double> peaks;
  final Color color;

  const _StudioWavePainter({required this.peaks, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height * 0.5;
    canvas.drawLine(
      Offset(0, cy),
      Offset(size.width, cy),
      Paint()..color = Colors.white.withValues(alpha: 0.14),
    );
    if (peaks.isEmpty) return;
    final step = size.width / peaks.length;
    final p = Paint()
      ..color = color
      ..strokeWidth = math.max(1.2, step - 0.5);
    for (int i = 0; i < peaks.length; i++) {
      final x = (i + 0.5) * step;
      final h = (peaks[i] * size.height * 0.45).clamp(0.8, size.height * 0.46);
      canvas.drawLine(Offset(x, cy - h), Offset(x, cy + h), p);
    }
  }

  @override
  bool shouldRepaint(covariant _StudioWavePainter old) =>
      old.peaks != peaks || old.color != color;
}
