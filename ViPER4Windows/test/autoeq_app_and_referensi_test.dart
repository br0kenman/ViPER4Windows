import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:provider/provider.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/pages/preset_page.dart';
import 'package:viper4windows/screens/autoeq_screen.dart';
import 'package:viper4windows/screens/convolver_studio_screen.dart';
import 'package:viper4windows/screens/ddc_toolbox_screen.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/autoeq_engine.dart';
import 'package:viper4windows/utils/convolver_analyzer.dart';
import 'package:viper4windows/utils/ddc_math.dart';
import 'package:viper4windows/utils/eel_parser.dart';
import 'package:viper4windows/widgets/autoeq_app_panel.dart';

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
  await tester.pumpAndSettle();
  return viper;
}

void main() {
  group('DDCToolbox Referensi Upgrades (Shift, Dual-Rate Stability, Custom SOS, Fitters)', () {
    test('shiftFrequencies scales/offsets within 20..20000 Hz and skips unityGain/custom', () {
      final pts = [
        DdcCalibrationPoint(type: DdcFilterType.peaking, freqHz: 100.0, bandwidth: 1.0, gainDb: 3.0),
        DdcCalibrationPoint(type: DdcFilterType.highShelf, freqHz: 15000.0, bandwidth: 1.0, gainDb: 2.0),
        DdcCalibrationPoint(type: DdcFilterType.unityGain, freqHz: 1000.0, bandwidth: 1.0, gainDb: -2.0),
        DdcCalibrationPoint(
          type: DdcFilterType.custom,
          freqHz: 500.0,
          bandwidth: 1.0,
          gainDb: 1.0,
          custom441: const DdcSosSection(b0: 1, b1: 0, b2: 0, negA1: 0, negA2: 0),
          custom48: const DdcSosSection(b0: 1, b1: 0, b2: 0, negA1: 0, negA2: 0),
        ),
      ];

      final shifted = DdcCodec.shiftFrequencies(pts, offsetHz: 50.0, scaleFactor: 1.5);
      expect(shifted[0].freqHz, closeTo(200.0, 0.2));
      expect(shifted[1].freqHz, equals(20000.0)); // clamped upper bound
      expect(shifted[2].freqHz, equals(1000.0)); // unityGain untouched
      expect(shifted[3].freqHz, equals(500.0)); // custom untouched

      final shiftedLow = DdcCodec.shiftFrequencies(pts, offsetHz: -500.0, scaleFactor: 1.0);
      expect(shiftedLow[0].freqHz, equals(20.0)); // clamped lower bound
    });

    test('serializeVdcPrj / parseVdcPrj preserves custom SOS coefficients at 44.1k & 48k', () {
      const c441 = DdcSosSection(b0: 1.02, b1: -1.85, b2: 0.87, negA1: 1.84, negA2: -0.88);
      const c48 = DdcSosSection(b0: 1.01, b1: -1.88, b2: 0.89, negA1: 1.87, negA2: -0.90);
      final orig = [
        DdcCalibrationPoint(type: DdcFilterType.peaking, freqHz: 250, bandwidth: 1.2, gainDb: -2.5),
        DdcCalibrationPoint(
          type: DdcFilterType.custom,
          freqHz: 1000,
          bandwidth: 1.0,
          gainDb: 0.0,
          custom441: c441,
          custom48: c48,
        ),
      ];

      final prj = DdcCodec.serializeVdcPrj(orig);
      final parsed = DdcCodec.parseVdcPrj(prj);
      expect(parsed.length, 2);
      expect(parsed[0].type, DdcFilterType.peaking);
      expect(parsed[1].type, DdcFilterType.custom);
      expect(parsed[1].custom441, isNotNull);
      expect(parsed[1].custom48, isNotNull);
      expect(parsed[1].custom441!.b0, closeTo(c441.b0, 1e-12));
      expect(parsed[1].custom441!.negA2, closeTo(c441.negA2, 1e-12));
      expect(parsed[1].custom48!.b1, closeTo(c48.b1, 1e-12));
      expect(parsed[1].custom48!.negA1, closeTo(c48.negA1, 1e-12));
    });

    test('dual-rate stability report preserves normal bass shelf as STABLE and catches 44.1k-only instability', () {
      // P0-1 regression check: normal bass filter has |p| ~ 0.9963 and MUST stay DdcStability.stable
      final bassShelf = DdcCalibrationPoint(
        type: DdcFilterType.lowShelf,
        freqHz: 100.0,
        bandwidth: DdcCalibrationPoint.qToBandwidth(1.5),
        gainDb: 6.0,
      );
      final okReport = DdcCodec.buildDualRateStabilityReport([bassShelf]);
      expect(okReport.allStable, isTrue);
      expect(okReport.entries.single.worstStability, DdcStability.stable);
      expect(okReport.entries.single.float32Unstable, isFalse);

      // Unstable at 44.1k (|p| > 1.0), stable at 48k -> must flag unstable even when viewing 48k!
      final splitUnstable = DdcCalibrationPoint(
        type: DdcFilterType.custom,
        freqHz: 1000,
        bandwidth: 1.0,
        gainDb: 0.0,
        custom441: const DdcSosSection(b0: 1, b1: 0, b2: 0, negA1: 0, negA2: -1.05),
        custom48: const DdcSosSection(b0: 1, b1: 0, b2: 0, negA1: 0, negA2: -0.5),
      );
      final badReport = DdcCodec.buildDualRateStabilityReport([splitUnstable]);
      expect(badReport.allStable, isFalse);
      expect(badReport.unstableCount, 1);
      expect(badReport.entries.single.stability441, DdcStability.unstable);
      expect(badReport.entries.single.stability48, DdcStability.stable);

      final dualAnalysis = DdcAnalysisResult.analyzePoints([splitUnstable], fs: 48000.0);
      expect(dualAnalysis.stability, DdcStability.unstable);
      expect(dualAnalysis.unstableSectionCount, 1);
    });

    test('fitFixedBandEq and fitParametricPreset converge accurately within bounds', () {
      // Target: +4 dB bass boost below 120 Hz, -3 dB cut around 3.5 kHz
      final freqs = DdcAnalysisResult.logFreqGrid(points: 96, fMin: 20, fMax: 20000);
      final target = freqs.map((f) {
        final bass = f < 120 ? 4.0 : 0.0;
        final cut = (f > 2500 && f < 4500) ? -3.0 : 0.0;
        return (freqHz: f, db: bass + cut);
      }).toList();

      final geq10 = DdcCurveFitter.fitFixedBandEq(
        target,
        centerFreqsHz: List.generate(10, (i) => 31.25 * (1 << i)),
        q: 1.41421356,
        minGain: -12,
        maxGain: 12,
      );
      expect(geq10.points.length, 10);
      expect(geq10.rmseDb, lessThan(1.5));
      expect(geq10.points.every((p) => p.gainDb >= -12.0 && p.gainDb <= 12.0), isTrue);

      final freeDsp = DdcCurveFitter.fitParametricPreset(
        target,
        filterSpecs: AutoEqAppEngine.specsForApp(AutoEqAppEqApp.moondropFreeDsp),
      );
      expect(freeDsp.points.length, 9);
      expect(freeDsp.points.every((p) => p.gainDb <= 3.05 && p.gainDb >= -12.05), isTrue);
      expect(freeDsp.points.every((p) => p.freqHz >= 39.9 && p.freqHz <= 10000.1), isTrue);
    });
  });

  group('AutoEqAppEngine (Official AutoEq.app Pipeline & Bug-Fixed Exporters)', () {
    test('target libraries keep Hangout at 33, AutoEq.app at 12, and resolve rig prefixes accurately', () {
      expect(AutoEqTargetLibrary.targetNames.length, 33);
      expect(AutoEqAppTargetLibrary.targets.length, 12);

      expect(
        AutoEqAppTargetLibrary.resolve('HMS II.3 AutoEq in-ear').label,
        'HMS II.3 AutoEq in-ear',
      );
      expect(
        AutoEqAppTargetLibrary.resolve('oratory1990 Optimum HiFi over-ear').label,
        'oratory1990 Optimum HiFi over-ear',
      );
      expect(
        AutoEqAppTargetLibrary.resolve('crinacle EARS + 711 Harman over-ear 2018').label,
        'crinacle EARS + 711 Harman over-ear 2018',
      );
    });

    test('no double bass boost, slope/gain/trebleGainK limiters work, and preference score improves', () {
      final entry = AutoEqBuiltinCatalog.entries.firstWhere(
        (e) => e.name.contains('Sennheiser HD 600'),
      );
      final baseParams = AutoEqAppParams.forTarget('Harman over-ear 2018');
      expect(baseParams.bassBoostGain, 6.0);

      final proc = AutoEqAppEngine.process(
        rawMeasurement: entry.rawFr!,
        params: baseParams,
        isOverEar: true,
      );
      // Verify 20 Hz target relative to 1 kHz is ~4-6 dB (NOT doubled to ~12 dB!)
      final idx1k = proc.freqsHz.indexWhere((f) => f >= 1000.0);
      final bassDelta = proc.targetDb.first - proc.targetDb[idx1k];
      expect(bassDelta, greaterThan(1.5));
      expect(bassDelta, lessThan(7.5));

      // Verify maxGain ceiling and trebleGainK=0 attenuation
      final capped = AutoEqAppEngine.process(
        rawMeasurement: entry.rawFr!,
        params: baseParams.copyWith(maxGain: 3.0, trebleGainK: 0.0, trebleFLower: 6000, trebleFUpper: 8000),
        isOverEar: true,
      );
      for (final g in capped.equalizationDb) {
        expect(g, lessThanOrEqualTo(3.25));
      }
      final idx14k = capped.freqsHz.indexWhere((f) => f >= 14000.0);
      expect(capped.equalizationDb[idx14k].abs(), lessThan(0.5));

      // Verify trebleFUpper >= trebleFLower + 100 guard
      final guarded = baseParams.copyWith(trebleFLower: 9000, trebleFUpper: 5000);
      expect(guarded.trebleFUpper, greaterThanOrEqualTo(guarded.trebleFLower + 100.0));

      // Verify Harman preference score improves after equalization
      expect(proc.rawPreferenceScore, isNotNull);
      expect(proc.equalizedPreferenceScore, isNotNull);
      expect(proc.equalizedPreferenceScore!, greaterThan(proc.rawPreferenceScore!));
    });

    test('bug-fixed exporters: Rockbox, SoundSource, Voicemeeter, Ears, AUNBandEq, Wavelet', () {
      final entry = AutoEqBuiltinCatalog.entries.first;
      final proc = AutoEqAppEngine.process(
        rawMeasurement: entry.rawFr!,
        params: AutoEqAppParams.forTarget('JM-1 with Harman filters'),
      );

      // 1. Rockbox: dedicated 1-based peaking counter (1..8)
      final rb = AutoEqAppEngine.optimizeForApp(
        processed: proc,
        app: AutoEqAppEqApp.rockbox,
        headphoneName: entry.name,
      );
      expect(rb.exportText, contains('eq enabled: on'));
      expect(rb.exportText, contains('eq precut:'));
      expect(rb.exportText, contains('eq low shelf filter:'));
      expect(rb.exportText, contains('eq high shelf filter:'));
      for (int i = 1; i <= 8; i++) {
        expect(rb.exportText, contains('eq peak filter $i:'));
      }
      expect(rb.exportText.contains('eq peak filter 0:'), isFalse);

      // 2. SoundSource: LS / PK / HS (never LSC / HSC)
      final ss = AutoEqAppEngine.optimizeForApp(
        processed: proc,
        app: AutoEqAppEqApp.soundSource,
        headphoneName: entry.name,
      );
      expect(ss.exportText, contains('ON LS Fc'));
      expect(ss.exportText, contains('ON PK Fc'));
      expect(ss.exportText, contains('ON HS Fc'));
      expect(ss.exportText.contains('LSC'), isFalse);
      expect(ss.exportText.contains('HSC'), isFalse);

      // 3. Voicemeeter XML: max 6 cells across 8 channels
      final vm = AutoEqAppEngine.optimizeForApp(
        processed: proc,
        app: AutoEqAppEqApp.voicemeeter,
        headphoneName: entry.name,
      );
      expect(vm.filters.length, 6);
      expect(vm.exportText, contains('<VBAudioVoicemeeterBUSEQConfig>'));
      expect(vm.exportText, contains('channel="1" cell="1"'));
      expect(vm.exportText, contains('channel="8" cell="6"'));
      expect(vm.exportText.contains('cell="7"'), isFalse);

      // 4. Ears Chrome Extension JSON: 11 bands positional arrays
      final ears = AutoEqAppEngine.optimizeForApp(
        processed: proc,
        app: AutoEqAppEqApp.earsChrome,
        headphoneName: entry.name,
      );
      final parsedEars = jsonDecode(ears.exportText) as Map<String, dynamic>;
      final inner = parsedEars[entry.name] as Map<String, dynamic>;
      expect((inner['frequencies'] as List).length, 11);
      expect((inner['gains'] as List).length, 11);
      expect((inner['qs'] as List).length, 11);

      // 5. AUNBandEq: fs=192000 & Width in octaves
      final au = AutoEqAppEngine.optimizeForApp(
        processed: proc,
        app: AutoEqAppEqApp.aunBandEq,
        headphoneName: entry.name,
      );
      expect(au.exportText, contains('fs=192000'));
      expect(au.exportText, contains('Width'));
      expect(au.exportText, contains('oct'));

      // 6. Wavelet 127-band GraphicEQ with -0.2 dB headroom
      final wav = AutoEqAppEngine.optimizeForApp(
        processed: proc,
        app: AutoEqAppEqApp.wavelet,
        headphoneName: entry.name,
      );
      expect(wav.exportText.startsWith('GraphicEQ:'), isTrue);
      final pairs = DdcCodec.parseFrequencyResponseCsv(wav.exportText);
      expect(pairs.length, 127);
      for (final p in pairs) {
        expect(p.db, lessThanOrEqualTo(-0.15));
      }
    });

    test('AutoEqAppSoundProfile JSON round-trip preserves all advanced fields', () {
      const prof = AutoEqAppSoundProfile(
        name: 'Warm Studio',
        params: AutoEqAppParams(
          targetName: 'Harman over-ear 2018',
          bassBoostGain: 7.5,
          bassBoostFc: 110.0,
          bassBoostQ: 0.65,
          trebleBoostGain: -2.0,
          tilt: -0.4,
          maxGain: 8.0,
          maxSlope: 15.0,
          trebleGainK: 0.75,
          soundSignature: [(freqHz: 100.0, db: 1.5), (freqHz: 8000.0, db: -1.0)],
          soundSignatureSmoothingWindowSize: 0.3,
        ),
      );
      final decoded = AutoEqAppSoundProfile.fromJson(
        jsonDecode(jsonEncode(prof.toJson())) as Map<String, dynamic>,
      );
      expect(decoded.name, 'Warm Studio');
      expect(decoded.params.bassBoostGain, 7.5);
      expect(decoded.params.trebleGainK, 0.75);
      expect(decoded.params.soundSignature.length, 2);
    });
  });

  group('Bundled JDSP4Linux True-Stereo 4-Ch HRTF Assets & EEL_VM e914b46 Scripts', () {
    test('all 4 bundled HRTF WAVs decode cleanly as 256-frame 4-ch 48 kHz True-Stereo IRs', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      for (final asset in const [
        'assets/irs/CorredHRTF_Crossfeed.wav',
        'assets/irs/CorredHRTF_Surround1.wav',
        'assets/irs/CorredHRTF_Surround2.wav',
        'assets/irs/CorredHRTF_Surround2_Wet64.wav',
      ]) {
        final data = await rootBundle.load(asset);
        final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
        final decoded = ConvolverIrEngine.decodeBytes(bytes);
        expect(decoded, isNotNull, reason: 'Failed decoding $asset');
        expect(decoded!.channels, 4, reason: '$asset must be 4-ch true-stereo');
        expect(decoded.sampleRate, 48000, reason: '$asset sample rate');
        expect(decoded.frames, greaterThanOrEqualTo(16), reason: '$asset must pass Convolver frameCount >= 16');
        expect(decoded.frames, 256);
      }
    });

    test('new EEL_VM e914b46 Liveprog scripts load & parse sliders + @init/@sample cleanly', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final expectations = <String, ({int minParams, String builtin})>{
        'assets/liveprog/svfFilter.eel': (minParams: 5, builtin: 'SVFProcess'),
        'assets/liveprog/freqShifterLive.eel': (minParams: 3, builtin: 'SineSProcessCplx'),
        'assets/liveprog/sosFilterLive.eel': (minParams: 2, builtin: 'IIRSOSProcess'),
      };
      for (final entry in expectations.entries) {
        final content = await rootBundle.loadString(entry.key);
        expect(content, contains(entry.value.builtin));
        final parsed = EelParser.parse(content);
        expect(parsed.parameters.length, greaterThanOrEqualTo(entry.value.minParams));
        final outline = EelParser.parseOutline(content);
        final dirs = outline.annotations.map((a) => a.name).toSet();
        expect(dirs.contains('@init'), isTrue);
        expect(dirs.contains('@sample'), isTrue);
        // Verify parameter injection preserves script structure
        final firstKey = parsed.parameters.first.key;
        final injected = EelParser.injectParameters(content, {firstKey: parsed.parameters.first.max});
        expect(injected, contains('$firstKey:'));
      }
    });
  });

  group('UI Widget & Overflow Verification (748x518 & 1280x760)', () {
    testWidgets('DdcToolboxScreen Shift Hz & Stability dialogs work with zero overflow & single toggle',
        (tester) async {
      for (final sz in const [Size(748, 518), Size(1280, 760)]) {
        await _pumpTool(
          tester,
          DdcToolboxScreen(
            initialPoints: [
              DdcCalibrationPoint(type: DdcFilterType.peaking, freqHz: 200, bandwidth: 1.0, gainDb: 3.0),
              DdcCalibrationPoint(type: DdcFilterType.lowShelf, freqHz: 100, bandwidth: 1.2, gainDb: 4.0),
            ],
          ),
          size: sz,
        );
        expect(tester.takeException(), isNull, reason: 'Overflow at $sz');
        expect(find.byType(ToggleSwitch), findsOneWidget);
      }

      // Open Stability dialog
      await tester.tap(find.byKey(const ValueKey('ddc_stability_report_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Dual-Rate Pole Stability Report'), findsOneWidget);
      expect(find.textContaining('ALL STABLE'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      // Open Shift Hz dialog & apply +50 Hz offset
      await tester.tap(find.byKey(const ValueKey('ddc_shift_freq_btn')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('ddc_shift_offset_input')), '50');
      await tester.tap(find.byKey(const ValueKey('ddc_shift_apply_btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Shifted filter frequencies'), findsOneWidget);
    });

    testWidgets('ConvolverStudioScreen loads bundled 4-ch HRTF IR safely with single toggle & ITD lock',
        (tester) async {
      await _pumpTool(tester, const ConvolverStudioScreen(), size: const Size(1280, 760));
      expect(tester.takeException(), isNull);
      expect(find.byType(ToggleSwitch), findsOneWidget);

      await tester.tap(find.text('Edit & Transform IR'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('convolver_bundled_hrtf_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Crossfeed (True-Stereo 4-Ch HRTF)'));
      await tester.pumpAndSettle();

      expect(find.textContaining('True-Stereo 4-Channel HRTF Matrix detected'), findsOneWidget);
      expect(find.textContaining('CorredHRTF_Crossfeed.wav'), findsWidgets);

      // Save in headless/in-memory mode skips disk safely
      await tester.tap(find.text('Save to Kernel'));
      await tester.pumpAndSettle();
      expect(find.textContaining('in-memory preview mode'), findsOneWidget);
    });

    testWidgets('AutoEqScreen AutoEq.app mode optimizes, blocks >10-band PEQ truncation, zero overflow',
        (tester) async {
      final viper = await _pumpTool(tester, const AutoEqScreen(), size: const Size(1280, 760));
      expect(tester.takeException(), isNull);
      expect(find.byType(ToggleSwitch), findsNothing);

      // Switch to AutoEq.app mode
      await tester.tap(find.byKey(const ValueKey('autoeq_app_mode_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ToggleSwitch), findsNothing);
      expect(find.byKey(const ValueKey('autoeq_app_optimize_btn')), findsOneWidget);

      // Optimize default 10-band EqualizerAPO ParametricEq
      await tester.tap(find.byKey(const ValueKey('autoeq_app_optimize_btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('EqualizerAPO ParametricEq'), findsWidgets);

      // Switch Equalizer App to 31-band Graphic Eq -> Optimize -> tap Apply -> Parametric EQ
      // Must refuse silent truncation!
      await tester.tap(find.byKey(const ValueKey('autoeq_app_eq_selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('31-band Graphic Eq').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('autoeq_app_optimize_btn')));
      await tester.pumpAndSettle();

      final beforeBands = viper.active.eq.peqBands.length;
      await tester.tap(find.byKey(const ValueKey('autoeq_apply_peq')));
      await tester.pumpAndSettle();
      expect(find.textContaining('exceed ViPER Parametric EQ\'s 10-band limit'), findsOneWidget);
      expect(viper.active.eq.peqBands.length, beforeBands);

      // Switch to Convolution Eq -> Optimize -> Apply ArbEQ works directly & Apply PEQ refuses stale _filters
      await tester.tap(find.byKey(const ValueKey('autoeq_app_eq_selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Convolution Eq / JamesDSP / V4A').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('autoeq_app_optimize_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Apply to ArbEQ'));
      await tester.pumpAndSettle();
      expect(find.textContaining('applied live to 8192-tap ArbEQ'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('autoeq_apply_peq')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Click "Optimize EQ"'), findsOneWidget);

      // Compact layout 748x518 zero overflow in AutoEq.app mode AFTER Optimize EQ (including long label)
      await _pumpTool(tester, const AutoEqScreen(), size: const Size(748, 518));
      await tester.ensureVisible(find.byKey(const ValueKey('autoeq_app_mode_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('autoeq_app_mode_btn')));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView).first, const Offset(0, -400));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('autoeq_app_optimize_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('autoeq_app_optimize_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('DdcToolboxScreen Save in headless mode skips disk safely', (tester) async {
      await _pumpTool(
        tester,
        DdcToolboxScreen(
          initialPoints: [
            DdcCalibrationPoint(type: DdcFilterType.peaking, freqHz: 1000, bandwidth: 1.0, gainDb: 2.0),
          ],
        ),
      );
      await tester.tap(find.text('Save to DDC'));
      await tester.pumpAndSettle();
      expect(find.textContaining('in-memory preview mode'), findsOneWidget);
    });
  });

  group('Code-Review Regression Guards (Headroom, Slope Preservation, NaN/Unsorted, Word Boundaries)', () {
    test('ViPER-DDC & EqualizerAPO GraphicEq exports include anti-clipping headroom', () {
      final entry = AutoEqBuiltinCatalog.entries.firstWhere((e) => e.name.contains('HD 600'));
      final proc = AutoEqAppEngine.process(
        rawMeasurement: entry.rawFr!,
        params: AutoEqAppParams.forTarget('Harman over-ear 2018'),
        isOverEar: true,
      );

      final vdcOpt = AutoEqAppEngine.optimizeForApp(
        processed: proc,
        app: AutoEqAppEqApp.viperDdc,
        headphoneName: entry.name,
      );
      final parsedVdc = DdcAnalysisResult.analyzeVdcText(vdcOpt.exportText, evalFs: 48000.0);
      expect(parsedVdc.isValid, isTrue);
      // Preamp unityGain section must be prepended -> peak boost <= 0.1 dB (no clipping!)
      expect(parsedVdc.peakBoostDb, lessThanOrEqualTo(0.25));

      final apoGeq = AutoEqAppEngine.optimizeForApp(
        processed: proc,
        app: AutoEqAppEqApp.equalizerApoGraphic,
        headphoneName: entry.name,
      );
      final pairs = DdcCodec.parseFrequencyResponseCsv(apoGeq.exportText);
      expect(pairs.length, 127);
      for (final p in pairs) {
        expect(p.db, lessThanOrEqualTo(-0.15));
      }
    });

    test('limitBiDirectionalSlope preserves surgical negative cuts without crater-widening', () {
      final freqs = DdcAnalysisResult.logFreqGrid(points: 128, fMin: 20, fMax: 20000);
      // Sharp -8 dB resonance notch centered around 8.3 kHz, flat 0 dB elsewhere
      final y = freqs.map((f) => (f >= 7800 && f <= 8800) ? -8.0 : 0.0).toList();
      final lim = AutoEqAppEngine.limitBiDirectionalSlope(freqs, y, maxSlopeDbPerOct: 18.0);
      // Adjacent frequencies outside the notch (e.g. 6.5 kHz & 10.5 kHz) must stay near 0 dB!
      final idx6500 = freqs.indexWhere((f) => f >= 6500);
      final idx10500 = freqs.indexWhere((f) => f >= 10500);
      expect(lim[idx6500], closeTo(0.0, 1e-6));
      expect(lim[idx10500], closeTo(0.0, 1e-6));
    });

    test('NaN, Inf, Q<=0, freqHz<=0, and unsorted curves never crash or produce NaN', () {
      expect(DdcCalibrationPoint.qToBandwidth(double.nan).isFinite, isTrue);
      expect(DdcCalibrationPoint.qToBandwidth(0.0).isFinite, isTrue);
      expect(DdcAnalysisResult.logFreqGrid(points: 1).length, 2);

      final badTarget = [
        (freqHz: 5000.0, db: -2.0),
        (freqHz: -10.0, db: 5.0),
        (freqHz: 0.0, db: 3.0),
        (freqHz: 100.0, db: 4.0),
        (freqHz: 1000.0, db: double.nan),
        (freqHz: 200.0, db: 2.0),
      ];
      final pk = DdcCurveFitter.fitPeakingFilters(badTarget, bandCount: 3);
      expect(pk.rmseDb.isFinite, isTrue);
      final proc = AutoEqAppEngine.process(
        rawMeasurement: badTarget,
        params: const AutoEqAppParams().copyWith(
          bassBoostGain: double.nan,
          maxSlope: double.infinity,
          trebleFLower: double.nan,
        ),
      );
      expect(proc.equalizationDb.every((v) => v.isFinite), isTrue);

      // Word-boundary target resolution: "Harman Diffuse Field" must NOT match 'ie' inside "field"!
      expect(
        AutoEqAppTargetLibrary.resolve('Diffuse Field 5128 (-1 dB/oct)').label,
        'Diffuse Field 5128 (-1 dB/oct)',
      );
    });
  });

  group('README.md Open-Source Attribution & Hygiene', () {
    test('README.md contains zero Enterprise buzzword and credits all upstream repos', () {
      final readme = File(r'..\README.md').readAsStringSync();
      expect(readme.toLowerCase().contains('enterprise'), isFalse);
      for (final url in const [
        'https://github.com/likelikeslike/ViPER4Windows',
        'https://github.com/Audio4Linux/JDSP4Linux',
        'https://github.com/james34602/JamesDSPManager',
        'https://github.com/timschneeb/DDCToolbox',
        'https://github.com/jaakkopasanen/AutoEq',
        'https://autoeq.app/',
        'https://github.com/james34602/EEL_VM',
        'https://github.com/james34602/libMultivariateOpt',
        'https://github.com/james34602/Open-DSP-Toolbox',
        'https://github.com/james34602/SpleeterRT',
      ]) {
        expect(readme, contains(url), reason: 'Missing upstream attribution link: $url');
      }
    });
  });

  group('Paket A+B Parity Features (CSV Export, PCM16 WAV, Custom PEQ, Conv Opts, Undo/Redo, BW-Q, Presets)', () {
    test('DdcCodec.serializeAnalysisCsv exports exact DDCToolbox CSV header and finite rows', () {
      final pts = [
        DdcCalibrationPoint(type: DdcFilterType.peaking, freqHz: 1000, bandwidth: 1.0, gainDb: 3.0),
      ];
      final analysis = DdcAnalysisResult.analyzePoints(pts, fs: 48000.0);
      final csv = DdcCodec.serializeAnalysisCsv(analysis);
      final lines = csv.trim().split('\n');
      expect(lines.first, 'Frequency (Hz),Magnitude (dB),Phase (deg),Group Delay (ms)');
      expect(lines.length, analysis.freqsHz.length + 1);
      final midCols = lines[lines.length ~/ 2].split(',');
      expect(midCols.length, 4);
      for (final c in midCols) {
        expect(double.tryParse(c)?.isFinite, isTrue);
      }
    });

    test('ConvolverIrEngine.encodeWavPcm16 round-trips cleanly via decodeBytes and clamps extremes', () {
      final rawSamples = Float32List.fromList([0.0, 0.5, -0.5, 1.5, -2.0, double.nan, 0.25, -0.25]);
      final ir = DecodedIrData(
        samples: rawSamples,
        channels: 2,
        sampleRate: 48000,
        bitDepth: 32,
        formatLabel: 'Test',
      );
      final wav16 = ConvolverIrEngine.encodeWavPcm16(ir);
      expect(wav16.length, 44 + rawSamples.length * 2);
      final decoded = ConvolverIrEngine.decodeBytes(wav16);
      expect(decoded, isNotNull);
      expect(decoded!.bitDepth, 16);
      expect(decoded.channels, 2);
      expect(decoded.sampleRate, 48000);
      expect(decoded.samples[0], closeTo(0.0, 1e-4));
      expect(decoded.samples[1], closeTo(0.5, 1e-4));
      expect(decoded.samples[2], closeTo(-0.5, 1e-4));
      expect(decoded.samples[3], closeTo(1.0, 1e-3)); // clamped from +1.5
      expect(decoded.samples[4], closeTo(-1.0, 1e-3)); // clamped from -2.0
      expect(decoded.samples[5], closeTo(0.0, 1e-4)); // NaN -> 0.0
    });

    test('AutoEqAppEqApp.customParametric honors custom filter specs & preampOffset', () {
      final entry = AutoEqBuiltinCatalog.entries.firstWhere((e) => e.name.contains('HD 600'));
      final baseParams = AutoEqAppParams.forTarget('Harman over-ear 2018');
      final proc0 = AutoEqAppEngine.process(
        rawMeasurement: entry.rawFr!,
        params: baseParams,
        isOverEar: true,
      );
      final procShift = AutoEqAppEngine.process(
        rawMeasurement: entry.rawFr!,
        params: baseParams.copyWith(preampOffset: -3.0),
        isOverEar: true,
      );
      const customSpecs = [
        DdcParametricFilterSpec(type: DdcFilterType.lowShelf, minFc: 80, maxFc: 150, minQ: 0.6, maxQ: 0.9, minGain: -10, maxGain: 10),
        DdcParametricFilterSpec(type: DdcFilterType.peaking, minFc: 200, maxFc: 6000, minQ: 0.5, maxQ: 4.0, minGain: -10, maxGain: 10),
        DdcParametricFilterSpec(type: DdcFilterType.highShelf, minFc: 6000, maxFc: 14000, minQ: 0.6, maxQ: 0.9, minGain: -10, maxGain: 10),
      ];
      final opt0 = AutoEqAppEngine.optimizeForApp(
        processed: proc0,
        app: AutoEqAppEqApp.customParametric,
        headphoneName: entry.name,
        customSpecs: customSpecs,
      );
      final optShift = AutoEqAppEngine.optimizeForApp(
        processed: procShift,
        app: AutoEqAppEqApp.customParametric,
        headphoneName: entry.name,
        customSpecs: customSpecs,
      );
      expect(opt0.filters.length, 3);
      expect(opt0.filters[0].type, DdcFilterType.lowShelf);
      expect(opt0.filters[1].type, DdcFilterType.peaking);
      expect(opt0.filters[2].type, DdcFilterType.highShelf);
      expect(optShift.preampDb, closeTo(opt0.preampDb - 3.0, 0.15));

      final convOpt = AutoEqAppEngine.optimizeForApp(
        processed: proc0,
        app: AutoEqAppEqApp.convolutionWav,
        headphoneName: entry.name,
        convolutionOptions: const AutoEqAppConvolutionOptions(
          minimumPhase: false,
          bitDepth: 16,
          taps: 16384,
        ),
      );
      expect(convOpt.exportText, contains('Linear-Phase'));
      expect(convOpt.exportText, contains('16-bit PCM'));
      expect(convOpt.exportText, contains('16384 taps'));
      expect(convOpt.suggestedFileName, contains('LinPhase'));
      expect(convOpt.suggestedFileName, contains('16bit.wav'));
    });

    test('ViperState savePreset, renamePreset, loadPreset & deletePreset work cleanly in headless mode', () {
      final mem = ThemeAwareSettingsService.inMemory();
      final viper = ViperState.forTest(settings: mem);
      addTearDown(viper.dispose);
      viper.savePreset('StudioRef');
      final info1 = viper.presetInfo('StudioRef');
      expect(info1.createdAt, isNotNull);
      expect(info1.updatedAt, isNotNull);
      expect(info1.formattedUpdated, matches(RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$')));

      viper.savePreset('StudioRef');
      final info2 = viper.presetInfo('StudioRef');
      expect(info2.createdAt, info1.createdAt);
      expect(info2.updatedAt!.millisecondsSinceEpoch,
          greaterThanOrEqualTo(info1.updatedAt!.millisecondsSinceEpoch));

      viper.renamePreset('StudioRef', 'StudioRef_V2');
      expect(viper.presetFiles, contains('StudioRef_V2'));
      expect(viper.presetFiles, isNot(contains('StudioRef')));
      expect(viper.presetInfo('StudioRef_V2').createdAt, info1.createdAt);

      expect(viper.loadPreset('StudioRef_V2'), viper.fxType);
      expect(viper.activePresetName, 'StudioRef_V2');

      viper.deletePreset('StudioRef_V2');
      expect(viper.presetFiles, isNot(contains('StudioRef_V2')));
      expect(viper.activePresetName, isEmpty);
    });

    testWidgets('AutoEqAppPanel handles non-standard Sound Profile fs=88200 without ComboBox assertion',
        (tester) async {
      final entry = AutoEqBuiltinCatalog.entries.firstWhere((e) => e.name.contains('HD 600'));
      const nonStdParams = AutoEqAppParams(targetName: 'Harman over-ear 2018', fs: 88200);
      final proc = AutoEqAppEngine.process(
        rawMeasurement: entry.rawFr!,
        params: nonStdParams,
        isOverEar: true,
      );
      await _pumpTool(
        tester,
        AutoEqAppPanel(
          params: nonStdParams,
          selectedApp: AutoEqAppEqApp.equalizerApoParametric,
          processed: proc,
          optimization: null,
          soundProfiles: const [],
          selectedSoundProfileName: 'Default',
          onParamsChanged: (_) {},
          onAppChanged: (_) {},
          onOptimize: () {},
          onCopyExport: () {},
          onSaveExport: () {},
          onSelectSoundProfile: (_) {},
          onSaveSoundProfile: (_) {},
          onDeleteSoundProfile: (_) {},
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('DdcToolboxScreen Undo/Redo & BW↔Q Calculator work cleanly with single toggle',
        (tester) async {
      await _pumpTool(
        tester,
        DdcToolboxScreen(
          initialPoints: [
            DdcCalibrationPoint(type: DdcFilterType.peaking, freqHz: 1000, bandwidth: 1.0, gainDb: 2.0),
          ],
        ),
        size: const Size(1280, 760),
      );
      expect(find.byType(ToggleSwitch), findsOneWidget);
      expect(find.text('Calibration Points (1)'), findsOneWidget);

      // Add a band -> 2 bands -> Undo -> 1 band -> Redo -> 2 bands
      await tester.tap(find.byKey(const ValueKey('ddc_add_filter')));
      await tester.pumpAndSettle();
      expect(find.text('Calibration Points (2)'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('ddc_undo_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Calibration Points (1)'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('ddc_redo_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Calibration Points (2)'), findsOneWidget);

      // Open BW ↔ Q Calculator, enter Q = 0.707107 -> Apply to Selected Band
      await tester.tap(find.byKey(const ValueKey('ddc_bw_calc_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Bandwidth ↔ Q Factor Calculator'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('ddc_bw_calc_q_input')), '0.707107');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ddc_bw_calc_apply_btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Applied BW 1.900 oct'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AutoEqScreen Custom Parametric Builder, Convolution options & Preamp Offset work with zero toggle/overflow',
        (tester) async {
      await _pumpTool(tester, const AutoEqScreen(), size: const Size(1280, 760));
      await tester.tap(find.byKey(const ValueKey('autoeq_app_mode_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('autoeq_app_preamp_slider')), findsOneWidget);
      expect(find.byType(ToggleSwitch), findsNothing);

      // Switch to Custom Parametric Eq -> add a slot (5 -> 6) -> Optimize EQ
      await tester.tap(find.byKey(const ValueKey('autoeq_app_eq_selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Custom Parametric Eq').last);
      await tester.pumpAndSettle();
      expect(find.text('CUSTOM PEQ SLOTS (5)'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('autoeq_custom_peq_add')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('autoeq_custom_peq_add')));
      await tester.pumpAndSettle();
      expect(find.text('CUSTOM PEQ SLOTS (6)'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('autoeq_app_optimize_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('autoeq_app_optimize_btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('6 bands'), findsWidgets);
      expect(find.byType(ToggleSwitch), findsNothing);
      expect(tester.takeException(), isNull);

      // Switch to Convolution Eq -> toggle Linear-Phase & 16-bit PCM -> Optimize EQ
      await tester.ensureVisible(find.byKey(const ValueKey('autoeq_app_eq_selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('autoeq_app_eq_selector')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Convolution Eq / JamesDSP / V4A').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Convolution Eq / JamesDSP / V4A').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('autoeq_conv_linphase')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('autoeq_conv_linphase')));
      await tester.tap(find.byKey(const ValueKey('autoeq_conv_16bit')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('autoeq_app_optimize_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('autoeq_app_optimize_btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Linear-Phase'), findsWidgets);
      expect(find.textContaining('16-bit PCM'), findsWidgets);
      expect(find.byType(ToggleSwitch), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('PresetPage displays formatted timestamp for saved preset without overflow',
        (tester) async {
      final mem = ThemeAwareSettingsService.inMemory();
      final viper = ViperState.forTest(settings: mem);
      addTearDown(viper.dispose);
      viper.savePreset('MasteringV2');
      await _pumpTool(tester, const PresetPage(), state: viper, size: const Size(1280, 760));
      expect(tester.takeException(), isNull);
      expect(find.text('MasteringV2'), findsWidgets);
      final stamp = viper.presetInfo('MasteringV2').formattedUpdated;
      expect(stamp, isNotEmpty);
      expect(find.text(stamp), findsOneWidget);
    });
  });
}
