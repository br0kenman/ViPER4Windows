import 'dart:async';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/services/studio_meter_native_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/db_format.dart';
import 'package:viper4windows/widgets/studio_strip_dock.dart';
import 'package:viper4windows/widgets/hex_color_picker.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/modular_meter_bar.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/studio_slider.dart';
import 'package:viper4windows/widgets/visualizer_painters.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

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
  StateSetter? _rebuildSettingsPanel;

  // 8 Color-Coded Precision Frequency Analysis Hold Snapshots [1..8]
  final List<List<double>?> _freqHoldSnapshots = List<List<double>?>.filled(8, null);
  Offset? _freqHoverPos;

  // 3-step user-adjustable studio visualizer height (Compact / Studio / Expanded)
  static const List<double> _heights = [136.0, 186.0, 248.0];
  static const double _collapsedHeight = 26.0;

  // --- Real-time smoothed / history buffers ---
  SharedStats? _lastProcessedStats;
  int _lastFrameMs = 0;

  // Spectrum smoothing & parabolic peak tracker
  final List<double> _smoothBands = List.filled(128, 0.0);
  final List<double> _smoothSecondaryBands = List.filled(128, 0.0);
  final List<double> _smoothPreBands = List.filled(128, 0.0);
  final List<double> _smoothPeaks = List.filled(128, 0.0);
  Offset? _deltaHoverPos;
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
    _prefs.onPersistHook = viper.rememberVisualizerPrefs;
    _prefs.addListener(_onPrefsChanged);
    _native.addListener(_onPrefsChanged);
    _prefs.ensureLoaded().then((_) {
      if (mounted) viper.pushParams();
    });
  }

  void _onPrefsChanged() {
    if (!mounted) return;
    setState(() {});
    if (_settingsFlyout.isOpen) {
      _rebuildSettingsPanel?.call(() {});
    }
  }

  @override
  void dispose() {
    _prefs.removeListener(_onPrefsChanged);
    _native.removeListener(_onPrefsChanged);
    _settingsFlyout.dispose();
    super.dispose();
  }

  Future<void> _openSettingsFlyout() async {
    if (_settingsFlyout.isOpen) {
      _settingsFlyout.close();
      return;
    }
    await _settingsFlyout.showFlyout<void>(
      barrierColor: Colors.transparent,
      placementMode: FlyoutPlacementMode.topRight,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setPanelState) {
          _rebuildSettingsPanel = setPanelState;
          return _buildSettingsFlyout(ctx, setPanelState);
        },
      ),
    );
    _rebuildSettingsPanel = null;
  }

  Future<void> _loadTargetCurve() async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['wav', 'mp3', 'flac'],
      );
      if (result == null || result.files.single.path == null) return;
      final path = result.files.single.path!;
      await _native.loadTargetCurveFromPath(path);
      if (mounted && _settingsFlyout.isOpen) {
        _rebuildSettingsPanel?.call(() {});
      }
    } catch (e) {
      debugPrint('Target curve picker failed: $e');
    }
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

    // Waveform scrolling / static sweep slices (full Mid/Side + 0.25x..3.0x speed)
    if (_prefs.vizMode == 1) {
      final int maxWaveSlices =
          (180 / _prefs.waveSpeed.clamp(0.25, 3.0)).round().clamp(60, 420);
      final slice = WaveSlice.fromStats(stats);
      if (_prefs.waveLoopMode == 'Static') {
        if (_waveHistory.length > maxWaveSlices) {
          _waveHistory.removeRange(maxWaveSlices, _waveHistory.length);
        }
        while (_waveHistory.length < maxWaveSlices) {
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
        _waveSweepIdx = _waveSweepIdx % maxWaveSlices;
        _waveHistory[_waveSweepIdx] = slice;
        _waveSweepIdx = (_waveSweepIdx + 1) % maxWaveSlices;
      } else {
        _waveHistory.add(slice);
        while (_waveHistory.length > maxWaveSlices) {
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

    // Loudness rolling history (true linear power-domain 0.3s Fast / 1.0s Slow RMS!)
    if (_prefs.vizMode == 5) {
      final rL = _safePos(stats.outputRmsL);
      final rR = _safePos(stats.outputRmsR);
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
      final sLufs = stats.lufsShortTerm.isFinite ? stats.lufsShortTerm : -70.0;
      final mLufs = stats.lufsMomentary.isFinite ? stats.lufsMomentary : -70.0;
      final double activeLoudness = switch (_prefs.vizLoudnessMode) {
        'LUFS: Short-Term' => sLufs,
        'RMS: Fast' => rmsFastDb,
        'RMS: Slow' => rmsSlowDb,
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
        final maxSlices =
            (180 / _prefs.waveSpeed.clamp(0.25, 3.0)).round().clamp(60, 420);
        return CustomPaint(
          painter: WaveformPainter(
            history: _waveHistory,
            maxSlices: maxSlices,
            style: _prefs.waveStyle,
            colorMode: _prefs.waveColorMode,
            staticColor: _prefs.waveStaticColor,
            channel: _prefs.waveChannel,
            loopMode: _prefs.waveLoopMode,
            sweepIndex: _waveSweepIdx,
            showPeakHistory: _prefs.waveShowPeakHistory,
            leftToRight: _prefs.scrollDirection == 'Left-to-Right',
          ),
          size: Size.infinite,
        );
      case 2: // Spectrogram
        return CustomPaint(
          painter: SpectrogramPainter(
            history: _spectrogramHistory,
            maxHistory: _maxSpectrogramHistory,
            palette: _prefs.vizSpectrogramPalette,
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
          ),
          size: Size.infinite,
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
      case 7: // Precision Frequency Analysis
        return MouseRegion(
          onHover: (e) => setState(() => _freqHoverPos = e.localPosition),
          onExit: (_) => setState(() => _freqHoverPos = null),
          child: CustomPaint(
            painter: PrecisionFreqAnalysisPainter(
              liveBands: _smoothBands,
              holdSnapshots: _freqHoldSnapshots,
              style: _prefs.vizFreqStyle,
              scale: _prefs.vizFreqScale,
              sampleRate: sampleRate,
              hoverPos: _freqHoverPos,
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
      case 9: // #11 Real-Time Transfer Function / Delta Curve (Wet - Dry)
        return MouseRegion(
          onHover: (e) => setState(() => _deltaHoverPos = e.localPosition),
          onExit: (_) => setState(() => _deltaHoverPos = null),
          child: CustomPaint(
            painter: DeltaTransferPainter(
              preBands: _smoothPreBands,
              postBands: _smoothBands,
              sampleRate: sampleRate,
              hoverPos: _deltaHoverPos,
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
        return CustomPaint(
          painter: SpectrumPainter(
            bands: _smoothBands,
            peaks: _smoothPeaks,
            secondaryBands: hasDualLayer ? _smoothSecondaryBands : null,
            targetCurve: _native.targetCurve,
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
          ),
          size: Size.infinite,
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
                        onPressed: () => _prefs.update(() {
                          _prefs.vizMeterBarPreset =
                              (_prefs.vizMeterBarPreset + 1) %
                              ModularPresetSpec.presets.length;
                          _prefs.vizMeterBarPanes = null;
                        }),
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
                      13 => const ModularMeterBar(
                          key: ValueKey('viz_analyzer_canvas'),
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

  Widget _buildSettingsFlyout(BuildContext ctx, StateSetter setPanel) {
    final safeIdx = _prefs.vizMode.clamp(0, _modeNames.length - 1);
    final activeName = _modeNames[safeIdx];
    return Container(
      width: 388,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.panelBackground,
        borderRadius: BorderRadius.circular(3),
        border: Border.all(color: AppColors.hairlineHover),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 500),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    '$activeName Settings',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                  const Spacer(),
                  StudioPressable(
                    onPressed: () => _settingsFlyout.close(),
                    semanticLabel: 'Close Settings',
                    focusBorderRadius: BorderRadius.circular(2),
                    builder: (_, hovered, _, _) => Padding(
                      padding: const EdgeInsets.all(3),
                      child: Icon(
                        FluentIcons.clear,
                        size: 11,
                        color: hovered
                            ? AppColors.enabledText
                            : AppColors.subtitleText,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Container(height: 1, color: AppColors.hairline),
              const SizedBox(height: 10),
              ..._buildModeSpecificSettings(ctx, setPanel),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildModeSpecificSettings(BuildContext ctx, StateSetter setPanel) {
    switch (_prefs.vizMode) {
      case 10: // Studio 6-Panel Mastering Strip
      case 11: // 4-Band Tonal Balance
      case 12: // Mid+Side RGB Waveform
        return [
          _dropdownRow(
            'Tonal Genre Target',
            _prefs.vizStripGenre,
            const ['EDM', 'Pop', 'Rock', 'Hip-Hop', 'Classical', 'Studio'],
            (v) => _prefs.update(() => _prefs.vizStripGenre = v),
            setPanel,
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Studio 6-Panel Strip streams 6 real-time pure-black meters: Monochrome Spectrogram, Mid+Side RGB Waveform, Short-Term Oscilloscope, 4-Band Tonal Balance, LUFS/PEAK/RMS Card, and XY Imager + Phase/Balance.',
              style: TextStyle(fontSize: 10.5, color: AppColors.subtitleText),
            ),
          ),
        ];
      case 3: // Spectrum
        return [
          _dropdownRow(
            'Visual Style',
            _prefs.spectrumStyle,
            VisualizerPrefs.spectrumStyles,
            (v) => _prefs.update(() => _prefs.spectrumStyle = v),
            setPanel,
          ),
          _dropdownRow(
            'Color Mode',
            _prefs.spectrumColorMode,
            VisualizerPrefs.spectrumColorModes,
            (v) => _prefs.update(() => _prefs.spectrumColorMode = v),
            setPanel,
          ),
          _hexColorRow(
            ctx,
            'FFT Color',
            _prefs.spectrumColor,
            (c) => _prefs.update(() {
              _prefs.spectrumColor = c;
              _prefs.spectrumColorMode = 'Static HEX';
            }),
            setPanel,
          ),
          _dropdownRow(
            'Mode',
            const ['FFT', 'Color Bars', 'Both'][_prefs.spectrumDrawingMode.clamp(0, 2)],
            const ['FFT', 'Color Bars', 'Both'],
            (v) => _prefs.update(() {
              _prefs.spectrumDrawingMode =
                  const ['FFT', 'Color Bars', 'Both'].indexOf(v).clamp(0, 2);
            }),
            setPanel,
          ),
          _dropdownRow(
            'Channel',
            VisualizerPrefs.spectrumChannels.contains(_prefs.spectrumChannel)
                ? _prefs.spectrumChannel
                : VisualizerPrefs.spectrumChannels.first,
            VisualizerPrefs.spectrumChannels,
            (v) => _prefs.update(() => _prefs.spectrumChannel = v),
            setPanel,
          ),
          _dropdownRow(
            'Freq Scale',
            _prefs.spectrumFftScale,
            const ['Logarithmic', 'Mel', 'Linear'],
            (v) => _prefs.update(() => _prefs.spectrumFftScale = v),
            setPanel,
          ),
          _resolutionSelectorRow(ctx, setPanel),
          _sliderRow(
            'Smoothing',
            _prefs.spectrumSmoothing,
            0.0,
            0.90,
            '${(_prefs.spectrumSmoothing * 100).round()}%',
            (v) => _prefs.update(() => _prefs.spectrumSmoothing = v),
            setPanel,
          ),
          _checkRow(
            'Live Peak Note HUD (dB / Hz / Note)',
            _prefs.spectrumShowPeakHud,
            (v) => _prefs.update(() => _prefs.spectrumShowPeakHud = v),
            setPanel,
          ),
          _checkRow(
            'Subtle Peak Hold Trace',
            _prefs.spectrumShowPeakHold,
            (v) => _prefs.update(() => _prefs.spectrumShowPeakHold = v),
            setPanel,
          ),
          _checkRow(
            'Reference Tilt Slope Guide',
            _prefs.spectrumShowSlopeLine,
            (v) => _prefs.update(() => _prefs.spectrumShowSlopeLine = v),
            setPanel,
          ),
          _checkRow(
            'Inline Peak / Note + Cents HUD',
            _prefs.spectrumInlineHud,
            (v) => _prefs.update(() => _prefs.spectrumInlineHud = v),
            setPanel,
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Button(
                  onPressed: _native.analyzingTargetCurve ? null : _loadTargetCurve,
                  child: Text(
                    _native.analyzingTargetCurve
                        ? 'Analyzing Audio...'
                        : (_native.targetCurveName.isEmpty
                              ? 'Load WAV / MP3 / FLAC Target Curve'
                              : 'Target: ${_native.targetCurveName}'),
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 10.5),
                  ),
                ),
              ),
              if (_native.targetCurve != null) ...[
                const SizedBox(width: 6),
                IconButton(
                  icon: const Icon(FluentIcons.clear, size: 11),
                  onPressed: () {
                    _native.clearTargetCurve();
                    setPanel(() {});
                  },
                ),
              ],
            ],
          ),
        ];

      case 4: // Stereometer
        return [
          _dropdownRow(
            'Display Mode',
            _prefs.stereoDisplayMode,
            VisualizerPrefs.stereoDisplayModes,
            (v) => _prefs.update(() => _prefs.stereoDisplayMode = v),
            setPanel,
          ),
          _dropdownRow(
            'Color Mode',
            _prefs.stereoColorMode,
            VisualizerPrefs.stereoColorModes,
            (v) => _prefs.update(() => _prefs.stereoColorMode = v),
            setPanel,
          ),
          if (_prefs.stereoColorMode == 'Static')
            _hexColorRow(
              ctx,
              'Dot Color',
              _prefs.stereoStaticColor,
              (c) => _prefs.update(() => _prefs.stereoStaticColor = c),
              setPanel,
            ),
          _dropdownRow(
            'Correlation',
            _prefs.stereoCorrelationMode,
            VisualizerPrefs.stereoCorrelationModes,
            (v) => _prefs.update(() => _prefs.stereoCorrelationMode = v),
            setPanel,
          ),
          const SizedBox(height: 6),
          Text(
            'Multi-Band splits Low (Red), Mid (Green), and High (Blue) via 4th-order Linkwitz-Riley crossovers.',
            style: TextStyle(fontSize: 10, color: AppColors.disabledText),
          ),
        ];

      case 7: // Precision Frequency Analysis
        return [
          _dropdownRow(
            'Plot Style',
            _prefs.vizFreqStyle,
            VisualizerPrefs.freqAnalysisStyles,
            (v) => _prefs.update(() => _prefs.vizFreqStyle = v),
            setPanel,
          ),
          _dropdownRow(
            'Scale',
            _prefs.vizFreqScale,
            const ['Logarithmic', 'Linear'],
            (v) => _prefs.update(() => _prefs.vizFreqScale = v),
            setPanel,
          ),
          _dropdownRow(
            'Channel',
            _prefs.vizFreqChannel,
            const ['L+R', 'Left', 'Right', 'Mid', 'Side'],
            (v) => _prefs.update(() => _prefs.vizFreqChannel = v),
            setPanel,
          ),
          _resolutionSelectorRow(ctx, setPanel),
          _sliderRow(
            'Smoothing',
            _prefs.spectrumSmoothing,
            0.0,
            0.90,
            '${(_prefs.spectrumSmoothing * 100).round()}%',
            (v) => _prefs.update(() => _prefs.spectrumSmoothing = v),
            setPanel,
          ),
          const SizedBox(height: 6),
          Text(
            'Click Hold slots [1–8] in the top bar to capture & compare up to 8 color-coded spectrum snapshots. Hover the graph for live Hz / dB / Note readout.',
            style: TextStyle(fontSize: 10, color: AppColors.disabledText),
          ),
        ];

      case 0: // VU / Peak+RMS (Tasks #2, #7, #15)
        return [
          _dropdownRow(
            'Meter Style',
            _prefs.vuStyle,
            VisualizerPrefs.vuStyles,
            (v) => _prefs.update(() => _prefs.vuStyle = v),
            setPanel,
          ),
          _dropdownRow(
            'Ballistics',
            _prefs.vuBallistics,
            VisualizerPrefs.vuBallisticsOptions,
            (v) => _prefs.update(() => _prefs.vuBallistics = v),
            setPanel,
          ),
          _dropdownRow(
            'Color Theme',
            _prefs.vuColorTheme,
            VisualizerPrefs.vuColorThemes,
            (v) => _prefs.update(() => _prefs.vuColorTheme = v),
            setPanel,
          ),
          if (_prefs.vuColorTheme == 'Custom HEX')
            _hexColorRow(
              ctx,
              'Meter Color',
              _prefs.vuCustomColor,
              (c) => _prefs.update(() => _prefs.vuCustomColor = c),
              setPanel,
            ),
          _dropdownRow(
            'Channel',
            _prefs.vuChannel,
            const ['Stereo', 'Left', 'Right', 'Mid', 'Side'],
            (v) => _prefs.update(() => _prefs.vuChannel = v),
            setPanel,
          ),
          _sliderRow(
            'Calibration',
            _prefs.vuCalDb,
            -20.0,
            20.0,
            formatSignedDb(_prefs.vuCalDb),
            (v) => _prefs.update(() => _prefs.vuCalDb = v),
            setPanel,
          ),
          _checkRow(
            'Peak Indicator (Yellow LED)',
            _prefs.vuShowPeakIndicator,
            (v) => _prefs.update(() => _prefs.vuShowPeakIndicator = v),
            setPanel,
          ),
          if (_prefs.vuShowPeakIndicator)
            _sliderRow(
              'Peak Level',
              _prefs.vuPeakThresholdDb,
              -24.0,
              0.0,
              '${_prefs.vuPeakThresholdDb.toStringAsFixed(1)} dB',
              (v) => _prefs.update(() => _prefs.vuPeakThresholdDb = v),
              setPanel,
            ),
          _checkRow(
            'Clip Indicator (Red LED)',
            _prefs.vuShowClipIndicator,
            (v) => _prefs.update(() => _prefs.vuShowClipIndicator = v),
            setPanel,
          ),
          if (_prefs.vuShowClipIndicator)
            _sliderRow(
              'Clip Level',
              _prefs.vuClipThresholdDb,
              -6.0,
              0.0,
              '${_prefs.vuClipThresholdDb.toStringAsFixed(1)} dB',
              (v) => _prefs.update(() => _prefs.vuClipThresholdDb = v),
              setPanel,
            ),
        ];

      case 1: // Waveform
        return [
          _dropdownRow(
            'Visual Style',
            _prefs.waveStyle,
            VisualizerPrefs.waveStyles,
            (v) => _prefs.update(() => _prefs.waveStyle = v),
            setPanel,
          ),
          _dropdownRow(
            'Color Mode',
            _prefs.waveColorMode,
            VisualizerPrefs.waveColorModes,
            (v) => _prefs.update(() => _prefs.waveColorMode = v),
            setPanel,
          ),
          if (_prefs.waveColorMode == 'Static' ||
              _prefs.waveStyle == 'Static HEX' ||
              _prefs.waveStyle == 'Transient Bars')
            _hexColorRow(
              ctx,
              'Wave Color',
              _prefs.waveStaticColor,
              (c) => _prefs.update(() => _prefs.waveStaticColor = c),
              setPanel,
            ),
          _dropdownRow(
            'Channel',
            VisualizerPrefs.waveChannels.contains(_prefs.waveChannel)
                ? _prefs.waveChannel
                : VisualizerPrefs.waveChannels.first,
            VisualizerPrefs.waveChannels,
            (v) => _prefs.update(() => _prefs.waveChannel = v),
            setPanel,
          ),
          _dropdownRow(
            'Loop Mode',
            _prefs.waveLoopMode,
            const ['Scrolling', 'Static'],
            (v) => _prefs.update(() {
              _prefs.waveLoopMode = v;
              _waveHistory.clear();
              _waveSweepIdx = 0;
            }),
            setPanel,
          ),
          _dropdownRow(
            'Direction',
            _prefs.scrollDirection,
            const ['Right-to-Left', 'Left-to-Right'],
            (v) => _prefs.update(() => _prefs.scrollDirection = v),
            setPanel,
          ),
          _sliderRow(
            'Scroll Speed',
            _prefs.waveSpeed,
            0.25,
            3.0,
            '${_prefs.waveSpeed.toStringAsFixed(2)}x',
            (v) => _prefs.update(() => _prefs.waveSpeed = v),
            setPanel,
          ),
          _checkRow(
            'Show Peak History',
            _prefs.waveShowPeakHistory,
            (v) => _prefs.update(() => _prefs.waveShowPeakHistory = v),
            setPanel,
          ),
        ];

      case 2: // Spectrogram
        return [
          _dropdownRow(
            'Palette',
            _prefs.vizSpectrogramPalette,
            VisualizerPrefs.spectrogramPalettes,
            (v) => _prefs.update(() => _prefs.vizSpectrogramPalette = v),
            setPanel,
          ),
          _resolutionSelectorRow(ctx, setPanel),
          _dropdownRow(
            'FFT Scale',
            _prefs.vizSpectrogramScale,
            const ['Mel', 'Logarithmic', 'Linear'],
            (v) => _prefs.update(() => _prefs.vizSpectrogramScale = v),
            setPanel,
          ),
          _dropdownRow(
            'Mode',
            _prefs.vizSpectrogramMode,
            VisualizerPrefs.spectrogramModes,
            (v) => _prefs.update(() => _prefs.vizSpectrogramMode = v),
            setPanel,
          ),
          _dropdownRow(
            'Orientation',
            _prefs.vizSpectrogramOrientation,
            const ['Horizontal', 'Vertical'],
            (v) => _prefs.update(() => _prefs.vizSpectrogramOrientation = v),
            setPanel,
          ),
          _dropdownRow(
            'Loop Mode',
            _prefs.vizSpectrogramLoopMode,
            const ['Scrolling', 'Static'],
            (v) => _prefs.update(() {
              _prefs.vizSpectrogramLoopMode = v;
              _spectrogramHistory.clear();
              _spectrogramSweepIdx = 0;
            }),
            setPanel,
          ),
          _dropdownRow(
            'Direction',
            _prefs.scrollDirection,
            const ['Right-to-Left', 'Left-to-Right'],
            (v) => _prefs.update(() => _prefs.scrollDirection = v),
            setPanel,
          ),
          _sliderRow(
            'Tilt',
            _prefs.vizSpectrogramTilt,
            -6.0,
            6.0,
            formatSignedDb(_prefs.vizSpectrogramTilt),
            (v) => _prefs.update(() => _prefs.vizSpectrogramTilt = v),
            setPanel,
          ),
          _checkRow(
            'Frequency Scale Overlay',
            _prefs.vizSpectrogramFreqOverlay,
            (v) => _prefs.update(() => _prefs.vizSpectrogramFreqOverlay = v),
            setPanel,
          ),
          _checkRow(
            'Piano Key Reference',
            _prefs.vizSpectrogramPianoOverlay,
            (v) => _prefs.update(() => _prefs.vizSpectrogramPianoOverlay = v),
            setPanel,
          ),
        ];

      case 5: // Loudness
        return [
          _dropdownRow(
            'Layout Style',
            _prefs.vizLoudnessStyle,
            VisualizerPrefs.loudnessStyles,
            (v) => _prefs.update(() => _prefs.vizLoudnessStyle = v),
            setPanel,
          ),
          _dropdownRow(
            'Measurement',
            _prefs.vizLoudnessMode,
            const [
              'LUFS: Momentary',
              'LUFS: Short-Term',
              'RMS: Fast',
              'RMS: Slow',
            ],
            (v) => _prefs.update(() => _prefs.vizLoudnessMode = v),
            setPanel,
          ),
          const SizedBox(height: 6),
          Text(
            'Powered by real-time ITU-R BS.1770-4 K-weighted loudness & linear power-domain RMS integration.',
            style: TextStyle(fontSize: 10, color: AppColors.disabledText),
          ),
        ];

      case 13: // Modular Meter Bar (5 Studio Presets + Custom Panes)
        final activePreset =
            ModularPresetSpec.byIndex(_prefs.vizMeterBarPreset);
        final activePanes = (_prefs.vizMeterBarPanes != null &&
                _prefs.vizMeterBarPanes!.length >= 2)
            ? _prefs.vizMeterBarPanes!
            : activePreset.panes;
        return [
          _dropdownRow(
            'Strip Preset',
            activePreset.name,
            VisualizerPrefs.meterBarPresets,
            (v) {
              final idx = VisualizerPrefs.meterBarPresets.indexOf(v);
              if (idx >= 0) {
                _prefs.update(() {
                  _prefs.vizMeterBarPreset = idx;
                  _prefs.vizMeterBarPanes = null;
                });
              }
            },
            setPanel,
          ),
          const SizedBox(height: 4),
          for (int i = 0; i < activePanes.length; i++)
            _dropdownRow(
              'Pane ${i + 1}',
              activePanes[i],
              VisualizerPrefs.modularPaneTypes,
              (v) {
                final next = List<String>.of(activePanes);
                next[i] = v;
                _prefs.update(() => _prefs.vizMeterBarPanes = next);
              },
              setPanel,
            ),
          if (_prefs.vizMeterBarPanes != null) ...[
            const SizedBox(height: 6),
            Button(
              onPressed: () {
                _prefs.update(() => _prefs.vizMeterBarPanes = null);
                setPanel(() {});
              },
              child: Text(
                'Reset to ${activePreset.name}',
                style: const TextStyle(fontSize: 10.5),
              ),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            'Tip: Right-click any pane inside the Meter Bar to swap visualizers instantly.',
            style: TextStyle(fontSize: 10, color: AppColors.disabledText),
          ),
        ];

      case 6: // Oscilloscope
      default:
        return [
          _dropdownRow(
            'Trace Style',
            _prefs.vizOscStyle,
            VisualizerPrefs.oscStyles,
            (v) => _prefs.update(() => _prefs.vizOscStyle = v),
            setPanel,
          ),
          _hexColorRow(
            ctx,
            'Trace Color',
            _prefs.vizOscColor,
            (c) => _prefs.update(() => _prefs.vizOscColor = c),
            setPanel,
          ),
          _dropdownRow(
            'Cycle View',
            _prefs.vizOscCycle,
            const ['Multi', 'Single'],
            (v) => _prefs.update(() => _prefs.vizOscCycle = v),
            setPanel,
          ),
          _checkRow(
            'Follow Pitch (Zero-Cross Lock)',
            _prefs.vizOscFollowPitch,
            (v) => _prefs.update(() => _prefs.vizOscFollowPitch = v),
            setPanel,
          ),
        ];
    }
  }

  Widget _resolutionSelectorRow(BuildContext ctx, StateSetter setPanel) {
    final viper = context.read<ViperState>();
    final sr = viper.apoSampleRate > 0 ? viper.apoSampleRate : 48000;
    final bool isHiRes = sr >= 192000;
    final binHz = sr / _prefs.spectrumFftSize;
    const sizes = [1024, 2048, 4096, 8192, 16384, 32768, 65536];
    const labels = ['1K', '2K', '4K', '8K', '16K', '32K', '64K'];

    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 84,
                child: Text(
                  'Resolution',
                  style: TextStyle(fontSize: 10.5, color: AppColors.subtitleText),
                ),
              ),
              Expanded(
                child: Row(
                  children: [
                    for (int i = 0; i < sizes.length; i++) ...[
                      Expanded(
                        child: Builder(
                          builder: (_) {
                            final btnBinHz = sr / sizes[i];
                            final winMs = (sizes[i] * 1000.0) / sr;
                            final isHiResRec = isHiRes && sizes[i] == 32768;
                            final tip = isHiResRec
                                ? 'FFT ${labels[i]} (${sizes[i]} pts) · ${btnBinHz.toStringAsFixed(1)} Hz/bin · ${winMs.toStringAsFixed(1)} ms window\nRecommended for Hi-Res (>= 192 kHz): matches 8K bass clarity at 48 kHz.'
                                : 'FFT ${labels[i]} (${sizes[i]} pts) · ${btnBinHz.toStringAsFixed(1)} Hz/bin · ${winMs.toStringAsFixed(1)} ms window';
                            return StudioPressable(
                              key: ValueKey('fft_res_${labels[i]}'),
                              tooltip: tip,
                              semanticLabel: isHiResRec
                                  ? 'FFT resolution ${labels[i]} (${sizes[i]} points, recommended for Hi-Res)'
                                  : 'FFT resolution ${labels[i]} (${sizes[i]} points)',
                              selected: _prefs.spectrumFftSize == sizes[i],
                              borderRadius: const BorderRadius.all(Radius.circular(3)),
                              onPressed: () {
                                final chosen = sizes[i];
                                if (_prefs.spectrumFftSize == chosen) return;
                                _prefs.update(() => _prefs.spectrumFftSize = chosen);
                                viper.pushParams();
                                if (mounted && _settingsFlyout.isOpen) {
                                  setPanel(() {});
                                }
                              },
                              builder: (_, hovered, _, _) => AnimatedContainer(
                                duration: const Duration(milliseconds: 110),
                                height: 24,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: _prefs.spectrumFftSize == sizes[i]
                                      ? AppColors.accent.withValues(alpha: 0.24)
                                      : (hovered
                                            ? AppColors.surfaceHover
                                            : AppColors.recessedSurface),
                                  borderRadius: BorderRadius.circular(3),
                                  border: Border.all(
                                    color: _prefs.spectrumFftSize == sizes[i]
                                        ? AppColors.accent
                                        : (isHiResRec
                                            ? AppColors.accent.withValues(alpha: 0.45)
                                            : (hovered
                                                  ? AppColors.hairlineHover
                                                  : AppColors.hairline)),
                                    width: 1.0,
                                  ),
                                ),
                                child: Text(
                                  labels[i],
                                  softWrap: false,
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontFamily: 'Consolas',
                                    fontSize: 9.0,
                                    fontWeight: FontWeight.w600,
                                    color: _prefs.spectrumFftSize == sizes[i]
                                        ? AppColors.enabledText
                                        : AppColors.subtitleText,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      if (i < sizes.length - 1) const SizedBox(width: 2.5),
                    ],
                  ],
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 84, top: 3),
            child: Text(
              'FFT ${_prefs.spectrumFftSize} pts  •  ${binHz.toStringAsFixed(1)} Hz/bin @ ${(sr / 1000).toStringAsFixed(1)} kHz${isHiRes ? "  •  HI-RES" : ""}',
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 9.0,
                color: isHiRes ? AppColors.accentText : AppColors.subtitleText,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _dropdownRow(
    String label,
    String current,
    List<String> options,
    ValueChanged<String> onSelected,
    StateSetter setPanel,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: TextStyle(fontSize: 10.5, color: AppColors.subtitleText),
            ),
          ),
          Expanded(
            child: DropDownButton(
              title: Text(
                current,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10.5),
              ),
              items: [
                for (final opt in options)
                  MenuFlyoutItem(
                    text: Text(opt, style: const TextStyle(fontSize: 10.5)),
                    onPressed: () {
                      onSelected(opt);
                      if (mounted && _settingsFlyout.isOpen) {
                        setPanel(() {});
                      }
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _hexColorRow(
    BuildContext ctx,
    String label,
    Color color,
    ValueChanged<Color> onPicked,
    StateSetter setPanel,
  ) {
    final hex = HexColorPickerDialog.colorToHex(color);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: TextStyle(fontSize: 10.5, color: AppColors.subtitleText),
            ),
          ),
          Expanded(
            child: Button(
              onPressed: () {
                HexColorPickerDialog.show(
                  ctx,
                  initialColor: color,
                  title: '$label (HEX Picker)',
                  onSelected: (picked) {
                    onPicked(picked);
                    if (mounted && _settingsFlyout.isOpen) {
                      setPanel(() {});
                    }
                  },
                );
              },
              child: Row(
                children: [
                  Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(3),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.45),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    hex,
                    style: const TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    'Pick HEX',
                    style: TextStyle(
                      fontSize: 10,
                      color: AppColors.subtitleText,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sliderRow(
    String label,
    double value,
    double min,
    double max,
    String readout,
    ValueChanged<double> onChanged,
    StateSetter setPanel,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: TextStyle(fontSize: 10.5, color: AppColors.subtitleText),
            ),
          ),
          Expanded(
            child: StudioSlider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              height: 22.0,
              thumbRadius: 6.0,
              semanticLabel: label,
              onChanged: (v) {
                onChanged(v);
                if (mounted && _settingsFlyout.isOpen) {
                  setPanel(() {});
                }
              },
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 56,
            child: Text(
              readout,
              textAlign: TextAlign.right,
              softWrap: false,
              maxLines: 1,
              overflow: TextOverflow.visible,
              style: const TextStyle(
                fontFamily: 'Consolas',
                fontSize: 10.0,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _checkRow(
    String label,
    bool checked,
    ValueChanged<bool> onChanged,
    StateSetter setPanel,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Checkbox(
            checked: checked,
            onChanged: (v) {
              onChanged(v ?? false);
              if (mounted && _settingsFlyout.isOpen) {
                setPanel(() {});
              }
            },
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontSize: 10.5, color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }
}
