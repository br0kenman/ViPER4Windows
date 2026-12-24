import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/device_detection_service.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/services/studio_meter_native_service.dart';
import 'package:viper4windows/services/win32_monitor_service.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/meter_hover_overlay.dart';
import 'package:viper4windows/widgets/modular_meter_bar.dart';
import 'package:viper4windows/widgets/popout_dock_shell.dart';
import 'package:viper4windows/widgets/studio_header.dart';
import 'package:viper4windows/widgets/studio_slider.dart';
import 'package:viper4windows/widgets/visualizer_bar.dart';
import 'package:viper4windows/widgets/visualizer_painters.dart';
import 'package:viper4windows/widgets/wired_status_card.dart';

SharedStats _makeStats({
  double peak = 0.72,
  double rms = 0.35,
  double measuredFps = 192000.0,
  int blockFrames = 1920,
  bool nan = false,
}) {
  final bands = List<double>.generate(
    128,
    (i) => nan ? double.nan : (0.12 + 0.45 * math.sin(i * 0.12).abs()),
  );
  final waveL = List<double>.generate(
    256,
    (i) => nan ? double.nan : peak * math.sin(i * 0.14),
  );
  final waveR = List<double>.generate(
    256,
    (i) => nan ? double.infinity : peak * 0.85 * math.cos(i * 0.14),
  );
  return SharedStats(
    inputPeakL: nan ? double.nan : peak,
    inputPeakR: nan ? double.infinity : peak * 0.95,
    outputPeakL: nan ? double.nan : peak,
    outputPeakR: nan ? double.nan : peak * 0.92,
    outputRmsL: nan ? double.nan : rms,
    outputRmsR: nan ? double.nan : rms * 0.95,
    outputVuL: nan ? double.nan : rms,
    outputVuR: nan ? double.nan : rms * 0.95,
    lufsMomentary: nan ? double.nan : -14.0,
    lufsShortTerm: nan ? double.nan : -13.6,
    truePeakDbL: -1.4,
    truePeakDbR: -1.8,
    corrOverall: nan ? double.nan : 0.72,
    corrLow: nan ? double.nan : 0.88,
    corrMid: nan ? double.nan : 0.70,
    corrHigh: nan ? double.nan : 0.55,
    energyLow: nan ? double.nan : 0.52,
    energyMid: nan ? double.nan : 0.38,
    energyHigh: nan ? double.nan : 0.25,
    visualizerBandsL: bands,
    visualizerBandsR: bands,
    visualizerBandsMid: bands,
    visualizerBandsSide: bands.map((v) => v * 0.45).toList(),
    visualizerPeaksL: bands.map((v) => v * 1.1).toList(),
    visualizerPeaksR: bands.map((v) => v * 1.05).toList(),
    preFxBands: bands.map((v) => v * 0.9).toList(),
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
    streamSampleRate: 192000,
    streamChannels: 2,
    blockFrames: blockFrames,
    cpuMicroseconds: 420,
    streamFlags: 0x1C5, // ACTIVE | FLOAT32_MIX | FLOAT64_DSP | AVX2+FMA | STD_BUFFER
    measuredFramesPerSec: measuredFps,
  );
}

Future<void> _pumpTestWidget(
  WidgetTester tester,
  Widget child, {
  required ViperState state,
  required Size size,
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    ChangeNotifierProvider<ViperState>.value(
      value: state,
      child: ViperThemeScope(
        controller: ThemeController.instance,
        child: FluentApp(
          themeMode: ThemeMode.dark,
          darkTheme: FluentThemeData(brightness: Brightness.dark),
          localizationsDelegates: S.localizationsDelegates,
          supportedLocales: S.supportedLocales,
          builder: (context, w) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
            ),
            child: w!,
          ),
          home: ScaffoldPage(content: child),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  setUpAll(() {
    FileLogger.shared.suppressDiskFlush = true;
  });

  setUp(() {
    final mem = ThemeAwareSettingsService.inMemory();
    ThemeController.instance.resetForTest(settings: mem, themeId: 'studioConsole');
    VisualizerPrefs.instance.resetForTest(settings: mem);
  });

  group('v2.1.3 Header 192k Dedup & Active Audio Pipeline Live Telemetry', () {
    testWidgets(
      'StudioHeader hides 192k on ViPER pill when AudioPipelineHeaderBadge is visible (>=1220px) and shows fallback at 1050px',
      (tester) async {
        const dev = WiredDeviceInfo(
          id: 'usb-dac',
          name: 'Studio USB DAC',
          enumerator: 'USB',
          sampleRate: 192000,
          channels: 2,
          containerBits: 32,
          validBits: 24,
          isFloat: false,
        );
        final state = ViperState.forTest(
          wiredDeviceInfo: dev,
          apoSampleRate: 192000,
          apoVersion: '2.1.3(261228)',
        );
        state.statsNotifier.value = _makeStats();
        addTearDown(state.dispose);

        // Wide layout (>= 1220px): Pipeline badge visible -> no duplicate 192k on ViPER pill
        await _pumpTestWidget(
          tester,
          StudioHeader(
            sidebarCollapsed: false,
            onToggleSidebar: () {},
            meterBridgeVisible: true,
            onToggleMeterBridge: () {},
            onOpenPresets: () {},
            onOpenDriver: () {},
          ),
          state: state,
          size: const Size(1400, 120),
        );
        expect(find.byKey(const ValueKey('header_pipeline_badge')), findsOneWidget);
        expect(find.byKey(const ValueKey('header_driver_sr_fallback')), findsNothing);
        expect(find.textContaining('192k'), findsOneWidget);

        // Medium layout (1050px, 960..1219): Pipeline badge hidden -> compact fallback shows 192k once
        await _pumpTestWidget(
          tester,
          StudioHeader(
            sidebarCollapsed: false,
            onToggleSidebar: () {},
            meterBridgeVisible: true,
            onToggleMeterBridge: () {},
            onOpenPresets: () {},
            onOpenDriver: () {},
          ),
          state: state,
          size: const Size(1050, 120),
        );
        expect(find.byKey(const ValueKey('header_pipeline_badge')), findsNothing);
        expect(find.byKey(const ValueKey('header_driver_sr_fallback')), findsOneWidget);
        expect(find.text('192k'), findsOneWidget);
      },
    );

    for (final scale in const [1.0, 1.25, 1.5]) {
      testWidgets(
        'AudioPipelineCard renders Live Output Peak & APO Callback Rate with 0.0px shift at ${(scale * 100).round()}% DPI',
        (tester) async {
          const dev = WiredDeviceInfo(
            id: 'usb-dac',
            name: 'Studio USB DAC',
            enumerator: 'USB',
            sampleRate: 192000,
            channels: 2,
            containerBits: 32,
            validBits: 24,
            isFloat: false,
          );
          final state = ViperState.forTest(
            wiredDeviceInfo: dev,
            apoSampleRate: 192000,
          );
          addTearDown(state.dispose);

          state.statsNotifier.value = SharedStats(
            streamSampleRate: 192000,
            streamFlags: 0x00,
          );

          await _pumpTestWidget(
            tester,
            SingleChildScrollView(
              child: SizedBox(
                width: 900,
                child: AudioPipelineCard(deviceInfoOverride: dev),
              ),
            ),
            state: state,
            size: const Size(1100, 600),
            textScale: scale,
          );

          final cardFinder = find.byKey(const ValueKey('audio_pipeline_card'));
          final idleSize = tester.getSize(cardFinder);
          expect(
            tester.widget<Text>(find.byKey(const ValueKey('pipeline_live_peak_value'))).data,
            '-∞ dBFS',
          );
          expect(
            tester.widget<Text>(find.byKey(const ValueKey('pipeline_callback_rate_value'))).data,
            'Idle',
          );

          // Transition to active streaming with real measured FPS and output peak
          state.statsNotifier.value = _makeStats(
            peak: 0.75,
            measuredFps: 192000.0,
            blockFrames: 1920,
          );
          await tester.pump();

          expect(
            tester.widget<Text>(find.byKey(const ValueKey('pipeline_live_peak_value'))).data,
            '-2.5 dBFS',
          );
          expect(
            tester.widget<Text>(find.byKey(const ValueKey('pipeline_callback_rate_value'))).data,
            '100.0 Hz (192.0k fr/s)',
          );
          expect(tester.getSize(cardFinder), equals(idleSize));
        },
      );
    }
  });

  group('v2.1.3 14 Scientific Color Maps, AES-17 RMS+3, Hover Crosshairs & Persistence', () {
    test('All 14 Color Maps produce valid 256-color & 1024-byte RGBA LUTs and in-place palette re-colorize preserves history', () {
      expect(VisualizerPrefs.spectrogramPalettes.length, 14);
      for (final pal in VisualizerPrefs.spectrogramPalettes) {
        final lut = VizMath.spectrogramColorLut(pal);
        final rgba = VizMath.spectrogramRgbaBytesLut(pal);
        expect(lut.length, 256);
        expect(rgba.length, 1024);
        expect(rgba[3], 255);
      }
      // Canonical Ultraviolet Magma & alias Ultraviolet produce identical endpoints
      expect(
        VizMath.spectrogramColor(1.0, 'Ultraviolet'),
        VizMath.spectrogramColor(1.0, 'Ultraviolet Magma'),
      );

      // In-place re-colorize on SpectrogramTextureController preserves pushedFrames
      final ctrl = SpectrogramTextureController();
      addTearDown(ctrl.dispose);
      ctrl.pushBands(List<double>.filled(128, 0.5));
      ctrl.pushBands(List<double>.filled(128, 0.3));
      expect(ctrl.pushedFrames, 2);
      ctrl.setPalette('Viridis');
      expect(ctrl.pushedFrames, 2);
    });

    test('Slate Mastering disables diagonal slope line by default & MeterIngestController computes AES-17 RMS +3 accurately', () {
      final slate = ModularPresetSpec.byIndex(0);
      expect(slate.spectrumSlopeLine, isFalse);

      final prefs = VisualizerPrefs.instance;
      expect(prefs.spectrumShowSlopeLine, isFalse);
      expect(prefs.spectrumThresholdEnabled, isFalse);

      final ctrlFast = MeterIngestController();
      final ctrlPlus3 = MeterIngestController();
      final s = _makeStats(rms: 0.5);

      prefs.vizLoudnessMode = 'RMS: Fast';
      for (int i = 0; i < 60; i++) {
        ctrlFast.ingest(
          stats: _makeStats(rms: 0.5),
          active: true,
          activePanes: {'Loudness'},
          prefs: prefs,
          preset: slate,
          sampleRate: 48000.0,
          specTex: null,
          nowMsOverride: 10000 + i * 16,
        );
      }

      prefs.vizLoudnessMode = 'RMS +3: Fast';
      for (int i = 0; i < 60; i++) {
        ctrlPlus3.ingest(
          stats: _makeStats(rms: 0.5),
          active: true,
          activePanes: {'Loudness'},
          prefs: prefs,
          preset: slate,
          sampleRate: 48000.0,
          specTex: null,
          nowMsOverride: 10000 + i * 16,
        );
      }
      // AES-17 RMS +3 must read exact +3.0103 dB hotter than raw RMS on identical signal
      expect(
        ctrlPlus3.loudnessCurrentDb - ctrlFast.loudnessCurrentDb,
        closeTo(3.0103, 0.001),
      );
      expect(s.outputRmsL, 0.5);
    });

    test('MeterHoverCrosshairPainter computes exact Waveform dB/s across 0.25x..3.0x speed & Spectrum dB/Hz/Note readouts', () {
      final slices = List<WaveSlice>.generate(
        360,
        (i) => WaveSlice(
          peakL: 0.5,
          peakR: 0.5,
          rmsL: 0.25,
          rmsR: 0.25,
          eLow: 0.3,
          eMid: 0.3,
          eHigh: 0.2,
          timestampMs: 10000 + i * 20, // 20 ms/slice -> 7.2s total ring
        ),
      );
      // At speed 1.0: visibleSlices = 90 (1.8s span) -> midpoint = 0.90s
      final wReadout1x = MeterHoverCrosshairPainter.computeWaveformReadout(
        pos: const Offset(100, 25),
        size: const Size(200, 100),
        history: slices,
        maxSlices: 360,
        speed: 1.0,
        leftToRight: false,
        dualLane: false,
        compact: true,
      );
      expect(wReadout1x.db, closeTo(-6.0, 0.6));
      expect(wReadout1x.elapsedSec, closeTo(0.90, 0.12));
      expect(wReadout1x.symTopY, lessThan(50.0));
      expect(wReadout1x.symBotY, greaterThan(50.0));

      // At speed 0.5: visibleSlices = 180 (3.6s span) -> midpoint = 1.80s (2x slower, no dead zone!)
      final wReadoutHalf = MeterHoverCrosshairPainter.computeWaveformReadout(
        pos: const Offset(100, 25),
        size: const Size(200, 100),
        history: slices,
        maxSlices: 360,
        speed: 0.5,
        leftToRight: false,
        dualLane: false,
        compact: true,
      );
      expect(wReadoutHalf.elapsedSec, closeTo(1.80, 0.15));

      // At speed 2.0: visibleSlices = 45 (0.9s span) -> midpoint = 0.45s (2x faster!)
      final wReadout2x = MeterHoverCrosshairPainter.computeWaveformReadout(
        pos: const Offset(100, 25),
        size: const Size(200, 100),
        history: slices,
        maxSlices: 360,
        speed: 2.0,
        leftToRight: false,
        dualLane: false,
        compact: true,
      );
      expect(wReadout2x.elapsedSec, closeTo(0.45, 0.10));

      final sReadout = MeterHoverCrosshairPainter.computeSpectrumReadout(
        pos: const Offset(200, 50),
        size: const Size(400, 100),
        compact: true,
        fftScale: 'Logarithmic',
        sampleRate: 48000.0,
        fftSize: 4096,
        minDb: -66.0,
        maxDb: 6.0,
      );
      expect(sReadout.db, closeTo(-30.0, 0.5));
      expect(sReadout.freqHz, closeTo(632.0, 20.0));
      expect(sReadout.label, contains('dB |'));
      expect(sReadout.label, contains('Cents'));
    });

    test('Win32MonitorService anchors Top/Bottom within rcWork and expands bottom dock UPWARD without taskbar clip', () {
      const work = Rect.fromLTWH(0, 0, 1920, 1040);
      final topRect = Win32MonitorService.computeEdgePosition(
        workArea: work,
        windowSize: const Size(780, 148),
        bottomEdge: false,
        currentLeft: 200,
      );
      expect(topRect.top, 0.0);
      expect(topRect.left, 200.0);

      final bottomRect = Win32MonitorService.computeEdgePosition(
        workArea: work,
        windowSize: const Size(780, 148),
        bottomEdge: true,
        currentLeft: 1400,
      );
      expect(bottomRect.bottom, 1040.0);
      expect(bottomRect.right, lessThanOrEqualTo(1920.0));

      // Expanding bottom-anchored dock by 290px must push top UPWARD so bottom stays <= 1040
      final expanded = Win32MonitorService.computeDrawerExpandedBounds(
        currentBounds: bottomRect,
        workArea: work,
        drawerExtraHeight: 290.0,
      );
      expect(expanded.height, closeTo(438.0, 0.5));
      expect(expanded.bottom, lessThanOrEqualTo(work.bottom));
      expect(expanded.top, lessThan(bottomRect.top));
    });

    test('All 24 new v2.1.3 VisualizerPrefs keys survive ThemeAwareSettingsService DSP save & reset cleanly', () async {
      final store = ThemeAwareSettingsService.inMemory({'masterEnabled': true});
      final prefs = VisualizerPrefs.instance;
      prefs.resetForTest(settings: store);

      prefs.update(() {
        prefs.vizMeterBarPanes = const [
          'Spectrogram',
          'Waveform',
          'Loudness',
          'Stereometer',
          'VU Needle',
          'Oscilloscope',
          'Spectrum',
        ];
        prefs.vizMeterBarWeights = {'Spectrum': 45.0, 'Waveform': 35.0};
        prefs.vizDisplayTrimDb = -3.5;
        prefs.vizColorMap = 'Viridis';
        prefs.vizSpectrogramFade = 0.5;
        prefs.vizSpectrogramSpeed = 1.75;
        prefs.vizSpectrogramLinkSpeed = false;
        prefs.waveChannel1 = 'Mid';
        prefs.waveChannel2 = 'Side';
        prefs.waveHistoryMode = 'Fast';
        prefs.vizLoudnessMode = 'RMS +3: Slow';
        prefs.stereoDisplayMode = 'Scaled - Bipolar';
        prefs.stereoPointSize = 2.5;
        prefs.stereoNormalize = true;
        prefs.stereoShowGuides = false;
        prefs.vuDialStyle = 'Style 2';
        prefs.vuChannel = 'LRmax';
        prefs.spectrumStyle = 'Both';
        prefs.spectrumTiltDb = 4.5;
        prefs.spectrumRangeDb = 60.0;
        prefs.spectrumCenterDb = -50.0;
        prefs.spectrumHudMode = 'Static';
        prefs.spectrumFreqLinesMode = 'Bright';
        prefs.spectrumThreshFollowsSlope = true;
        prefs.spectrumThresholdEnabled = true;
        prefs.spectrumThresholdDb = -18.0;
        prefs.spectrumShowTargetCurve = false;
        prefs.spectrumTargetTrack = 'Harman 2018';
        prefs.spectrumTargetOffsetDb = 3.0;
        prefs.spectrumTargetSpreadDb = 4.5;
      });

      // DSP save must preserve every single new key
      await store.save({'masterEnabled': false});
      final saved = await store.load();
      expect(saved, isNotNull);

      prefs.resetForTest(settings: store);
      prefs.applyPrefsMap(saved!);

      expect(prefs.vizMeterBarPanes!.length, 7);
      expect(prefs.vizMeterBarWeights['Spectrum'], 45.0);
      expect(prefs.vizDisplayTrimDb, -3.5);
      expect(prefs.vizColorMap, 'Viridis');
      expect(prefs.vizSpectrogramFade, 0.5);
      expect(prefs.vizSpectrogramSpeed, 1.75);
      expect(prefs.vizSpectrogramLinkSpeed, isFalse);
      expect(prefs.waveChannel1, 'Mid');
      expect(prefs.waveChannel2, 'Side');
      expect(prefs.waveHistoryMode, 'Fast');
      expect(prefs.vizLoudnessMode, 'RMS +3: Slow');
      expect(prefs.stereoDisplayMode, 'Scaled - Bipolar');
      expect(prefs.stereoPointSize, 2.5);
      expect(prefs.stereoNormalize, isTrue);
      expect(prefs.stereoShowGuides, isFalse);
      expect(prefs.vuDialStyle, 'Style 2');
      expect(prefs.vuChannel, 'LRmax');
      expect(prefs.spectrumStyle, 'Both');
      expect(prefs.spectrumTiltDb, 4.5);
      expect(prefs.spectrumRangeDb, 60.0);
      expect(prefs.spectrumCenterDb, -50.0);
      expect(prefs.spectrumHudMode, 'Static');
      expect(prefs.spectrumFreqLinesMode, 'Bright');
      expect(prefs.spectrumThreshFollowsSlope, isTrue);
      expect(prefs.spectrumThresholdEnabled, isTrue);
      expect(prefs.spectrumThresholdDb, -18.0);
      expect(prefs.spectrumShowTargetCurve, isFalse);
      expect(prefs.spectrumTargetTrack, 'Harman 2018');
      expect(prefs.spectrumTargetOffsetDb, 3.0);
      expect(prefs.spectrumTargetSpreadDb, 4.5);

      prefs.resetForTest();
      expect(prefs.vizMeterBarWeights, isEmpty);
      expect(prefs.vizDisplayTrimDb, 0.0);
      expect(prefs.spectrumTiltDb, 0.0);
      expect(prefs.spectrumRangeDb, 72.0);
      expect(prefs.spectrumCenterDb, -30.0);
      expect(prefs.spectrumThresholdEnabled, isFalse);
      expect(prefs.vuDialStyle, 'Style 1');
    });
  });

  group('v2.1.3 7-Pane ModularMeterBar, Drag Dividers, Reorder Pills & Settings Drawer Across Hosts', () {
    testWidgets(
      '7 simultaneous modules render cleanly with live & NaN stats, drag resize persists weights, and < ▲ > pills reorder/solo',
      (tester) async {
        final prefs = VisualizerPrefs.instance;
        prefs.vizMeterBarPanes = const [
          'Spectrogram',
          'Waveform',
          'Loudness',
          'Stereometer',
          'VU Needle',
          'Oscilloscope',
          'Spectrum',
        ];
        prefs.spectrumStyle = 'Both';
        prefs.spectrumTiltDb = 3.0;
        prefs.spectrumThresholdEnabled = true;
        prefs.spectrumThreshFollowsSlope = true;
        prefs.spectrumTargetTrack = 'Harman 2018';
        prefs.vuDialStyle = 'Style 2';
        prefs.stereoDisplayMode = 'Scaled - Bipolar';
        prefs.stereoNormalize = true;
        prefs.waveHistoryMode = 'Fast';
        prefs.vizSpectrogramFade = 0.5;
        prefs.vizColorMap = 'Plasma';

        final state = ViperState.forTest();
        state.masterEnabled = true;
        state.statsNotifier.value = _makeStats();
        addTearDown(state.dispose);

        await _pumpTestWidget(
          tester,
          const ModularMeterBar(settingsOpen: true),
          state: state,
          size: const Size(1280, 148),
        );
        expect(tester.takeException(), isNull);
        for (int i = 0; i < 7; i++) {
          expect(find.byKey(ValueKey('modular_pane_$i')), findsOneWidget);
        }

        // Hover over Waveform pane (pane 1) -> zero exceptions
        final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);
        await gesture.moveTo(tester.getCenter(find.byKey(const ValueKey('modular_pane_1'))));
        await tester.pump();
        expect(tester.takeException(), isNull);

        // Drag divider 0 horizontally -> updates vizMeterBarWeights
        final div0 = find.byKey(const ValueKey('modular_divider_0'));
        expect(div0, findsOneWidget);
        await tester.drag(div0, const Offset(40, 0));
        await tester.pump(const Duration(milliseconds: 60));
        expect(prefs.vizMeterBarWeights, isNotEmpty);

        // Click '>' on pane 0 (Spectrogram) -> swaps Spectrogram & Waveform
        await tester.tap(find.byKey(const ValueKey('modular_pane_right_0')));
        await tester.pump();
        expect(prefs.vizMeterBarPanes![0], 'Waveform');
        expect(prefs.vizMeterBarPanes![1], 'Spectrogram');

        // Click '▲' solo on pane 0 -> only pane 0 rendered; click again restores all 7
        await tester.tap(find.byKey(const ValueKey('modular_pane_solo_0')));
        await tester.pump();
        expect(find.byKey(const ValueKey('modular_pane_1')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('modular_pane_solo_0')));
        await tester.pump();
        expect(find.byKey(const ValueKey('modular_pane_6')), findsOneWidget);

        // NaN stats across all 7 modules -> zero exceptions
        state.statsNotifier.value = _makeStats(nan: true);
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Unified VisualizerSettingsDrawer opens and closes cleanly across Studio VisualizerBar, CompactMeterDockShell & StudioStripDockShell at 100% & 150% DPI',
      (tester) async {
        final state = ViperState.forTest();
        state.masterEnabled = true;
        state.statsNotifier.value = _makeStats();
        addTearDown(state.dispose);

        // 1. CompactMeterDockShell Settings Drawer (Meter Bar tab=9) at 100% & 150% DPI
        VisualizerPrefs.instance.vizCompactDockTab = 9;
        for (final scale in const [1.0, 1.5]) {
          await _pumpTestWidget(
            tester,
            CompactMeterDockShell(
              onExpandStudio: () async {},
              onSwitchToStrip: () async {},
              onMinimizeToTray: () async {},
            ),
            state: state,
            size: const Size(860, 420),
            textScale: scale,
          );
          await tester.tap(find.byKey(const ValueKey('dock_quick_settings_btn')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byKey(const ValueKey('visualizer_settings_drawer')), findsOneWidget);
          expect(find.text('Strip Preset'), findsOneWidget);
          expect(find.text('Color Map'), findsOneWidget);
          expect(find.text('Close Settings'), findsOneWidget);

          // Toggle a Color Map directly inside the drawer (scroll into view for 150% DPI)
          final infernoBtn = find.byKey(const ValueKey('drawer_colormap_Inferno'));
          await tester.ensureVisible(infernoBtn);
          await tester.pumpAndSettle();
          await tester.tap(infernoBtn);
          await tester.pump();
          expect(VisualizerPrefs.instance.vizColorMap, 'Inferno');

          // Close drawer via Close Settings
          final closeBtn = find.byKey(const ValueKey('drawer_close_settings_btn'));
          await tester.ensureVisible(closeBtn);
          await tester.pumpAndSettle();
          await tester.tap(closeBtn);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('visualizer_settings_drawer')), findsNothing);
        }

        // 2. StudioStripDockShell Settings Drawer opens cleanly (ZERO dead Color Map / Display Trim controls!)
        await _pumpTestWidget(
          tester,
          StudioStripDockShell(
            onExpandStudio: () async {},
            onSwitchToCompact: () async {},
            onMinimizeToTray: () async {},
          ),
          state: state,
          size: const Size(960, 380),
        );
        await tester.tap(find.byKey(const ValueKey('dock_quick_settings_btn')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('visualizer_settings_drawer')), findsOneWidget);
        expect(find.text('Studio Strip'), findsOneWidget);
        expect(find.text('Color Map'), findsNothing);
        expect(find.text('Display Trim'), findsNothing);
        expect(find.byKey(const ValueKey('strip_drawer_reposition_btn')), findsOneWidget);

        // Open Reposition popover from drawer footer -> Position at Top & Bottom, ZERO Stick Mode
        await tester.tap(find.byKey(const ValueKey('strip_drawer_reposition_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('reposition_top_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('reposition_bottom_btn')), findsOneWidget);
        expect(find.textContaining('Stick'), findsNothing);

        // 3. VisualizerBar (Studio single Spectrum tab=3) opens unified Settings Drawer with 32K key & keyboard StudioSlider
        VisualizerPrefs.instance.vizMode = 3;
        await _pumpTestWidget(
          tester,
          const Align(
            alignment: Alignment.bottomCenter,
            child: VisualizerBar(height: 186),
          ),
          state: state,
          size: const Size(1200, 520),
        );
        await tester.tap(find.byKey(const ValueKey('viz_settings_trigger')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('visualizer_settings_drawer')), findsOneWidget);
        expect(find.byKey(const ValueKey('fft_res_32K')), findsOneWidget);
        // Every drawer slider must be a keyboard-accessible StudioSlider (zero raw Fluent Slider)
        expect(find.byType(StudioSlider), findsWidgets);
        final tiltBefore = VisualizerPrefs.instance.spectrumTiltDb;
        final sliders = find.byType(StudioSlider);
        // Tilt is the 2nd slider in Spectrum Main tab (after Smoothing)
        await tester.tap(sliders.at(1));
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(VisualizerPrefs.instance.spectrumTiltDb, isNot(tiltBefore));
      },
    );
  });

  group('v2.1.3 Dual-Audit Hardening Regressions (Security, Mixed-DPI, Non-Finite, Narrow Hover)', () {
    test('Win32MonitorService mixed-DPI physical-coordinate mapping & stretched dock expand never throw', () {
      // Primary 4K@150% (currentDpr=1.5) -> Secondary 1080p@100% at physical x=[3840..5760]
      final logicalForSetBounds =
          Win32MonitorService.computeCrossMonitorEdgeBoundsLogical(
        targetWorkAreaPhysical: const Rect.fromLTRB(3840, 0, 5760, 1040),
        targetMonitorDpr: 1.0,
        desiredLogicalSize: const Size(780, 148),
        currentWindowDpr: 1.5,
        bottomEdge: false,
      );
      // window_manager multiplies by currentWindowDpr (1.5) -> physical [4410, 0, 5190, 148]
      expect(logicalForSetBounds.left * 1.5, closeTo(4410.0, 0.5));
      expect(logicalForSetBounds.top * 1.5, closeTo(0.0, 0.5));
      expect(logicalForSetBounds.width * 1.5, closeTo(780.0, 0.5));
      expect(logicalForSetBounds.height * 1.5, closeTo(148.0, 0.5));

      // Negative-X left monitor ([-1920, 0, 0, 1040] @ 100%) from 150% primary
      final leftMonBounds =
          Win32MonitorService.computeCrossMonitorEdgeBoundsLogical(
        targetWorkAreaPhysical: const Rect.fromLTRB(-1920, 0, 0, 1040),
        targetMonitorDpr: 1.0,
        desiredLogicalSize: const Size(780, 148),
        currentWindowDpr: 1.5,
        bottomEdge: true,
      );
      expect(leftMonBounds.left * 1.5, closeTo(-1350.0, 0.5));
      expect(leftMonBounds.bottom * 1.5, closeTo(1040.0, 0.5));

      // Stretched/oversized dock taller than workArea.height - 16 must NOT throw clamp ArgumentError
      final stretched = Win32MonitorService.computeDrawerExpandedBounds(
        currentBounds: const Rect.fromLTWH(0, 0, 1920, 1040),
        workArea: const Rect.fromLTWH(0, 0, 1920, 1040),
        drawerExtraHeight: 290.0,
      );
      expect(stretched.height, lessThanOrEqualTo(1040.0));
      expect(stretched.top, greaterThanOrEqualTo(0.0));
    });

    test('StudioMeterNativeService.isSafeRecordingFolderPath blocks UNC, traversal, ADS & OS roots', () {
      expect(
        StudioMeterNativeService.isSafeRecordingFolderPath(
          r'C:\Users\Operator\Music\ViPER4Windows Recordings',
        ),
        isTrue,
      );
      expect(
        StudioMeterNativeService.isSafeRecordingFolderPath(r'\\evil-smb\share'),
        isFalse,
      );
      expect(
        StudioMeterNativeService.isSafeRecordingFolderPath(r'\\.\C:\Temp'),
        isFalse,
      );
      expect(
        StudioMeterNativeService.isSafeRecordingFolderPath(r'C:\Users\..\Windows'),
        isFalse,
      );
      expect(
        StudioMeterNativeService.isSafeRecordingFolderPath(r'C:\Temp\rec:ads'),
        isFalse,
      );
      expect(
        StudioMeterNativeService.isSafeRecordingFolderPath(r'C:\Windows\System32'),
        isFalse,
      );
      expect(
        StudioMeterNativeService.isSafeRecordingFolderPath(r'C:\Program Files\App'),
        isFalse,
      );
      expect(
        StudioMeterNativeService.isSafeRecordingFolderPath('relative/path'),
        isFalse,
      );
    });

    test('applyPrefsMap sanitizes Infinity/NaN, deduplicates pane families, and rejects unsafe recording folder', () {
      final prefs = VisualizerPrefs.instance;
      prefs.resetForTest();
      prefs.applyPrefsMap(<String, dynamic>{
        'vizMode': double.infinity,
        'spectrumTiltDb': double.nan,
        'vizDisplayTrimDb': double.negativeInfinity,
        'vizMeterBarPanes': <dynamic>[
          'Waveform',
          'Dual Waveform',
          'Loudness',
          'Peak + RMS',
          'Spectrum',
          'Spectrum',
          'InvalidPane',
        ],
        'vizRecordingFolder': r'\\attacker\smb',
      });
      expect(prefs.vizMode, 10);
      expect(prefs.spectrumTiltDb, 0.0);
      expect(prefs.vizDisplayTrimDb, 0.0);
      expect(prefs.vizMeterBarPanes, const ['Waveform', 'Loudness', 'Spectrum']);
      expect(prefs.vizRecordingFolder, isNull);
    });

    test('VizMath.builtInTargetCurve memoizes curves and returns null for None / Custom File', () {
      expect(VizMath.builtInTargetCurve('None'), isNull);
      expect(VizMath.builtInTargetCurve('Custom File'), isNull);
      final a = VizMath.builtInTargetCurve('Harman 2018');
      final b = VizMath.builtInTargetCurve('Harman 2018');
      expect(a, isNotNull);
      expect(identical(a, b), isTrue);
    });

    testWidgets(
      'PrecisionFreqAnalysisPainter & DeltaTransferPainter survive narrow hover without clamp crash',
      (tester) async {
        final state = ViperState.forTest();
        state.masterEnabled = true;
        final s = _makeStats();
        state.statsNotifier.value = s;
        addTearDown(state.dispose);

        // 1. Direct narrow-plot hover (110x64) where tooltip width exceeds plot width
        final narrowHover = ValueNotifier<Offset?>(const Offset(55, 32));
        addTearDown(narrowHover.dispose);
        await _pumpTestWidget(
          tester,
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 110,
                height: 64,
                child: CustomPaint(
                  painter: PrecisionFreqAnalysisPainter(
                    liveBands: s.visualizerBandsL,
                    holdSnapshots: List<List<double>?>.filled(8, null),
                    style: 'Lines',
                    scale: 'Logarithmic',
                    sampleRate: 48000.0,
                    hoverPosNotifier: narrowHover,
                    liveColor: const Color(0xFF34D399),
                  ),
                ),
              ),
              SizedBox(
                width: 110,
                height: 64,
                child: CustomPaint(
                  painter: DeltaTransferPainter(
                    preBands: s.preFxBands,
                    postBands: s.visualizerBandsL,
                    sampleRate: 48000.0,
                    hoverPosNotifier: narrowHover,
                  ),
                ),
              ),
            ],
          ),
          state: state,
          size: const Size(240, 200),
        );
        expect(tester.takeException(), isNull);

        // 2. Full VisualizerBar modes 7 & 9 zero-setState pointer hover
        final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await g.addPointer(location: Offset.zero);
        addTearDown(g.removePointer);
        for (final mode in const [7, 9]) {
          VisualizerPrefs.instance.vizMode = mode;
          await _pumpTestWidget(
            tester,
            const SizedBox(
              width: 800,
              height: 186,
              child: VisualizerBar(height: 186),
            ),
            state: state,
            size: const Size(820, 220),
          );
          await g.moveTo(const Offset(360, 110));
          await tester.pump();
          expect(tester.takeException(), isNull);
        }
      },
    );
  });
}
