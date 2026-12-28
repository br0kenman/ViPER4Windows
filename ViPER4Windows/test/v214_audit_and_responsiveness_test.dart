import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/pages/output_page.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/ddc_math.dart';
import 'package:viper4windows/widgets/glass_card.dart';
import 'package:viper4windows/widgets/graphic_eq_curve.dart';
import 'package:viper4windows/widgets/master_meter_bridge.dart';
import 'package:viper4windows/widgets/meter_ingest_controller.dart';
import 'package:viper4windows/widgets/mini_analyzer.dart';
import 'package:viper4windows/widgets/studio_header.dart';
import 'package:viper4windows/widgets/studio_knob.dart';
import 'package:viper4windows/widgets/studio_slider.dart';
import 'package:viper4windows/widgets/studio_strip_dock.dart';
import 'package:viper4windows/widgets/visualizer_bar.dart';
import 'package:viper4windows/widgets/visualizer_painters.dart';

double _contrastRatio(Color fg, Color bg) {
  final l1 = fg.computeLuminance();
  final l2 = bg.computeLuminance();
  final hi = l1 > l2 ? l1 : l2;
  final lo = l1 > l2 ? l2 : l1;
  return (hi + 0.05) / (lo + 0.05);
}

SharedStats _makeBurstStats({
  double peak = 0.9,
  double rms = 0.65,
  double vu = 0.15,
  double bandLevel = 0.8,
  double lufsMomentary = -9.5,
}) {
  final bands = List<double>.filled(128, bandLevel);
  final wave = List<double>.generate(256, (i) => 0.7 * math.sin(i * 0.2));
  return SharedStats(
    outputPeakL: peak,
    outputPeakR: peak,
    outputRmsL: rms,
    outputRmsR: rms,
    outputVuL: vu,
    outputVuR: vu,
    lufsMomentary: lufsMomentary,
    lufsShortTerm: lufsMomentary,
    corrOverall: 1.0,
    visualizerBandsL: bands,
    visualizerBandsR: bands,
    visualizerBandsMid: bands,
    visualizerBandsSide: List<double>.filled(128, 0.0),
    visualizerPeaksL: bands,
    visualizerPeaksR: bands,
    preFxBands: bands,
    waveformL: wave.sublist(0, 128),
    waveformR: wave.sublist(0, 128),
    stereoL: wave,
    stereoR: wave,
    stereoLowL: wave.sublist(0, 128),
    stereoLowR: wave.sublist(0, 128),
    stereoMidL: wave.sublist(0, 128),
    stereoMidR: wave.sublist(0, 128),
    stereoHighL: wave.sublist(0, 128),
    stereoHighR: wave.sublist(0, 128),
    streamSampleRate: 48000,
    streamChannels: 2,
    blockFrames: 480,
    streamFlags: 0x05,
    measuredFramesPerSec: 48000.0,
  );
}

Future<void> _pumpTest(
  WidgetTester tester,
  Widget child, {
  required ViperState state,
  Size size = const Size(1280, 720),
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

  group('v2.1.4 EDM Ballistics, Stability & Snappy Spectrum Release', () {
    test('MeterIngestController honors vuBallistics (Aggressive snaps faster than Classic VU) and stays stable at dt=100ms', () {
      final slate = ModularPresetSpec.byIndex(0);

      final prefsAgg = VisualizerPrefs.instance;
      prefsAgg.vuBallistics = 'Aggressive';
      final ctrlAgg = MeterIngestController();
      for (int i = 0; i < 4; i++) {
        ctrlAgg.ingest(
          stats: _makeBurstStats(peak: 0.95, rms: 0.75, vu: 0.12),
          active: true,
          activePanes: {'VU Needle'},
          prefs: prefsAgg,
          preset: slate,
          sampleRate: 48000.0,
          specTex: null,
          nowMsOverride: 1000 + i * 16,
        );
      }

      prefsAgg.vuBallistics = 'Classic VU';
      final ctrlClassic = MeterIngestController();
      for (int i = 0; i < 4; i++) {
        ctrlClassic.ingest(
          stats: _makeBurstStats(peak: 0.95, rms: 0.75, vu: 0.12),
          active: true,
          activePanes: {'VU Needle'},
          prefs: prefsAgg,
          preset: slate,
          sampleRate: 48000.0,
          specTex: null,
          nowMsOverride: 1000 + i * 16,
        );
      }

      expect(
        ctrlAgg.needleDbL,
        greaterThan(ctrlClassic.needleDbL + 4.0),
        reason: 'Aggressive VU must respond dramatically faster than Classic VU on fast EDM kicks',
      );

      // Stability check under extreme dt=100ms (must not diverge or oscillate wildly)
      prefsAgg.vuBallistics = 'Aggressive';
      for (int i = 0; i < 20; i++) {
        ctrlAgg.ingest(
          stats: _makeBurstStats(peak: 0.9, rms: 0.7, vu: 0.6),
          active: true,
          activePanes: {'VU Needle'},
          prefs: prefsAgg,
          preset: slate,
          sampleRate: 48000.0,
          specTex: null,
          nowMsOverride: 2000 + i * 100,
        );
        expect(ctrlAgg.needleDbL.isFinite, isTrue);
        expect(ctrlAgg.needleDbL, inInclusiveRange(-20.0, 3.0));
      }
    });

    test('MeterIngestController spectrum release at Smoothing=0% drops >= 110 dB/s for fast EDM transients', () {
      final slate = ModularPresetSpec.byIndex(0);
      final prefs = VisualizerPrefs.instance;
      prefs.spectrumSmoothing = 0.0;
      final ctrl = MeterIngestController();

      // Peak hit at t=1000ms
      ctrl.ingest(
        stats: _makeBurstStats(bandLevel: 1.0),
        active: true,
        activePanes: {'Spectrum'},
        prefs: prefs,
        preset: slate,
        sampleRate: 48000.0,
        specTex: null,
        nowMsOverride: 1000,
      );
      expect(ctrl.smoothBands[40], closeTo(1.0, 0.01));

      // Drop to silence over 200ms (12 frames x 16ms)
      for (int i = 1; i <= 12; i++) {
        ctrl.ingest(
          stats: _makeBurstStats(bandLevel: 0.0),
          active: true,
          activePanes: {'Spectrum'},
          prefs: prefs,
          preset: slate,
          sampleRate: 48000.0,
          specTex: null,
          nowMsOverride: 1000 + i * 16,
        );
      }
      final dropDb = -VizMath.ampToDb(ctrl.smoothBands[40], floorDb: -96.0);
      // 192ms * 110 dB/s = 21.1 dB minimum drop (old 60 dB/s only dropped 11.5 dB!)
      expect(
        dropDb,
        greaterThanOrEqualTo(21.0),
        reason: 'Spectrum at 0% smoothing dropped only ${dropDb.toStringAsFixed(1)} dB in 192ms (expected >= 21 dB)',
      );
    });
  });

  group('v2.1.4 Flat Architectural VU Needle Bounds & Stereometer Vertical Mono Axis', () {
    test('FlatVuGeometry keeps needle tip strictly at/below tickTopY (never piercing numerals) across aspect ratios', () {
      for (final rect in const [
        Rect.fromLTWH(0, 0, 400, 140),
        Rect.fromLTWH(0, 0, 200, 120),
        Rect.fromLTWH(0, 0, 140, 90),
        Rect.fromLTWH(0, 0, 90, 120),
        Rect.fromLTWH(0, 0, 80, 200),
      ]) {
        final g = VuMeterPainter.computeFlatVuGeometry(rect);
        expect(g.inner.contains(g.pivot), isTrue, reason: 'pivot out of bounds for $rect');
        expect(
          g.needleTopY,
          greaterThanOrEqualTo(g.tickTopY - 0.5),
          reason: 'needleTopY (${g.needleTopY}) pierces numeral zone above tickTopY (${g.tickTopY}) for $rect',
        );
        for (final db in const [-20.0, -7.0, 0.0, 3.0]) {
          final tip = g.needleTipForDb(db);
          expect(g.inner.contains(tip), isTrue, reason: 'tip($db) out of bounds for $rect');
        }
      }
    });

    test('StereometerPainter plots pure mono (L == R) strictly VERTICAL in all modes including Lissajous', () {
      const rect = Rect.fromLTWH(0, 0, 200, 200);
      for (final mode in const [
        'Scaled - Unipolar',
        'Scaled - Bipolar',
        'Linear - Unipolar',
        'Linear - Bipolar',
        'Lissajous',
      ]) {
        final p = StereometerPainter(
          trail: const [],
          displayMode: mode,
          colorMode: 'Static',
          correlationMode: 'Off',
          staticColor: Colors.white,
          corrOverall: 1.0,
          corrLow: 1.0,
          corrMid: 1.0,
          corrHigh: 1.0,
        );
        final ptPos = p.mapSampleForTest(0.8, 0.8, rect);
        expect(
          (ptPos.dx - rect.center.dx).abs(),
          lessThan(1.0),
          reason: 'Mode $mode tilted mono signal horizontally to dx=${ptPos.dx} (center=${rect.center.dx})',
        );
      }
    });
  });

  group('v2.1.4 UI Polish: Tab Order, 1% Volume Arrow, No Hotkeys, Flat Blood Red, 16 Themes, Full Headphone/Speaker', () {
    testWidgets('VisualizerBar bottom tabs start cleanly with Meter Bar, Studio Strip, Spectrum', (tester) async {
      final state = ViperState.forTest();
      state.masterEnabled = true;
      addTearDown(state.dispose);

      await _pumpTest(
        tester,
        const Align(
          alignment: Alignment.bottomCenter,
          child: VisualizerBar(height: 186),
        ),
        state: state,
        size: const Size(1280, 260),
      );

      final meterBarX = tester.getTopLeft(find.text('Meter Bar')).dx;
      final studioStripX = tester.getTopLeft(find.text('Studio Strip')).dx;
      final spectrumX = tester.getTopLeft(find.text('Spectrum')).dx;
      expect(meterBarX, lessThan(studioStripX));
      expect(studioStripX, lessThan(spectrumX));
    });

    testWidgets('MasterMeterBridge System Volume Right Arrow steps exact 1% (49% -> 50% -> 51%)', (tester) async {
      final state = ViperState.forTest();
      state.masterEnabled = true;
      addTearDown(state.dispose);

      double vol = 0.49;
      await _pumpTest(
        tester,
        StatefulBuilder(
          builder: (context, setSt) => SizedBox(
            width: 112,
            height: 620,
            child: MasterMeterBridge(
              systemVolume: vol,
              onSystemVolumeChanged: (v) => setSt(() => vol = v),
              onToggleMute: () {},
            ),
          ),
        ),
        state: state,
        size: const Size(200, 660),
      );

      final sysSlider = find.byWidgetPredicate(
        (w) => w is StudioSlider && w.semanticLabel == 'System Volume',
      );
      expect(sysSlider, findsOneWidget);
      final focusFinder = find.descendant(of: sysSlider, matching: find.byType(Focus));
      tester.widget<Focus>(focusFinder.first).focusNode!.requestFocus();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect((vol * 100).round(), equals(50), reason: 'Expected 49% -> 50% (1% step), got ${(vol * 100).round()}%');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect((vol * 100).round(), equals(51), reason: 'Expected 50% -> 51% (1% step), got ${(vol * 100).round()}%');
    });

    testWidgets('OutputPage removes Global Studio Hotkeys card and ViperState defaults hotkeys OFF', (tester) async {
      final state = ViperState.forTest();
      addTearDown(state.dispose);
      expect(state.globalHotkeysEnabled, isFalse);

      await _pumpTest(tester, const OutputPage(), state: state, size: const Size(1100, 800));
      expect(find.text('Global Studio Hotkeys'), findsNothing);
      expect(find.text('Enable System-Wide Hotkeys'), findsNothing);
    });

    testWidgets('16-theme suite passes WCAG AA >= 4.5:1 and Blood Red uses pure flat Black/Red/White with ZERO gradients', (tester) async {
      expect(ViperTheme.themes.length, equals(16));

      final mem = ThemeAwareSettingsService.inMemory();
      for (final theme in ViperTheme.themes) {
        ThemeController.instance.resetForTest(settings: mem, themeId: theme.id);
        final surfaces = <String, Color>{
          'background': theme.background,
          'panelBackground': theme.panelBackground,
          'cardBackground': theme.cardBackground,
          'recessedSurface': theme.recessedSurface,
          'surfaceElevated': theme.surfaceElevated,
          'buttonActive': theme.buttonActive,
        };
        final foregrounds = <String, Color>{
          'enabledText': theme.enabledText,
          'subtitleText': theme.subtitleText,
          'disabledText': theme.disabledText,
          'accentText': AppColors.accentText,
          'success': AppColors.success,
          'warning': AppColors.warning,
          'danger': AppColors.danger,
        };
        for (final s in surfaces.entries) {
          for (final f in foregrounds.entries) {
            expect(
              _contrastRatio(f.value, s.value),
              greaterThanOrEqualTo(4.5),
              reason: '${theme.id}: ${f.key} on ${s.key} failed WCAG AA',
            );
          }
        }
        expect(_contrastRatio(AppColors.onAccent, theme.accent), greaterThanOrEqualTo(4.5));
      }

      // Blood Red flat black/red/white + zero gradients
      ThemeController.instance.resetForTest(settings: mem, themeId: 'bloodRed');
      final blood = ThemeController.instance.current;
      expect(blood.noGradients, isTrue);
      expect(blood.background, equals(const Color(0xFF000000)));
      expect(blood.enabledText, equals(const Color(0xFFFFFFFF)));

      final state = ViperState.forTest();
      addTearDown(state.dispose);
      await _pumpTest(
        tester,
        SingleChildScrollView(
          child: Column(
            children: [
              StudioHeader(
                sidebarCollapsed: false,
                onToggleSidebar: () {},
                meterBridgeVisible: true,
                onToggleMeterBridge: () {},
                onOpenPresets: () {},
                onOpenDriver: () {},
              ),
              const GlassCard(child: Text('Flat Blood Red')),
              Row(
                children: [
                  SizedBox(
                    width: 140,
                    child: StudioSlider(value: 0.5, min: 0, max: 1, onChanged: (_) {}),
                  ),
                  StudioKnob(
                    label: 'FREQ',
                    value: 1000,
                    min: 20,
                    max: 20000,
                    onChanged: (_) {},
                  ),
                ],
              ),
              SizedBox(
                height: 120,
                child: const StudioStripMeterDock(),
              ),
              SizedBox(
                height: 80,
                child: const MiniAnalyzer(height: 80, expandPanes: true),
              ),
            ],
          ),
        ),
        state: state,
        size: const Size(1280, 620),
      );
      expect(tester.takeException(), isNull);
      for (final container in tester.widgetList<Container>(find.byType(Container))) {
        final dec = container.decoration;
        if (dec is BoxDecoration) {
          expect(dec.gradient, isNull, reason: 'Blood Red must have ZERO BoxDecoration gradients');
        }
      }
    });

    testWidgets('MasterMeterBridge toggles masterEnabled true -> false -> true with live stats without setState-during-build error', (tester) async {
      final state = ViperState.forTest();
      state.masterEnabled = true;
      state.statsNotifier.value = _makeBurstStats(peak: 0.85, rms: 0.55);
      addTearDown(state.dispose);

      await _pumpTest(
        tester,
        SizedBox(
          width: 112,
          height: 620,
          child: MasterMeterBridge(
            systemVolume: 0.5,
            onSystemVolumeChanged: (_) {},
            onToggleMute: () {},
          ),
        ),
        state: state,
        size: const Size(200, 660),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('-∞'), findsNothing);

      // Toggle Master OFF while active stats exist -> must NOT throw FlutterError during build
      state.masterEnabled = false;
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('-∞'), findsWidgets);

      // Toggle Master back ON -> immediate live readout restoration with zero exceptions
      state.masterEnabled = true;
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('-∞'), findsNothing);
    });

    testWidgets('GraphicEqCurve 6 dB/oct LP/HP SOS sign convention, 3-layer RepaintBoundary & clean rebuild/dispose', (tester) async {
      const lp = StudioEqNode(
        frequency: 1000.0,
        gain: 0.0,
        q: 0.7071,
        filterType: DdcFilterType.lowPass,
        slope: 1,
        enabled: true,
      );
      const hp = StudioEqNode(
        frequency: 1000.0,
        gain: 0.0,
        q: 0.7071,
        filterType: DdcFilterType.highPass,
        slope: 1,
        enabled: true,
      );
      // 6 dB/oct 1st-order LP/HP must be ~-3.0 dB at fc and ~-20 dB/decade away
      expect(lp.magnitudeDbAt(1000.0, 48000.0), closeTo(-3.01, 0.25));
      expect(lp.magnitudeDbAt(100.0, 48000.0), closeTo(0.0, 0.2));
      expect(lp.magnitudeDbAt(10000.0, 48000.0), lessThan(-15.0));
      expect(hp.magnitudeDbAt(1000.0, 48000.0), closeTo(-3.01, 0.25));
      expect(hp.magnitudeDbAt(10000.0, 48000.0), closeTo(0.0, 0.2));
      expect(hp.magnitudeDbAt(100.0, 48000.0), lessThan(-15.0));

      final state = ViperState.forTest();
      addTearDown(state.dispose);
      await _pumpTest(
        tester,
        SizedBox(
          width: 760,
          height: 300,
          child: GraphicEqCurve(
            bands: List<double>.filled(10, 0.0),
            labels: const ['31', '62', '125', '250', '500', '1k', '2k', '4k', '8k', '16k'],
            nodes: const [lp, hp],
            selectedBand: 0,
            onBandChanged: (_, _) {},
            onNodeChanged: (_, _, _) {},
          ),
        ),
        state: state,
        size: const Size(800, 340),
      );
      expect(tester.takeException(), isNull);
      // Verify 3-layer RepaintBoundary architecture inside GraphicEqCurve
      expect(
        find.descendant(
          of: find.byType(GraphicEqCurve),
          matching: find.byType(RepaintBoundary),
        ),
        findsAtLeastNWidgets(3),
      );
    });

    testWidgets('StudioHeader never abbreviates Headphone as HP or Speaker as SPK even in compact widths', (tester) async {
      final state = ViperState.forTest();
      addTearDown(state.dispose);

      await _pumpTest(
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
        size: const Size(1000, 100),
      );

      expect(find.text('Headphone'), findsOneWidget);
      expect(find.text('Speaker'), findsOneWidget);
      expect(find.text('HP'), findsNothing);
      expect(find.text('SPK'), findsNothing);
    });

    test('ViperState.setGlobalHotkeysEnabled stays permanently disabled (retired in v2.1.4)', () {
      final state = ViperState.forTest();
      addTearDown(state.dispose);
      state.setGlobalHotkeysEnabled(true);
      expect(state.globalHotkeysEnabled, isFalse);
    });

    test('EqualizerAPO text parser & computeRawCoeffs harden negative Q, Q=0, huge Preamp, invalid fs, and oversized input', () {
      const txt = '''
Preamp: +1e30 dB
Filter 1: ON PK Fc 100 Hz Gain 4.0 dB Q -1.5
Filter 2: ON LS 24 dB Fc 80 Hz Gain -25.0 dB
Filter 3: ON HS 0 dB Fc 8000 Hz Gain 3.0 dB
Filter 4: ON PK Fc 1000 Hz Gain 2.0 dB Q 0
Filter 5: ON PK Fc 2000 Hz Gain 2.0 dB Q -0.0
''';
      final parsed = DdcCodec.parseParametricEqText(txt);
      expect(parsed.preampDb, equals(48.0));
      expect(parsed.points.length, equals(5));
      // Q=0 / Q=-0.0 must fall back to 0.7071 (bandwidth ~1.89 oct), not extreme Q=0.05!
      expect(parsed.points[3].qFactor, closeTo(0.7071, 0.01));
      expect(parsed.points[4].qFactor, closeTo(0.7071, 0.01));
      for (final p in parsed.points) {
        expect(p.bandwidth.isFinite && p.bandwidth > 0.0, isTrue);
        final sos = p.toSos(48000);
        expect(sos.b0.isFinite && sos.a1.isFinite && sos.a2.isFinite, isTrue);
      }

      // Invalid sample rates / NaN / extreme gain in computeRawCoeffs must never throw or emit NaN/Inf
      final badPt = DdcCalibrationPoint(
        type: DdcFilterType.peaking,
        freqHz: double.nan,
        bandwidth: double.nan,
        gainDb: 10000.0,
      );
      for (final fs in const [0.0, -48000.0, double.nan, 48000.0, 768000.0]) {
        final raw = badPt.computeRawCoeffs(fs);
        expect(raw.b0.isFinite && raw.a0.isFinite && raw.a1.isFinite && raw.a2.isFinite, isTrue);
      }

      // Filter count cap prevents UI DoS on crafted multi-thousand-line files
      final huge = List.generate(700, (i) => 'Filter ${i + 1}: ON PK Fc 1000 Hz Gain 1 dB Q 1').join('\n');
      expect(DdcCodec.parseParametricEqText(huge).points.length, equals(512));
    });
  });
}
