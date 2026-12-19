import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/modular_meter_bar.dart';
import 'package:viper4windows/widgets/popout_dock_shell.dart';
import 'package:viper4windows/widgets/studio_strip_dock.dart';
import 'package:viper4windows/widgets/visualizer_bar.dart';
import 'package:viper4windows/widgets/visualizer_painters.dart';

SharedStats _makeStats({bool nan = false, bool antiPhase = false}) {
  final bands = List<double>.generate(
    128,
    (i) => nan ? double.nan : (0.14 + 0.52 * math.sin(i * 0.13).abs()),
  );
  final waveL = List<double>.generate(
    256,
    (i) => nan ? double.nan : 0.72 * math.sin(i * 0.16),
  );
  final waveR = List<double>.generate(
    256,
    (i) => nan
        ? double.infinity
        : (antiPhase ? -0.72 * math.sin(i * 0.16) : 0.62 * math.sin(i * 0.16)),
  );
  return SharedStats(
    inputPeakL: nan ? double.nan : 0.78,
    inputPeakR: nan ? double.infinity : 0.74,
    outputPeakL: nan ? double.nan : 0.72,
    outputPeakR: nan ? double.infinity : 0.68,
    outputRmsL: nan ? double.negativeInfinity : 0.34,
    outputRmsR: nan ? double.nan : 0.31,
    outputVuL: nan ? double.nan : 0.28,
    outputVuR: nan ? double.infinity : 0.25,
    lufsMomentary: nan ? double.nan : -11.8,
    lufsShortTerm: nan ? double.negativeInfinity : -11.6,
    truePeakDbL: nan ? double.infinity : -1.2,
    truePeakDbR: nan ? double.nan : -1.4,
    corrOverall: nan ? double.nan : (antiPhase ? -1.0 : 0.75),
    corrLow: nan ? double.nan : 0.90,
    corrMid: nan ? double.nan : 0.72,
    corrHigh: nan ? double.nan : 0.58,
    energyLow: nan ? double.nan : 0.55,
    energyMid: nan ? double.infinity : 0.35,
    energyHigh: nan ? double.nan : 0.24,
    visualizerBandsL: bands,
    visualizerBandsR: bands,
    visualizerBandsMid: bands,
    visualizerBandsSide: bands.map((v) => v * 0.42).toList(),
    visualizerPeaksL: bands.map((v) => v * 1.1).toList(),
    visualizerPeaksR: bands.map((v) => v * 1.05).toList(),
    preFxBands: bands.map((v) => v * 0.85).toList(),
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

Future<ViperState> _pumpMeterWidget(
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
    ThemeController.instance.resetForTest(settings: mem, themeId: 'studioConsole');
    VisualizerPrefs.instance.resetForTest(settings: mem);
  });

  group('VizMath Pitch/Cents, Spectrogram LUTs & Flat VU Geometry', () {
    test('VizMath.freqToPitch, freqToNote(verboseCents) & formatAdaptiveFreq behave accurately', () {
      final a4 = VizMath.freqToPitch(440.0);
      expect(a4, isNotNull);
      expect(a4!.note, 'A');
      expect(a4.octave, 4);
      expect(a4.cents, 0);
      expect(VizMath.freqToNote(440.0), 'A4 ±0¢');
      expect(VizMath.freqToNote(440.0, verboseCents: true), 'A4 0 Cents');

      // Sharp G1 (~50.38 Hz is ~+48 cents above G1 = 49.00 Hz)
      final g1Sharp = VizMath.freqToPitch(50.38);
      expect(g1Sharp, isNotNull);
      expect(g1Sharp!.note, 'G');
      expect(g1Sharp.octave, 1);
      expect(g1Sharp.cents, inInclusiveRange(45, 50));
      expect(VizMath.freqToNote(50.38, verboseCents: true), contains('G1 +'));
      expect(VizMath.freqToNote(50.38, verboseCents: true), endsWith(' Cents'));

      // Non-finite / out-of-range safety
      expect(VizMath.freqToPitch(double.nan), isNull);
      expect(VizMath.freqToPitch(double.infinity), isNull);
      expect(VizMath.freqToPitch(5.0), isNull);
      expect(VizMath.freqToNote(double.nan), '--');

      // Honest adaptive Hz precision based on FFT bin width
      expect(VizMath.formatAdaptiveFreq(50.38, binWidthHz: 1.5), '50.38Hz');
      expect(VizMath.formatAdaptiveFreq(50.38, binWidthHz: 5.0), '50.4Hz');
      expect(VizMath.formatAdaptiveFreq(50.38, binWidthHz: 46.875), '50Hz');
      expect(VizMath.formatAdaptiveFreq(1450.0, binWidthHz: 11.72), '1.45kHz');
    });

    test('Spectrogram 256-entry LUTs cover all palettes including Ultraviolet Magma', () {
      for (final pal in VisualizerPrefs.spectrogramPalettes) {
        final colorLut = VizMath.spectrogramColorLut(pal);
        final rgbaLut = VizMath.spectrogramRgbaBytesLut(pal);
        expect(colorLut.length, 256, reason: 'Color LUT length for $pal');
        expect(rgbaLut.length, 1024, reason: 'RGBA LUT byte length for $pal');
        expect(rgbaLut[3], 255);
        expect(rgbaLut[1023], 255);
      }
      final uv = VizMath.spectrogramColorLut('Ultraviolet Magma');
      expect(uv.first, const Color(0xFF0C061D));
      expect(uv.last, const Color(0xFFFF4518));

      // Non-finite input must never throw across any palette
      for (final pal in VisualizerPrefs.spectrogramPalettes) {
        expect(VizMath.spectrogramColor(double.nan, pal), isA<Color>());
        expect(VizMath.spectrogramColor(double.infinity, pal), isA<Color>());
        expect(VizMath.spectrogramColor(double.negativeInfinity, pal), isA<Color>());
      }
    });

    test('VuMeterPainter.computeFlatVuGeometry keeps needle strictly inside bounds across all aspect ratios', () {
      for (final rect in const [
        Rect.fromLTWH(0, 0, 400, 140),
        Rect.fromLTWH(0, 0, 240, 110),
        Rect.fromLTWH(0, 0, 100, 100),
        Rect.fromLTWH(0, 0, 72, 82),
        Rect.fromLTWH(0, 0, 80, 200),
      ]) {
        final g = VuMeterPainter.computeFlatVuGeometry(rect);
        expect(g.inner.contains(g.pivot), isTrue, reason: 'Pivot outside $rect');
        for (final vuDb in const [-20.0, -10.0, -3.0, 0.0, 3.0, double.nan, double.infinity]) {
          final tip = g.needleTipForDb(vuDb);
          expect(tip.dx.isFinite && tip.dy.isFinite, isTrue);
          expect(
            g.inner.contains(tip),
            isTrue,
            reason: 'Flat VU tip $tip at $vuDb fell outside ${g.inner} for $rect',
          );
        }
      }
    });

    test('SpectrogramTextureController handles pushBands, palette switch, clear & in-flight dispose safely', () {
      int readyCount = 0;
      final ctrl = SpectrogramTextureController(onImageReady: () => readyCount++);
      ctrl.pushBands(List<double>.filled(128, 0.5));
      ctrl.setPalette('Frost Ice');
      ctrl.pushBands(List<double>.filled(128, double.nan));
      ctrl.clear();
      ctrl.pushBands(List<double>.filled(128, 0.25));
      // Dispose immediately while decodeImageFromPixels may still be in-flight
      ctrl.dispose();
      expect(ctrl.isDisposed, isTrue);
      expect(ctrl.image, isNull);
      // Subsequent calls after dispose must be safe no-ops
      ctrl.pushBands(List<double>.filled(128, 0.8));
      ctrl.clear();
      expect(readyCount, greaterThanOrEqualTo(0));
    });

    test('MeterIngestController computes accurate anti-phase Mid/Side without false Mid inflation & snaps to zero on bypass', () {
      final ctrl = MeterIngestController();
      final prefs = VisualizerPrefs.instance;
      final preset = ModularPresetSpec.byIndex(2); // Midnight Quad

      // Pure anti-phase signal (L=+0.72 sin, R=-0.72 sin, corr=-1.0): Mid MUST stay ~0.0, Side ~0.72!
      ctrl.ingest(
        stats: _makeStats(antiPhase: true),
        active: true,
        activePanes: {'Dual Waveform', 'Spectrum'},
        prefs: prefs,
        preset: preset,
        sampleRate: 48000.0,
        specTex: null,
      );
      expect(ctrl.waveHistory.length, 1);
      expect(ctrl.waveHistory.last.midPeak, lessThan(0.05));
      expect(ctrl.waveHistory.last.sidePeak, greaterThan(0.65));

      // Bypass snaps all buffers cleanly to zero
      ctrl.ingest(
        stats: _makeStats(antiPhase: false),
        active: false,
        activePanes: {'Dual Waveform', 'Spectrum'},
        prefs: prefs,
        preset: preset,
        sampleRate: 48000.0,
        specTex: null,
      );
      expect(ctrl.waveHistory, isEmpty);
      expect(ctrl.hasActivePeak, isFalse);
      expect(ctrl.smoothBands.every((v) => v == 0.0), isTrue);
    });
  });

  group('Persistence Round-Trip & ThemeAwareSettingsService Preservation', () {
    test('vizMode=13, vizCompactDockTab=9, vizMeterBarPreset, vizMeterBarPanes & new styles survive DSP save', () async {
      final store = ThemeAwareSettingsService.inMemory({'masterEnabled': true});
      final prefs = VisualizerPrefs.instance;
      prefs.resetForTest(settings: store);

      prefs.update(() {
        prefs.vizMode = 13;
        prefs.vizCompactDockTab = 9;
        prefs.vizMeterBarPreset = 3;
        prefs.vizMeterBarPanes = const ['Waveform', 'Spectrum', 'Peak + RMS'];
        prefs.spectrumColorMode = 'Ocean Ice';
        prefs.vizSpectrogramPalette = 'Ultraviolet Magma';
        prefs.vuStyle = 'Flat Architectural VU';
        prefs.waveStyle = 'Dual-Lane Spectral';
        prefs.vizOscStyle = 'Clean Mono';
        prefs.spectrumShowSlopeLine = true;
        prefs.spectrumInlineHud = true;
      });

      // Simulate DSP save rewriting settings.json
      await store.save({'masterEnabled': false});
      final reloaded = await store.load();
      expect(reloaded?['vizMode'], 13);
      expect(reloaded?['vizCompactDockTab'], 9);
      expect(reloaded?['vizMeterBarPreset'], 3);
      expect(reloaded?['vizMeterBarPanes'], ['Waveform', 'Spectrum', 'Peak + RMS']);
      expect(reloaded?['spectrumColorMode'], 'Ocean Ice');
      expect(reloaded?['vizSpectrogramPalette'], 'Ultraviolet Magma');
      expect(reloaded?['vuStyle'], 'Flat Architectural VU');
      expect(reloaded?['waveStyle'], 'Dual-Lane Spectral');
      expect(reloaded?['vizOscStyle'], 'Clean Mono');
      expect(reloaded?['spectrumShowSlopeLine'], isTrue);
      expect(reloaded?['spectrumInlineHud'], isTrue);

      // Re-hydrate into clean singleton: Ocean Ice & Ultraviolet Magma must NOT be clobbered by suffix migration!
      prefs.resetForTest(settings: store);
      prefs.applyPrefsMap(reloaded!);
      expect(prefs.vizMode, 13);
      expect(prefs.vizCompactDockTab, 9);
      expect(prefs.vizMeterBarPreset, 3);
      expect(prefs.vizMeterBarPanes, ['Waveform', 'Spectrum', 'Peak + RMS']);
      expect(prefs.spectrumColorMode, 'Ocean Ice');
      expect(prefs.vizSpectrogramPalette, 'Ultraviolet Magma');
      expect(prefs.vuStyle, 'Flat Architectural VU');
      expect(prefs.waveStyle, 'Dual-Lane Spectral');
      expect(prefs.vizOscStyle, 'Clean Mono');
      expect(prefs.spectrumShowSlopeLine, isTrue);
      expect(prefs.spectrumInlineHud, isTrue);

      // resetForTest must restore every new field to clean default
      prefs.resetForTest();
      expect(prefs.vizMode, 10);
      expect(prefs.vizCompactDockTab, 9);
      expect(prefs.vizMeterBarPreset, 0);
      expect(prefs.vizMeterBarPanes, isNull);
      expect(prefs.spectrumShowSlopeLine, isFalse);
      expect(prefs.spectrumInlineHud, isFalse);
    });
  });

  group('ModularMeterBar, VisualizerBar & CompactMeterDockShell Integration', () {
    testWidgets('All 5 presets render cleanly at 1394x128, 780x148 & 464x110 (100% & 150% DPI) with live and NaN stats', (tester) async {
      final viper = ViperState.forTest();
      viper.masterEnabled = true;

      for (int p = 0; p < ModularPresetSpec.presets.length; p++) {
        VisualizerPrefs.instance.vizMeterBarPreset = p;
        VisualizerPrefs.instance.vizMeterBarPanes = null;
        for (final cfg in const [
          (Size(1394, 128), 1.0),
          (Size(780, 148), 1.5),
          (Size(464, 110), 1.5),
        ]) {
          viper.statsNotifier.value = _makeStats();
          await _pumpMeterWidget(
            tester,
            const ModularMeterBar(showPresetChip: true),
            size: cfg.$1,
            textScale: cfg.$2,
            state: viper,
          );
          expect(
            tester.takeException(),
            isNull,
            reason: 'Overflow on preset $p at ${cfg.$1} scale=${cfg.$2}',
          );

          viper.statsNotifier.value = _makeStats(nan: true);
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'NaN crash on preset $p at ${cfg.$1} scale=${cfg.$2}',
          );
        }
      }
    });

    testWidgets('VisualizerBar mounts ModularMeterBar on vizMode=13, collapses/expands across 16ms frames & opens Meter Bar settings', (tester) async {
      final prefs = VisualizerPrefs.instance;
      prefs.vizMode = 13;
      final viper = ViperState.forTest();
      viper.masterEnabled = true;
      viper.statsNotifier.value = _makeStats();

      await _pumpMeterWidget(
        tester,
        const Align(
          alignment: Alignment.bottomCenter,
          child: VisualizerBar(height: 150),
        ),
        size: const Size(1100, 320),
        state: viper,
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(ModularMeterBar), findsOneWidget);
      expect(find.byKey(const ValueKey('viz_bar_meter_preset_btn')), findsOneWidget);

      // Cycle preset with 0.0px shift on settings gear
      final gearBefore = tester.getRect(find.byKey(const ValueKey('viz_settings_trigger')));
      await tester.tap(find.byKey(const ValueKey('viz_bar_meter_preset_btn')));
      await tester.pump();
      expect(prefs.vizMeterBarPreset, 1);
      expect(tester.getRect(find.byKey(const ValueKey('viz_settings_trigger'))), equals(gearBefore));

      // Collapse & expand across intermediate 16 ms frames -> zero RenderFlex overflow
      await tester.tap(find.byKey(const ValueKey('viz_collapse_toggle')));
      for (int f = 0; f < 10; f++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.byKey(const ValueKey('viz_collapse_toggle')));
      for (int f = 0; f < 12; f++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull, reason: 'Overflow on expand frame $f');
      }

      // Open settings flyout on vizMode=13 -> MUST show Strip Preset (NOT Oscilloscope fallback)
      await tester.tap(find.byKey(const ValueKey('viz_settings_trigger')));
      await tester.pumpAndSettle();
      expect(find.text('Strip Preset'), findsOneWidget);
      expect(find.text('Trace Style'), findsNothing);
    });

    testWidgets('CompactMeterDockShell opens in Meter Bar (tab=9), never mounts StudioStripMeterDock, keeps 0.0px EXPAND & shows fallback chip at 150% DPI', (tester) async {
      final viper = ViperState.forTest();
      viper.masterEnabled = true;
      viper.statsNotifier.value = _makeStats();

      // At 780x148 @ 100% DPI: header shows compact_dock_preset_btn, in-canvas chip hidden
      await _pumpMeterWidget(
        tester,
        CompactMeterDockShell(
          onExpandStudio: () async {},
          onSwitchToStrip: () async {},
          onMinimizeToTray: () async {},
        ),
        size: const Size(780, 148),
        textScale: 1.0,
        state: viper,
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(ModularMeterBar), findsOneWidget);
      expect(find.byType(StudioStripMeterDock), findsNothing);
      expect(find.byKey(const ValueKey('compact_dock_preset_btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('modular_bar_preset_chip')), findsNothing);

      final expandBefore = tester.getRect(find.text('EXPAND'));
      await tester.tap(find.byKey(const ValueKey('compact_dock_preset_btn')));
      await tester.pump();
      expect(VisualizerPrefs.instance.vizMeterBarPreset, 1);
      expect(tester.getRect(find.text('EXPAND')), equals(expandBefore));

      // At 780x148 @ 150% DPI (effW = 520 < 580): header hides button -> fallback chip appears!
      await _pumpMeterWidget(
        tester,
        CompactMeterDockShell(
          onExpandStudio: () async {},
          onSwitchToStrip: () async {},
          onMinimizeToTray: () async {},
        ),
        size: const Size(780, 148),
        textScale: 1.5,
        state: viper,
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('compact_dock_preset_btn')), findsNothing);
      expect(find.byKey(const ValueKey('modular_bar_preset_chip')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('modular_bar_preset_chip')));
      await tester.pump();
      expect(VisualizerPrefs.instance.vizMeterBarPreset, 2);
    });

    testWidgets('ModularMeterBar right-click pane swap updates vizMeterBarPanes & resets to null, and TickerMode(false) pauses ingest', (tester) async {
      final prefs = VisualizerPrefs.instance;
      prefs.vizMeterBarPreset = 0; // Slate Mastering (5 panes, slot 0 = Stereometer)
      prefs.vizMeterBarPanes = null;
      final viper = ViperState.forTest();
      viper.masterEnabled = true;
      viper.statsNotifier.value = _makeStats();

      await _pumpMeterWidget(
        tester,
        const ModularMeterBar(showPresetChip: false),
        size: const Size(900, 148),
        state: viper,
      );
      expect(tester.takeException(), isNull);

      // Right-click slot 0 -> swap Stereometer -> Spectrogram
      await tester.tap(
        find.byKey(const ValueKey('modular_pane_0')),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('Spectrogram'), findsOneWidget);
      await tester.tap(find.text('Spectrogram'));
      await tester.pumpAndSettle();
      expect(prefs.vizMeterBarPanes, isNotNull);
      expect(prefs.vizMeterBarPanes!.first, 'Spectrogram');
      expect(prefs.toPrefsMap()['vizMeterBarPanes'], prefs.vizMeterBarPanes);

      // Right-click slot 0 again -> Reset to Slate Mastering clears override to null
      await tester.tap(
        find.byKey(const ValueKey('modular_pane_0')),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reset to Slate Mastering'));
      await tester.pumpAndSettle();
      expect(prefs.vizMeterBarPanes, isNull);
      expect(prefs.toPrefsMap().containsKey('vizMeterBarPanes'), isTrue);
      expect(prefs.toPrefsMap()['vizMeterBarPanes'], isNull);

      // TickerMode(enabled: false) pauses ValueListenableBuilder & ingest cleanly
      await _pumpMeterWidget(
        tester,
        const TickerMode(
          enabled: false,
          child: ModularMeterBar(showPresetChip: false),
        ),
        size: const Size(900, 148),
        state: viper,
      );
      expect(tester.takeException(), isNull);
      final pane0PaintFinder = find.descendant(
        of: find.byKey(const ValueKey('modular_pane_0')),
        matching: find.byType(CustomPaint),
      );
      final CustomPaint beforePaint = tester.widget<CustomPaint>(
        pane0PaintFinder.first,
      );
      final int? seqBefore = (beforePaint.painter as StereometerPainter).frameSeq;
      // Push 5 live frames while TickerMode is off -> frameSeq MUST NOT advance
      for (int i = 0; i < 5; i++) {
        viper.statsNotifier.value = _makeStats();
        await tester.pump();
      }
      final CustomPaint afterPaint = tester.widget<CustomPaint>(
        pane0PaintFinder.first,
      );
      expect((afterPaint.painter as StereometerPainter).frameSeq, seqBefore);
      expect(tester.takeException(), isNull);
    });
  });
}
