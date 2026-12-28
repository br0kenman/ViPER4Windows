import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/services/studio_meter_native_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/studio_text_cache.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

/// Genre target corridors (`[low, lowMid, highMid, high]` normalized `0..1` bands)
/// calibrated against dB-domain pink-tilt-compensated energy (4-band tonal balance).
class StudioTonalGenre {
  final String name;
  final List<(double lo, double hi)> bands; // 4 bands: LOW, Low-Mid, High-Mid, High

  const StudioTonalGenre(this.name, this.bands);

  static const List<StudioTonalGenre> presets = [
    StudioTonalGenre('EDM', [
      (0.36, 0.66),
      (0.44, 0.70),
      (0.38, 0.64),
      (0.28, 0.56),
    ]),
    StudioTonalGenre('Pop', [
      (0.32, 0.60),
      (0.46, 0.72),
      (0.40, 0.66),
      (0.30, 0.56),
    ]),
    StudioTonalGenre('Rock', [
      (0.28, 0.54),
      (0.48, 0.74),
      (0.44, 0.70),
      (0.26, 0.52),
    ]),
    StudioTonalGenre('Hip-Hop', [
      (0.42, 0.74),
      (0.40, 0.66),
      (0.36, 0.62),
      (0.28, 0.56),
    ]),
    StudioTonalGenre('Classical', [
      (0.22, 0.48),
      (0.44, 0.70),
      (0.38, 0.64),
      (0.20, 0.46),
    ]),
    StudioTonalGenre('Studio', [
      (0.34, 0.60),
      (0.42, 0.66),
      (0.38, 0.64),
      (0.30, 0.56),
    ]),
  ];

  static StudioTonalGenre byName(String name) {
    for (final g in presets) {
      if (g.name == name) return g;
    }
    return presets.first;
  }
}

class _MidSideSlice {
  final double midAmp;
  final double sideAmp;
  final Color midColor;
  final Color sideColor;

  const _MidSideSlice({
    required this.midAmp,
    required this.sideAmp,
    required this.midColor,
    required this.sideColor,
  });
}

class _ImagerFrame {
  final List<double> l;
  final List<double> r;

  const _ImagerFrame(this.l, this.r);
}

/// Self-contained 60 fps **Studio 6-Panel Horizontal Mastering Meter Dock**:
/// 1. Monochrome High-Contrast dB-Domain Spectrogram (48 log bins × 72 cols, 256-shade LUT)
/// 2. Mid + Side RGB Frequency-Colored Scrolling Waveform (packet-peak + perceptual RGB)
/// 3. Short-Term Zero-Crossing White Oscilloscope (rate-normalized 2.67 ms window @ 48..384 kHz)
/// 4. 4-Band Tonal Balance Target Corridor (dB + pink-tilt calibrated, dedicated genre footer)
/// 5. Studio LUFS / PEAK / RMS Telemetry Card (True-Peak + Sample-Peak fallback, DPI-safe)
/// 6. Stereo Imager (clipped XY Goniometer) + Vertical Phase Correlation (`+1..-1`) + `L/R` Balance
///
/// Can also render a single expanded panel via [singlePanel]:
/// - `null` -> Full 6-panel Studio Mastering Strip
/// - `StudioStripPanel.tonalBalance` -> Full-width 4-Band Tonal Balance
/// - `StudioStripPanel.midSideWave` -> Full-width Mid+Side RGB Waveform
enum StudioStripPanel {
  spectrogram,
  midSideWave,
  shortTermWave,
  tonalBalance,
  lufsCard,
  imager,
}

class StudioStripMeterDock extends StatefulWidget {
  final StudioStripPanel? singlePanel;
  final bool showGenreChip;

  const StudioStripMeterDock({
    super.key,
    this.singlePanel,
    this.showGenreChip = true,
  });

  /// Converts a linear FFT magnitude at normalized log-frequency position
  /// `binFrac` (`0.0 = 20 Hz .. 1.0 = 20 kHz`) into a calibrated `0..1`
  /// spectrogram intensity using dB scaling (`-64..0 dBFS`) + `+2.5 dB/oct`
  /// perceptual tilt so mids & highs remain crisp and visible.
  static double fftMagToSpectrogramNorm(double linearMag, double binFrac) {
    if (!linearMag.isFinite || linearMag <= 1e-5) return 0.0;
    final db = VizMath.ampToDb(linearMag, floorDb: -68.0);
    // 20 Hz..20 kHz ≈ 9.96 octaves; pivot at ~1 kHz (octave ~5.64)
    final octavesFrom1k = (binFrac.clamp(0.0, 1.0) * 9.96) - 5.64;
    final tiltedDb = db + octavesFrom1k * 2.5;
    return ((tiltedDb + 62.0) / 58.0).clamp(0.0, 1.0);
  }

  /// Converts a 4-band RMS linear FFT magnitude (`bandIdx` 0..3: LOW, L-MID,
  /// H-MID, HIGH) into a calibrated `0..1` Tonal Balance corridor value using
  /// dB scaling (`-58..0 dBFS`) + pink-noise slope compensation (+3 dB/oct) so
  /// balanced music naturally sits inside the genre corridors (`0.30..0.68`).
  static double tonalBandRmsToNorm(double rmsLinear, int bandIdx) {
    if (!rmsLinear.isFinite || rmsLinear <= 1e-5) return 0.0;
    final db = VizMath.ampToDb(rmsLinear, floorDb: -68.0);
    // Approximate octave offsets relative to 1 kHz for band centers:
    // LOW (~90 Hz = -3.47 oct), L-MID (~700 Hz = -0.51 oct),
    // H-MID (~4 kHz = +2.0 oct), HIGH (~13 kHz = +3.7 oct).
    const pinkTiltDb = [-2.5, 2.0, 7.5, 13.0];
    final compDb = db + pinkTiltDb[bandIdx.clamp(0, 3)];
    return ((compDb + 58.0) / 50.0).clamp(0.0, 1.0);
  }

  @override
  State<StudioStripMeterDock> createState() => _StudioStripMeterDockState();
}

class _StudioStripMeterDockState extends State<StudioStripMeterDock> {
  static const int _specCols = 72;
  static const int _specBins = 48;
  static const int _waveCols = 110;

  // Precomputed 256-shade monochrome LUT (eliminates math.pow & Color allocs at 60 fps!)
  static final List<Color> _monoLut = List<Color>.generate(256, (i) {
    final norm = i / 255.0;
    final lum = (math.pow(norm, 0.78) * 255.0).round().clamp(0, 255);
    return Color.fromARGB(255, lum, lum, lum);
  }, growable: false);

  final List<Uint8List> _specHistory = [];
  final List<_MidSideSlice> _msHistory = [];
  final List<_ImagerFrame> _imagerTrail = [];
  final List<double> _tonalSmooth = [0.0, 0.0, 0.0, 0.0];

  double _smoothLufs = -70.0;
  double _smoothPeakDb = -70.0;
  double _smoothRmsDb = -70.0;
  double _smoothCorr = 0.0;
  double _smoothBalance = 0.0; // -1.0 (L) .. +1.0 (R)

  SharedStats? _lastStats;
  bool _lastActive = false;
  int _lastMs = 0;
  int _frameSeq = 0;

  static double _safeNum(double v, double lo, double hi, double fallback) {
    if (!v.isFinite) return fallback;
    return v.clamp(lo, hi).toDouble();
  }

  static Color _spectralColor(double eLow, double eMid, double eHigh) {
    // Pink-noise perceptual weights so highs/mids shine in Cyan/Gold instead of
    // being permanently drowned out by 1/f bass power!
    final wLow = eLow * 0.72;
    final wMid = eMid * 1.35;
    final wHigh = eHigh * 2.45;
    final sum = wLow + wMid + wHigh;
    if (sum <= 1e-6) return const Color(0xFF475569);
    final r = (wLow / sum).clamp(0.0, 1.0);
    final m = (wMid / sum).clamp(0.0, 1.0);
    final h = (wHigh / sum).clamp(0.0, 1.0);
    // Crisp spectral frequency palette: Red lows, Warm Orange/Gold mids, Electric Cyan/Violet highs
    final red = (245.0 * r + 250.0 * m * 0.92 + 56.0 * h).clamp(0.0, 255.0).round();
    final grn = (48.0 * r + 156.0 * m + 224.0 * h).clamp(0.0, 255.0).round();
    final blu = (58.0 * r + 32.0 * m + 255.0 * h).clamp(0.0, 255.0).round();
    return Color.fromARGB(255, red, grn, blu);
  }

  @override
  void didUpdateWidget(covariant StudioStripMeterDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.singlePanel != widget.singlePanel) {
      // Clear stale paused histories when switching between singlePanel & full strip
      if (oldWidget.singlePanel != null &&
          oldWidget.singlePanel != StudioStripPanel.spectrogram) {
        _specHistory.clear();
      }
      if (oldWidget.singlePanel != null &&
          oldWidget.singlePanel != StudioStripPanel.midSideWave) {
        _msHistory.clear();
      }
      if (oldWidget.singlePanel != null &&
          oldWidget.singlePanel != StudioStripPanel.tonalBalance) {
        _tonalSmooth.fillRange(0, 4, 0.0);
      }
      if (oldWidget.singlePanel != null &&
          oldWidget.singlePanel != StudioStripPanel.imager) {
        _imagerTrail.clear();
      }
      _lastStats = null;
      _frameSeq++;
    }
  }

  final Stopwatch _clock = Stopwatch()..start();

  void _ingest(SharedStats stats, bool active) {
    if (identical(stats, _lastStats) && active == _lastActive) return;
    if (active && StudioMeterNativeService.instance.metersPaused) {
      _lastStats = stats;
      _lastActive = active;
      return;
    }
    _lastStats = stats;
    _lastActive = active;
    _frameSeq++;

    final nowMs = _clock.elapsedMilliseconds;
    final dt = _lastMs == 0
        ? 0.016
        : ((nowMs - _lastMs) / 1000.0).clamp(0.004, 0.12);
    _lastMs = nowMs;

    final bands = active ? stats.visualizerBands : const <double>[];

    // Bucketed 48-bin Monochrome dB-Domain Spectrogram (Uint8List LUT)
    if (widget.singlePanel == null ||
        widget.singlePanel == StudioStripPanel.spectrogram) {
      final col = Uint8List(_specBins);
      if (bands.length >= 128) {
        for (int b = 0; b < _specBins; b++) {
          final start = (b * 128) ~/ _specBins;
          final end = math.max(start + 1, ((b + 1) * 128) ~/ _specBins);
          double mx = 0.0;
          for (int k = start; k < end && k < 128; k++) {
            final v = _safeNum(bands[k], 0.0, 4.0, 0.0);
            if (v > mx) mx = v;
          }
          final norm = StudioStripMeterDock.fftMagToSpectrogramNorm(
            mx,
            (b + 0.5) / _specBins,
          );
          col[b] = (norm * 255.0).round().clamp(0, 255);
        }
      }
      _specHistory.add(col);
      while (_specHistory.length > _specCols) {
        _specHistory.removeAt(0);
      }
    }

    // Mid + Side RGB Frequency-Colored Scrolling Waveform
    if (widget.singlePanel == null ||
        widget.singlePanel == StudioStripPanel.midSideWave) {
      double midPk = 0.0;
      double sidePk = 0.0;
      if (active) {
        final pL = _safeNum(stats.outputPeakL, 0.0, 4.0, 0.0);
        final pR = _safeNum(stats.outputPeakR, 0.0, 4.0, 0.0);

        // Combine rate-normalized stereo ring with exact L/R packet peaks
        // (avoids slow-correlation false Side spikes on mono transients &
        // avoids +3 dB overestimation on hard-panned signals).
        if (stats.stereoL.isNotEmpty && stats.stereoR.isNotEmpty) {
          final n = math.min(stats.stereoL.length, stats.stereoR.length);
          for (int i = 0; i < n; i++) {
            final l = _safeNum(stats.stereoL[i], -2.0, 2.0, 0.0);
            final r = _safeNum(stats.stereoR[i], -2.0, 2.0, 0.0);
            final mid = ((l + r) * 0.5).abs();
            final side = ((l - r) * 0.5).abs();
            if (mid > midPk) midPk = mid;
            if (side > sidePk) sidePk = side;
          }
        }
        final pktMidFloor = (pL + pR) * 0.5;
        final pktSideFloor = (pL - pR).abs() * 0.5;
        if (pktMidFloor > midPk) midPk = pktMidFloor;
        if (pktSideFloor > sidePk) sidePk = pktSideFloor;
      }

      // Compute perceptual RGB coloring for Mid & Side channels
      final midBands = active && stats.visualizerBandsMid.length == 128
          ? stats.visualizerBandsMid
          : bands;
      final sideBands = active && stats.visualizerBandsSide.length == 128
          ? stats.visualizerBandsSide
          : bands;

      (double, double, double) triEnergy(List<double> b) {
        if (b.length < 128) {
          return (
            _safeNum(stats.energyLow, 0.0, 2.0, 0.0),
            _safeNum(stats.energyMid, 0.0, 2.0, 0.0),
            _safeNum(stats.energyHigh, 0.0, 2.0, 0.0),
          );
        }
        // RMS per band (20..250 Hz, 250..2.5 kHz, 2.5..20 kHz)
        double loSq = 0, mdSq = 0, hiSq = 0;
        for (int i = 0; i < 46; i++) {
          final v = _safeNum(b[i], 0.0, 4.0, 0.0);
          loSq += v * v;
        }
        for (int i = 46; i < 90; i++) {
          final v = _safeNum(b[i], 0.0, 4.0, 0.0);
          mdSq += v * v;
        }
        for (int i = 90; i < 128; i++) {
          final v = _safeNum(b[i], 0.0, 4.0, 0.0);
          hiSq += v * v;
        }
        return (
          math.sqrt(loSq / 46.0),
          math.sqrt(mdSq / 44.0),
          math.sqrt(hiSq / 38.0),
        );
      }

      final (mLo, mMd, mHi) = triEnergy(midBands);
      final (sLo, sMd, sHi) = triEnergy(sideBands);
      // Gentle perceptual curve (gamma 0.78) keeps quiet passages & Side readable
      final midDisp = midPk > 1e-4
          ? math.pow(midPk.clamp(0.0, 1.0), 0.78).toDouble()
          : 0.0;
      final sideDisp = sidePk > 1e-4
          ? math.pow((sidePk * 1.25).clamp(0.0, 1.0), 0.78).toDouble()
          : 0.0;

      _msHistory.add(
        _MidSideSlice(
          midAmp: midDisp,
          sideAmp: sideDisp,
          midColor: _spectralColor(mLo, mMd, mHi),
          sideColor: _spectralColor(sLo, sMd, sHi),
        ),
      );
      while (_msHistory.length > _waveCols) {
        _msHistory.removeAt(0);
      }
    }

    // 4-Band Tonal Balance (LOW 20-250, Low-Mid 250-2k, High-Mid 2k-8k, High 8k-20k)
    if (widget.singlePanel == null ||
        widget.singlePanel == StudioStripPanel.tonalBalance) {
      if (!active) {
        // Snap cleanly to zero when bypassed or APO stops so bars never freeze mid-air.
        _tonalSmooth.fillRange(0, 4, 0.0);
      } else {
        const ranges = [(0, 46), (46, 85), (85, 111), (111, 128)];
        // Asymmetric EDM-grade ballistics: crisp 35 ms attack / 110 ms release
        final atkAlpha = (1.0 - math.exp(-dt / 0.035)).clamp(0.15, 0.85);
        final relAlpha = (1.0 - math.exp(-dt / 0.110)).clamp(0.06, 0.50);
        for (int b = 0; b < 4; b++) {
          double targetNorm = 0.0;
          if (bands.length >= 128) {
            final (s, e) = ranges[b];
            double sumSq = 0.0;
            for (int k = s; k < e; k++) {
              final v = _safeNum(bands[k], 0.0, 4.0, 0.0);
              sumSq += v * v;
            }
            final rms = math.sqrt(sumSq / math.max(1, e - s));
            targetNorm = StudioStripMeterDock.tonalBandRmsToNorm(rms, b);
          }
          final a = targetNorm >= _tonalSmooth[b] ? atkAlpha : relAlpha;
          _tonalSmooth[b] += (targetNorm - _tonalSmooth[b]) * a;
          if (!_tonalSmooth[b].isFinite || _tonalSmooth[b] < 0.002) {
            _tonalSmooth[b] = 0.0;
          }
        }
      }
    }

    // LUFS / PEAK / RMS Card
    if (!active) {
      // Snap cleanly to silence when bypassed or APO stops abruptly so IIR
      // smoothers never freeze mid-air after _statsIdle halts notifications!
      _smoothLufs = -70.0;
      _smoothPeakDb = -70.0;
      _smoothRmsDb = -70.0;
      _smoothCorr = 0.0;
      _smoothBalance = 0.0;
      _imagerTrail.clear();
      return;
    }
    final shortLufs = _safeNum(stats.lufsShortTerm, -96.0, 6.0, -96.0);
    final momLufs = _safeNum(stats.lufsMomentary, -96.0, 6.0, -96.0);
    final rawLufs = active
        ? (shortLufs > -68.5 ? shortLufs : momLufs).clamp(-70.0, 6.0)
        : -70.0;

    final tpMax = math.max(
      _safeNum(stats.truePeakDbL, -96.0, 12.0, -96.0),
      _safeNum(stats.truePeakDbR, -96.0, 12.0, -96.0),
    );
    final samplePeakDb = VizMath.ampToDb(
      math.max(
        _safeNum(stats.outputPeakL, 0.0, 4.0, 0.0),
        _safeNum(stats.outputPeakR, 0.0, 4.0, 0.0),
      ),
      floorDb: -70.0,
    );
    // True fallback: if truePeakDb is at sentinel (-96 dB) while audio flows,
    // use live outputPeakL/R dBFS instead of clamping -96 to -70!
    final rawPeak = active
        ? (tpMax > -95.0 ? tpMax.clamp(-70.0, 6.0) : samplePeakDb)
        : -70.0;

    final rmsL = active ? _safeNum(stats.outputRmsL, 0.0, 4.0, 0.0) : 0.0;
    final rmsR = active ? _safeNum(stats.outputRmsR, 0.0, 4.0, 0.0) : 0.0;
    final rawRms = active
        ? VizMath.ampToDb(
            math.sqrt((rmsL * rmsL + rmsR * rmsR) * 0.5),
            floorDb: -70.0,
          )
        : -70.0;

    final lAlpha = (1.0 - math.exp(-dt / 0.14)).clamp(0.08, 0.55);
    if (active && rawLufs > -68.5 && _smoothLufs <= -68.5) {
      _smoothLufs = rawLufs;
    } else {
      _smoothLufs += (rawLufs - _smoothLufs) * lAlpha;
    }
    _smoothPeakDb = rawPeak >= _smoothPeakDb
        ? rawPeak
        : math.max(rawPeak, _smoothPeakDb - 36.0 * dt);
    if (active && rawRms > -68.5 && _smoothRmsDb <= -68.5) {
      _smoothRmsDb = rawRms;
    } else {
      _smoothRmsDb += (rawRms - _smoothRmsDb) * lAlpha;
    }
    if (!_smoothLufs.isFinite) _smoothLufs = -70.0;
    if (!_smoothPeakDb.isFinite) _smoothPeakDb = -70.0;
    if (!_smoothRmsDb.isFinite) _smoothRmsDb = -70.0;

    // Imager + Phase Correlation + L/R Balance
    final rawCorr = active ? _safeNum(stats.corrOverall, -1.0, 1.0, 0.0) : 0.0;
    _smoothCorr += (rawCorr - _smoothCorr) * lAlpha;
    final balSum = rmsL + rmsR;
    final rawBal = (active && balSum > 1e-4)
        ? ((rmsR - rmsL) / balSum).clamp(-1.0, 1.0)
        : 0.0;
    _smoothBalance += (rawBal - _smoothBalance) * lAlpha;
    if (!_smoothCorr.isFinite) _smoothCorr = 0.0;
    if (!_smoothBalance.isFinite) _smoothBalance = 0.0;

    if (widget.singlePanel == null ||
        widget.singlePanel == StudioStripPanel.imager) {
      if (active && stats.stereoL.isNotEmpty && stats.stereoR.isNotEmpty) {
        _imagerTrail.add(_ImagerFrame(stats.stereoL, stats.stereoR));
        while (_imagerTrail.length > 3) {
          _imagerTrail.removeAt(0);
        }
      } else if (_imagerTrail.isNotEmpty) {
        _imagerTrail.removeAt(0);
      }
    }
  }

  void _cycleGenre() {
    final prefs = VisualizerPrefs.instance;
    final list = StudioTonalGenre.presets;
    final curIdx = list.indexWhere((g) => g.name == prefs.vizStripGenre);
    final next = list[(curIdx + 1) % list.length];
    prefs.update(() => prefs.vizStripGenre = next.name);
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final active = context.select<ViperState, bool>(
      (v) => v.effectiveMasterEnabled && v.apoProcessing,
    );
    final statsNotifier = context.read<ViperState>().statsNotifier;
    final tickerEnabled = TickerMode.valuesOf(context).enabled;

    return ListenableBuilder(
      listenable: VisualizerPrefs.instance,
      builder: (context, _) {
        final genre = StudioTonalGenre.byName(VisualizerPrefs.instance.vizStripGenre);
        Widget buildBody(SharedStats stats) {
          if (tickerEnabled) {
            _ingest(stats, active);
          }

          if (widget.singlePanel != null) {
            return _buildSinglePanel(widget.singlePanel!, stats, active, genre);
          }

          return LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : 1000.0;
              final showAll6 = w >= 820.0;
              final showSpec = w >= 600.0;
              final compactTonal = w < 860.0;

              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (showSpec) ...[
                    Expanded(
                      flex: 14,
                      child: CustomPaint(
                        painter: _StripSpectrogramPainter(
                          history: _specHistory,
                          lut: _monoLut,
                          maxCols: _specCols,
                          bins: _specBins,
                          frameSeq: _frameSeq,
                        ),
                        size: Size.infinite,
                      ),
                    ),
                    _vDivider(),
                  ],
                  Expanded(
                    flex: 22,
                    child: CustomPaint(
                      painter: _StripMidSideWavePainter(
                        history: _msHistory,
                        maxCols: _waveCols,
                        frameSeq: _frameSeq,
                      ),
                      size: Size.infinite,
                    ),
                  ),
                  _vDivider(),
                  if (showAll6) ...[
                    Expanded(
                      flex: 13,
                      child: CustomPaint(
                        painter: _StripShortTermOscPainter(
                          stereoL: active ? stats.stereoL : const [],
                          stereoR: active ? stats.stereoR : const [],
                          fallbackWaveL: active ? stats.waveformL : const [],
                          fallbackWaveR: active ? stats.waveformR : const [],
                          frameSeq: _frameSeq,
                        ),
                        size: Size.infinite,
                      ),
                    ),
                    _vDivider(),
                  ],
                  Expanded(
                    flex: 25,
                    child: _buildTonalBalancePanel(genre, compact: compactTonal),
                  ),
                  _vDivider(),
                  Expanded(
                    flex: 13,
                    child: _buildLufsCardPanel(),
                  ),
                  _vDivider(),
                  Expanded(
                    flex: 15,
                    child: CustomPaint(
                      painter: _StripImagerPainter(
                        trail: _imagerTrail,
                        corr: _smoothCorr,
                        balance: _smoothBalance,
                        active: active,
                        frameSeq: _frameSeq,
                      ),
                      size: Size.infinite,
                    ),
                  ),
                ],
              );
            },
          );
        }

        return Container(
          color: const Color(0xFF000000),
          child: RepaintBoundary(
            child: tickerEnabled
                ? ValueListenableBuilder<SharedStats>(
                    valueListenable: statsNotifier,
                    builder: (_, stats, _) => buildBody(stats),
                  )
                : buildBody(statsNotifier.value),
          ),
        );
      },
    );
  }

  Widget _buildSinglePanel(
    StudioStripPanel panel,
    SharedStats stats,
    bool active,
    StudioTonalGenre genre,
  ) {
    return switch (panel) {
      StudioStripPanel.spectrogram => CustomPaint(
        painter: _StripSpectrogramPainter(
          history: _specHistory,
          lut: _monoLut,
          maxCols: _specCols,
          bins: _specBins,
          frameSeq: _frameSeq,
        ),
        size: Size.infinite,
      ),
      StudioStripPanel.midSideWave => CustomPaint(
        painter: _StripMidSideWavePainter(
          history: _msHistory,
          maxCols: _waveCols,
          frameSeq: _frameSeq,
        ),
        size: Size.infinite,
      ),
      StudioStripPanel.shortTermWave => CustomPaint(
        painter: _StripShortTermOscPainter(
          stereoL: active ? stats.stereoL : const [],
          stereoR: active ? stats.stereoR : const [],
          fallbackWaveL: active ? stats.waveformL : const [],
          fallbackWaveR: active ? stats.waveformR : const [],
          frameSeq: _frameSeq,
        ),
        size: Size.infinite,
      ),
      StudioStripPanel.tonalBalance => _buildTonalBalancePanel(genre, compact: false),
      StudioStripPanel.lufsCard => Center(
        child: SizedBox(width: 190, child: _buildLufsCardPanel()),
      ),
      StudioStripPanel.imager => CustomPaint(
        painter: _StripImagerPainter(
          trail: _imagerTrail,
          corr: _smoothCorr,
          balance: _smoothBalance,
          active: active,
          frameSeq: _frameSeq,
        ),
        size: Size.infinite,
      ),
    };
  }

  Widget _vDivider() => Container(width: 1.0, color: const Color(0xFF1A1C22));

  Widget _buildTonalBalancePanel(StudioTonalGenre genre, {required bool compact}) {
    return Stack(
      children: [
        Positioned.fill(
          child: CustomPaint(
            painter: _StripTonalBalancePainter(
              bandLevels: _tonalSmooth,
              genre: genre,
              compactLabels: compact,
              frameSeq: _frameSeq,
              flatTheme: AppColors.noGradients,
            ),
            size: Size.infinite,
          ),
        ),
        if (widget.showGenreChip)
          Positioned(
            left: 5,
            bottom: 2,
            child: StudioPressable(
              key: const ValueKey('strip_tonal_genre_btn'),
              tooltip: 'Click to cycle Tonal Balance genre target (${genre.name})',
              semanticLabel: 'Cycle Tonal Balance genre target (${genre.name})',
              borderRadius: const BorderRadius.all(Radius.circular(2)),
              onPressed: _cycleGenre,
              builder: (_, hovered, _, _) => Container(
                height: 15,
                padding: const EdgeInsets.symmetric(horizontal: 5),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: hovered
                      ? const Color(0xFF1A1D24)
                      : const Color(0xE60D0E12),
                  borderRadius: BorderRadius.circular(2),
                  border: Border.all(
                    color: hovered
                        ? const Color(0xFF4B5563)
                        : const Color(0xFF2B2E36),
                    width: 0.7,
                  ),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '${genre.name} ▾',
                    maxLines: 1,
                    style: const TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 8.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFD1D5DB),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildLufsCardPanel() {
    final lufsStr = _smoothLufs <= -68.5 ? '--.--' : _smoothLufs.toStringAsFixed(2);
    final peakStr = _smoothPeakDb <= -68.5 ? '--.--' : _smoothPeakDb.toStringAsFixed(2);
    final rmsStr = _smoothRmsDb <= -68.5 ? '--.--' : _smoothRmsDb.toStringAsFixed(2);
    final peakHot = _smoothPeakDb > -0.3;

    return Padding(
      padding: const EdgeInsets.all(4),
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF121316),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: const Color(0xFF23262E), width: 0.8),
        ),
        child: LayoutBuilder(
          builder: (context, c) {
            // Prevent RenderFlex overflow during VisualizerBar 26px->136px expand animation!
            if (c.maxHeight < 46.0 || c.maxWidth < 36.0) {
              return const SizedBox.shrink();
            }
            final showBottomBar = c.maxHeight >= 68.0;
            final tightH = c.maxHeight < 108.0;
            final tightW = c.maxWidth < 92.0;
            return Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (!tightH)
                  const Padding(
                    padding: EdgeInsets.only(top: 5),
                    child: StudioRadialEmblem(size: 14),
                  )
                else
                  const SizedBox(height: 2),
                // Main LUFS numeric display (Flexible + FittedBox -> 0 overflow at 150% DPI)
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            lufsStr,
                            maxLines: 1,
                            style: const TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 18,
                              fontWeight: FontWeight.w500,
                              letterSpacing: -0.5,
                              color: Color(0xFFDADCE2),
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          const Text(
                            'LUFS',
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 8.5,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.8,
                              color: Color(0xFF7C8290),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                // Bottom recessed PEAK | RMS strip
                if (showBottomBar)
                  Container(
                  margin: const EdgeInsets.fromLTRB(4, 2, 4, 4),
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFF181A1F),
                    borderRadius: BorderRadius.circular(2.5),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                peakStr,
                                maxLines: 1,
                                style: TextStyle(
                                  fontFamily: 'Consolas',
                                  fontSize: tightW ? 8.5 : 9.5,
                                  fontWeight: FontWeight.w600,
                                  color: peakHot
                                      ? const Color(0xFFFB8585)
                                      : const Color(0xFFD1D5DB),
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                              const Text(
                                'PEAK',
                                style: TextStyle(
                                  fontFamily: 'Consolas',
                                  fontSize: 7.0,
                                  color: Color(0xFF9CA3AF),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Container(width: 1, height: 16, color: const Color(0xFF262932)),
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                rmsStr,
                                maxLines: 1,
                                style: TextStyle(
                                  fontFamily: 'Consolas',
                                  fontSize: tightW ? 8.5 : 9.5,
                                  fontWeight: FontWeight.w600,
                                  color: const Color(0xFFD1D5DB),
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                              const Text(
                                'RMS',
                                style: TextStyle(
                                  fontFamily: 'Consolas',
                                  fontSize: 7.0,
                                  color: Color(0xFF9CA3AF),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Crisp 10-spoke radial spectrum emblem shared across the Studio Strip LUFS
/// card, Studio Strip Pop-Out Dock header, and sidebar dock launcher.
class StudioRadialEmblem extends StatelessWidget {
  final double size;

  const StudioRadialEmblem({super.key, this.size = 14.0});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _StudioRadialEmblemPainter()),
    );
  }
}

class _StudioRadialEmblemPainter extends CustomPainter {
  static const List<Color> _spokes = [
    Color(0xFF38BDF8),
    Color(0xFF818CF8),
    Color(0xFFC084FC),
    Color(0xFFF472B6),
    Color(0xFFFB7185),
    Color(0xFFF97316),
    Color(0xFFFACC15),
    Color(0xFF4ADE80),
    Color(0xFF2DD4BF),
    Color(0xFF22D3EE),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width * 0.5, size.height * 0.5);
    const strokeW = 1.4;
    final rOut = math.max(1.0, math.min(size.width, size.height) * 0.5 - strokeW * 0.5);
    final rIn = rOut * 0.48;
    final p = Paint()
      ..strokeWidth = strokeW
      ..strokeCap = StrokeCap.round;
    for (int i = 0; i < _spokes.length; i++) {
      final a = (i / _spokes.length) * math.pi * 2.0 - math.pi * 0.5;
      p.color = _spokes[i];
      canvas.drawLine(
        Offset(c.dx + math.cos(a) * rIn, c.dy + math.sin(a) * rIn),
        Offset(c.dx + math.cos(a) * rOut, c.dy + math.sin(a) * rOut),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _StripSpectrogramPainter extends CustomPainter {
  final List<Uint8List> history;
  final List<Color> lut;
  final int maxCols;
  final int bins;
  final int frameSeq;

  const _StripSpectrogramPainter({
    required this.history,
    required this.lut,
    required this.maxCols,
    required this.bins,
    required this.frameSeq,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1 || history.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final colW = size.width / maxCols;
    final binH = size.height / bins;
    final offsetCols = maxCols - history.length;
    final p = Paint()..style = PaintingStyle.fill;

    for (int c = 0; c < history.length; c++) {
      final col = history[c];
      final x = (offsetCols + c) * colW;
      final limit = math.min(col.length, bins);
      for (int b = 0; b < limit; b++) {
        final idx = col[b];
        if (idx < 8) continue;
        p.color = lut[idx];
        final y = size.height - (b + 1) * binH;
        canvas.drawRect(Rect.fromLTWH(x, y, colW + 0.6, binH + 0.5), p);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _StripSpectrogramPainter old) =>
      old.frameSeq != frameSeq;
}

class _StripMidSideWavePainter extends CustomPainter {
  final List<_MidSideSlice> history;
  final int maxCols;
  final int frameSeq;

  const _StripMidSideWavePainter({
    required this.history,
    required this.maxCols,
    required this.frameSeq,
  });

  static const _laneLabelStyle = TextStyle(
    fontFamily: 'Consolas',
    fontSize: 7.5,
    fontWeight: FontWeight.w700,
    color: Color(0xFF9CA3AF),
  );

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final midCy = size.height * 0.30;
    final midMaxH = size.height * 0.25;
    final sideCy = size.height * 0.76;
    final sideMaxH = size.height * 0.19;

    final basePaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..strokeWidth = 0.7;
    canvas.drawLine(Offset(0, midCy), Offset(size.width, midCy), basePaint);
    canvas.drawLine(Offset(0, sideCy), Offset(size.width, sideCy), basePaint);

    if (history.isNotEmpty) {
      final stepW = size.width / maxCols;
      final offsetCols = maxCols - history.length;
      final barPaint = Paint()
        ..strokeCap = StrokeCap.butt
        ..strokeWidth = math.max(1.0, stepW * 0.85);

      for (int i = 0; i < history.length; i++) {
        final s = history[i];
        final x = (offsetCols + i) * stepW + stepW * 0.5;

        if (s.midAmp > 0.005) {
          final h = math.max(1.0, s.midAmp * midMaxH);
          barPaint.color = s.midColor;
          canvas.drawLine(Offset(x, midCy - h), Offset(x, midCy + h), barPaint);
        }
        if (s.sideAmp > 0.005) {
          final h = math.max(1.0, s.sideAmp * sideMaxH);
          barPaint.color = s.sideColor;
          canvas.drawLine(Offset(x, sideCy - h), Offset(x, sideCy + h), barPaint);
        }
      }
    }

    // Subtle lane legends (M / S)
    StudioTextCache.get('M', _laneLabelStyle).paint(canvas, const Offset(4, 3));
    StudioTextCache.get('S', _laneLabelStyle).paint(
      canvas,
      Offset(4, size.height * 0.54),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _StripMidSideWavePainter old) =>
      old.frameSeq != frameSeq;
}

class _StripShortTermOscPainter extends CustomPainter {
  final List<double> stereoL;
  final List<double> stereoR;
  final List<double> fallbackWaveL;
  final List<double> fallbackWaveR;
  final int frameSeq;

  const _StripShortTermOscPainter({
    required this.stereoL,
    required this.stereoR,
    required this.fallbackWaveL,
    required this.fallbackWaveR,
    required this.frameSeq,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    final cy = size.height * 0.5;
    canvas.drawLine(
      Offset(0, cy),
      Offset(size.width, cy),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.10)
        ..strokeWidth = 0.7,
    );

    // Prefer rate-normalized 256-sample stereo buffer (~5.33 ms @ 44.1..384 kHz)
    // with rising-edge zero-crossing lock so 192 kHz Hi-Res audio renders crisp
    // multi-cycle waveforms instead of a 0.66 ms diagonal line!
    final useStereo = stereoL.length >= 64 && stereoR.length >= 64;
    final srcL = useStereo ? stereoL : fallbackWaveL;
    final srcR = useStereo ? stereoR : fallbackWaveR;
    final total = math.min(srcL.length, srcR.length);
    if (total < 2) {
      canvas.restore();
      return;
    }

    // Detect pure anti-phase / SIDE-solo audio where Mid=(L+R)/2 cancels to 0,
    // and automatically display Side=(L-R)/2 instead of a dead flat line!
    double midMax = 0.0;
    double sideMax = 0.0;
    for (int i = 0; i < total; i++) {
      final l = srcL[i].isFinite ? srcL[i] : 0.0;
      final r = srcR[i].isFinite ? srcR[i] : 0.0;
      final m = ((l + r) * 0.5).abs();
      final s = ((l - r) * 0.5).abs();
      if (m > midMax) midMax = m;
      if (s > sideMax) sideMax = s;
    }
    final useSide = midMax < 1e-3 && sideMax > 1e-3;
    double sampleAt(int idx) {
      final l = srcL[idx].isFinite ? srcL[idx] : 0.0;
      final r = srcR[idx].isFinite ? srcR[idx] : 0.0;
      return useSide ? (l - r) * 0.5 : (l + r) * 0.5;
    }

    int startIdx = 0;
    int drawLen = total;
    if (useStereo && total >= 160) {
      drawLen = 128;
      final searchLimit = total - drawLen - 1;
      int trig = -1;
      for (int i = 0; i <= searchLimit; i++) {
        final cur = sampleAt(i);
        final nxt = sampleAt(i + 1);
        if (cur < 0.0 && nxt >= 0.0 && (nxt - cur) > 0.005) {
          trig = i;
          break;
        }
      }
      if (trig < 0) {
        for (int i = 0; i <= searchLimit; i++) {
          final cur = sampleAt(i);
          final nxt = sampleAt(i + 1);
          if (cur < 0.0 && nxt >= 0.0) {
            trig = i;
            break;
          }
        }
      }
      startIdx = trig >= 0 ? trig : 0;
    }

    final path = Path();
    final ampScale = size.height * 0.42;
    for (int i = 0; i < drawLen; i++) {
      final raw = sampleAt(startIdx + i);
      final s = raw.isFinite ? raw.clamp(-1.0, 1.0) : 0.0;
      final x = (i / (drawLen - 1)) * size.width;
      final y = cy - s * ampScale;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.35
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _StripShortTermOscPainter old) =>
      old.frameSeq != frameSeq;
}

class _StripTonalBalancePainter extends CustomPainter {
  final List<double> bandLevels;
  final StudioTonalGenre genre;
  final bool compactLabels;
  final int frameSeq;
  final bool flatTheme;

  const _StripTonalBalancePainter({
    required this.bandLevels,
    required this.genre,
    required this.compactLabels,
    required this.frameSeq,
    required this.flatTheme,
  });

  static const _hdrStyle = TextStyle(
    fontFamily: 'Consolas',
    fontSize: 8.5,
    fontWeight: FontWeight.w700,
    color: Color(0xFF9CA3AF),
  );
  static const _tickStyle = TextStyle(
    fontFamily: 'Consolas',
    fontSize: 7.5,
    color: Color(0xFF9CA3AF),
  );

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 40 || size.height <= 28) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    const topPad = 16.0;
    const footerH = 19.0; // Dedicated clean footer strip for Genre chip (zero divider overlap!)
    final axisY = size.height - footerH;
    final plotH = math.max(10.0, axisY - topPad);

    const fracs = [0.27, 0.30, 0.25, 0.18];
    final names = compactLabels
        ? const ['LOW', 'L-MID', 'H-MID', 'HIGH']
        : const ['LOW', 'Low-Mid', 'High-Mid', 'High'];
    const freqTicks = [
      ['40', '100', '200'],
      ['400', '600', '1k', '2k'],
      ['4k', '6k'],
      ['10k'],
    ];

    final divPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.18)
      ..strokeWidth = 0.8;
    final railPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.34)
      ..strokeWidth = 0.9;
    final fillPaint = Paint()..style = PaintingStyle.fill;
    final glowPaint = Paint()..strokeWidth = 4.5;
    final barPaint = Paint()..strokeWidth = 2.0;
    final meterFillPaint = Paint()..style = PaintingStyle.fill;

    // Bottom axis rule separating plot from dedicated Genre footer
    canvas.drawLine(Offset(0, axisY), Offset(size.width, axisY), divPaint);

    double x = 0.0;
    for (int i = 0; i < 4; i++) {
      final colW = size.width * fracs[i];
      if (i > 0) {
        // Stop dividers cleanly at axisY so Genre chip never cuts across them!
        canvas.drawLine(Offset(x, 4), Offset(x, axisY), divPaint);
      }

      // Column title
      final tp = StudioTextCache.get(names[i], _hdrStyle);
      tp.paint(canvas, Offset(x + (colW - tp.width) * 0.5, 3));

      // Target corridor shaded envelope
      final (lo, hi) = genre.bands[i];
      final yTop = topPad + (1.0 - hi) * plotH;
      final yBot = topPad + (1.0 - lo) * plotH;
      final bandRect = Rect.fromLTRB(x + 1.5, yTop, x + colW - 1.5, yBot);
      if (flatTheme) {
        fillPaint
          ..shader = null
          ..color = Colors.white.withValues(alpha: 0.11);
      } else {
        fillPaint.shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: 0.16),
            Colors.white.withValues(alpha: 0.06),
            Colors.white.withValues(alpha: 0.14),
          ],
        ).createShader(bandRect);
      }
      canvas.drawRect(bandRect, fillPaint);
      canvas.drawLine(Offset(bandRect.left, yTop), Offset(bandRect.right, yTop), railPaint);
      canvas.drawLine(Offset(bandRect.left, yBot), Offset(bandRect.right, yBot), railPaint);

      // Live calibrated energy fill + glowing horizontal bar
      final lvl = (i < bandLevels.length ? bandLevels[i] : 0.0).clamp(0.0, 1.0);
      final yBar = topPad + (1.0 - lvl) * plotH;
      final inCorridor = lvl >= lo && lvl <= hi;
      final barColor = lvl <= 0.01
          ? Colors.white.withValues(alpha: 0.30)
          : (inCorridor ? Colors.white : const Color(0xFFF5A623));

      if (lvl > 0.01) {
        meterFillPaint.color = barColor.withValues(alpha: 0.10);
        canvas.drawRect(
          Rect.fromLTRB(bandRect.left, yBar, bandRect.right, axisY),
          meterFillPaint,
        );
        glowPaint.color = barColor.withValues(alpha: 0.32);
        canvas.drawLine(Offset(bandRect.left, yBar), Offset(bandRect.right, yBar), glowPaint);
      }
      barPaint.color = barColor;
      canvas.drawLine(Offset(bandRect.left, yBar), Offset(bandRect.right, yBar), barPaint);

      // Frequency tick labels neatly above axisY when wide enough
      if (!compactLabels) {
        final ticks = freqTicks[i];
        for (int t = 0; t < ticks.length; t++) {
          final tt = StudioTextCache.get(ticks[t], _tickStyle);
          final tx = x + ((t + 0.5) / ticks.length) * colW - tt.width * 0.5;
          if (tx >= x + 2 && tx + tt.width <= x + colW - 2) {
            tt.paint(canvas, Offset(tx, axisY - tt.height - 1));
          }
        }
      }

      x += colW;
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _StripTonalBalancePainter old) =>
      old.frameSeq != frameSeq ||
      old.genre.name != genre.name ||
      old.compactLabels != compactLabels ||
      old.flatTheme != flatTheme;
}

class _StripImagerPainter extends CustomPainter {
  final List<_ImagerFrame> trail;
  final double corr; // -1..+1
  final double balance; // -1..+1
  final bool active;
  final int frameSeq;

  const _StripImagerPainter({
    required this.trail,
    required this.corr,
    required this.balance,
    required this.active,
    required this.frameSeq,
  });

  static const _lblStyle = TextStyle(
    fontFamily: 'Consolas',
    fontSize: 7.5,
    fontWeight: FontWeight.w700,
    color: Color(0xFFD1D5DB),
  );

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 40 || size.height <= 30) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    const corrW = 16.0;
    const balH = 14.0;
    final scopeW = math.max(10.0, size.width - corrW - 4.0);
    final scopeH = math.max(10.0, size.height - balH - 4.0);
    final scopeRect = Rect.fromLTWH(2.0, 2.0, scopeW - 2.0, scopeH - 2.0);
    final cx = scopeRect.center.dx;
    final cy = scopeRect.center.dy;
    final rad = math.min(scopeRect.width, scopeRect.height) * 0.45;

    // Strictly clipped XY Goniometer scope (M/S normalized to [-1, +1] -> zero bleed!)
    canvas.save();
    canvas.clipRect(scopeRect);

    final guidePaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..strokeWidth = 0.7;
    canvas.drawLine(Offset(cx, scopeRect.top), Offset(cx, scopeRect.bottom), guidePaint);
    canvas.drawLine(Offset(scopeRect.left, cy), Offset(scopeRect.right, cy), guidePaint);

    final tracePaint = Paint()..style = PaintingStyle.stroke;
    for (int f = 0; f < trail.length; f++) {
      final fr = trail[f];
      final n = math.min(fr.l.length, fr.r.length);
      if (n < 2) continue;
      final isLatest = f == trail.length - 1;
      final alpha = isLatest ? 0.92 : (0.18 + 0.22 * (f / trail.length));
      final path = Path();
      final stride = n > 128 ? 2 : 1;
      bool started = false;
      for (int i = 0; i < n; i += stride) {
        final l = fr.l[i].isFinite ? fr.l[i].clamp(-1.0, 1.0) : 0.0;
        final r = fr.r[i].isFinite ? fr.r[i].clamp(-1.0, 1.0) : 0.0;
        // True normalized M/S diamond mapping: (r-l)/2 and (l+r)/2 stay in [-1, +1]
        final side = (r - l) * 0.5;
        final mid = (l + r) * 0.5;
        final px = cx + side * rad;
        final py = cy - mid * rad;
        if (!started) {
          path.moveTo(px, py);
          started = true;
        } else {
          path.lineTo(px, py);
        }
      }
      tracePaint
        ..color = Colors.white.withValues(alpha: alpha)
        ..strokeWidth = isLatest ? 1.15 : 0.75;
      canvas.drawPath(path, tracePaint);
    }
    canvas.restore();

    // Right vertical Phase Correlation meter (+1 top .. -1 bottom)
    final corrX = size.width - corrW * 0.5 - 2.0;
    final tpPlus = StudioTextCache.get('+1', _lblStyle);
    final tpMinus = StudioTextCache.get('-1', _lblStyle);
    tpPlus.paint(canvas, Offset(corrX - tpPlus.width * 0.5, 2));
    tpMinus.paint(canvas, Offset(corrX - tpMinus.width * 0.5, scopeH - tpMinus.height));

    final trackTop = tpPlus.height + 5.0;
    final trackBot = math.max(trackTop + 8.0, scopeH - tpMinus.height - 3.0);
    final trackMid = (trackTop + trackBot) * 0.5;
    canvas.drawLine(
      Offset(corrX, trackTop),
      Offset(corrX, trackBot),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.14)
        ..strokeWidth = 3.5,
    );
    final clampedCorr = corr.clamp(-1.0, 1.0);
    final corrY = trackMid - clampedCorr * (trackBot - trackTop) * 0.5;
    final barHalfMin = 1.25;
    final corrBarTop = math.min(trackMid - barHalfMin, corrY);
    final corrBarBot = math.max(trackMid + barHalfMin, corrY);
    canvas.drawRect(
      Rect.fromLTRB(corrX - 2.5, corrBarTop, corrX + 2.5, corrBarBot),
      Paint()
        ..color = !active
            ? Colors.white.withValues(alpha: 0.35)
            : (clampedCorr < -0.02 ? const Color(0xFFEF4444) : Colors.white),
    );

    // Bottom horizontal L / R Stereo Balance bar
    final balY = size.height - balH * 0.5 - 1.0;
    final tpL = StudioTextCache.get('L', _lblStyle);
    final tpR = StudioTextCache.get('R', _lblStyle);
    tpL.paint(canvas, Offset(4, balY - tpL.height * 0.5));
    tpR.paint(canvas, Offset(scopeW - tpR.width - 2, balY - tpR.height * 0.5));

    final bLeft = 4.0 + tpL.width + 6.0;
    final bRight = math.max(bLeft + 8.0, scopeW - tpR.width - 8.0);
    final bCenter = (bLeft + bRight) * 0.5;
    canvas.drawLine(
      Offset(bLeft, balY),
      Offset(bRight, balY),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.14)
        ..strokeWidth = 3.0,
    );
    final bx = (bCenter + balance.clamp(-1.0, 1.0) * (bRight - bLeft) * 0.45)
        .clamp(bLeft + 2.5, bRight - 2.5);
    canvas.drawRect(
      Rect.fromCenter(center: Offset(bx, balY), width: 5.0, height: 7.0),
      Paint()..color = active ? Colors.white : Colors.white.withValues(alpha: 0.45),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _StripImagerPainter old) =>
      old.frameSeq != frameSeq || old.active != active;
}
