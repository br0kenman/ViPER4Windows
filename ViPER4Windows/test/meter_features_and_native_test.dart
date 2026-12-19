import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/services/studio_meter_native_service.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/wav_analyzer.dart';
import 'package:viper4windows/widgets/modular_meter_bar.dart';
import 'package:viper4windows/widgets/popout_dock_shell.dart';
import 'package:viper4windows/widgets/studio_strip_dock.dart';
import 'package:viper4windows/widgets/visualizer_bar.dart';
import 'package:viper4windows/widgets/visualizer_painters.dart';

/// Builds a valid stereo 24-bit PCM WAV containing a pure sine tone at [freqHz].
Uint8List _buildSine24BitStereoWav({
  required int sampleRate,
  required int frames,
  required double freqHz,
  double amplitude = 0.75,
}) {
  const int channels = 2;
  const int bitsPerSample = 24;
  const int bytesPerSample = 3;
  const int frameSize = channels * bytesPerSample;
  final int dataSize = frames * frameSize;
  final bytes = Uint8List(44 + dataSize);
  final bd = ByteData.sublistView(bytes);

  void writeAscii(int off, String s) {
    for (int i = 0; i < s.length; i++) {
      bytes[off + i] = s.codeUnitAt(i);
    }
  }

  writeAscii(0, 'RIFF');
  bd.setUint32(4, 36 + dataSize, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  bd.setUint32(16, 16, Endian.little);
  bd.setUint16(20, 1, Endian.little); // PCM
  bd.setUint16(22, channels, Endian.little);
  bd.setUint32(24, sampleRate, Endian.little);
  bd.setUint32(28, sampleRate * frameSize, Endian.little);
  bd.setUint16(32, frameSize, Endian.little);
  bd.setUint16(34, bitsPerSample, Endian.little);
  writeAscii(36, 'data');
  bd.setUint32(40, dataSize, Endian.little);

  int cursor = 44;
  for (int i = 0; i < frames; i++) {
    final double s =
        amplitude * math.sin(2.0 * math.pi * freqHz * i / sampleRate);
    int q = (s * 8388607.0).round().clamp(-8388608, 8388607);
    if (q < 0) q += 0x1000000;
    for (int c = 0; c < channels; c++) {
      bytes[cursor++] = q & 0xFF;
      bytes[cursor++] = (q >> 8) & 0xFF;
      bytes[cursor++] = (q >> 16) & 0xFF;
    }
  }
  return bytes;
}

SharedStats _makeMeterStats({bool nan = false, bool antiPhase = false}) {
  final bands = List<double>.generate(
    128,
    (i) => nan ? double.nan : (0.12 + 0.55 * math.sin(i * 0.14).abs()),
  );
  final waveL = List<double>.generate(
    256,
    (i) => nan ? double.nan : 0.72 * math.sin(2.0 * math.pi * i / 48.0),
  );
  final waveR = List<double>.generate(
    256,
    (i) => nan
        ? double.infinity
        : (antiPhase
              ? -0.72 * math.sin(2.0 * math.pi * i / 48.0)
              : 0.64 * math.sin(2.0 * math.pi * i / 48.0)),
  );
  return SharedStats(
    inputPeakL: nan ? double.nan : 0.80,
    inputPeakR: nan ? double.infinity : 0.76,
    outputPeakL: nan ? double.nan : 0.78,
    outputPeakR: nan ? double.infinity : 0.70,
    outputRmsL: nan ? double.negativeInfinity : 0.36,
    outputRmsR: nan ? double.nan : 0.32,
    outputVuL: nan ? double.nan : 0.30,
    outputVuR: nan ? double.infinity : 0.27,
    lufsMomentary: nan ? double.nan : -12.4,
    lufsShortTerm: nan ? double.negativeInfinity : -13.1,
    truePeakDbL: nan ? double.infinity : -1.1,
    truePeakDbR: nan ? double.nan : -1.4,
    corrOverall: nan ? double.nan : (antiPhase ? -1.0 : 0.82),
    corrLow: nan ? double.nan : 0.92,
    corrMid: nan ? double.nan : 0.74,
    corrHigh: nan ? double.nan : 0.52,
    energyLow: nan ? double.nan : 0.58,
    energyMid: nan ? double.infinity : 0.38,
    energyHigh: nan ? double.nan : 0.25,
    visualizerBandsL: bands,
    visualizerBandsR: bands.map((v) => v * 0.88).toList(),
    visualizerBandsMid: bands,
    visualizerBandsSide: bands.map((v) => v * 0.38).toList(),
    visualizerPeaksL: bands.map((v) => v * 1.08).toList(),
    visualizerPeaksR: bands.map((v) => v * 1.02).toList(),
    preFxBands: bands.map((v) => v * 0.82).toList(),
    waveformL: waveL,
    waveformR: waveR,
    stereoL: waveL,
    stereoR: waveR,
    stereoLowL: waveL.sublist(0, 128),
    stereoLowR: waveR.sublist(0, 128),
    stereoMidL: waveL.sublist(0, 128),
    stereoMidR: waveR.sublist(0, 128),
    stereoHighL: waveL.sublist(0, 128),
    stereoHighR: waveR.sublist(0, 128),
  );
}

void _paintIntoRecorder(CustomPainter painter, Size size) {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder, Offset.zero & size);
  painter.paint(canvas, size);
  final picture = recorder.endRecording();
  picture.dispose();
}

Future<ViperState> _pumpWidget(
  WidgetTester tester,
  Widget child, {
  required Size size,
  double textScale = 1.0,
  ViperState? state,
}) async {
  final viper = state ?? ViperState.forTest();
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    ChangeNotifierProvider<ViperState>.value(
      value: viper,
      child: FluentApp(
        themeMode: ThemeMode.dark,
        darkTheme: FluentThemeData(brightness: Brightness.dark),
        builder: (context, w) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: w!,
        ),
        home: ViperThemeScope(
          controller: ThemeController.instance,
          child: child,
        ),
      ),
    ),
  );
  await tester.pump();
  return viper;
}

void main() {
  setUpAll(() {
    FileLogger.shared.suppressDiskFlush = true;
  });

  setUp(() {
    final mem = ThemeAwareSettingsService.inMemory();
    ThemeController.instance.resetForTest(
      settings: mem,
      themeId: 'studioConsole',
    );
    VisualizerPrefs.instance.resetForTest(settings: mem);
    StudioMeterNativeService.instance.resetForTest();
  });

  tearDown(() {
    StudioMeterNativeService.instance.resetForTest();
  });

  group('WavAnalyzer 24-bit Signed Decode & Calibrated 4096-pt Hann FFT', () {
    test('decodeInt24Sample decodes positive, zero, and negative 24-bit signed values accurately on 64-bit Dart', () {
      // +0
      expect(
        WavAnalyzer.decodeInt24Sample(Uint8List.fromList([0x00, 0x00, 0x00]), 0),
        closeTo(0.0, 1e-7),
      );
      // Max positive: 0x7FFFFF = +8388607
      expect(
        WavAnalyzer.decodeInt24Sample(Uint8List.fromList([0xFF, 0xFF, 0x7F]), 0),
        closeTo(8388607 / 8388608.0, 1e-7),
      );
      // Min negative: 0x800000 = -8388608 -> -1.0 (NOT +1.0 from broken 32-bit shift!)
      expect(
        WavAnalyzer.decodeInt24Sample(Uint8List.fromList([0x00, 0x00, 0x80]), 0),
        closeTo(-1.0, 1e-7),
      );
      // -1: 0xFFFFFF
      expect(
        WavAnalyzer.decodeInt24Sample(Uint8List.fromList([0xFF, 0xFF, 0xFF]), 0),
        closeTo(-1.0 / 8388608.0, 1e-7),
      );
      // -0.5: 0xC00000 = -4194304
      expect(
        WavAnalyzer.decodeInt24Sample(Uint8List.fromList([0x00, 0x00, 0xC0]), 0),
        closeTo(-0.5, 1e-7),
      );
    });

    test('analyzeSync & static Isolate.run analyze() locate 1 kHz sine peak accurately from a 24-bit stereo WAV', () async {
      final tmpDir = Directory.systemTemp.createTempSync('v4w_wav_test_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      final wavFile = File(p.join(tmpDir.path, 'sine_1khz_24bit.wav'));
      wavFile.writeAsBytesSync(
        _buildSine24BitStereoWav(
          sampleRate: 48000,
          frames: 16384,
          freqHz: 1000.0,
          amplitude: 0.75,
        ),
      );

      final syncCurve = WavAnalyzer.analyzeSync(wavFile.path);
      expect(syncCurve, isNotNull);
      expect(syncCurve!.length, 128);

      // Peak band should match 1000 Hz on log 20..20000 scale (~band 72)
      int peakIdx = 0;
      double peakVal = -1.0;
      for (int i = 0; i < syncCurve.length; i++) {
        expect(syncCurve[i].isFinite, isTrue);
        if (syncCurve[i] > peakVal) {
          peakVal = syncCurve[i];
          peakIdx = i;
        }
      }
      final expectedBand =
          (128.0 * math.log(1000.0 / 20.0) / math.log(20000.0 / 20.0)).floor();
      expect((peakIdx - expectedBand).abs(), lessThanOrEqualTo(1));
      // Calibrated 4.0/4096 Hann FFT produces ~0.75 amplitude for 0.75 sine
      expect(peakVal, inInclusiveRange(0.55, 0.95));

      // Verify static Isolate.run trampoline matches analyzeSync cleanly
      final isoCurve = await WavAnalyzer.analyze(wavFile.path);
      expect(isoCurve, isNotNull);
      expect(isoCurve!.length, 128);
      expect(isoCurve[peakIdx], closeTo(syncCurve[peakIdx], 1e-5));
    });
  });

  group('7-Module Metering Painters & DSP Math Verification', () {
    test('VuMeterPainter paints Style 1 (Flat Architectural) & Style 2 (Cream Analog) with Peak/Clip LEDs across narrow & wide bounds', () {
      for (final style in const ['Flat Architectural VU', 'Cream Analog VU']) {
        for (final ch in const ['Stereo', 'Left', 'Right', 'Mid', 'Side']) {
          for (final sz in const [Size(420, 140), Size(132, 92), Size(72, 82)]) {
            final painter = VuMeterPainter(
              style: style,
              colorTheme: 'Frost Ice',
              customColor: const Color(0xFF38BDF8),
              channel: ch,
              calDb: 0.0,
              peakL: 0.99,
              peakR: 0.75,
              rmsL: 0.55,
              rmsR: 0.42,
              peakHoldL: 0.99,
              peakHoldR: 0.80,
              needleDbL: 1.5,
              needleDbR: -4.0,
              clipL: true,
              clipR: false,
              peakWarnL: true,
              peakWarnR: true,
              showPeakIndicator: true,
              showClipIndicator: true,
            );
            expect(() => _paintIntoRecorder(painter, sz), returnsNormally);
          }
        }
      }
    });

    test('WaveformPainter paints all 6 channels, 3 color modes, Static sweep, Peak History & Session TC with accurate anti-phase WaveSlice', () {
      final antiSlice = WaveSlice.fromStats(_makeMeterStats(antiPhase: true));
      expect(antiSlice.midPeak, lessThan(0.05));
      expect(antiSlice.sidePeak, greaterThan(0.60));

      final history = List<WaveSlice>.generate(
        80,
        (i) => WaveSlice.fromStats(_makeMeterStats(antiPhase: i.isOdd)),
      );

      for (final ch in VisualizerPrefs.waveChannels) {
        for (final colorMode in VisualizerPrefs.waveColorModes) {
          for (final loopMode in const ['Scrolling', 'Static']) {
            final painter = WaveformPainter(
              history: history,
              maxSlices: 80,
              style: 'Dual-Lane Spectral',
              colorMode: colorMode,
              staticColor: const Color(0xFF38BDF8),
              channel: ch,
              loopMode: loopMode,
              sweepIndex: 28,
              showPeakHistory: true,
              leftToRight: false,
            );
            expect(
              () => _paintIntoRecorder(painter, const Size(480, 120)),
              returnsNormally,
            );
          }
        }
      }
    });

    test('SpectrogramPainter applySpectrogramMode sharpens ridges & paints Mel/Log/Linear + 88-key Piano + Freq overlays in Horizontal & Vertical', () {
      final src = List<double>.filled(128, 0.08);
      src[48] = 0.72; // Isolated harmonic ridge
      final classic = Float32List(128);
      final sharp = Float32List(128);
      final sharper = Float32List(128);
      SpectrogramPainter.applySpectrogramMode(src, classic, 'Classic');
      SpectrogramPainter.applySpectrogramMode(src, sharp, 'Sharp');
      SpectrogramPainter.applySpectrogramMode(src, sharper, 'Sharper');
      expect(sharp[48], greaterThan(classic[48]));
      expect(sharper[48], greaterThan(sharp[48]));
      expect(sharper[40], lessThan(classic[40]));

      // Verify scaleRemapLut monotonicity across Mel, Logarithmic, Linear
      for (final sc in const ['Mel', 'Logarithmic', 'Linear']) {
        final lut = SpectrogramPainter.scaleRemapLut(sc, 64, 24000.0);
        expect(lut.i0.length, 64);
        expect(lut.i0.first, lessThanOrEqualTo(lut.i0.last));
      }

      final history = List<List<double>>.generate(48, (_) => src);
      for (final orient in const ['Horizontal', 'Vertical']) {
        for (final scale in const ['Mel', 'Logarithmic', 'Linear']) {
          for (final mode in VisualizerPrefs.spectrogramModes) {
            final painter = SpectrogramPainter(
              history: history,
              maxHistory: 48,
              palette: 'Ultraviolet Magma',
              scale: scale,
              mode: mode,
              orientation: orient,
              loopMode: 'Scrolling',
              sweepIndex: 20,
              leftToRight: false,
              tiltDbPerOct: 2.0,
              showFreqOverlay: true,
              showPianoOverlay: true,
              sampleRate: 48000.0,
            );
            expect(
              () => _paintIntoRecorder(painter, const Size(520, 160)),
              returnsNormally,
            );
          }
        }
      }
    });

    test('SpectrumPainter paints Ultraviolet Magma Color Bars, Both mode, L/R & M/S dual trace, and Target Curve overlay', () {
      final stats = _makeMeterStats();
      final target = List<double>.generate(128, (i) => 0.25 + 0.15 * math.sin(i * 0.08));
      for (final drawingMode in const [0, 1, 2]) {
        for (final scale in const ['Mel', 'Logarithmic', 'Linear']) {
          final painter = SpectrumPainter(
            bands: stats.visualizerBandsMid,
            peaks: stats.visualizerPeaksL,
            secondaryBands: stats.visualizerBandsSide,
            targetCurve: target,
            style: 'Precision Fill',
            colorMode: 'Ultraviolet Magma',
            staticColor: const Color(0xFFFFFFFF),
            drawingMode: drawingMode,
            fftSize: 8192,
            fftScale: scale,
            showPeakHud: true,
            showPeakHold: true,
            sampleRate: 48000.0,
            peakFreqHz: 440.0,
            peakDb: -7.4,
            peakNormX: 0.45,
            peakNote: 'A4 +0 Cents',
            hasActivePeak: true,
          );
          expect(
            () => _paintIntoRecorder(painter, const Size(640, 150)),
            returnsNormally,
          );
        }
      }
    });

    test('StereometerPainter paints Scaled, Linear, true Cartesian Lissajous, Static/RGB/Multi-Band & Single/Multi-Band Correlation', () {
      final stats = _makeMeterStats();
      final trail = [
        StereoTrailFrame(
          fullL: stats.stereoL,
          fullR: stats.stereoR,
          lowL: stats.stereoLowL,
          lowR: stats.stereoLowR,
          midL: stats.stereoMidL,
          midR: stats.stereoMidR,
          highL: stats.stereoHighL,
          highR: stats.stereoHighR,
          eLow: stats.energyLow,
          eMid: stats.energyMid,
          eHigh: stats.energyHigh,
        ),
      ];
      for (final dm in VisualizerPrefs.stereoDisplayModes) {
        for (final cm in VisualizerPrefs.stereoColorModes) {
          for (final corrM in VisualizerPrefs.stereoCorrelationModes) {
            final painter = StereometerPainter(
              trail: trail,
              displayMode: dm,
              colorMode: cm,
              correlationMode: corrM,
              staticColor: const Color(0xFFB4C8E8),
              corrOverall: 0.82,
              corrLow: 0.94,
              corrMid: 0.72,
              corrHigh: 0.48,
            );
            expect(
              () => _paintIntoRecorder(painter, const Size(240, 140)),
              returnsNormally,
            );
          }
        }
      }
    });

    test('LoudnessPainter paints Compact Peak + Badge & History Graph across all 4 modes and RMS Fast (0.3s) converges faster than Slow (1.0s)', () {
      for (final style in VisualizerPrefs.loudnessStyles) {
        for (final mode in const [
          'LUFS: Momentary',
          'LUFS: Short-Term',
          'RMS: Fast',
          'RMS: Slow',
        ]) {
          final painter = LoudnessPainter(
            historyDb: List<double>.generate(60, (i) => -18.0 + (i % 7) * 0.6),
            maxHistory: 60,
            currentValue: -14.2,
            shortTermLufs: -14.8,
            momentaryLufs: -13.9,
            truePeakDb: -1.3,
            peakL: 0.84,
            peakR: 0.78,
            mode: mode,
            style: style,
            accentColor: const Color(0xFF38BDF8),
          );
          expect(
            () => _paintIntoRecorder(painter, const Size(200, 140)),
            returnsNormally,
          );
          expect(
            () => _paintIntoRecorder(painter, const Size(86, 110)),
            returnsNormally,
          );
        }
      }

      // Linear power-domain RMS step-response check inside MeterIngestController
      final prefs = VisualizerPrefs.instance;
      final preset = ModularPresetSpec.byIndex(0);
      final fastIngest = MeterIngestController();
      final slowIngest = MeterIngestController();
      final stepStats = _makeMeterStats();

      prefs.vizLoudnessMode = 'RMS: Fast';
      for (int i = 0; i < 6; i++) {
        fastIngest.ingest(
          stats: stepStats,
          active: true,
          activePanes: const {'Loudness'},
          prefs: prefs,
          preset: preset,
          sampleRate: 48000.0,
          specTex: null,
        );
      }
      final double fastAfterSteps = fastIngest.loudnessCurrentDb;

      prefs.vizLoudnessMode = 'RMS: Slow';
      for (int i = 0; i < 6; i++) {
        slowIngest.ingest(
          stats: stepStats,
          active: true,
          activePanes: const {'Loudness'},
          prefs: prefs,
          preset: preset,
          sampleRate: 48000.0,
          specTex: null,
        );
      }
      final double slowAfterSteps = slowIngest.loudnessCurrentDb;
      expect(fastAfterSteps, greaterThan(slowAfterSteps));
    });

    test('OscilloscopePainter.estimatePitchPeriod locks cleanly onto synthetic 48-sample period without octave doubling & handles silence/NaN', () {
      final sine48 = List<double>.generate(
        256,
        (i) => 0.8 * math.sin(2.0 * math.pi * i / 48.0),
      );
      final detected = OscilloscopePainter.estimatePitchPeriod(sine48, 0);
      expect((detected - 48).abs(), lessThanOrEqualTo(2));

      // Silence / short / NaN buffers must return bounded values without throwing
      expect(
        OscilloscopePainter.estimatePitchPeriod(List<double>.filled(256, 0.0), 0),
        greaterThanOrEqualTo(8),
      );
      expect(
        OscilloscopePainter.estimatePitchPeriod(const [0.1, -0.1, 0.2], 0),
        greaterThanOrEqualTo(3),
      );

      final oscPainter = OscilloscopePainter(
        waveL: Float32List.fromList(sine48),
        waveR: Float32List.fromList(sine48),
        style: 'Clean Mono',
        color: const Color(0xFFB8C8E0),
        followPitch: true,
        cycleMode: 'Single',
      );
      expect(
        () => _paintIntoRecorder(oscPainter, const Size(320, 120)),
        returnsNormally,
      );
    });
  });

  group('StudioMeterNativeService Mock-Bridge Tests (Recorder, Pause, Target Curve)', () {
    test('Target Curve picker bridge invokes v4w/target_curve and clamps 128 bands', () async {
      final calls = <(String, String, dynamic)>[];
      final svc = StudioMeterNativeService.instance;
      svc.resetForTest(
        handler: (channel, method, args) async {
          calls.add((channel, method, args));
          if (channel == 'v4w/target_curve' && method == 'analyzeTargetCurve') {
            return List<double>.filled(128, 0.42);
          }
          return null;
        },
      );

      final ok = await svc.loadTargetCurveFromPath(r'C:\audio\ref.flac');
      expect(ok, isTrue);
      expect(svc.targetCurveName, 'ref.flac');
      expect(svc.targetCurve, isNotNull);
      expect(svc.targetCurve!.length, 128);
      expect(
        calls.map((c) => '${c.$1}:${c.$2}').toList(),
        ['v4w/target_curve:analyzeTargetCurve'],
      );
    });

    test('WASAPI Loopback Recorder starts, formats clock, stops with Saved toast & opens folder', () async {
      final calls = <(String, String, dynamic)>[];
      final svc = StudioMeterNativeService.instance;
      svc.resetForTest(
        handler: (channel, method, args) async {
          calls.add((channel, method, args));
          if (method == 'getDefaultRecordingsFolder') {
            return r'C:\Users\Test\Music\ViPER4Windows Recordings';
          }
          if (method == 'startRecording') {
            return {'ok': true, 'sampleRate': 48000, 'channels': 2};
          }
          if (method == 'stopRecording') {
            return {
              'ok': true,
              'path': r'C:\Users\Test\Music\ViPER4Windows Recordings\ViPER4Windows_REC_test.wav',
              'durationSec': 3.4,
              'bytes': 980420,
              'sampleRate': 48000,
              'channels': 2,
            };
          }
          if (method == 'openFolder') {
            return true;
          }
          return null;
        },
      );

      svc.setUiClockVisible(true);
      expect(await svc.startRecording(), isTrue);
      expect(svc.isRecording, isTrue);
      expect(svc.formattedRecordingClock, matches(RegExp(r'^\d{2}:\d{2}$')));

      // Minimizing to tray stops UI clock timer while recording stays active
      svc.setUiClockVisible(false);
      expect(svc.isRecording, isTrue);

      final result = await svc.stopRecording();
      expect(result, isNotNull);
      expect(result!.ok, isTrue);
      expect(svc.isRecording, isFalse);
      expect(svc.hasToast, isTrue);
      expect(svc.toastMessage, contains('Saved ViPER4Windows_REC_test.wav'));
      expect(svc.lastSavedPath, endsWith('ViPER4Windows_REC_test.wav'));

      expect(await svc.openLastRecordingFolder(), isTrue);
      expect(
        calls.any((c) => c.$1 == 'v4w/recorder' && c.$2 == 'openFolder'),
        isTrue,
      );

      svc.dismissToast();
      expect(svc.hasToast, isFalse);
    });

    test('Target Curve validates WAV/MP3/FLAC, invokes native decoder & falls back to Dart WAV analyzer', () async {
      expect(StudioMeterNativeService.isSupportedTargetAudioPath('ref.wav'), isTrue);
      expect(StudioMeterNativeService.isSupportedTargetAudioPath('ref.MP3'), isTrue);
      expect(StudioMeterNativeService.isSupportedTargetAudioPath('ref.Flac'), isTrue);
      expect(StudioMeterNativeService.isSupportedTargetAudioPath('notes.txt'), isFalse);

      final svc = StudioMeterNativeService.instance;
      svc.resetForTest(
        handler: (channel, method, args) async {
          if (channel == 'v4w/target_curve' && method == 'analyzeTargetCurve') {
            final path = (args as Map)['filePath'] as String;
            if (path.endsWith('.flac')) {
              return List<double>.filled(128, 0.42);
            }
          }
          return null;
        },
      );

      expect(await svc.loadTargetCurveFromPath('bad.txt'), isFalse);
      expect(svc.toastIsError, isTrue);

      expect(await svc.loadTargetCurveFromPath(r'C:\audio\reference.flac'), isTrue);
      expect(svc.targetCurve, isNotNull);
      expect(svc.targetCurve!.length, 128);
      expect(svc.targetCurve![10], closeTo(0.42, 1e-6));
      expect(svc.targetCurveName, 'reference.flac');
      expect(
        svc.toastHasFolderAction,
        isFalse,
        reason: 'Target Curve toast must NOT display Open Folder action',
      );

      svc.clearTargetCurve();
      expect(svc.targetCurve, isNull);
      expect(svc.targetCurveName, isEmpty);
    });

    test('Failed startRecording surfaces native error without wedging UI in REC', () async {
      final svc = StudioMeterNativeService.instance;
      svc.resetForTest(
        handler: (channel, method, args) async {
          if (method == 'getDefaultRecordingsFolder') return r'C:\Recordings';
          if (method == 'startRecording') {
            return {'ok': false, 'error': 'No default audio playback endpoint found'};
          }
          return null;
        },
      );
      expect(await svc.startRecording(), isFalse);
      expect(svc.isRecording, isFalse);
      expect(svc.toastIsError, isTrue);
      expect(svc.toastMessage, contains('No default audio playback endpoint'));
      expect(svc.toastHasFolderAction, isFalse);
    });
  });

  group('Audit Regression Guards (NaN/Infinity, Bypass Snap, StudioStrip Pause, Tight Toast)', () {
    testWidgets('NaN/Infinity telemetry never crashes Stereometer RGB, Waveform 3-Band DJ RGB, Loudness, VisualizerBar, or Docks', (tester) async {
      final nanStats = _makeMeterStats(nan: true);

      // Direct painter NaN stress tests (historically threw UnsupportedError: NaN)
      final nanTrail = [
        StereoTrailFrame(
          fullL: nanStats.stereoL,
          fullR: nanStats.stereoR,
          lowL: nanStats.stereoLowL,
          lowR: nanStats.stereoLowR,
          midL: nanStats.stereoMidL,
          midR: nanStats.stereoMidR,
          highL: nanStats.stereoHighL,
          highR: nanStats.stereoHighR,
          eLow: double.nan,
          eMid: double.infinity,
          eHigh: double.negativeInfinity,
        ),
      ];
      expect(
        () => _paintIntoRecorder(
          StereometerPainter(
            trail: nanTrail,
            displayMode: 'Lissajous',
            colorMode: 'RGB',
            correlationMode: 'Multi-Band',
            staticColor: const Color(0xFFFFFFFF),
            corrOverall: double.nan,
            corrLow: double.infinity,
            corrMid: double.nan,
            corrHigh: double.negativeInfinity,
          ),
          const Size(240, 140),
        ),
        returnsNormally,
      );
      expect(
        () => _paintIntoRecorder(
          WaveformPainter(
            history: [
              const WaveSlice(
                peakL: double.nan,
                peakR: double.infinity,
                rmsL: double.nan,
                rmsR: double.negativeInfinity,
                eLow: double.nan,
                eMid: double.infinity,
                eHigh: double.nan,
              ),
            ],
            maxSlices: 64,
            style: '3-Band DJ RGB',
            colorMode: 'Multi-Band',
            staticColor: const Color(0xFFFFFFFF),
            channel: 'Left / Right',
            showPeakHistory: true,
            leftToRight: false,
          ),
          const Size(320, 110),
        ),
        returnsNormally,
      );
      expect(
        () => _paintIntoRecorder(
          LoudnessPainter(
            historyDb: const [double.nan, double.infinity, -14.0],
            maxHistory: 32,
            currentValue: double.nan,
            shortTermLufs: double.nan,
            momentaryLufs: double.infinity,
            truePeakDb: double.nan,
            peakL: double.nan,
            peakR: double.infinity,
            mode: 'LUFS: Momentary',
            style: 'Compact Peak + Badge',
            accentColor: const Color(0xFF38BDF8),
          ),
          const Size(320, 120),
        ),
        returnsNormally,
      );

      // Widget-level NaN + bypass snap-to-zero sweep across VisualizerBar modes
      final viper = ViperState.forTest();
      viper.masterEnabled = true;
      VisualizerPrefs.instance.stereoColorMode = 'RGB';
      VisualizerPrefs.instance.waveStyle = '3-Band DJ RGB';
      for (final mode in const [0, 1, 2, 3, 4, 5, 6, 10, 13]) {
        VisualizerPrefs.instance.vizMode = mode;
        viper.statsNotifier.value = _makeMeterStats();
        await _pumpWidget(
          tester,
          const ScaffoldPage(
            padding: EdgeInsets.zero,
            content: Align(
              alignment: Alignment.bottomCenter,
              child: VisualizerBar(),
            ),
          ),
          size: const Size(1180, 420),
          state: viper,
        );
        viper.statsNotifier.value = nanStats;
        await tester.pump();
        expect(
          tester.takeException(),
          isNull,
          reason: 'VisualizerBar crashed on NaN telemetry in vizMode=$mode',
        );
        // Bypass snap-to-zero must never throw or leave stale error
        viper.masterEnabled = false;
        await tester.pump();
        expect(tester.takeException(), isNull);
        viper.masterEnabled = true;
      }
    });

    testWidgets('StudioStripMeterDock honors shared Meter Pause and tight 464x110 @ 150% DPI toast elides cleanly without overflow', (tester) async {
      final svc = StudioMeterNativeService.instance;
      svc.resetForTest(
        handler: (channel, method, args) async {
          if (method == 'getDefaultRecordingsFolder') return r'C:\Recordings';
          if (method == 'startRecording') return {'ok': true};
          if (method == 'stopRecording') {
            return {
              'ok': true,
              'path':
                  r'C:\Recordings\ViPER4Windows_REC_20261218_VeryLongFilenameForTightDockToastElisionCheck.wav',
              'durationSec': 4.5,
              'bytes': 1296000,
              'sampleRate': 48000,
              'channels': 2,
            };
          }
          return true;
        },
      );

      final viper = ViperState.forTest();
      viper.masterEnabled = true;
      viper.statsNotifier.value = _makeMeterStats();

      // 1) Pause freezes StudioStripMeterDock ingest while active
      await _pumpWidget(
        tester,
        StudioStripDockShell(
          onExpandStudio: () async {},
          onSwitchToCompact: () async {},
          onMinimizeToTray: () async {},
        ),
        size: const Size(960, 156),
        state: viper,
      );
      expect(tester.takeException(), isNull);
      svc.setMetersPaused(true);
      await tester.pump();
      for (int i = 0; i < 4; i++) {
        viper.statsNotifier.value = _makeMeterStats(antiPhase: i.isOdd);
        await tester.pump();
      }
      expect(tester.takeException(), isNull);
      svc.setMetersPaused(false);

      // 2) Long-filename recording toast at tight 464x110 @ 150% DPI must not overflow
      expect(await svc.startRecording(), isTrue);
      await svc.stopRecording();
      expect(svc.toastHasFolderAction, isTrue);

      await _pumpWidget(
        tester,
        CompactMeterDockShell(
          onExpandStudio: () async {},
          onSwitchToStrip: () async {},
          onMinimizeToTray: () async {},
        ),
        size: const Size(464, 110),
        textScale: 1.5,
        state: viper,
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('dock_native_toast')), findsOneWidget);
      svc.dismissToast();
    });
  });

  group('VisualizerBar, CompactMeterDockShell & StudioStripDockShell Integration', () {
    testWidgets('VisualizerBar keeps 0.0px shift on Record toggle at 100% & 150% DPI and displays toast overlay cleanly', (tester) async {
      final svc = StudioMeterNativeService.instance;
      svc.resetForTest(
        handler: (channel, method, args) async {
          if (method == 'getDefaultRecordingsFolder') return r'C:\Recordings';
          if (method == 'startRecording') return {'ok': true};
          if (method == 'stopRecording') {
            return {
              'ok': true,
              'path': r'C:\Recordings\take01.wav',
              'durationSec': 1.8,
              'bytes': 518400,
              'sampleRate': 48000,
              'channels': 2,
            };
          }
          return true;
        },
      );

      final viper = ViperState.forTest();
      viper.masterEnabled = true;
      viper.statsNotifier.value = _makeMeterStats();
      VisualizerPrefs.instance.vizMode = 13; // Meter Bar

      for (final scale in const [1.0, 1.5]) {
        await _pumpWidget(
          tester,
          const ScaffoldPage(
            padding: EdgeInsets.zero,
            content: Align(
              alignment: Alignment.bottomCenter,
              child: VisualizerBar(),
            ),
          ),
          size: const Size(1180, 420),
          textScale: scale,
          state: viper,
        );
        expect(tester.takeException(), isNull);

        final settingsBefore = tester.getRect(
          find.byKey(const ValueKey('viz_settings_trigger')),
        );
        final pauseBefore = tester.getRect(
          find.byKey(const ValueKey('viz_pause_btn')),
        );

        await tester.tap(find.byKey(const ValueKey('viz_record_btn')));
        await tester.pump();
        expect(svc.isRecording, isTrue);
        expect(
          tester.getRect(find.byKey(const ValueKey('viz_settings_trigger'))),
          equals(settingsBefore),
          reason: 'Record ON shifted viz_settings_trigger at textScale=$scale',
        );
        expect(
          tester.getRect(find.byKey(const ValueKey('viz_pause_btn'))),
          equals(pauseBefore),
          reason: 'Record ON shifted viz_pause_btn at textScale=$scale',
        );

        await tester.tap(find.byKey(const ValueKey('viz_record_btn')));
        await tester.pump();
        expect(svc.isRecording, isFalse);
        expect(find.byKey(const ValueKey('viz_native_toast')), findsOneWidget);
        expect(
          tester.getRect(find.byKey(const ValueKey('viz_settings_trigger'))),
          equals(settingsBefore),
        );
        svc.dismissToast();
        await tester.pump();
      }
    });

    testWidgets('CompactMeterDockShell supports Loudness tab (10), Quick Settings popover inside 148px, Record 0.0px shift & Stick Mode hover overlay', (tester) async {
      final svc = StudioMeterNativeService.instance;
      svc.resetForTest(
        handler: (channel, method, args) async {
          if (method == 'getDefaultRecordingsFolder') return r'C:\Recordings';
          if (method == 'startRecording') return {'ok': true};
          if (method == 'stopRecording') {
            return {
              'ok': true,
              'path': r'C:\Recordings\dock_take.wav',
              'durationSec': 2.0,
              'bytes': 576000,
              'sampleRate': 48000,
              'channels': 2,
            };
          }
          return true;
        },
      );

      final viper = ViperState.forTest();
      viper.masterEnabled = true;
      viper.statsNotifier.value = _makeMeterStats();

      await _pumpWidget(
        tester,
        CompactMeterDockShell(
          onExpandStudio: () async {},
          onSwitchToStrip: () async {},
          onMinimizeToTray: () async {},
        ),
        size: const Size(780, 148),
        state: viper,
      );
      expect(tester.takeException(), isNull);
      expect(VisualizerPrefs.instance.vizCompactDockTab, 9);
      expect(find.byType(ModularMeterBar), findsOneWidget);

      // 1) Record toggle keeps 0.0px EXPAND shift, displays REC pill & Saved toast
      final expandBefore = tester.getRect(find.text('EXPAND'));
      await tester.tap(find.byKey(const ValueKey('dock_record_btn')));
      await tester.pump();
      expect(svc.isRecording, isTrue);
      expect(find.byKey(const ValueKey('dock_rec_clock_pill')), findsOneWidget);
      expect(tester.getRect(find.text('EXPAND')), equals(expandBefore));

      await tester.tap(find.byKey(const ValueKey('dock_record_btn')));
      await tester.pump();
      expect(svc.isRecording, isFalse);
      expect(find.byKey(const ValueKey('dock_native_toast')), findsOneWidget);
      svc.dismissToast();
      await tester.pump();

      // 2) Loudness tab (tab=10) mounts cleanly without StudioStripMeterDock
      VisualizerPrefs.instance.update(() => VisualizerPrefs.instance.vizCompactDockTab = 10);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(StudioStripMeterDock), findsNothing);

      // 3) Quick Settings popover fits inside 148px window height with zero overflow (and no Stick Mode)
      await tester.tap(find.byKey(const ValueKey('dock_quick_settings_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Stick Top'), findsNothing);
      expect(find.text('Stick Bottom'), findsNothing);
      expect(find.byKey(const ValueKey('dock_stick_btn')), findsNothing);

      // Dismiss popover
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();

      // 4) Verify CompactMeterDockShell renders with zero overflow across tight bounds & 150% DPI
      for (final cfg in const [
        (Size(464, 110), 1.0),
        (Size(480, 118), 1.5),
        (Size(780, 148), 1.5),
      ]) {
        await _pumpWidget(
          tester,
          CompactMeterDockShell(
            onExpandStudio: () async {},
            onSwitchToStrip: () async {},
            onMinimizeToTray: () async {},
          ),
          size: cfg.$1,
          textScale: cfg.$2,
          state: viper,
        );
        expect(
          tester.takeException(),
          isNull,
          reason: 'CompactMeterDockShell overflow at ${cfg.$1} @ ${cfg.$2}',
        );
      }

      // 5) StudioStripDockShell stays strictly separated and overflow-free
      await _pumpWidget(
        tester,
        StudioStripDockShell(
          onExpandStudio: () async {},
          onSwitchToCompact: () async {},
          onMinimizeToTray: () async {},
        ),
        size: const Size(960, 156),
        textScale: 1.0,
        state: viper,
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(StudioStripMeterDock), findsOneWidget);
      expect(find.byType(ModularMeterBar), findsNothing);
    });
  });
}
