import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:provider/provider.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/screens/autoeq_screen.dart';
import 'package:viper4windows/screens/convolver_studio_screen.dart';
import 'package:viper4windows/screens/ddc_toolbox_screen.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/v4a_preset_converter.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/autoeq_engine.dart';
import 'package:viper4windows/utils/ddc_math.dart';
import 'package:viper4windows/utils/eel_parser.dart';

Future<ViperState> _pumpTool(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(1280, 760),
  ViperState? state,
}) async {
  FileLogger.shared.suppressDiskFlush = true;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  final mem = ThemeAwareSettingsService.inMemory();
  ThemeController.instance.resetForTest(settings: mem);
  final viper = state ?? ViperState.forTest(settings: mem);
  if (state == null) addTearDown(viper.dispose);

  await tester.pumpWidget(
    ChangeNotifierProvider<ViperState>.value(
      value: viper,
      child: ViperThemeScope(
        controller: ThemeController.instance,
        child: FluentApp(
          debugShowCheckedModeBanner: false,
          localizationsDelegates: const [
            S.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            FluentLocalizations.delegate,
          ],
          supportedLocales: S.supportedLocales,
          themeMode: ThemeMode.dark,
          darkTheme: FluentThemeData(brightness: Brightness.dark),
          home: child,
        ),
      ),
    ),
  );
  await tester.pump();
  return viper;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Audit #1 — RBJ Q-Shelf Biquad Math Accuracy (ddc_math.dart)', () {
    test(
      'LowShelf Q=0.7071 (+6 dB @ 105 Hz) hits +6 dB DC, +3 dB @ 105 Hz, 0 dB HF',
      () {
        final pt = DdcCalibrationPoint(
          type: DdcFilterType.lowShelf,
          freqHz: 105.0,
          bandwidth: DdcCalibrationPoint.qToBandwidth(0.70710678),
          gainDb: 6.0,
        );
        final sos = pt.toSos(48000.0);
        expect(sos.magnitudeDbAt(20.0, 48000.0), closeTo(5.95, 0.15));
        // RBJ Q-shelf corner frequency gain MUST be half the shelf gain (+3.0 dB)
        expect(sos.magnitudeDbAt(105.0, 48000.0), closeTo(3.0, 0.08));
        expect(sos.magnitudeDbAt(10000.0, 48000.0), closeTo(0.0, 0.05));
      },
    );

    test(
      'HighShelf Q=0.7071 (+6 dB @ 8000 Hz) hits 0 dB LF and +3 dB @ 8000 Hz',
      () {
        final pt = DdcCalibrationPoint(
          type: DdcFilterType.highShelf,
          freqHz: 8000.0,
          bandwidth: DdcCalibrationPoint.qToBandwidth(0.70710678),
          gainDb: 6.0,
        );
        final sos = pt.toSos(48000.0);
        expect(sos.magnitudeDbAt(100.0, 48000.0), closeTo(0.0, 0.05));
        expect(sos.magnitudeDbAt(8000.0, 48000.0), closeTo(3.0, 0.12));
      },
    );

    test(
      'Resonant LowShelf Q=1.5 (+6 dB @ 100 Hz) produces clean finite overshoot (no clamped slope NaN)',
      () {
        final pt = DdcCalibrationPoint(
          type: DdcFilterType.lowShelf,
          freqHz: 100.0,
          bandwidth: DdcCalibrationPoint.qToBandwidth(1.5),
          gainDb: 6.0,
        );
        final sos = pt.toSos(48000.0);
        expect(sos.checkStability().stability, equals(DdcStability.stable));
        // Resonant Q=1.5 shelf overshoots > +6.5 dB below 100 Hz
        expect(sos.magnitudeDbAt(75.0, 48000.0), greaterThan(6.4));
      },
    );
  });

  group('Audit #2 — Universal PEQ & Hangout.Audio / Squig.link Parsers', () {
    test(
      'parseParametricEqText supports unnumbered Filter:, reordered Gain/Fc, comma decimals, and TSV tables',
      () {
        const text1 = '''
Preamp: -1,9 dB
Filter: ON PK Fc 26 Hz Gain -1,1 dB Q 1,1
Filter 2: ON LSC Gain 5.5 dB Fc 105 Hz Q 0.71
Filter 3: OFF PK Fc 1000 Hz Gain 3.0 dB Q 1.0
''';
        final r1 = DdcCodec.parseParametricEqText(text1);
        expect(r1.preampDb, closeTo(-1.9, 1e-6));
        expect(r1.points.length, equals(3));
        expect(r1.points[0].freqHz, closeTo(26.0, 1e-6));
        expect(r1.points[0].gainDb, closeTo(-1.1, 1e-6));
        expect(r1.points[1].type, equals(DdcFilterType.lowShelf));
        expect(r1.points[1].freqHz, closeTo(105.0, 1e-6));
        expect(r1.points[1].gainDb, closeTo(5.5, 1e-6));
        expect(r1.points[2].enabled, isFalse);

        // Hangout.Audio / Oratory table paste (Type, Freq, Gain, Q)
        const table = '''
PK\t26\t-1.1\t1.1
PK\t100\t1.4\t0.9
PK\t15000\t-5.0\t1.2
''';
        final r2 = AutoEqTextParser.parseAny(table);
        expect(r2, isNotNull);
        expect(r2!.filters.length, equals(3));
        expect(r2.filters[0].freqHz, closeTo(26.0, 1e-6));
        expect(r2.filters[2].gainDb, closeTo(-5.0, 1e-6));
      },
    );

    test(
      'HangoutShareParser parses Hangout.Audio URLs & round-trips buildShareUrl()',
      () {
        final url = HangoutShareParser.buildShareUrl(
          phoneName: 'CrinEar Daybreak (Shortwide tips)',
          targetName: 'PopAvg-DF (Headphones.com)',
          preampDb: -1.9,
          bassDb: 8.0,
          tiltDbPerOct: -0.4,
          trebleDb: 0.0,
          earGainDb: 0.0,
          filters: [
            DdcCalibrationPoint(
              type: DdcFilterType.peaking,
              freqHz: 26,
              bandwidth: DdcCalibrationPoint.qToBandwidth(1.1),
              gainDb: -1.1,
            ),
            DdcCalibrationPoint(
              type: DdcFilterType.peaking,
              freqHz: 15000,
              bandwidth: DdcCalibrationPoint.qToBandwidth(1.2),
              gainDb: -5.0,
            ),
          ],
        );
        expect(url, contains('graph.hangout.audio'));
        final parsed = HangoutShareParser.parseUrl(url);
        expect(parsed, isNotNull);
        expect(parsed!.phoneName, contains('CrinEar Daybreak'));
        expect(parsed.preampDb, closeTo(-1.9, 1e-3));
        expect(parsed.bassDb, closeTo(8.0, 1e-3));
        expect(parsed.tiltDbPerOct, closeTo(-0.4, 1e-3));
        expect(parsed.filters.length, equals(2));
        expect(parsed.filters[0].freqHz, closeTo(26.0, 1e-3));
        expect(parsed.filters[1].gainDb, closeTo(-5.0, 1e-3));

        // Bare Hangout.Audio URL with path/phone only (no F1..F10)
        final bare = HangoutShareParser.parseUrl(
          'https://graph.hangout.audio/iem/5128/?share=PopAvg-DF,CrinEar_Daybreak&bass=8&tilt=-0.4',
        );
        expect(bare, isNotNull);
        expect(bare!.bassDb, closeTo(8.0, 1e-3));
        expect(bare.tiltDbPerOct, closeTo(-0.4, 1e-3));

        // Malformed NaN / Infinity URL params and .vdcprj MUST be rejected safely
        final nanUrl = HangoutShareParser.parseUrl(
          'https://graph.hangout.audio/iem/5128/?share=PopAvg-DF,Unknown_IEM&F1=NaN&G1=NaN&Q1=Infinity&bass=NaN&tilt=Infinity&F2=100&G2=2.0&Q2=1.0',
        );
        expect(nanUrl, isNotNull);
        expect(nanUrl!.bassDb.isFinite, isTrue);
        expect(nanUrl.tiltDbPerOct.isFinite, isTrue);
        expect(nanUrl.filters.length, equals(1));
        expect(nanUrl.filters.first.freqHz, closeTo(100.0, 1e-6));

        final prjPts = DdcCodec.parseVdcPrj(
          'NaN,1.0,3.0,Peaking\n1000,1.0,2.5,Peaking\n500,Infinity,-2.0,Peaking',
        );
        expect(prjPts.length, equals(1));
        expect(prjPts.first.freqHz, closeTo(1000.0, 1e-6));

        // Non-finite SOS coefficients MUST fail stability check
        const badSos = DdcSosSection(
          b0: double.nan,
          b1: 0,
          b2: 0,
          negA1: 0,
          negA2: 0,
        );
        expect(
          badSos.checkStability().stability,
          equals(DdcStability.unstable),
        );
      },
    );
  });

  group('Audit #3 — AutoEQ Studio Hangout.Audio 1:1 Fidelity & Zero Pinna-Hump Bug', () {
    test(
      'CrinEar Daybreak built-in profile carries Raw FR + DF-compensated PopAvg-DF defaults (-0.4 tilt, +8 dB bass)',
      () {
        final daybreak = AutoEqBuiltinCatalog.entries.firstWhere(
          (e) => e.name.toLowerCase().contains('daybreak'),
        );
        expect(daybreak.defaultTiltDb, closeTo(-0.4, 1e-3));
        expect(daybreak.defaultBassDb, closeTo(8.0, 1e-3));
        expect(daybreak.rawFr, isNotNull);
        expect(daybreak.rawFr!.length, greaterThanOrEqualTo(20));

        // DF-compensated PopAvg-DF (Headphones.com) with Tilt -0.4 & Bass +8 dB:
        // matches Hangout.Audio screenshot: ~+9..+11 dB @ 20 Hz, ~0 dB @ 1 kHz, ~-1..-2 dB @ 10 kHz (NO +7 dB pinna peak!)
        final t20 = AutoEqTargetLibrary.evaluateTarget(
          'PopAvg-DF (Headphones.com)',
          20.0,
          bassDb: 8.0,
          tiltDbPerOct: -0.4,
          dfCompensated: true,
        );
        final t1k = AutoEqTargetLibrary.evaluateTarget(
          'PopAvg-DF (Headphones.com)',
          1000.0,
          bassDb: 8.0,
          tiltDbPerOct: -0.4,
          dfCompensated: true,
        );
        final t3k = AutoEqTargetLibrary.evaluateTarget(
          'PopAvg-DF (Headphones.com)',
          3000.0,
          bassDb: 8.0,
          tiltDbPerOct: -0.4,
          dfCompensated: true,
        );
        expect(t20, inInclusiveRange(8.5, 11.5));
        expect(t1k, closeTo(0.0, 0.5));
        expect(t3k, inInclusiveRange(-2.0, 1.5));

        // Flat / Studio 0 dB MUST be consistent between DF-Comp (0 dB) and Raw SPL (5128-DF)
        final flatDf = AutoEqTargetLibrary.evaluateTarget(
          'Flat / Studio 0 dB',
          3500.0,
          dfCompensated: true,
        );
        final flatRaw = AutoEqTargetLibrary.evaluateTarget(
          'Flat / Studio 0 dB',
          3500.0,
          dfCompensated: false,
        );
        expect(flatDf, closeTo(0.0, 1e-6));
        expect(
          flatRaw,
          closeTo(AutoEqTargetLibrary.evaluateDfBaseline(3500.0), 1e-6),
        );
      },
    );

    testWidgets(
      'AutoEQ Studio loads CrinEar Daybreak with Orig FR + Post-EQ FR, optimizes without pinna-hump bug, and applies ±24 dB cleanly',
      (tester) async {
        final viper = await _pumpTool(
          tester,
          const AutoEqScreen(),
          size: const Size(1280, 760),
        );
        expect(tester.takeException(), isNull);

        // Search & load CrinEar Daybreak
        await tester.enterText(
          find.byKey(const ValueKey('autoeq_search_box')),
          'daybreak',
        );
        await tester.pump();
        await tester.tap(find.textContaining('CrinEar Daybreak').first);
        await tester.pump();
        expect(tester.takeException(), isNull);

        // Legend MUST show Raw FR and Post-EQ curves (not just flat EQ delta!)
        expect(find.textContaining('EQ (AVG)'), findsOneWidget);

        // Run AutoEQ Optimizer -> MUST NEVER produce a +6.8 dB @ 3.5 kHz raw pinna hump!
        await tester.tap(find.byKey(const ValueKey('autoeq_run_optimizer')));
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.takeException(), isNull);

        // Apply to Parametric EQ -> verifies bands applied & gainScale/invert reset
        viper.update((s) {
          s.eq.gainScalePct = 150;
          s.eq.invertCurve = true;
        });
        await tester.tap(find.byKey(const ValueKey('autoeq_apply_peq')));
        await tester.pump(const Duration(milliseconds: 150));
        expect(viper.active.eq.enabled, isTrue);
        expect(viper.active.eq.gainScalePct, equals(100));
        expect(viper.active.eq.invertCurve, isFalse);
        // Verify no band has a bogus +5.5+ dB 3.5 kHz pinna hump!
        for (final b in viper.active.eq.peqBands) {
          if (b.frequency >= 2800 && b.frequency <= 4200) {
            expect(
              b.gain,
              lessThan(4.5),
              reason:
                  'Bogus pinna hump detected at ${b.frequency} Hz (${b.gain} dB)',
            );
          }
        }

        // Importing an unknown headphone URL MUST clear stale Daybreak Raw FR and keep optimizer safe!
        await tester.enterText(
          find.byKey(const ValueKey('autoeq_url_box')),
          'https://graph.hangout.audio/iem/5128/?share=PopAvg-DF,BrandNewUnknownIEM&bass=4&tilt=0&F1=100&G1=2.0&Q1=1.0',
        );
        await tester.tap(find.text('Parse URL'));
        await tester.pump(const Duration(milliseconds: 150));
        // Stale Raw FR cleared -> legend MUST NOT show EQ (AVG) and button switches to tone-only fit!
        expect(find.textContaining('EQ (AVG)'), findsNothing);
        expect(find.text('Fit Tone Adjustments Only'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('autoeq_run_optimizer')));
        await tester.pump(const Duration(milliseconds: 150));
        await tester.tap(find.byKey(const ValueKey('autoeq_apply_peq')));
        await tester.pump(const Duration(milliseconds: 150));
        for (final b in viper.active.eq.peqBands) {
          if (b.frequency >= 2500 && b.frequency <= 4500) {
            expect(
              b.gain,
              lessThan(2.5),
              reason:
                  'No-FR optimizer leaked pinna hump at ${b.frequency} Hz (${b.gain} dB)',
            );
          }
        }
      },
    );
  });

  group('Audit #4 — DDCToolbox & Convolver Studio Live Toggles & Correctness', () {
    testWidgets(
      'DDCToolbox exposes 1 live ViPER-DDC ToggleSwitch and handles custom .vdc invert/edit',
      (tester) async {
        final seedPts = [
          DdcCalibrationPoint(
            type: DdcFilterType.peaking,
            freqHz: 1000.0,
            bandwidth: 1.0,
            gainDb: 4.0,
          ),
        ];
        final vdcText = DdcCodec.serializeVdc(seedPts);
        final customPts = DdcCodec.importVdcToPoints(vdcText);
        expect(customPts.length, equals(1));
        expect(customPts.first.type, equals(DdcFilterType.custom));

        final viper = await _pumpTool(
          tester,
          DdcToolboxScreen(initialPoints: customPts, initialName: 'TestCustom'),
          size: const Size(1100, 680),
        );
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('ddc_enable_switch')), findsOneWidget);
        final before = viper.active.ddc.enabled;
        await tester.tap(find.byKey(const ValueKey('ddc_enable_switch')));
        await tester.pump(const Duration(milliseconds: 150));
        expect(viper.active.ddc.enabled, equals(!before));

        // Custom SOS inspector + Invert Gain MUST cleanly invert the +4 dB peak to ~-4 dB
        expect(find.text('Convert to Editable Peaking'), findsOneWidget);
        await tester.tap(find.text('Invert Gain'));
        await tester.pump(const Duration(milliseconds: 150));
        expect(
          find.textContaining('Inverted gain of 1 filter(s)'),
          findsOneWidget,
        );
        await tester.tap(find.text('Convert to Editable Peaking'));
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.textContaining('-4.0 dB'), findsWidgets);
      },
    );

    testWidgets(
      'ConvolverStudio exposes 1 live Convolver ToggleSwitch and pulls enabled/scaled PEQ + Tilt Shelf + BP2 accurately',
      (tester) async {
        final viper = await _pumpTool(
          tester,
          const ConvolverStudioScreen(),
          size: const Size(1100, 680),
        );
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('convolver_enable_switch')),
          findsOneWidget,
        );
        final convBefore = viper.active.convolver.enabled;
        await tester.tap(find.byKey(const ValueKey('convolver_enable_switch')));
        await tester.pump(const Duration(milliseconds: 150));
        expect(viper.active.convolver.enabled, equals(!convBefore));

        viper.update((s) {
          s.eq.gainScalePct = 50;
          s.eq.invertCurve = true;
          s.eq.peqBands = [
            PeqBand(
              frequency: 100,
              gain: 4.0,
              q: 1.0,
              typeIndex: 5,
              enabled: true,
            ),
            PeqBand(
              frequency: 2000,
              gain: 6.0,
              q: 1.0,
              typeIndex: 5,
              enabled: false,
            ),
            PeqBand(
              frequency: 1000,
              gain: 4.0,
              q: 1.4,
              typeIndex: 8,
              enabled: true,
            ),
            PeqBand(
              frequency: 500,
              gain: 0.0,
              q: 1.2,
              typeIndex: 2,
              enabled: true,
            ),
          ];
        });
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('convolver_pull_peq')));
        await tester.pump(const Duration(milliseconds: 150));
        // Band 1 (+4 dB * 0.5 * -1 = -2.0 dB) present; disabled Band 2 (2000 Hz) skipped;
        // Tilt Shelf (typeIndex 8, Q 1.4 -> tiltQ 0.770, effGain -2.0 -> LSC +1.0 / HSC -1.0);
        // BandPass (typeIndex 2 -> BP2)!
        final textBox = tester.widget<TextBox>(
          find.byKey(const ValueKey('convolver_eq_input')),
        );
        final txt = textBox.controller!.text;
        expect(txt, contains('100.0 Hz'));
        expect(txt, contains('-2.00 dB'));
        expect(txt, isNot(contains('2000.0 Hz')));
        expect(txt, contains('ON LSC Fc 1000.0 Hz Gain 1.00 dB Q 0.770'));
        expect(txt, contains('ON HSC Fc 1000.0 Hz Gain -1.00 dB Q 0.770'));
        expect(txt, contains('ON BP2 Fc 500.0 Hz'));
      },
    );
  });

  group(
    'Audit #5 — Hangout.Audio 4-Tool Suite (EQ Tool, 5128, 711, 43AG-7) & Codebase Audit',
    () {
      test(
        'All 33 Hangout.Audio multi-rig targets & 46 offline profiles are unique, finite, and rig-calibrated',
        () {
          // Zero duplicate target names
          final targets = AutoEqTargetLibrary.targetNames;
          expect(targets.length, equals(33));
          expect(targets.toSet().length, equals(targets.length));

          // Verify exact rig target groups exist for all 3 measurement rigs
          expect(
            AutoEqTargetLibrary.dfTargetsForRig(HangoutRigTool.iem5128),
            contains('PopAvg-DF (Headphones.com)'),
          );
          expect(
            AutoEqTargetLibrary.prefTargetsForRig(HangoutRigTool.iem5128),
            contains('Harman 2025 MoA Average'),
          );
          expect(
            AutoEqTargetLibrary.dfTargetsForRig(HangoutRigTool.iem711),
            contains('PopAvg-DF (JM-1 Delta)'),
          );
          expect(
            AutoEqTargetLibrary.prefTargetsForRig(HangoutRigTool.iem711),
            contains('Harman IE 2019 v2'),
          );
          expect(
            AutoEqTargetLibrary.dfTargetsForRig(HangoutRigTool.headphones43ag7),
            contains('Diffuse Field (KEMAR-KB50XX)'),
          );
          expect(
            AutoEqTargetLibrary.prefTargetsForRig(
              HangoutRigTool.headphones43ag7,
            ),
            contains('Harman AE/OE 2018'),
          );

          // Every single target across all 3 rigs evaluates finite across 20..20k Hz
          for (final rig in HangoutRigTool.values) {
            for (final t in targets) {
              final v1k = AutoEqTargetLibrary.evaluateTarget(
                t,
                1000.0,
                dfCompensated: true,
                rig: rig,
              );
              final v3k = AutoEqTargetLibrary.evaluateTarget(
                t,
                3000.0,
                dfCompensated: false,
                rig: rig,
              );
              expect(
                v1k.isFinite,
                isTrue,
                reason: 'Non-finite DF-comp at 1k for $t ($rig)',
              );
              expect(
                v3k.isFinite,
                isTrue,
                reason: 'Non-finite Raw at 3k for $t ($rig)',
              );
            }
          }

          // Zero duplicate profile names across all 46 curated offline entries; every entry has valid finite Raw FR
          final entries = AutoEqBuiltinCatalog.entries;
          expect(entries.length, equals(46));
          expect(
            entries.map((e) => e.name.toLowerCase()).toSet().length,
            equals(entries.length),
          );
          expect(
            entries.where((e) => e.rig == HangoutRigTool.iem5128).length,
            greaterThanOrEqualTo(15),
          );
          expect(
            entries.where((e) => e.rig == HangoutRigTool.iem711).length,
            greaterThanOrEqualTo(5),
          );
          expect(
            entries
                .where((e) => e.rig == HangoutRigTool.headphones43ag7)
                .length,
            greaterThanOrEqualTo(15),
          );
          for (final e in entries) {
            final fr = e.rawFr;
            expect(fr, isNotNull, reason: '${e.name} missing rawFr');
            expect(
              fr!.length,
              greaterThanOrEqualTo(20),
              reason: '${e.name} rawFr too short',
            );
            expect(
              fr.every((p) => p.freqHz.isFinite && p.db.isFinite),
              isTrue,
              reason: '${e.name} non-finite rawFr',
            );
          }
        },
      );

      test(
        'HangoutEqTool Easy EQ, default 10-band Reset, Sub-Band Guide & eq.hangout.audio Share URLs work 1:1',
        () {
          final def = HangoutEqTool.defaultEqBands();
          expect(def.length, equals(10));
          expect(def.first.freqHz, closeTo(50.0, 1e-6));
          expect(def.last.freqHz, closeTo(19000.0, 1e-6));
          expect(HangoutEqTool.subBandGuides.length, equals(6));

          final easy = HangoutEqTool.buildEasyEqFilters(
            bassDb: 4.5,
            brightnessDb: -2.0,
            bassThicknessHz: 120.0,
          );
          expect(easy.filters.length, equals(2));
          expect(easy.filters[0].type, equals(DdcFilterType.lowShelf));
          expect(easy.filters[0].freqHz, closeTo(120.0, 1e-6));
          expect(easy.filters[0].gainDb, closeTo(4.5, 1e-6));
          expect(easy.filters[1].type, equals(DdcFilterType.highShelf));
          expect(easy.filters[1].freqHz, closeTo(1400.0, 1e-6));
          expect(easy.filters[1].gainDb, closeTo(-2.0, 1e-6));
          expect(easy.preampDb, lessThanOrEqualTo(-4.0));

          // eq.hangout.audio URL roundtrip & rig detection
          const eqUrl =
              'https://eq.hangout.audio/?P=-2.5&T1=LSQ&F1=105&Q1=0.7&G1=3.0&T2=HSQ&F2=1400&Q2=0.7&G2=-1.5';
          final parsedEq = HangoutShareParser.parseUrl(eqUrl);
          expect(parsedEq, isNotNull);
          expect(parsedEq!.detectedRig, equals(HangoutRigTool.eqTool));
          expect(parsedEq.filters.length, equals(2));
          expect(parsedEq.preampDb, closeTo(-2.5, 1e-3));

          final hpUrl = HangoutShareParser.buildShareUrl(
            phoneName: 'Sennheiser HD 600',
            targetName: 'Diffuse Field (KEMAR-KB50XX)',
            preampDb: -4.0,
            bassDb: 4.0,
            tiltDbPerOct: -1.0,
            trebleDb: 0.0,
            earGainDb: 0.0,
            filters: easy.filters,
            rig: HangoutRigTool.headphones43ag7,
          );
          expect(hpUrl, contains('graph.hangout.audio/headphones/'));
          final parsedHp = HangoutShareParser.parseUrl(hpUrl);
          expect(parsedHp!.detectedRig, equals(HangoutRigTool.headphones43ag7));
        },
      );

      testWidgets(
        'AutoEQ Studio switches all 4 Hangout.Audio tools (EQ Tool Easy/Adv, 5128, 711, 43AG-7) cleanly',
        (tester) async {
          await _pumpTool(
            tester,
            const AutoEqScreen(),
            size: const Size(1280, 760),
          );
          expect(tester.takeException(), isNull);

          // 4 Hangout.Audio tool tabs present
          expect(find.byKey(const ValueKey('hangout_tool_eq')), findsOneWidget);
          expect(
            find.byKey(const ValueKey('hangout_tool_5128')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('hangout_tool_711')),
            findsOneWidget,
          );
          expect(find.byKey(const ValueKey('hangout_tool_hp')), findsOneWidget);

          // Switch to EQ Tool -> Easy EQ controls + Flatten + EQ Reset + Sub-band guide
          await tester.tap(find.byKey(const ValueKey('hangout_tool_eq')));
          await tester.pump(const Duration(milliseconds: 150));
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const ValueKey('hangout_flatten_btn')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('hangout_eq_reset_btn')),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const ValueKey('hangout_flatten_btn')));
          await tester.pump(const Duration(milliseconds: 150));
          expect(tester.takeException(), isNull);
          await tester.tap(find.byKey(const ValueKey('hangout_eq_reset_btn')));
          await tester.pump(const Duration(milliseconds: 150));
          expect(tester.takeException(), isNull);

          // Switch to IEM (711) -> shows 711 target chips
          await tester.tap(find.byKey(const ValueKey('hangout_tool_711')));
          await tester.pump(const Duration(milliseconds: 150));
          expect(tester.takeException(), isNull);
          expect(find.text('PopAvg-DF (JM-1 Delta)'), findsWidgets);

          // Switch to Headphones (43AG-7) -> auto-loads 43AG-7 native profile & shows KEMAR-KB50XX chips
          await tester.tap(find.byKey(const ValueKey('hangout_tool_hp')));
          await tester.pump(const Duration(milliseconds: 150));
          expect(tester.takeException(), isNull);
          expect(find.text('Diffuse Field (KEMAR-KB50XX)'), findsWidgets);

          // Switch to EQ Tool while 43AG-7 Over-Ear FR is loaded -> Flatten uses KEMAR-KB50XX (NOT 5128!)
          await tester.tap(find.byKey(const ValueKey('hangout_tool_eq')));
          await tester.pump(const Duration(milliseconds: 150));
          expect(tester.takeException(), isNull);
          await tester.tap(find.byKey(const ValueKey('hangout_flatten_btn')));
          await tester.pump(const Duration(milliseconds: 150));
          expect(tester.takeException(), isNull);
          expect(
            find.textContaining('Diffuse Field (KEMAR-KB50XX)'),
            findsWidgets,
          );
        },
      );

      testWidgets(
        'AutoEQ Studio switches cleanly to compact scrollable layout at 1100x660 with zero overflow',
        (tester) async {
          await _pumpTool(
            tester,
            const AutoEqScreen(),
            size: const Size(1100, 660),
          );
          expect(tester.takeException(), isNull);
          await tester.tap(find.byKey(const ValueKey('hangout_tool_711')));
          await tester.pump(const Duration(milliseconds: 150));
          expect(tester.takeException(), isNull);
        },
      );

      test(
        'Code-reviewer regression guards: trailing-? URL rig, rig-aware resolveTargetAlias, LSQ/HSQ, Nyquist wide-BW finite',
        () {
          // Trailing '?' must preserve exact rig (never rewrite to iem5128)
          final hpBare = HangoutShareParser.parseUrl(
            'https://graph.hangout.audio/headphones/?',
          );
          expect(hpBare, isNotNull);
          expect(hpBare!.detectedRig, equals(HangoutRigTool.headphones43ag7));

          final eqBare = HangoutShareParser.parseUrl(
            'https://eq.hangout.audio/?',
          );
          expect(eqBare, isNotNull);
          expect(eqBare!.detectedRig, equals(HangoutRigTool.eqTool));

          // buildShareUrl emits live eq.hangout.audio LSQ / HSQ codes
          final share = HangoutShareParser.buildShareUrl(
            phoneName: 'Test',
            targetName: 'PopAvg-DF (JM-1)',
            preampDb: -3.0,
            bassDb: 0.0,
            tiltDbPerOct: 0.0,
            trebleDb: 0.0,
            earGainDb: 0.0,
            filters: [
              DdcCalibrationPoint(
                type: DdcFilterType.lowShelf,
                freqHz: 105,
                bandwidth: DdcCalibrationPoint.qToBandwidth(0.7),
                gainDb: 3.0,
              ),
              DdcCalibrationPoint(
                type: DdcFilterType.highShelf,
                freqHz: 1400,
                bandwidth: DdcCalibrationPoint.qToBandwidth(0.7),
                gainDb: -1.5,
              ),
            ],
            rig: HangoutRigTool.eqTool,
          );
          expect(share, contains('T1=LSQ'));
          expect(share, contains('T2=HSQ'));

          // Rig-aware target alias resolution
          expect(
            AutoEqTargetLibrary.resolveTargetAlias(
              'Diffuse Field',
              rig: HangoutRigTool.iem711,
            ),
            equals('Diffuse Field (711)'),
          );
          expect(
            AutoEqTargetLibrary.resolveTargetAlias(
              'Diffuse Field',
              rig: HangoutRigTool.headphones43ag7,
            ),
            equals('Diffuse Field (KEMAR-KB50XX)'),
          );
          expect(
            AutoEqTargetLibrary.resolveTargetAlias(
              'PopAvg-DF',
              rig: HangoutRigTool.iem711,
            ),
            equals('PopAvg-DF (JM-1 Delta)'),
          );
          expect(
            AutoEqTargetLibrary.resolveTargetAlias(
              'IEF Neutral',
              rig: HangoutRigTool.headphones43ag7,
            ),
            equals('IEF Neutral (OE)'),
          );

          // Extreme wide bandwidth near Nyquist @ 44.1kHz must NEVER produce NaN/Infinity
          final extremePt = DdcCalibrationPoint(
            type: DdcFilterType.peaking,
            freqHz: 22000.0,
            bandwidth: 20.0,
            gainDb: 6.0,
          );
          final sos = extremePt.toSos(44100.0);
          expect(sos.b0.isFinite && sos.b1.isFinite && sos.b2.isFinite, isTrue);
          expect(sos.a1.isFinite && sos.a2.isFinite, isTrue);
        },
      );

      test(
        'Whole-codebase audit guards: addDynEqBand near 20k, GraphicEQ NaN, EEL inverted range, V4A NaN',
        () {
          final viper = ViperState.forTest();
          addTearDown(viper.dispose);
          viper.update((s) {
            s.dynamicEq.bandCount = 2;
            s.dynamicEq.freqs[0] = 1000;
            s.dynamicEq.freqs[1] = 19998;
          });
          // Previously threw ArgumentError: 20003 > 20000
          expect(() => viper.addDynEqBand(), returnsNormally);
          expect(viper.active.dynamicEq.bandCount, equals(2));

          // GraphicEQ NaN / Infinity rejected
          final fr = DdcCodec.parseFrequencyResponseCsv(
            'GraphicEQ: 20 0; 1000 NaN; 5000 Infinity; 10000 2',
          );
          expect(fr.length, equals(2));
          expect(fr.every((p) => p.db.isFinite), isTrue);

          // EEL inverted slider range does NOT throw ArgumentError
          const badEel =
              'desc:Test\nslider1:5<10,0,1>Inverted\n@sample\nspl0=spl0;';
          final meta = EelParser.parse(badEel);
          expect(meta.parameters.length, equals(1));
          expect(
            meta.parameters.first.min,
            lessThanOrEqualTo(meta.parameters.first.max),
          );

          // V4A corrupt NaN fields do NOT crash translateText
          const badV4a =
              'viper4android.headphonefx.enable=true\nviper4android.headphonefx.outvol=NaN\nviper4android.headphonefx.fireq.custom=NaN;Infinity;0;0;0;0;0;0;0;0';
          expect(
            () => V4aPresetConverter.translateText(badV4a),
            returnsNormally,
          );
        },
      );
    },
  );
}
