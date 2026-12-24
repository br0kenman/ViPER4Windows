import 'dart:async';
import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/services/studio_meter_native_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/meter_hover_overlay.dart';
import 'package:viper4windows/widgets/modular_meter_bar.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/studio_strip_dock.dart';
import 'package:viper4windows/widgets/visualizer_painters.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';
import 'package:viper4windows/widgets/visualizer_settings_drawer.dart';

export 'package:viper4windows/widgets/visualizer_prefs.dart'
    show VisualizerPrefs, VizMath;

class VisualizerBar extends StatefulWidget {
  final double height;
  final bool isProcessing;

  const VisualizerBar({
    super.key,
    this.height = 186.0,
    this.isProcessing = false,
  });

  @override
  State<VisualizerBar> createState() => _VisualizerBarState();
}

class _VisualizerBarState extends State<VisualizerBar> {
  static const List<String> _modeNames = [
    'VU',
    'Waveform',
    'Spectrogram',
    'Spectrum',
    'Stereometer',
    'Loudness',
    'Oscilloscope',
    'Freq Analysis',
    'Limiter Scope',
    'Delta Δ',
    'Studio Strip',
    'Tonal Balance',
    'Mid+Side',
    'Meter Bar',
  ];

  // Tonal Balance (11) and Mid+Side (12) are exposed as Studio Strip sub-views
  // so the primary dock strip stays uncluttered across 12 distinct analyzers.
  static const List<int> _modeOrder = [10, 3, 13, 9, 7, 8, 4, 0, 1, 2, 5, 6];

  final VisualizerPrefs _prefs = VisualizerPrefs.instance;
  final StudioMeterNativeService _native = StudioMeterNativeService.instance;
  final FlyoutController _settingsFlyout = FlyoutController();
  bool _settingsDrawerOpen = false;

  // 8 Color-Coded Precision Frequency Analysis Hold Snapshots [1..8]
  final List<List<double>?> _freqHoldSnapshots = List<List<double>?>.filled(8, null);
  final ValueNotifier<Offset?> _freqHoverNotifier = ValueNotifier<Offset?>(null);

  // 3-step user-adjustable studio visualizer height (Compact / Studio / Expanded)
  static const List<double> _heights = [136.0, 186.0, 248.0];
  static const double _collapsedHeight = 26.0;
  static const int _maxWaveSlices = 360;

  // --- Real-time smoothed / history buffers ---
  SharedStats? _lastProcessedStats;
  int _lastFrameMs = 0;

  // Spectrum smoothing & parabolic peak tracker
  final List<double> _smoothBands = List.filled(128, 0.0);
  final List<double> _smoothSecondaryBands = List.filled(128, 0.0);
  final List<double> _smoothPreBands = List.filled(128, 0.0);
  final List<double> _smoothPeaks = List.filled(128, 0.0);
  final ValueNotifier<Offset?> _deltaHoverNotifier = ValueNotifier<Offset?>(null);
  void Function(Map<String, dynamic>)? _persistHook;
  double _peakFreqHz = 0.0;
  double _peakDb = -96.0;
  double _peakNormX = 0.0;
  String _peakNote = '--';
  bool _hasActivePeak = false;
  int _peakHoldMs = 0;

  // Stereometer 4-frame phosphor trail
  final List<StereoTrailFrame> _stereoTrail = [];

  // VU Peak-Hold, Peak/Clip LEDs & real-dt Analog Needle physics
  double _vuHoldL = 0.0;
  double _vuHoldR = 0.0;
  int _vuHoldTimerL = 0;
  int _vuHoldTimerR = 0;
  bool _vuClipL = false;
  bool _vuClipR = false;
  bool _vuPeakWarnL = false;
  bool _vuPeakWarnR = false;
  int _vuClipTimerL = 0;
  int _vuClipTimerR = 0;
  int _vuPeakTimerL = 0;
  int _vuPeakTimerR = 0;
  double _vuNeedleL = -20.0;
  double _vuNeedleR = -20.0;
  double _vuVelL = 0.0;
  double _vuVelR = 0.0;

  final List<WaveSlice> _waveHistory = [];
  int _waveSweepIdx = 0;

  // Spectrogram rolling frames
  static const int _maxSpectrogramHistory = 140;
  final List<List<double>> _spectrogramHistory = [];
  int _spectrogramSweepIdx = 0;

  // Loudness rolling dB history (linear power-domain RMS integration)
  static const int _maxLoudnessHistory = 160;
  final List<double> _loudnessHistory = [];
  double _loudnessRmsSlowPower = 0.0;
  double _loudnessRmsFastPower = 0.0;

  // Scrolling Limiter Dynamics & Gain-Reduction history
  static const int _maxLimiterHistory = 180;
  final List<LimiterSlice> _limiterHistory = [];

  @override
  void initState() {
    super.initState();
    final viper = context.read<ViperState>();
    _persistHook = viper.rememberVisualizerPrefs;
    _prefs.onPersistHook = _persistHook;
    _prefs.addListener(_onPrefsChanged);
    _native.addListener(_onPrefsChanged);
    _prefs.ensureLoaded().then((_) {
      if (mounted) viper.pushParams();
    });
  }

  void _onPrefsChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    if (identical(_prefs.onPersistHook, _persistHook)) {
      _prefs.onPersistHook = null;
    }
    _prefs.removeListener(_onPrefsChanged);
    _native.removeListener(_onPrefsChanged);
    _freqHoverNotifier.dispose();
    _deltaHoverNotifier.dispose();
    _settingsFlyout.dispose();
    super.dispose();
  }

  Future<void> _openSettingsFlyout() async {
    if (_settingsFlyout.isOpen) {
      _settingsFlyout.close();
      return;
    }
    if (mounted) setState(() => _settingsDrawerOpen = true);
    final viewport = MediaQuery.sizeOf(context);
    final bool isModular = _prefs.vizMode == 13;
    final double maxW = math.min(isModular ? 1040.0 : 900.0, viewport.width - 24.0);
    final double maxH = math.min(isModular ? 430.0 : 340.0, viewport.height - 64.0);
    await _settingsFlyout.showFlyout<void>(
      barrierColor: Colors.transparent,
      placementMode: FlyoutPlacementMode.topRight,
      builder: (ctx) => FlyoutContent(
        padding: EdgeInsets.zero,
        color: AppColors.panelBackground,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(3),
          side: BorderSide(color: AppColors.hairlineHover),
        ),
        constraints: BoxConstraints(
          maxWidth: math.max(320.0, maxW),
          maxHeight: math.max(180.0, maxH),
        ),
        child: VisualizerSettingsDrawer(
          modularMode: isModular,
          singleVizMode: _prefs.vizMode,
          onClose: () => _settingsFlyout.close(),
        ),
      ),
    );
    if (mounted) setState(() => _settingsDrawerOpen = false);
  }

  /// Select the appropriate 128-band spectrum vector based on active Channel mode.
  List<double> _selectSpectrumBands(SharedStats stats, {String? channelOverride}) {
    final ch = channelOverride ?? _prefs.spectrumChannel;
    switch (ch) {
      case 'Left':
        return stats.visualizerBandsL;
      case 'Right':
        return stats.visualizerBandsR;
      case 'Mid':
      case 'Mid / Side':
        return stats.visualizerBandsMid.length == 128
            ? stats.visualizerBandsMid
            : stats.visualizerBands;
      case 'Side':
        return stats.visualizerBandsSide.length == 128
            ? stats.visualizerBandsSide
            : stats.visualizerBands;
      case 'Left / Right':
        return stats.visualizerBandsL.length == 128
            ? stats.visualizerBandsL
            : stats.visualizerBands;
      case 'L+R':
      case 'Stereo':
      default:
        return stats.visualizerBands;
    }
  }

  List<double> _selectSecondarySpectrumBands(SharedStats stats) {
    if (_prefs.spectrumChannel == 'Left / Right') {
      return stats.visualizerBandsR.length == 128
          ? stats.visualizerBandsR
          : stats.visualizerBands;
    }
    return stats.visualizerBandsSide.length == 128
        ? stats.visualizerBandsSide
        : stats.visualizerBandsR;
  }

  bool _lastActive = false;

  static double _safePos(double v) => (v.isFinite && v > 0.0) ? v : 0.0;

  /// Processes one fresh [SharedStats] tick (guarded so ancestor rebuilds never
  /// double-step scrolling histories or ballistics!).
  void _ingestStatsFrame(SharedStats stats, bool active, double sampleRate) {
    if (identical(stats, _lastProcessedStats) && active == _lastActive) return;
    _lastProcessedStats = stats;
    _lastActive = active;

    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final double dt = _lastFrameMs == 0
        ? 0.033
        : ((nowMs - _lastFrameMs) / 1000.0).clamp(0.008, 0.12);
    _lastFrameMs = nowMs;

    if (!active) {
      // Snap decayed meters cleanly to silence when bypassed or APO stops so
      // meters never freeze mid-air after _statsIdle halts 60 fps ticks.
      _smoothBands.fillRange(0, 128, 0.0);
      _smoothSecondaryBands.fillRange(0, 128, 0.0);
      _smoothPreBands.fillRange(0, 128, 0.0);
      _smoothPeaks.fillRange(0, 128, 0.0);
      _hasActivePeak = false;
      _stereoTrail.clear();
      _vuHoldL = 0.0;
      _vuHoldR = 0.0;
      _vuClipL = false;
      _vuClipR = false;
      _vuPeakWarnL = false;
      _vuPeakWarnR = false;
      _vuNeedleL = -20.0;
      _vuNeedleR = -20.0;
      _vuVelL = 0.0;
      _vuVelR = 0.0;
      _loudnessRmsFastPower = 0.0;
      _loudnessRmsSlowPower = 0.0;
      _waveHistory.clear();
      _waveSweepIdx = 0;
      _spectrogramHistory.clear();
      _spectrogramSweepIdx = 0;
      _loudnessHistory.clear();
      _limiterHistory.clear();
      return;
    }
    if (_native.metersPaused) {
      return;
    }

    final double nyquist = math.min(20000.0, (sampleRate > 8000 ? sampleRate : 48000.0) * 0.5);

    // Spectrum, Delta Δ (#11) & Precision Freq Analysis smoothing + aggressive Peak Note tracker
    if (_prefs.vizMode == 2 || _prefs.vizMode == 3 || _prefs.vizMode == 7 || _prefs.vizMode == 9) {
      final srcBands = active
          ? _selectSpectrumBands(
              stats,
              channelOverride: _prefs.vizMode == 7
                  ? _prefs.vizFreqChannel
                  : (_prefs.vizMode == 9 ? 'Stereo' : null),
            )
          : const <double>[];
      final srcPre = active ? stats.preFxBands : const <double>[];
      final srcPeaks = active ? stats.visualizerPeaks : const <double>[];
      final double smooth = _prefs.spectrumSmoothing.clamp(0.0, 1.0);
      // Pro DAW dB-domain asymmetric attack/release metering physics:
      // - Attack: instantaneous (0 ms lag) when smoothing <= 0.12 so transients snap immediately!
      // - Release: calibrated gravity in dB/sec (92 dB/s at 0% -> 14 dB/s at 100%)
      //   so single-frame FFT Hann-window phase dips never strobe -6 dB -> -66 dB!
      final double releaseDbPerSec = 92.0 * (1.0 - smooth) + 14.0 * smooth;
      final double releaseFactor = math
          .pow(10.0, -(releaseDbPerSec * dt) / 20.0)
          .toDouble()
          .clamp(0.05, 0.995);
      final double attackCoeff = smooth <= 0.12
          ? 1.0
          : (1.0 - math.exp(-dt / (0.008 + smooth * 0.055))).clamp(0.18, 1.0);

      int maxIdx = -1;
      double maxVal = 0.0;
      final srcSec = _selectSecondarySpectrumBands(stats);
      for (int i = 0; i < 128; i++) {
        final raw = (i < srcBands.length) ? _safePos(srcBands[i]) : 0.0;
        final cur = _smoothBands[i];
        if (raw >= cur) {
          _smoothBands[i] = attackCoeff >= 0.999
              ? raw
              : cur + (raw - cur) * attackCoeff;
        } else {
          final decayed = cur * releaseFactor;
          _smoothBands[i] = raw > decayed ? raw : decayed;
        }
        if (_smoothBands[i] < 1e-5) _smoothBands[i] = 0.0;

        if (_prefs.vizMode == 9) {
          final rawPre = (i < srcPre.length) ? _safePos(srcPre[i]) : 0.0;
          final curPre = _smoothPreBands[i];
          if (rawPre >= curPre) {
            _smoothPreBands[i] = attackCoeff >= 0.999
                ? rawPre
                : curPre + (rawPre - curPre) * attackCoeff;
          } else {
            final decayedPre = curPre * releaseFactor;
            _smoothPreBands[i] = rawPre > decayedPre ? rawPre : decayedPre;
          }
          if (_smoothPreBands[i] < 1e-5) _smoothPreBands[i] = 0.0;
        }

        final pk = (i < srcPeaks.length)
            ? _safePos(srcPeaks[i])
            : _smoothBands[i];
        if (pk > _smoothPeaks[i]) {
          _smoothPeaks[i] = pk;
        } else {
          _smoothPeaks[i] *= math.pow(0.88, dt * 30.0).toDouble();
        }

        if (!active) {
          _smoothSecondaryBands[i] = 0.0;
        } else if (_prefs.spectrumColorMode == 'Sunset Coral' ||
            _prefs.spectrumColorMode == 'Ocean Ice') {
          _smoothSecondaryBands[i] = math.max(_smoothPeaks[i], _smoothBands[i]);
        } else {
          final rawSec = i < srcSec.length ? _safePos(srcSec[i]) : 0.0;
          final curSec = _smoothSecondaryBands[i];
          final nextSec = rawSec >= curSec
              ? rawSec
              : math.max(rawSec, curSec * releaseFactor);
          _smoothSecondaryBands[i] = nextSec < 1e-5 ? 0.0 : nextSec;
        }

        if (_smoothBands[i] > maxVal) {
          maxVal = _smoothBands[i];
          maxIdx = i;
        }
      }

      if (active && maxIdx >= 0 && maxVal > 0.0018) {
        double interpIdx = maxIdx.toDouble();
        if (maxIdx > 0 && maxIdx < 127) {
          final yL = VizMath.ampToDb(_smoothBands[maxIdx - 1], floorDb: -90.0);
          final yC = VizMath.ampToDb(_smoothBands[maxIdx], floorDb: -90.0);
          final yR = VizMath.ampToDb(_smoothBands[maxIdx + 1], floorDb: -90.0);
          final denom = (yL - 2.0 * yC + yR);
          if (denom.abs() > 1e-4) {
            final delta = (0.5 * (yL - yR) / denom).clamp(-0.5, 0.5);
            interpIdx += delta;
          }
        }
        // Match C++ Visualizer.cpp geometric band centers `(i + 0.5) / 128.0`
        final logRatio = ((interpIdx + 0.5) / 128.0).clamp(0.0, 1.0);
        final freqHz = 20.0 * math.pow(nyquist / 20.0, logRatio).toDouble();
        final db = VizMath.ampToDb(maxVal, floorDb: -66.0);
        // Responsive yet flicker-free Peak Note HUD hysteresis
        final int peakHoldWindowMs = (70.0 + smooth * 140.0).round();

        if (!_hasActivePeak ||
            db >= _peakDb - 0.6 ||
            (nowMs - _peakHoldMs) > peakHoldWindowMs) {
          _peakFreqHz = freqHz;
          _peakDb = db;
          _peakNormX = SpectrumPainter.freqToNormX(
            freqHz,
            _prefs.spectrumFftScale,
            nyquist,
          );
          _peakNote = VizMath.freqToNote(freqHz);
          _hasActivePeak = true;
          _peakHoldMs = nowMs;
        } else {
          _peakDb = db;
        }
      } else if ((nowMs - _peakHoldMs) > 260) {
        _hasActivePeak = false;
      }
    }

    // Stereometer 4-frame phosphor trail
    if (_prefs.vizMode == 4) {
      if (active && stats.stereoL.isNotEmpty) {
        _stereoTrail.add(
          StereoTrailFrame(
            fullL: stats.stereoL,
            fullR: stats.stereoR,
            lowL: stats.stereoLowL,
            lowR: stats.stereoLowR,
            midL: stats.stereoMidL,
            midR: stats.stereoMidR,
            highL: stats.stereoHighL,
            highR: stats.stereoHighR,
            eLow: _safePos(stats.energyLow),
            eMid: _safePos(stats.energyMid),
            eHigh: _safePos(stats.energyHigh),
          ),
        );
        while (_stereoTrail.length > 4) {
          _stereoTrail.removeAt(0);
        }
      } else if (_stereoTrail.isNotEmpty) {
        _stereoTrail.removeAt(0);
      }
    }

    // VU / Peak+RMS ballistics (true Left/Right/Mid/Side + configurable Peak & Clip LEDs)
    if (_prefs.vizMode == 0) {
      double safeAmp(double v) => (!v.isFinite || v <= 0.0) ? 0.0 : v.clamp(0.0, 4.0);
      double pL = active ? safeAmp(stats.outputPeakL) : 0.0;
      double pR = active ? safeAmp(stats.outputPeakR) : 0.0;
      double rmsL = active ? safeAmp(stats.outputRmsL) : 0.0;
      double rmsR = active ? safeAmp(stats.outputRmsR) : 0.0;
      double vuL = active ? safeAmp(stats.outputVuL) : 0.0;
      double vuR = active ? safeAmp(stats.outputVuR) : 0.0;

      if (active && (_prefs.vuChannel == 'Mid' || _prefs.vuChannel == 'Side')) {
        final ms = WaveSlice.fromStats(stats);
        final bool isMid = _prefs.vuChannel == 'Mid';
        final double msPk = isMid ? ms.midPeak : ms.sidePeak;
        final double msRm = isMid ? ms.midRms : ms.sideRms;
        pL = msPk;
        pR = msPk;
        rmsL = msRm;
        rmsR = msRm;
        vuL = msRm;
        vuR = msRm;
      }

      if (!_vuHoldL.isFinite) _vuHoldL = 0.0;
      if (!_vuHoldR.isFinite) _vuHoldR = 0.0;
      if (pL >= _vuHoldL) {
        _vuHoldL = pL;
        _vuHoldTimerL = 32; // ~1s hold
      } else if (_vuHoldTimerL > 0) {
        _vuHoldTimerL--;
      } else {
        _vuHoldL *= math.pow(0.90, dt * 30.0).toDouble();
      }
      if (pR >= _vuHoldR) {
        _vuHoldR = pR;
        _vuHoldTimerR = 32;
      } else if (_vuHoldTimerR > 0) {
        _vuHoldTimerR--;
      } else {
        _vuHoldR *= math.pow(0.90, dt * 30.0).toDouble();
      }

      final double pkDbL = VizMath.ampToDb(pL, floorDb: -96.0) + _prefs.vuCalDb;
      final double pkDbR = VizMath.ampToDb(pR, floorDb: -96.0) + _prefs.vuCalDb;

      if (pkDbL >= _prefs.vuClipThresholdDb) {
        _vuClipL = true;
        _vuClipTimerL = 45;
      } else if (_vuClipTimerL > 0) {
        _vuClipTimerL--;
        if (_vuClipTimerL == 0) _vuClipL = false;
      }
      if (pkDbR >= _prefs.vuClipThresholdDb) {
        _vuClipR = true;
        _vuClipTimerR = 45;
      } else if (_vuClipTimerR > 0) {
        _vuClipTimerR--;
        if (_vuClipTimerR == 0) _vuClipR = false;
      }
      if (pkDbL >= _prefs.vuPeakThresholdDb) {
        _vuPeakWarnL = true;
        _vuPeakTimerL = 24;
      } else if (_vuPeakTimerL > 0) {
        _vuPeakTimerL--;
        if (_vuPeakTimerL == 0) _vuPeakWarnL = false;
      }
      if (pkDbR >= _prefs.vuPeakThresholdDb) {
        _vuPeakWarnR = true;
        _vuPeakTimerR = 24;
      } else if (_vuPeakTimerR > 0) {
        _vuPeakTimerR--;
        if (_vuPeakTimerR == 0) _vuPeakWarnR = false;
      }

      final double driveL;
      final double driveR;
      final double stiffness;
      final double damping;
      if (_prefs.vuBallistics == 'Classic VU') {
        driveL = vuL > 0.0 ? vuL : rmsL;
        driveR = vuR > 0.0 ? vuR : rmsR;
        stiffness = 150.0;
        damping = 19.0;
      } else if (_prefs.vuBallistics == 'Fast PPM') {
        driveL = rmsL;
        driveR = rmsR;
        stiffness = 280.0;
        damping = 24.0;
      } else {
        driveL = pL * 0.78 + rmsL * 0.22;
        driveR = pR * 0.78 + rmsR * 0.22;
        stiffness = 520.0;
        damping = 30.0;
      }
      if (!_vuNeedleL.isFinite || !_vuVelL.isFinite) {
        _vuNeedleL = -20.0;
        _vuVelL = 0.0;
      }
      if (!_vuNeedleR.isFinite || !_vuVelR.isFinite) {
        _vuNeedleR = -20.0;
        _vuVelR = 0.0;
      }
      final double targetVuDbL =
          (VizMath.ampToDb(driveL, floorDb: -48.0) + 14.0 + _prefs.vuCalDb).clamp(-20.0, 3.0);
      final double targetVuDbR =
          (VizMath.ampToDb(driveR, floorDb: -48.0) + 14.0 + _prefs.vuCalDb).clamp(-20.0, 3.0);
      _vuVelL = (_vuVelL + ((targetVuDbL - _vuNeedleL) * stiffness - _vuVelL * damping) * dt)
          .clamp(-240.0, 240.0);
      _vuNeedleL = (_vuNeedleL + _vuVelL * dt).clamp(-20.0, 3.0);
      _vuVelR = (_vuVelR + ((targetVuDbR - _vuNeedleR) * stiffness - _vuVelR * damping) * dt)
          .clamp(-240.0, 240.0);
      _vuNeedleR = (_vuNeedleR + _vuVelR * dt).clamp(-20.0, 3.0);
    }

    // Waveform scrolling / static sweep slices (fixed 360-slice ring; speed zooms smoothly in painter)
    if (_prefs.vizMode == 1) {
      final double trimGain = _prefs.vizDisplayTrimDb.abs() < 0.001
          ? 1.0
          : math.pow(10.0, _prefs.vizDisplayTrimDb / 20.0).toDouble();
      final slice = WaveSlice.fromStats(
        stats,
        trimGain: trimGain,
        timestampMs: nowMs,
      );
      if (_prefs.waveLoopMode == 'Static') {
        final int sweepCap = WaveformPainter.visibleSlicesForSpeed(
          _maxWaveSlices,
          _prefs.waveSpeed,
        );
        if (_waveHistory.length > sweepCap) {
          _waveHistory.removeRange(sweepCap, _waveHistory.length);
        }
        while (_waveHistory.length < sweepCap) {
          _waveHistory.add(
            const WaveSlice(
              peakL: 0,
              peakR: 0,
              rmsL: 0,
              rmsR: 0,
              eLow: 0,
              eMid: 0,
              eHigh: 0,
            ),
          );
        }
        _waveSweepIdx = _waveSweepIdx % sweepCap;
        _waveHistory[_waveSweepIdx] = slice;
        _waveSweepIdx = (_waveSweepIdx + 1) % sweepCap;
      } else {
        _waveHistory.add(slice);
        while (_waveHistory.length > _maxWaveSlices) {
          _waveHistory.removeAt(0);
        }
      }
    }

    // Spectrogram rolling / static sweep history (with ingest-time Sharp/Sharper contrast)
    if (_prefs.vizMode == 2) {
      final frame = List<double>.filled(128, 0.0);
      SpectrogramPainter.applySpectrogramMode(
        _smoothBands,
        frame,
        _prefs.vizSpectrogramMode,
      );
      if (_prefs.vizSpectrogramLoopMode == 'Static') {
        while (_spectrogramHistory.length < _maxSpectrogramHistory) {
          _spectrogramHistory.add(List<double>.filled(128, 0.0));
        }
        _spectrogramHistory[_spectrogramSweepIdx % _maxSpectrogramHistory] = frame;
        _spectrogramSweepIdx = (_spectrogramSweepIdx + 1) % _maxSpectrogramHistory;
      } else {
        _spectrogramHistory.add(frame);
        while (_spectrogramHistory.length > _maxSpectrogramHistory) {
          _spectrogramHistory.removeAt(0);
        }
      }
    }

    // Loudness rolling history (true linear power-domain 0.3s Fast / 1.0s Slow RMS + AES-17 RMS +3)
    if (_prefs.vizMode == 5) {
      final double trimDb = _prefs.vizDisplayTrimDb.clamp(-12.0, 12.0);
      final double trimGain =
          trimDb.abs() < 0.001 ? 1.0 : math.pow(10.0, trimDb / 20.0).toDouble();
      final rL = _safePos(stats.outputRmsL) * trimGain;
      final rR = _safePos(stats.outputRmsR) * trimGain;
      final double instPower = (rL * rL + rR * rR) * 0.5;
      final double alphaFast = (1.0 - math.exp(-dt / 0.30)).clamp(0.01, 1.0);
      final double alphaSlow = (1.0 - math.exp(-dt / 1.00)).clamp(0.005, 1.0);
      _loudnessRmsFastPower += (instPower - _loudnessRmsFastPower) * alphaFast;
      _loudnessRmsSlowPower += (instPower - _loudnessRmsSlowPower) * alphaSlow;
      final double rmsFastDb = _loudnessRmsFastPower > 1e-10
          ? (10.0 * math.log(_loudnessRmsFastPower) / math.ln10)
          : -70.0;
      final double rmsSlowDb = _loudnessRmsSlowPower > 1e-10
          ? (10.0 * math.log(_loudnessRmsSlowPower) / math.ln10)
          : -70.0;
      final sLufsRaw = stats.lufsShortTerm.isFinite ? stats.lufsShortTerm : -70.0;
      final mLufsRaw = stats.lufsMomentary.isFinite ? stats.lufsMomentary : -70.0;
      final sLufs =
          sLufsRaw > -69.5 ? (sLufsRaw + trimDb).clamp(-70.0, 12.0) : -70.0;
      final mLufs =
          mLufsRaw > -69.5 ? (mLufsRaw + trimDb).clamp(-70.0, 12.0) : -70.0;
      final double activeLoudness = switch (_prefs.vizLoudnessMode) {
        'LUFS: Short-Term' => sLufs,
        'RMS: Fast' => rmsFastDb,
        'RMS: Slow' => rmsSlowDb,
        'RMS +3: Fast' =>
          rmsFastDb > -69.5 ? (rmsFastDb + 3.0103).clamp(-70.0, 12.0) : -70.0,
        'RMS +3: Slow' =>
          rmsSlowDb > -69.5 ? (rmsSlowDb + 3.0103).clamp(-70.0, 12.0) : -70.0,
        _ => mLufs,
      };
      _loudnessHistory.add(activeLoudness);
      while (_loudnessHistory.length > _maxLoudnessHistory) {
        _loudnessHistory.removeAt(0);
      }
    }

    // Limiter Dynamics & Gain-Reduction Scope
    if (_prefs.vizMode == 8) {
      final inPk = math.max(
        _safePos(stats.inputPeakL),
        _safePos(stats.inputPeakR),
      );
      final outPk = math.max(
        _safePos(stats.outputPeakL),
        _safePos(stats.outputPeakR),
      );
      final rL = _safePos(stats.outputRmsL);
      final rR = _safePos(stats.outputRmsR);
      final outRms = math.sqrt((rL * rL + rR * rR) * 0.5);
      final inDb = VizMath.ampToDb(inPk, floorDb: -48.0);
      final outDb = VizMath.ampToDb(outPk, floorDb: -48.0);
      final rmsDb = VizMath.ampToDb(outRms, floorDb: -48.0);
      final deltaDb = (inPk > 1e-4 && outPk > 1e-4) ? (outDb - inDb) : 0.0;
      _limiterHistory.add(
        LimiterSlice(
          inPeakDb: inDb,
          outPeakDb: outDb,
          outRmsDb: rmsDb,
          gainDeltaDb: deltaDb,
        ),
      );
      while (_limiterHistory.length > _maxLimiterHistory) {
        _limiterHistory.removeAt(0);
      }
    }
  }

  Widget _buildActiveCanvas(
    SharedStats stats,
    bool active,
    double sampleRate,
    double limiterCeilingDb,
  ) {
    switch (_prefs.vizMode) {
      case 0: // VU / Peak+RMS
        final double stLufs = stats.lufsShortTerm.isFinite ? stats.lufsShortTerm : -70.0;
        final double mLufs = stats.lufsMomentary.isFinite ? stats.lufsMomentary : -70.0;
        return CustomPaint(
          painter: VuMeterPainter(
            style: _prefs.vuStyle,
            dialStyle: _prefs.vuDialStyle,
            colorTheme: _prefs.vuColorTheme,
            customColor: _prefs.vuCustomColor,
            channel: _prefs.vuChannel,
            calDb: _prefs.vuCalDb,
            peakL: active ? stats.outputPeakL : 0.0,
            peakR: active ? stats.outputPeakR : 0.0,
            rmsL: active ? stats.outputRmsL : 0.0,
            rmsR: active ? stats.outputRmsR : 0.0,
            peakHoldL: _vuHoldL,
            peakHoldR: _vuHoldR,
            needleDbL: _vuNeedleL,
            needleDbR: _vuNeedleR,
            clipL: _vuClipL,
            clipR: _vuClipR,
            peakWarnL: _vuPeakWarnL,
            peakWarnR: _vuPeakWarnR,
            showPeakIndicator: _prefs.vuShowPeakIndicator,
            showClipIndicator: _prefs.vuShowClipIndicator,
            backgroundColor: _prefs.vuStyle == 'Flat Architectural VU'
                ? const Color(0xFF000000)
                : null,
            lufsDb: active ? (stLufs > -68.5 ? stLufs : mLufs) : -70.0,
          ),
          size: Size.infinite,
        );
      case 1: // Waveform
        final bool leftToRight = _prefs.scrollDirection == 'Left-to-Right';
        final bool dualWave = _prefs.waveChannel2 != 'Off' &&
            (_prefs.waveStyle == 'Dual-Lane Stereo' ||
                _prefs.waveStyle == 'Dual-Lane Spectral');
        return MeterHoverOverlay(
          kind: MeterHoverKind.waveform,
          waveHistory: _waveHistory,
          maxWaveSlices: _maxWaveSlices,
          waveSpeed: _prefs.waveSpeed,
          leftToRight: leftToRight,
          dualLaneWave: dualWave,
          child: CustomPaint(
            painter: WaveformPainter(
              history: _waveHistory,
              maxSlices: _maxWaveSlices,
              style: _prefs.waveStyle,
              colorMode: _prefs.waveColorMode,
              staticColor: _prefs.waveStaticColor,
              channel: _prefs.waveChannel,
              channel1: _prefs.waveChannel1,
              channel2: _prefs.waveChannel2,
              loopMode: _prefs.waveLoopMode,
              sweepIndex: _waveSweepIdx,
              showPeakHistory: _prefs.waveShowPeakHistory,
              leftToRight: leftToRight,
              colorMap: _prefs.vizColorMap,
              historyMode: _prefs.waveHistoryMode,
              speed: _prefs.waveSpeed,
            ),
            size: Size.infinite,
          ),
        );
      case 2: // Spectrogram
        return MeterHoverOverlay(
          kind: MeterHoverKind.spectrogram,
          fftScale: _prefs.vizSpectrogramScale,
          sampleRate: sampleRate,
          fftSize: _prefs.spectrumFftSize,
          spectrogramOrientation: _prefs.vizSpectrogramOrientation,
          spectrogramSpeed: _prefs.vizSpectrogramSpeed,
          spectrogramMaxRows: _maxSpectrogramHistory,
          spectrogramShowFreqOverlay: _prefs.vizSpectrogramFreqOverlay,
          spectrogramShowPianoOverlay: _prefs.vizSpectrogramPianoOverlay,
          leftToRight: _prefs.scrollDirection == 'Left-to-Right',
          child: CustomPaint(
            painter: SpectrogramPainter(
              history: _spectrogramHistory,
              maxHistory: _maxSpectrogramHistory,
              palette: _prefs.vizColorMap,
              scale: _prefs.vizSpectrogramScale,
              mode: _prefs.vizSpectrogramMode,
              orientation: _prefs.vizSpectrogramOrientation,
              loopMode: _prefs.vizSpectrogramLoopMode,
              sweepIndex: _spectrogramSweepIdx,
              leftToRight: _prefs.scrollDirection == 'Left-to-Right',
              tiltDbPerOct: _prefs.vizSpectrogramTilt,
              showFreqOverlay: _prefs.vizSpectrogramFreqOverlay,
              showPianoOverlay: _prefs.vizSpectrogramPianoOverlay,
              sampleRate: sampleRate,
              fade: _prefs.vizSpectrogramFade,
              speed: _prefs.vizSpectrogramSpeed,
            ),
            size: Size.infinite,
          ),
        );
      case 4: // Stereometer
        return CustomPaint(
          painter: StereometerPainter(
            trail: _stereoTrail,
            displayMode: _prefs.stereoDisplayMode,
            colorMode: _prefs.stereoColorMode,
            correlationMode: _prefs.stereoCorrelationMode,
            staticColor: _prefs.stereoStaticColor,
            corrOverall: active && stats.corrOverall.isFinite
                ? stats.corrOverall
                : 0.0,
            corrLow: active && stats.corrLow.isFinite ? stats.corrLow : 0.0,
            corrMid: active && stats.corrMid.isFinite ? stats.corrMid : 0.0,
            corrHigh: active && stats.corrHigh.isFinite ? stats.corrHigh : 0.0,
            showCorrelation: _prefs.stereoCorrelationMode != 'Off',
            pointSize: _prefs.stereoPointSize,
            normalize: _prefs.stereoNormalize,
            showGuides: _prefs.stereoShowGuides,
          ),
          size: Size.infinite,
        );
      case 5: // Loudness
        final currentVal = _loudnessHistory.isEmpty ? -70.0 : _loudnessHistory.last;
        final pkL = active ? _safePos(stats.outputPeakL) : 0.0;
        final pkR = active ? _safePos(stats.outputPeakR) : 0.0;
        final peakDb = VizMath.ampToDb(math.max(pkL, pkR), floorDb: -70.0);
        return CustomPaint(
          painter: LoudnessPainter(
            historyDb: _loudnessHistory,
            maxHistory: _maxLoudnessHistory,
            currentValue: currentVal,
            shortTermLufs: active && stats.lufsShortTerm.isFinite
                ? stats.lufsShortTerm
                : -70.0,
            momentaryLufs: active && stats.lufsMomentary.isFinite
                ? stats.lufsMomentary
                : -70.0,
            truePeakDb: peakDb,
            peakL: pkL,
            peakR: pkR,
            mode: _prefs.vizLoudnessMode,
            style: _prefs.vizLoudnessStyle,
            accentColor: AppColors.accent,
          ),
          size: Size.infinite,
        );
      case 6: // Oscilloscope
        return CustomPaint(
          painter: OscilloscopePainter(
            waveL: active ? stats.waveformL : const [],
            waveR: active ? stats.waveformR : const [],
            style: _prefs.vizOscStyle,
            color: _prefs.vizOscColor,
            followPitch: _prefs.vizOscFollowPitch,
            cycleMode: _prefs.vizOscCycle,
          ),
          size: Size.infinite,
        );
      case 7: // Precision Frequency Analysis (zero-setState hover notifier)
        return MouseRegion(
          onHover: (e) => _freqHoverNotifier.value = e.localPosition,
          onExit: (_) => _freqHoverNotifier.value = null,
          child: CustomPaint(
            painter: PrecisionFreqAnalysisPainter(
              liveBands: _smoothBands,
              holdSnapshots: _freqHoldSnapshots,
              style: _prefs.vizFreqStyle,
              scale: _prefs.vizFreqScale,
              sampleRate: sampleRate,
              hoverPosNotifier: _freqHoverNotifier,
              liveColor: const Color(0xFF34D399),
            ),
            size: Size.infinite,
          ),
        );
      case 8: // Limiter Dynamics & Gain-Reduction Scope
        return CustomPaint(
          painter: LimiterScopePainter(
            history: _limiterHistory,
            maxSlices: _maxLimiterHistory,
            ceilingDb: limiterCeilingDb,
            leftToRight: _prefs.scrollDirection == 'Left-to-Right',
            accentColor: AppColors.accent,
          ),
          size: Size.infinite,
        );
      case 9: // #11 Real-Time Transfer Function / Delta Curve (Wet - Dry, zero-setState hover)
        return MouseRegion(
          onHover: (e) => _deltaHoverNotifier.value = e.localPosition,
          onExit: (_) => _deltaHoverNotifier.value = null,
          child: CustomPaint(
            painter: DeltaTransferPainter(
              preBands: _smoothPreBands,
              postBands: _smoothBands,
              sampleRate: sampleRate,
              hoverPosNotifier: _deltaHoverNotifier,
            ),
            size: Size.infinite,
          ),
        );
      case 3: // Spectrum (default)
      default:
        final bool hasDualLayer = _prefs.spectrumChannel == 'Left / Right' ||
            _prefs.spectrumChannel == 'Mid / Side' ||
            _prefs.spectrumColorMode == 'Sunset Coral' ||
            _prefs.spectrumColorMode == 'Ocean Ice' ||
            _prefs.spectrumColorMode == 'Slate Frost';
        final List<double>? targetCurve =
            (!_prefs.spectrumShowTargetCurve ||
                    _prefs.spectrumTargetTrack == 'None')
                ? null
                : (_prefs.spectrumTargetTrack == 'Custom File'
                      ? _native.targetCurve
                      : VizMath.builtInTargetCurve(_prefs.spectrumTargetTrack));
        return MeterHoverOverlay(
          kind: MeterHoverKind.spectrum,
          enabled: _prefs.spectrumHudMode != 'Off',
          fftScale: _prefs.spectrumFftScale,
          sampleRate: sampleRate,
          fftSize: _prefs.spectrumFftSize,
          spectrumMinDb: _prefs.spectrumMinDb,
          spectrumMaxDb: _prefs.spectrumMaxDb,
          spectrumPlotTop: _prefs.spectrumShowPeakHud ? 26.0 : 4.0,
          child: CustomPaint(
            painter: SpectrumPainter(
              bands: _smoothBands,
              peaks: _smoothPeaks,
              secondaryBands: hasDualLayer ? _smoothSecondaryBands : null,
              targetCurve: targetCurve,
              style: _prefs.spectrumStyle,
              colorMode: _prefs.spectrumColorMode,
              staticColor: _prefs.spectrumColor,
              drawingMode: _prefs.spectrumDrawingMode,
              fftSize: _prefs.spectrumFftSize,
              fftScale: _prefs.spectrumFftScale,
              showPeakHud: _prefs.spectrumShowPeakHud,
              showPeakHold: _prefs.spectrumShowPeakHold,
              sampleRate: sampleRate,
              peakFreqHz: _peakFreqHz,
              peakDb: _peakDb,
              peakNormX: _peakNormX,
              peakNote: _peakNote,
              hasActivePeak: _hasActivePeak,
              showSlopeLine: _prefs.spectrumShowSlopeLine,
              inlineHud: _prefs.spectrumInlineHud,
              tiltDbPerOct: _prefs.spectrumTiltDb,
              minDb: _prefs.spectrumMinDb,
              maxDb: _prefs.spectrumMaxDb,
              colorMap: _prefs.vizColorMap,
              freqLinesMode: _prefs.spectrumFreqLinesMode,
              hudMode: _prefs.spectrumHudMode,
              thresholdEnabled: _prefs.spectrumThresholdEnabled,
              thresholdDb: _prefs.spectrumThresholdDb,
              threshFollowsSlope: _prefs.spectrumThreshFollowsSlope,
              showTargetCurve: _prefs.spectrumShowTargetCurve,
              targetOffsetDb: _prefs.spectrumTargetOffsetDb,
              targetSpreadDb: _prefs.spectrumTargetSpreadDb,
            ),
            size: Size.infinite,
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final viper = context.read<ViperState>();
    final isSelfDrivenMode = _prefs.vizMode >= 10 && _prefs.vizMode <= 13;
    // Subscribe via context.select ONLY for modes 0..9 so toggling masterEnabled
    // or dragging the limiter ceiling repaints cleanly even when stats are idle,
    // without rebuilding self-driven StudioStripMeterDock / ModularMeterBar.
    final (bool vizActive, int vizSampleRate, int vizLimiter) = isSelfDrivenMode
        ? (false, 48000, 100)
        : context.select<ViperState, (bool, int, int)>(
            (v) => (
              v.effectiveMasterEnabled && v.apoProcessing,
              v.apoSampleRate,
              v.active.out.limiter,
            ),
          );
    final collapsed = _prefs.vizCollapsed;
    final heightIdx = _prefs.vizHeightPreset.clamp(0, _heights.length - 1);
    final targetHeight = collapsed ? _collapsedHeight : _heights[heightIdx];

    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
      height: targetHeight,
      decoration: BoxDecoration(
        color: collapsed ? AppColors.panelBackground : AppColors.meterWell,
        border: Border(top: BorderSide(color: AppColors.hairline)),
      ),
      child: Column(
        children: [
          // Dedicated 26px Studio Analyzer HUD bar (never overlaps plots or overflows at 800px)
          Container(
            height: 25,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: AppColors.panelBackground,
              border: collapsed
                  ? null
                  : Border(bottom: BorderSide(color: AppColors.divider)),
            ),
            child: Row(
              children: [
                StudioPressable(
                  key: const ValueKey('viz_collapse_toggle'),
                  onPressed: () => _prefs.update(
                    () => _prefs.vizCollapsed = !_prefs.vizCollapsed,
                  ),
                  tooltip: collapsed
                      ? 'Expand Studio Analyzer Dock'
                      : 'Collapse Studio Analyzer Dock',
                  semanticLabel: collapsed
                      ? 'Expand Analyzer Dock'
                      : 'Collapse Analyzer Dock',
                  focusBorderRadius: BorderRadius.circular(2.5),
                  builder: (_, hovered, _, _) => Container(
                    width: 22,
                    height: 19,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: hovered
                          ? AppColors.surfaceElevated
                          : AppColors.recessedSurface,
                      borderRadius: BorderRadius.circular(2.5),
                      border: Border.all(
                        color: hovered
                            ? AppColors.hairlineHover
                            : AppColors.hairline,
                      ),
                    ),
                    child: Icon(
                      collapsed
                          ? FluentIcons.chevron_up
                          : FluentIcons.chevron_down,
                      size: 9.5,
                      color: collapsed
                          ? AppColors.accentText
                          : AppColors.subtitleText,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: ScrollConfiguration(
                    behavior: ScrollConfiguration.of(context)
                        .copyWith(scrollbars: false),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final modeIdx in _modeOrder) ...[
                            _modePill(modeIdx, _modeNames[modeIdx], collapsed),
                            const SizedBox(width: 3),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                if (!collapsed &&
                    (_prefs.vizMode == 10 ||
                        _prefs.vizMode == 11 ||
                        _prefs.vizMode == 12)) ...[
                  const SizedBox(width: 6),
                  _stripSubModeChip(10, '6-Panel'),
                  const SizedBox(width: 2),
                  _stripSubModeChip(11, 'Tonal'),
                  const SizedBox(width: 2),
                  _stripSubModeChip(12, 'M+S'),
                ],
                if (!collapsed && _prefs.vizMode == 13) ...[
                  const SizedBox(width: 6),
                  Builder(
                    builder: (_) {
                      final curPreset =
                          ModularPresetSpec.byIndex(_prefs.vizMeterBarPreset);
                      return StudioPressable(
                        key: const ValueKey('viz_bar_meter_preset_btn'),
                        onPressed: () {
                          final next = (_prefs.vizMeterBarPreset + 1) %
                              ModularPresetSpec.presets.length;
                          final spec = ModularPresetSpec.byIndex(next);
                          _prefs.applyMeterBarPresetDefaults(
                            next,
                            spectrogramPalette: spec.spectrogramPalette,
                            stereoMode: spec.stereoDisplayMode,
                            stereoColor: spec.stereoColorMode,
                            stereoColorStatic: spec.stereoStaticColor,
                            specColorMode: spec.spectrumColorMode,
                            specColorStatic: spec.spectrumStaticColor,
                            specInlineHud: spec.spectrumInlineHud,
                            waveformStyle: spec.waveStyle,
                            oscTraceColor: spec.oscColor,
                          );
                        },
                        tooltip:
                            'Meter Bar Preset (${curPreset.name}). Click to cycle presets, right-click any pane to customize',
                        semanticLabel: 'Meter Bar Preset ${curPreset.name}',
                        focusBorderRadius: BorderRadius.circular(2.5),
                        builder: (_, hovered, _, _) => Container(
                          height: 19,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: hovered
                                ? AppColors.surfaceElevated
                                : AppColors.recessedSurface,
                            borderRadius: BorderRadius.circular(2.5),
                            border: Border.all(
                              color: hovered
                                  ? AppColors.hairlineHover
                                  : AppColors.hairline,
                            ),
                          ),
                          child: LockedTextWidth(
                            sizerSamples: const ['Midnight ▾', 'Crimson ▾'],
                            style: const TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 8.5,
                              fontWeight: FontWeight.w700,
                            ),
                            child: Text(
                              '${curPreset.shortLabel} ▾',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontFamily: 'Consolas',
                                fontSize: 8.5,
                                fontWeight: FontWeight.w700,
                                color: AppColors.accentText,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ],
                if (!collapsed && _prefs.vizMode == 7) ...[
                  const SizedBox(width: 6),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'HOLD',
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 8.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.subtitleText,
                        ),
                      ),
                      const SizedBox(width: 4),
                      for (int s = 0; s < 8; s++) ...[
                        _freqHoldSlotButton(s),
                        const SizedBox(width: 2),
                      ],
                      const SizedBox(width: 2),
                      Visibility(
                        visible: _freqHoldSnapshots.any((e) => e != null),
                        maintainSize: true,
                        maintainAnimation: true,
                        maintainState: true,
                        child: StudioPressable(
                          onPressed: () => setState(() {
                            for (int i = 0; i < 8; i++) {
                              _freqHoldSnapshots[i] = null;
                            }
                          }),
                          semanticLabel: 'Clear Hold Snapshots',
                          focusBorderRadius: BorderRadius.circular(2.5),
                          builder: (_, hovered, _, _) => Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: hovered
                                  ? AppColors.surfaceElevated
                                  : AppColors.recessedSurface,
                              borderRadius: BorderRadius.circular(2.5),
                              border: Border.all(
                                color: hovered
                                    ? AppColors.hairlineHover
                                    : AppColors.hairline,
                              ),
                            ),
                            child: Text(
                              'CLR',
                              style: TextStyle(
                                fontFamily: 'Consolas',
                                fontSize: 8.5,
                                color: AppColors.subtitleText,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                if (!collapsed) ...[
                  const SizedBox(width: 6),
                  StudioPressable(
                    key: const ValueKey('viz_record_btn'),
                    onPressed: () => unawaited(
                      _native.toggleRecording(
                        customFolder: _prefs.vizRecordingFolder,
                      ),
                    ),
                    tooltip: _native.isRecording
                        ? 'Stop Recording Audio (${_native.formattedRecordingClock})'
                        : 'Begin Recording Audio (WASAPI Loopback 24-bit WAV)',
                    semanticLabel: _native.isRecording
                        ? 'Stop Audio Recording'
                        : 'Start Audio Recording',
                    semanticToggled: _native.isRecording,
                    focusBorderRadius: BorderRadius.circular(2.5),
                    builder: (_, hovered, _, _) => Container(
                      height: 19,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _native.isRecording
                            ? const Color(0xFFEF233C).withValues(alpha: 0.20)
                            : (hovered
                                  ? AppColors.surfaceElevated
                                  : AppColors.recessedSurface),
                        borderRadius: BorderRadius.circular(2.5),
                        border: Border.all(
                          color: _native.isRecording
                              ? const Color(0xFFEF233C)
                              : (hovered
                                    ? AppColors.hairlineHover
                                    : AppColors.hairline),
                          width: 0.8,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: _native.isRecording
                                  ? const Color(0xFFEF233C)
                                  : const Color(0xFFE5EDF8),
                            ),
                          ),
                          const SizedBox(width: 4),
                          LockedTextWidth(
                            sizerSamples: const ['REC', '99:59'],
                            style: const TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 8.5,
                              fontWeight: FontWeight.w700,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                            child: Text(
                              _native.isRecording
                                  ? _native.formattedRecordingClock
                                  : 'REC',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontFamily: 'Consolas',
                                fontSize: 8.5,
                                fontWeight: FontWeight.w700,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                                color: _native.isRecording
                                    ? AppColors.danger
                                    : AppColors.subtitleText,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  StudioPressable(
                    key: const ValueKey('viz_pause_btn'),
                    onPressed: _native.toggleMetersPaused,
                    tooltip: _native.metersPaused
                        ? 'Resume Live Meters'
                        : 'Pause Live Meters',
                    semanticLabel: _native.metersPaused
                        ? 'Resume Live Meters'
                        : 'Pause Live Meters',
                    semanticToggled: _native.metersPaused,
                    focusBorderRadius: BorderRadius.circular(2.5),
                    builder: (_, hovered, _, _) => Container(
                      height: 19,
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _native.metersPaused
                            ? AppColors.warning.withValues(alpha: 0.22)
                            : (hovered
                                  ? AppColors.surfaceElevated
                                  : AppColors.recessedSurface),
                        borderRadius: BorderRadius.circular(2.5),
                        border: Border.all(
                          color: _native.metersPaused
                              ? AppColors.warning
                              : (hovered
                                    ? AppColors.hairlineHover
                                    : AppColors.hairline),
                          width: 0.8,
                        ),
                      ),
                      child: Icon(
                        _native.metersPaused
                            ? FluentIcons.play
                            : FluentIcons.pause,
                        size: 9.0,
                        color: _native.metersPaused
                            ? AppColors.warning
                            : AppColors.subtitleText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  StudioPressable(
                    key: const ValueKey('viz_height_cycle'),
                    onPressed: () => _prefs.update(
                      () => _prefs.vizHeightPreset =
                          (heightIdx + 1) % _heights.length,
                    ),
                    tooltip:
                        'Analyzer Height (${_heights[heightIdx].round()}px, click to cycle)',
                    semanticLabel: 'Cycle Analyzer Height',
                    focusBorderRadius: BorderRadius.circular(2.5),
                    builder: (_, hovered, _, _) => Container(
                      height: 19,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: hovered
                            ? AppColors.surfaceElevated
                            : AppColors.recessedSurface,
                        borderRadius: BorderRadius.circular(2.5),
                        border: Border.all(
                          color: hovered
                              ? AppColors.hairlineHover
                              : AppColors.hairline,
                        ),
                      ),
                      child: Icon(
                        heightIdx == 0
                            ? FluentIcons.mini_expand
                            : (heightIdx == 2
                                  ? FluentIcons.mini_contract
                                  : FluentIcons.chevron_up_med),
                        size: 9.5,
                        color: hovered
                            ? AppColors.enabledText
                            : AppColors.subtitleText,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 4),
                FlyoutTarget(
                  controller: _settingsFlyout,
                  child: StudioPressable(
                    key: const ValueKey('viz_settings_trigger'),
                    onPressed: _openSettingsFlyout,
                    tooltip: 'Visualizer Style and Color Settings',
                    semanticLabel: 'Visualizer Settings',
                    focusBorderRadius: BorderRadius.circular(2.5),
                    builder: (_, hovered, _, _) => Container(
                      height: 19,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: hovered
                            ? AppColors.surfaceElevated
                            : AppColors.recessedSurface,
                        borderRadius: BorderRadius.circular(2.5),
                        border: Border.all(
                          color: hovered
                              ? AppColors.hairlineHover
                              : AppColors.hairline,
                        ),
                      ),
                      child: Icon(
                        FluentIcons.settings,
                        size: 10,
                        color: hovered
                            ? AppColors.enabledText
                            : AppColors.subtitleText,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Live 60 fps analyzer canvas (unmounted when collapsed -> 0 GPU/CPU draw cost!).
          // Modes 10/11/12 render StudioStripMeterDock directly without a redundant outer
          // ValueListenableBuilder<SharedStats> wrapper!
          if (!collapsed)
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: switch (_prefs.vizMode) {
                      10 => const StudioStripMeterDock(
                          key: ValueKey('viz_analyzer_canvas'),
                        ),
                      11 => const StudioStripMeterDock(
                          key: ValueKey('viz_analyzer_canvas'),
                          singlePanel: StudioStripPanel.tonalBalance,
                        ),
                      12 => const StudioStripMeterDock(
                          key: ValueKey('viz_analyzer_canvas'),
                          singlePanel: StudioStripPanel.midSideWave,
                        ),
                      13 => ModularMeterBar(
                          key: const ValueKey('viz_analyzer_canvas'),
                          settingsOpen: _settingsDrawerOpen,
                        ),
                      _ => RepaintBoundary(
                          key: const ValueKey('viz_analyzer_canvas'),
                          child: TickerMode.valuesOf(context).enabled
                              ? ValueListenableBuilder<SharedStats>(
                                  valueListenable: viper.statsNotifier,
                                  builder: (context, stats, _) {
                                    final sr = vizSampleRate > 0
                                        ? vizSampleRate.toDouble()
                                        : 48000.0;
                                    final limFrac =
                                        (vizLimiter / 100.0).clamp(0.01, 1.0);
                                    final ceilDb =
                                        20.0 * math.log(limFrac) / math.ln10;
                                    _ingestStatsFrame(stats, vizActive, sr);
                                    return _buildActiveCanvas(
                                      stats,
                                      vizActive,
                                      sr,
                                      ceilDb,
                                    );
                                  },
                                )
                              : const SizedBox.shrink(),
                        ),
                    },
                  ),
                  if (_native.hasToast)
                    Positioned(
                      left: 8,
                      right: 8,
                      top: 6,
                      child: Align(
                        alignment: Alignment.topRight,
                        child: Container(
                          key: const ValueKey('viz_native_toast'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: _native.toastIsError
                                ? const Color(0xE6451218)
                                : const Color(0xE6111620),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: _native.toastIsError
                                  ? const Color(0xFFEF4444)
                                  : AppColors.accent.withValues(alpha: 0.72),
                              width: 0.9,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  _native.toastMessage,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontFamily: 'Consolas',
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                              if (_native.toastHasFolderAction &&
                                  !_native.toastIsError) ...[
                                const SizedBox(width: 8),
                                StudioPressable(
                                  onPressed: () => unawaited(
                                    _native.openLastRecordingFolder(
                                      customFolder: _prefs.vizRecordingFolder,
                                    ),
                                  ),
                                  semanticLabel: 'Open Recordings Folder',
                                  focusBorderRadius: BorderRadius.circular(2),
                                  builder: (_, _, _, _) => Text(
                                    'Open Folder',
                                    style: TextStyle(
                                      fontFamily: 'Consolas',
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.accentText,
                                      decoration: TextDecoration.underline,
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(width: 6),
                              StudioPressable(
                                onPressed: _native.dismissToast,
                                semanticLabel: 'Dismiss Notification',
                                focusBorderRadius: BorderRadius.circular(2),
                                builder: (_, hovered, _, _) => Padding(
                                  padding: const EdgeInsets.all(2),
                                  child: Icon(
                                    FluentIcons.clear,
                                    size: 9,
                                    color: hovered
                                        ? Colors.white
                                        : const Color(0xFFB7BECD),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _stripSubModeChip(int modeIdx, String label) {
    final active = _prefs.vizMode == modeIdx;
    return StudioPressable(
      onPressed: () => _prefs.update(() => _prefs.vizMode = modeIdx),
      semanticLabel: 'Studio Strip $label view',
      semanticSelected: active,
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, _, _) => Container(
        height: 19,
        padding: const EdgeInsets.symmetric(horizontal: 5),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active
              ? AppColors.accent.withValues(alpha: 0.16)
              : (hovered
                    ? AppColors.surfaceElevated
                    : AppColors.recessedSurface),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: active
                ? AppColors.accent.withValues(alpha: 0.6)
                : AppColors.hairline,
            width: 0.8,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 8.5,
            fontWeight: FontWeight.w700,
            color: active ? AppColors.accentText : AppColors.subtitleText,
          ),
        ),
      ),
    );
  }

  Widget _modePill(int modeIdx, String label, bool collapsed) {
    final active = modeIdx == 10
        ? (_prefs.vizMode == 10 || _prefs.vizMode == 11 || _prefs.vizMode == 12)
        : _prefs.vizMode == modeIdx;
    return StudioPressable(
      onPressed: () => _prefs.update(() {
        _prefs.vizMode = modeIdx;
        if (_prefs.vizCollapsed) {
          _prefs.vizCollapsed = false;
        }
      }),
      semanticLabel: '$label visualizer tab',
      semanticSelected: active,
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, _, _) => Container(
        height: 19,
        padding: const EdgeInsets.symmetric(horizontal: 7),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active && !collapsed
              ? AppColors.accent.withValues(alpha: 0.14)
              : (active || hovered
                    ? AppColors.surfaceElevated
                    : Colors.transparent),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: active && !collapsed
                ? AppColors.accent.withValues(alpha: 0.55)
                : (active ? AppColors.hairline : Colors.transparent),
            width: 0.8,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w600,
            color: active
                ? (collapsed ? AppColors.enabledText : AppColors.accentText)
                : AppColors.subtitleText,
          ),
        ),
      ),
    );
  }

  Widget _freqHoldSlotButton(int slot) {
    final col = PrecisionFreqAnalysisPainter.holdSlotColors[slot];
    final hasSnap = _freqHoldSnapshots[slot] != null;
    return StudioPressable(
      onPressed: () {
        setState(() {
          if (hasSnap) {
            _freqHoldSnapshots[slot] = null;
          } else {
            _freqHoldSnapshots[slot] = List<double>.of(_smoothBands);
          }
        });
      },
      onSecondaryTap: () {
        setState(() {
          _freqHoldSnapshots[slot] = List<double>.of(_smoothBands);
        });
      },
      tooltip: hasSnap
          ? 'Hold Slot ${slot + 1} active. Click to clear, right-click to recapture'
          : 'Click to freeze live spectrum into Hold Slot ${slot + 1}',
      semanticLabel: 'Frequency Hold Slot ${slot + 1}',
      semanticToggled: hasSnap,
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, _, _, _) => Container(
        width: 18,
        height: 18,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: hasSnap ? col : col.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: hasSnap
                ? Colors.white.withValues(alpha: 0.75)
                : col.withValues(alpha: 0.55),
            width: 1.0,
          ),
        ),
        child: Text(
          '${slot + 1}',
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.0,
            fontWeight: FontWeight.w800,
            color: hasSnap ? const Color(0xFF000000) : col,
          ),
        ),
      ),
    );
  }
}
