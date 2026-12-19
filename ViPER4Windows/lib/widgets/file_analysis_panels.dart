import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/utils/convolver_analyzer.dart';
import 'package:viper4windows/utils/ddc_math.dart';
import 'package:viper4windows/widgets/ddc_response_plot.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';

/// Inline ViPER-DDC Technical File Inspector & Magnitude / Phase / Group Delay
/// Plot displayed directly inside the ViPER-DDC card.
///
/// Uses stale-while-revalidate rendering, a fixed plot height, and a single-row
/// horizontal scrollable stats strip so switching `.vdc` files with `<` / `>`
/// or encountering an unreadable file produces `0.0px` vertical height change
/// and never forces the parent `Scrollable` to clamp upward.
class DdcInlineAnalysisPanel extends StatefulWidget {
  final String filePath;
  final int activeSampleRate;
  final String? errorMessage;

  const DdcInlineAnalysisPanel({
    super.key,
    required this.filePath,
    this.activeSampleRate = 48000,
    this.errorMessage,
  });

  @override
  State<DdcInlineAnalysisPanel> createState() => _DdcInlineAnalysisPanelState();
}

class _DdcInlineAnalysisPanelState extends State<DdcInlineAnalysisPanel> {
  static const double _plotHeight = 144.0;

  DdcAnalysisResult? _result;
  int _fileBytes = 0;
  bool _loading = false;
  ResponsePlotMode _plotMode = ResponsePlotMode.magnitude;
  int _loadGen = 0;
  bool _visible = false;
  bool _dirty = true;
  String _loadedPath = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    if (_visible && (_dirty || _loadedPath != widget.filePath)) {
      _dirty = false;
      _loadedPath = widget.filePath;
      _startLoad();
    }
  }

  static bool _is441Family(int sr) => sr > 0 && sr % 44100 == 0;

  @override
  void didUpdateWidget(covariant DdcInlineAnalysisPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filePath != widget.filePath ||
        _is441Family(oldWidget.activeSampleRate) !=
            _is441Family(widget.activeSampleRate)) {
      // Always invalidate in-flight async loads immediately (even while offstage!)
      // so a stale completion can never overwrite newer state.
      ++_loadGen;
      _loading = false;
      _dirty = true;
      if (widget.filePath.isEmpty) {
        _result = null;
        _loadedPath = '';
      }
      if (_visible) {
        _dirty = false;
        _loadedPath = widget.filePath;
        _startLoad();
      }
    }
  }

  void _startLoad() {
    final gen = ++_loadGen;
    final path = widget.filePath;
    if (path.isEmpty) {
      _result = null;
      _loading = false;
      return;
    }
    // Stale-while-revalidate: keep previous `_result` visible while decoding
    // the newly selected `.vdc` so container height stays strictly constant.
    _loading = true;
    unawaited(_loadAsync(gen, path));
  }

  Future<void> _loadAsync(int gen, String path) async {
    try {
      final f = File(path);
      if (!await f.exists()) {
        if (gen != _loadGen || !mounted) return;
        setState(() {
          _result = null;
          _loading = false;
        });
        return;
      }
      final bytes = await f.readAsBytes();
      if (gen != _loadGen || !mounted) return;
      final text = latin1.decode(bytes, allowInvalid: true);
      final evalFs = (widget.activeSampleRate % 44100 == 0 &&
              widget.activeSampleRate > 0)
          ? 44100.0
          : 48000.0;
      final res = DdcAnalysisResult.analyzeVdcText(text, evalFs: evalFs);
      if (gen != _loadGen || !mounted) return;
      setState(() {
        _fileBytes = bytes.length;
        _result = res;
        _loading = false;
      });
    } catch (_) {
      if (gen != _loadGen || !mounted) return;
      setState(() {
        _result = null;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.filePath.isEmpty) return const SizedBox.shrink();

    final res = _result;
    final hasValid = res != null && res.isValid;
    final err = widget.errorMessage;

    final List<Widget> chips;
    if (hasValid) {
      final stabColor = switch (res.stability) {
        DdcStability.stable => AppColors.success,
        DdcStability.partiallyStable => AppColors.warning,
        DdcStability.unstable => AppColors.danger,
      };
      final stabLabel = switch (res.stability) {
        DdcStability.stable => 'STABLE |p|=${res.maxPoleRadius.toStringAsFixed(4)}',
        DdcStability.partiallyStable => 'MARGINAL |p|=${res.maxPoleRadius.toStringAsFixed(6)}',
        DdcStability.unstable => 'UNSTABLE (${res.unstableSectionCount} sect)',
      };
      final srLabel = res.hasSr44100 && res.hasSr48000
          ? '44.1k + 48k'
          : (res.hasSr48000 ? '48k only' : '44.1k only');

      chips = [
        if (err != null && err.isNotEmpty)
          _statChip('ERROR', err, accentColor: AppColors.danger),
        _statChip('SECTIONS', '${res.sectionCount} SOS'),
        _statChip('RATES', srLabel),
        _statChip(
          'PEAK BOOST',
          '${res.peakBoostDb >= 0 ? "+" : ""}${res.peakBoostDb.toStringAsFixed(1)} dB @ ${_fmtHz(res.peakBoostFreqHz)}',
        ),
        _statChip(
          'PEAK CUT',
          '${res.peakCutDb.toStringAsFixed(1)} dB @ ${_fmtHz(res.peakCutFreqHz)}',
        ),
        _statChip('MAX GD', '${res.maxGroupDelayMs.toStringAsFixed(2)} ms'),
        _statChip('SIZE', '${(_fileBytes / 1024).toStringAsFixed(1)} KB'),
        _statChip('POLES', stabLabel, accentColor: stabColor),
      ];
    } else {
      chips = [
        _statChip(
          'STATUS',
          _loading
              ? 'Analyzing DDC profile...'
              : (err != null && err.isNotEmpty
                    ? err
                    : 'Invalid or unreadable .vdc'),
          accentColor: _loading ? null : AppColors.danger,
        ),
      ];
    }

    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.recessedSurface,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        'DDC TRANSFER ANALYSIS',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.7,
                          color: AppColors.subtitleText,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _loadingSlot(_loading),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _tabPill('Magnitude', ResponsePlotMode.magnitude, AppColors.accent),
              const SizedBox(width: 4),
              _tabPill('Phase', ResponsePlotMode.phase, const Color(0xFF38BDF8)),
              const SizedBox(width: 4),
              _tabPill('Group Delay', ResponsePlotMode.groupDelay, const Color(0xFFF59E0B)),
            ],
          ),
          const SizedBox(height: 8),
          if (hasValid)
            AnimatedOpacity(
              opacity: _loading ? 0.65 : 1.0,
              duration: const Duration(milliseconds: 90),
              child: DdcResponsePlot(
                freqsHz: res.freqsHz,
                magnitudeDb: res.magnitudeDb,
                phaseDeg: res.phaseDeg,
                groupDelayMs: res.groupDelayMs,
                mode: _plotMode,
                height: _plotHeight,
              ),
            )
          else
            _emptyAnalysisWell(
              height: _plotHeight,
              message: _loading
                  ? 'Analyzing DDC profile...'
                  : (err != null && err.isNotEmpty
                        ? err
                        : 'Unable to analyze DDC file'),
              isError: !_loading,
            ),
          const SizedBox(height: 8),
          _fixedStatsStrip(context, chips),
        ],
      ),
    );
  }

  Widget _tabPill(String label, ResponsePlotMode mode, Color col) {
    final active = _plotMode == mode;
    return StudioPressable(
      semanticLabel: 'DDC plot $label',
      selected: active,
      borderRadius: const BorderRadius.all(Radius.circular(2.5)),
      onPressed: () => setState(() => _plotMode = mode),
      builder: (context, hovered, pressed, focused) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: active
                ? col.withValues(alpha: 0.20)
                : (hovered ? AppColors.surfaceHover : Colors.transparent),
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(
              color: focused
                  ? AppColors.accent
                  : (active
                        ? col.withValues(alpha: 0.70)
                        : (hovered ? AppColors.hairlineHover : AppColors.hairline)),
            ),
          ),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 9.5,
              fontWeight: FontWeight.w600,
              color: active ? AppColors.enabledText : AppColors.subtitleText,
            ),
          ),
        );
      },
    );
  }
}

/// Inline Convolver `.wav` / `.irs` Acoustic Inspector:
/// Displays Waveform + FFT Frequency Response toggle AND rich audio metrics
/// (Format, SR, Channels, Duration, Peak/RMS dBFS, Crest Factor, RT60, Phase Type).
///
/// Uses stale-while-revalidate rendering, a uniform `132px` height across
/// Waveform, FFT Spectrum, loading, and error states, and a fixed-height
/// single-row horizontal stats strip so stepping `<` / `>` through 5,500+ IRs
/// causes `0.0px` vertical shift or page scroll jump.
class ConvolverInlineAnalysisPanel extends StatefulWidget {
  final String filePath;
  final int fallbackSampleRate;
  final String? errorMessage;

  const ConvolverInlineAnalysisPanel({
    super.key,
    required this.filePath,
    this.fallbackSampleRate = 48000,
    this.errorMessage,
  });

  @override
  State<ConvolverInlineAnalysisPanel> createState() =>
      _ConvolverInlineAnalysisPanelState();
}

class _ConvolverInlineAnalysisPanelState
    extends State<ConvolverInlineAnalysisPanel> {
  static const double _chartHeight = 132.0;

  ConvolverAnalysisResult? _result;
  bool _loading = false;
  int _viewMode = 0; // 0 = Waveform, 1 = FFT Magnitude
  int _loadGen = 0;
  bool _visible = false;
  bool _dirty = true;
  String _loadedPath = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    if (_visible && (_dirty || _loadedPath != widget.filePath)) {
      _dirty = false;
      _loadedPath = widget.filePath;
      _startLoad();
    }
  }

  @override
  void didUpdateWidget(covariant ConvolverInlineAnalysisPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filePath != widget.filePath ||
        oldWidget.fallbackSampleRate != widget.fallbackSampleRate) {
      // Always invalidate in-flight async loads immediately (even while offstage!)
      ++_loadGen;
      _loading = false;
      _dirty = true;
      if (widget.filePath.isEmpty) {
        _result = null;
        _loadedPath = '';
      }
      if (_visible) {
        _dirty = false;
        _loadedPath = widget.filePath;
        _startLoad();
      }
    }
  }

  void _startLoad() {
    final gen = ++_loadGen;
    final path = widget.filePath;
    if (path.isEmpty) {
      _result = null;
      _loading = false;
      return;
    }
    // Stale-while-revalidate: keep previous `_result` rendered while the next
    // IR analyzes off the UI thread so height never collapses mid-load.
    _loading = true;
    unawaited(_loadAsync(gen, path));
  }

  Future<void> _loadAsync(int gen, String path) async {
    final res = await ConvolverIrEngine.analyzeFile(
      path,
      fallbackSampleRate: widget.fallbackSampleRate,
    );
    if (gen != _loadGen || !mounted) return;
    setState(() {
      _result = res;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.filePath.isEmpty) return const SizedBox.shrink();

    final res = _result;
    final hasValid = res != null && res.isValid;
    final err = widget.errorMessage;

    final List<Widget> chips;
    if (hasValid) {
      final phaseCol = switch (res.phaseType) {
        'Minimum-Phase' => const Color(0xFF22C55E),
        'Linear-Phase' => const Color(0xFF38BDF8),
        _ => const Color(0xFFF59E0B),
      };
      chips = [
        if (err != null && err.isNotEmpty)
          _statChip('ERROR', err, accentColor: AppColors.danger),
        _statChip('FORMAT', res.formatLabel),
        _statChip('SPEC', '${res.channelLabel} • ${res.sampleRate} Hz'),
        _statChip('LENGTH', '${res.frames} f (${res.durationMs.toStringAsFixed(1)} ms)'),
        _statChip('PEAK', '${res.peakDbfs.toStringAsFixed(1)} dBFS @ ${res.peakTimeMs.toStringAsFixed(1)} ms'),
        _statChip('RMS', '${res.rmsDbfs.toStringAsFixed(1)} dBFS'),
        _statChip('CREST', '${res.crestFactorDb.toStringAsFixed(1)} dB'),
        _statChip('IR GAIN', '${res.integratedGainDb >= 0 ? "+" : ""}${res.integratedGainDb.toStringAsFixed(1)} dB'),
        _statChip('EST RT60', '${res.estimatedRt60Ms.toStringAsFixed(0)} ms'),
        _statChip('PHASE', res.phaseType, accentColor: phaseCol),
        _statChip('SIZE', '${(res.fileSizeBytes / 1024).toStringAsFixed(1)} KB'),
      ];
    } else {
      final fallbackErr = err != null && err.isNotEmpty
          ? err
          : (res?.error ?? 'Unable to analyze IR file');
      chips = [
        _statChip(
          'STATUS',
          _loading ? 'Analyzing impulse response...' : fallbackErr,
          accentColor: _loading ? null : AppColors.danger,
        ),
      ];
    }

    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.recessedSurface,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        'IMPULSE RESPONSE ANALYSIS',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.7,
                          color: AppColors.subtitleText,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _loadingSlot(_loading),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _viewTab('Waveform', 0),
              const SizedBox(width: 4),
              _viewTab('FFT Spectrum', 1),
            ],
          ),
          const SizedBox(height: 8),
          if (hasValid)
            AnimatedOpacity(
              opacity: _loading ? 0.65 : 1.0,
              duration: const Duration(milliseconds: 90),
              child: _viewMode == 0
                  ? Container(
                      height: _chartHeight,
                      decoration: BoxDecoration(
                        color: const Color(0xFF040507),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppColors.hairline),
                      ),
                      child: CustomPaint(
                        painter: _IrWaveformMiniPainter(
                          peaks: res.waveformPeaks,
                          color: AppColors.accent,
                        ),
                        size: Size.infinite,
                      ),
                    )
                  : DdcResponsePlot(
                      freqsHz: res.spectrumFreqsHz,
                      magnitudeDb: res.spectrumMagDb,
                      phaseDeg: List<double>.filled(res.spectrumFreqsHz.length, 0.0),
                      groupDelayMs: List<double>.filled(res.spectrumFreqsHz.length, 0.0),
                      mode: ResponsePlotMode.magnitude,
                      height: _chartHeight,
                      curveColor: const Color(0xFF34D399),
                    ),
            )
          else
            _emptyAnalysisWell(
              height: _chartHeight,
              message: _loading
                  ? 'Analyzing impulse response...'
                  : (err != null && err.isNotEmpty
                        ? err
                        : (res?.error ?? 'Unable to analyze IR file')),
              isError: !_loading,
            ),
          const SizedBox(height: 8),
          _fixedStatsStrip(context, chips),
        ],
      ),
    );
  }

  Widget _viewTab(String label, int idx) {
    final active = _viewMode == idx;
    return StudioPressable(
      semanticLabel: 'Convolver view $label',
      selected: active,
      borderRadius: const BorderRadius.all(Radius.circular(2.5)),
      onPressed: () => setState(() => _viewMode = idx),
      builder: (context, hovered, pressed, focused) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: active
                ? AppColors.accent.withValues(alpha: 0.20)
                : (hovered ? AppColors.surfaceHover : Colors.transparent),
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(
              color: focused
                  ? AppColors.accent
                  : (active
                        ? AppColors.accent.withValues(alpha: 0.70)
                        : (hovered ? AppColors.hairlineHover : AppColors.hairline)),
            ),
          ),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 9.5,
              fontWeight: FontWeight.w600,
              color: active ? AppColors.enabledText : AppColors.subtitleText,
            ),
          ),
        );
      },
    );
  }
}

Widget _loadingSlot(bool loading) {
  return SizedBox(
    width: 12,
    height: 12,
    child: loading ? const ProgressRing(strokeWidth: 1.6) : null,
  );
}

Widget _emptyAnalysisWell({
  required double height,
  required String message,
  required bool isError,
}) {
  return Container(
    height: height,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    decoration: BoxDecoration(
      color: AppColors.meterWell,
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: AppColors.hairline),
    ),
    alignment: Alignment.center,
    child: Text(
      message,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      style: TextStyle(
        fontFamily: 'Consolas',
        fontSize: 10.5,
        color: isError ? AppColors.danger : AppColors.disabledText,
      ),
    ),
  );
}

double _statStripHeight(BuildContext context) {
  return math.max(
    28.0,
    MediaQuery.textScalerOf(context).scale(16.0) + 12.0,
  );
}

Widget _fixedStatsStrip(BuildContext context, List<Widget> chips) {
  return SizedBox(
    height: _statStripHeight(context),
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      primary: false,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          for (int i = 0; i < chips.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            chips[i],
          ],
        ],
      ),
    ),
  );
}

class _IrWaveformMiniPainter extends CustomPainter {
  final List<double> peaks;
  final Color color;

  const _IrWaveformMiniPainter({required this.peaks, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height * 0.5;
    canvas.drawLine(
      Offset(0, cy),
      Offset(size.width, cy),
      Paint()..color = Colors.white.withValues(alpha: 0.12),
    );
    if (peaks.isEmpty) return;

    final step = size.width / peaks.length;
    final fillPaint = Paint()
      ..color = color.withValues(alpha: 0.85)
      ..strokeWidth = math.max(1.2, step - 0.6)
      ..strokeCap = StrokeCap.round;

    for (int i = 0; i < peaks.length; i++) {
      final x = (i + 0.5) * step;
      final h = (peaks[i] * (size.height * 0.44)).clamp(0.8, size.height * 0.45);
      canvas.drawLine(Offset(x, cy - h), Offset(x, cy + h), fillPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _IrWaveformMiniPainter old) =>
      old.peaks != peaks || old.color != color;
}

Widget _statChip(String label, String value, {Color? accentColor}) {
  final singleLineValue = value.replaceAll(RegExp(r'\s+'), ' ').trim();
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
    decoration: BoxDecoration(
      color: AppColors.background,
      borderRadius: BorderRadius.circular(4),
      border: Border.all(
        color: accentColor != null
            ? accentColor.withValues(alpha: 0.45)
            : AppColors.hairline,
      ),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$label ',
          maxLines: 1,
          softWrap: false,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.0,
            color: AppColors.disabledText,
          ),
        ),
        Text(
          singleLineValue,
          maxLines: 1,
          softWrap: false,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.5,
            fontWeight: FontWeight.w600,
            color: accentColor ?? AppColors.enabledText,
          ),
        ),
      ],
    ),
  );
}

String _fmtHz(double hz) =>
    hz >= 1000 ? '${(hz / 1000).toStringAsFixed(1)}k' : '${hz.round()} Hz';
