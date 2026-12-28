import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:provider/provider.dart';
import 'package:viper4windows/app.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/pages/devices_page.dart';
import 'package:viper4windows/pages/driver_page.dart';
import 'package:viper4windows/pages/dynamics_page.dart';
import 'package:viper4windows/pages/equalizer_page.dart';
import 'package:viper4windows/pages/liveprog_page.dart';
import 'package:viper4windows/pages/output_page.dart';
import 'package:viper4windows/pages/preset_page.dart';
import 'package:viper4windows/pages/spatial_page.dart';
import 'package:viper4windows/pages/tone_page.dart';
import 'package:viper4windows/screens/autoeq_screen.dart';
import 'package:viper4windows/screens/convolver_studio_screen.dart';
import 'package:viper4windows/screens/ddc_toolbox_screen.dart';
import 'package:viper4windows/screens/signal_chain_screen.dart';
import 'package:viper4windows/screens/signal_generator_screen.dart';
import 'package:viper4windows/services/device_detection_service.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/settings_service.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/studio_strip_dock.dart';
import 'package:viper4windows/widgets/effect_card.dart';
import 'package:viper4windows/widgets/studio_header.dart';
import 'package:viper4windows/widgets/studio_sidebar.dart';
import 'package:viper4windows/widgets/eq_band_inspector.dart';
import 'package:viper4windows/widgets/eq_filter_icons.dart';
import 'package:viper4windows/widgets/graphic_eq_curve.dart';
import 'package:viper4windows/widgets/master_meter_bridge.dart';
import 'package:viper4windows/widgets/rack_grid.dart';
import 'package:viper4windows/widgets/studio_knob.dart';
import 'package:viper4windows/widgets/studio_text_cache.dart';
import 'package:viper4windows/widgets/visualizer_bar.dart';
import 'package:viper4windows/widgets/visualizer_painters.dart';

/// Shared localized widget-test harness with isolated in-memory settings and
/// deterministic desktop viewport sizing (no real AppData / SHM / timers).
Future<ViperState> pumpStudioWidget(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(1280, 720),
  ViperState? state,
}) async {
  FileLogger.shared.suppressDiskFlush = true;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final ownState = state == null;
  final viper =
      state ??
      ViperState.forTest(
        settings: ThemeAwareSettingsService.inMemory(),
        wiredDeviceInfo: const WiredDeviceInfo(
          id: '{test-usb-dac}',
          name: 'Speakers (Cyberdrive USB DAC)',
          enumerator: 'USB',
          driverInf: 'usbaudio2.inf',
          hardwareInstance: r'{1}.USB\VID_20B1&PID_305D&MI_00\1',
          formFactor: 1,
          formatTag: 0xFFFE,
          channels: 2,
          sampleRate: 192000,
          containerBits: 32,
          validBits: 24,
          channelMask: 0x3,
        ),
        presetFiles: const ['Studio Reference', 'Warm Analog', 'Broadcast'],
      );
  if (ownState) {
    addTearDown(viper.dispose);
  }

  await tester.pumpWidget(
    ChangeNotifierProvider<ViperState>.value(
      value: viper,
      child: ListenableBuilder(
        listenable: ThemeController.instance,
        builder: (context, _) {
          return FluentApp(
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
          );
        },
      ),
    ),
  );
  await tester.pump();
  return viper;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FileLogger.shared.suppressDiskFlush = true;
    final mem = ThemeAwareSettingsService.inMemory();
    ThemeController.instance.resetForTest(settings: mem);
    VisualizerPrefs.instance.resetForTest(settings: mem);
  });

  group('Task 0 — Test Isolation & Zero-Side-Effect Seams', () {
    test(
      'SettingsService.inMemory roundtrips JSON in RAM without touching disk',
      () async {
        final svc = SettingsService.inMemory({'masterEnabled': true});
        final loaded = await svc.load();
        expect(loaded?['masterEnabled'], isTrue);

        await svc.save({'masterEnabled': false, 'fxType': 1});
        final updated = await svc.load();
        expect(updated?['masterEnabled'], isFalse);
        expect(updated?['fxType'], equals(1));

        svc.saveSync({'syncKey': 42});
        expect((await svc.load())?['syncKey'], equals(42));
      },
    );

    testWidgets('ViperState.forTest runs & disposes with zero pending timers', (
      tester,
    ) async {
      final viper = await pumpStudioWidget(tester, const SizedBox.expand());

      viper.masterEnabled = false;
      viper.fxType = 1;
      viper.setMonitorMode(1);
      viper.switchAbSlot(1);
      final stepped = viper.stepPreset(1);

      expect(viper.masterEnabled, isFalse);
      expect(viper.fxType, equals(1));
      expect(viper.monitorMode, equals(1));
      expect(viper.abActiveIsB, isTrue);
      expect(stepped, equals('Studio Reference'));
      expect(viper.activePresetName, equals('Studio Reference'));
    });
  });

  group('Task 1 — Studio Theme System, ViperThemeScope & WCAG AA Contrast', () {
    double contrastRatio(Color fg, Color bg) {
      final l1 = fg.computeLuminance();
      final l2 = bg.computeLuminance();
      final hi = l1 > l2 ? l1 : l2;
      final lo = l1 > l2 ? l2 : l1;
      return (hi + 0.05) / (lo + 0.05);
    }

    test(
      'ViperTheme catalog has 16 curated themes (Console, Pure OLED, Pastel Studio & Mastering Lab) with legacy migration',
      () {
        expect(ViperTheme.themes.length, equals(16));
        expect(ViperTheme.themes.first.id, equals('studioConsole'));

        final studio = ViperTheme.themes
            .where((t) => t.isStudio)
            .toList();
        final oled = ViperTheme.themes.where((t) => t.isOled).toList();
        expect(studio.length, equals(11));
        expect(oled.length, equals(5));

        for (final id in const [
          'studioConsole',
          'consoleSteel',
          'studioAmberGraphite',
          'studioWarmTitanium',
        ]) {
          final t = ViperTheme.byId(id);
          expect(t, isNotNull, reason: 'Missing console theme $id');
          expect(t!.isStudio, isTrue);
          expect(t.isOled, isFalse);
          expect(t.background, isNot(equals(const Color(0xFF000000))));
        }

        for (final oledId in const [
          'bloodRed',
          'oledWhite',
          'electricCyan',
          'solarAmber',
        ]) {
          final t = ViperTheme.byId(oledId);
          expect(t, isNotNull, reason: 'Missing OLED theme $oledId');
          expect(t!.isOled, isTrue);
          expect(t.isStudio, isFalse);
        }

        // Retired legacy IDs migrate cleanly onto the closest curated theme
        expect(ViperTheme.byId('studioGraphite')?.id, equals('studioConsole'));
        expect(ViperTheme.byId('studioCobalt')?.id, equals('consoleSteel'));
        expect(ViperTheme.byId('studioTitanium')?.id, equals('studioWarmTitanium'));
        expect(ViperTheme.byId('obsidianViolet')?.id, equals('oledWhite'));
        expect(ViperTheme.byId('dspClassic')?.id, equals('electricCyan'));
        expect(ViperTheme.byId('graphiteMono')?.id, equals('oledWhite'));
      },
    );

    test(
      'WCAG AA contrast >= 4.5:1 for text & onAccent across all 8 curated themes',
      () async {
        final mem = ThemeAwareSettingsService.inMemory();
        for (final theme in ViperTheme.themes) {
          final id = theme.id;
          ThemeController.instance.resetForTest(settings: mem, themeId: id);
          final t = ThemeController.instance.current;
          expect(
            contrastRatio(t.enabledText, t.cardBackground),
            greaterThanOrEqualTo(4.5),
            reason: '$id enabledText on cardBackground',
          );
          expect(
            contrastRatio(t.subtitleText, t.cardBackground),
            greaterThanOrEqualTo(4.5),
            reason: '$id subtitleText on cardBackground',
          );
          expect(
            contrastRatio(AppColors.onAccent, t.accent),
            greaterThanOrEqualTo(4.5),
            reason: '$id onAccent on accent',
          );
          expect(AppColors.meterWell, equals(t.meterWell));
          expect(AppColors.surfaceElevated, equals(t.surfaceElevated));
          expect(AppColors.divider, equals(t.divider));
        }
      },
    );

    test(
      'ThemeAwareSettingsService preserves themeId, vizCollapsed & vizHeightPreset across saves',
      () async {
        final svc = ThemeAwareSettingsService.inMemory({
          'themeId': 'studioConsole',
          'vizCollapsed': true,
          'vizHeightPreset': 2,
        });
        await svc.load();
        await svc.save({'masterEnabled': true});
        final after = await svc.load();
        expect(after?['themeId'], equals('studioConsole'));
        expect(after?['vizCollapsed'], isTrue);
        expect(after?['vizHeightPreset'], equals(2));
      },
    );

    testWidgets(
      'ViperThemeScope rebuilds descendants without unmounting stateful children',
      (tester) async {
        int mountCount = 0;
        String observedTheme = '';
        await tester.pumpWidget(
          ViperThemeScope(
            controller: ThemeController.instance,
            child: Builder(
              builder: (ctx) {
                observedTheme = ViperThemeScope.of(ctx).current.id;
                return _MountCounterWidget(onMount: () => mountCount++);
              },
            ),
          ),
        );
        expect(mountCount, equals(1));
        expect(observedTheme, equals('studioConsole'));

        await ThemeController.instance.setTheme('bloodRed');
        await tester.pump();
        expect(observedTheme, equals('bloodRed'));
        expect(mountCount, equals(1)); // State preserved — ZERO unmount!
      },
    );
  });

  group(
    'Task 2 — StudioTextCache, StudioKnob, EqFilterShape, EffectCard & ResponsiveRackGrid',
    () {
      test(
        'StudioTextCache caches hits and bounds entries with safe eviction',
        () {
          StudioTextCache.clear();
          const s1 = TextStyle(fontSize: 10, color: Color(0xFFFFFFFF));
          const s2 = TextStyle(fontSize: 10, color: Color(0xFFE5A93B));

          final a = StudioTextCache.get('0 dB', s1);
          final b = StudioTextCache.get('0 dB', s1);
          final c = StudioTextCache.get('0 dB', s2);
          expect(identical(a, b), isTrue);
          expect(identical(a, c), isFalse);

          for (int i = 0; i < 240; i++) {
            StudioTextCache.get('lbl_$i', s1);
          }
          expect(
            StudioTextCache.length,
            lessThanOrEqualTo(StudioTextCache.maxEntries),
          );
          StudioTextCache.clear();
          expect(StudioTextCache.length, equals(0));
        },
      );

      test(
        'StudioKnob math handles linear, logarithmic, min<=0 guard, min==max & clamping',
        () {
          // Linear & clamping
          expect(StudioKnob.valueToNorm(50, 0, 100), closeTo(0.5, 1e-6));
          expect(StudioKnob.valueToNorm(-10, 0, 100), equals(0.0));
          expect(StudioKnob.valueToNorm(150, 0, 100), equals(1.0));
          expect(StudioKnob.normToValue(0.5, -24, 24), closeTo(0.0, 1e-6));

          // Logarithmic frequency 20..20000 Hz (geometric midpoint ~632.45 Hz)
          final midHz = StudioKnob.normToValue(
            0.5,
            20,
            20000,
            logarithmic: true,
          );
          expect(midHz, closeTo(632.455, 0.5));
          expect(
            StudioKnob.valueToNorm(midHz, 20, 20000, logarithmic: true),
            closeTo(0.5, 1e-4),
          );

          // Logarithmic Q 0.1..10.0 (midpoint 1.0)
          expect(
            StudioKnob.normToValue(0.5, 0.1, 10.0, logarithmic: true),
            closeTo(1.0, 1e-4),
          );

          // Degenerate / min <= 0 log guards — MUST NEVER return NaN or Infinity
          final badLog = StudioKnob.valueToNorm(0, 0, 100, logarithmic: true);
          final badLogInv = StudioKnob.normToValue(
            0.5,
            -10,
            100,
            logarithmic: true,
          );
          final zeroSpan = StudioKnob.valueToNorm(5, 5, 5);
          final zeroSpanInv = StudioKnob.normToValue(0.5, 5, 5);
          expect(badLog.isFinite, isTrue);
          expect(badLogInv.isFinite, isTrue);
          expect(zeroSpan, equals(0.0));
          expect(zeroSpanInv, equals(5.0));
        },
      );

      testWidgets(
        'StudioKnob vertical drag, double-click reset & disabled state',
        (tester) async {
          double current = 0.0;
          await pumpStudioWidget(
            tester,
            StatefulBuilder(
              builder: (ctx, setState) => Center(
                child: StudioKnob(
                  label: 'GAIN',
                  value: current,
                  min: -24.0,
                  max: 24.0,
                  defaultValue: 0.0,
                  bipolar: true,
                  unit: 'dB',
                  onChanged: (v) => setState(() => current = v),
                ),
              ),
            ),
          );

          // Drag upward to increase gain
          final knob = find.byType(StudioKnob);
          await tester.drag(knob, const Offset(0, -45));
          await tester.pump();
          expect(current, greaterThan(4.0));

          // Double-tap resets to defaultValue (0.0)
          await tester.tap(knob);
          await tester.pump(const Duration(milliseconds: 50));
          await tester.tap(knob);
          await tester.pumpAndSettle();
          expect(current, closeTo(0.0, 1e-6));
        },
      );

      test(
        'EqFilterShape maps PEQ (0..8) and DynEQ (0..7) 1:1 with StudioEqNode',
        () {
          for (int i = 0; i <= 8; i++) {
            final shape = EqFilterShape.fromPeqType(i);
            expect(shape.toPeqType(), equals(i));
            if (i == 8) {
              expect(shape, equals(EqFilterShape.tiltShelf));
            } else {
              expect(
                shape.ddcFilterType,
                equals(StudioEqNode.fromPeqTypeIndex(i)),
              );
            }
          }
          for (int i = 0; i <= 7; i++) {
            final shape = EqFilterShape.fromDynEqType(i);
            expect(shape.toDynEqType(), equals(i));
            if (i == 7) {
              expect(shape, equals(EqFilterShape.tiltShelf));
            } else {
              expect(
                shape.ddcFilterType,
                equals(StudioEqNode.fromDynEqTypeIndex(i)),
              );
            }
          }
        },
      );

      testWidgets('EqFilterShapeIcon renders all 9 shapes cleanly', (
        tester,
      ) async {
        await pumpStudioWidget(
          tester,
          Wrap(
            children: [
              for (final s in EqFilterShape.values)
                EqFilterShapeIcon(shape: s, selected: s == EqFilterShape.bell),
            ],
          ),
        );
        expect(find.byType(EqFilterShapeIcon), findsNWidgets(9));
      });

      testWidgets(
        'EffectCard renders EXACTLY ONE ON/OFF ToggleSwitch + ON/OFF label (no duplicate left power toggle)',
        (tester) async {
          bool enabled = false;
          await pumpStudioWidget(
            tester,
            StatefulBuilder(
              builder: (ctx, setState) => EffectCard(
                title: 'ViPER Bass',
                subtitle: 'Natural sub-harmonic enhancement',
                enabled: enabled,
                initiallyExpanded: true,
                onToggle: (v) => setState(() => enabled = v),
                child: const SizedBox(height: 40),
              ),
            ),
          );
          expect(find.byType(ToggleSwitch), findsOneWidget);
          expect(
            find.byKey(const ValueKey('effect_card_power_ViPER Bass')),
            findsNothing,
          );
          expect(find.text('OFF'), findsOneWidget);

          // Toggle ON via the single explicit ToggleSwitch
          await tester.tap(
            find.byKey(const ValueKey('effect_card_toggle_ViPER Bass')),
          );
          await tester.pump(const Duration(milliseconds: 150));
          expect(enabled, isTrue);
          expect(find.text('ON'), findsOneWidget);

          // Toggle OFF via the same single ToggleSwitch
          await tester.tap(
            find.byKey(const ValueKey('effect_card_toggle_ViPER Bass')),
          );
          await tester.pump(const Duration(milliseconds: 150));
          expect(enabled, isFalse);
          expect(find.text('OFF'), findsOneWidget);
        },
      );

      testWidgets(
        'ResponsiveRackGrid renders strict 1-column vertical stack at both 920px and 760px without overflow',
        (tester) async {
          final cards = List.generate(
            4,
            (i) => EffectCard(
              title: 'Module $i',
              enabled: i.isEven,
              initiallyExpanded: true,
              onToggle: (_) {},
              child: const SizedBox(height: 60),
            ),
          );

          for (final w in const [920.0, 760.0]) {
            await pumpStudioWidget(
              tester,
              SingleChildScrollView(child: ResponsiveRackGrid(children: cards)),
              size: Size(w, 600),
            );
            expect(tester.takeException(), isNull);
            // Strict single-column vertical stacking at every width
            final r0 = tester.getRect(find.byType(EffectCard).at(0));
            final r1 = tester.getRect(find.byType(EffectCard).at(1));
            expect((r0.left - r1.left).abs(), lessThan(0.1));
            expect((r0.width - r1.width).abs(), lessThan(0.1));
            expect(r1.top, greaterThanOrEqualTo(r0.bottom - 0.1));
          }
        },
      );
    },
  );

  group('Task 3 — MasterMeterBridge (60 fps Vertical Meters & Control Room)', () {
    test(
      'MasterMeterBridge.dbToMeterFrac clamps safely on NaN, Infinity & extreme dB',
      () {
        expect(MasterMeterBridge.dbToMeterFrac(-96.0), equals(0.0));
        expect(MasterMeterBridge.dbToMeterFrac(-60.0), equals(0.0));
        expect(MasterMeterBridge.dbToMeterFrac(-30.0), closeTo(0.5, 1e-6));
        expect(MasterMeterBridge.dbToMeterFrac(0.0), equals(1.0));
        expect(MasterMeterBridge.dbToMeterFrac(6.0), equals(1.0));
        expect(MasterMeterBridge.dbToMeterFrac(double.nan), equals(0.0));
        expect(
          MasterMeterBridge.dbToMeterFrac(double.negativeInfinity),
          equals(0.0),
        );
        expect(MasterMeterBridge.dbToMeterFrac(double.infinity), equals(1.0));
      },
    );

    testWidgets(
      'MasterMeterBridge renders cleanly at 306px, 418px, 520px & 720px with silent and NaN stats',
      (tester) async {
        for (final h in const [306.0, 418.0, 520.0, 720.0]) {
          final viper = await pumpStudioWidget(
            tester,
            Align(
              alignment: Alignment.centerRight,
              child: SizedBox(
                height: h,
                child: MasterMeterBridge(
                  key: ValueKey('mmb_vu_$h'),
                  systemVolume: 0.75,
                  onSystemVolumeChanged: (_) {},
                  onToggleMute: () {},
                ),
              ),
            ),
            size: Size(400, h),
          );
          expect(
            tester.takeException(),
            isNull,
            reason: 'Overflow at height $h',
          );

          // Inject toxic NaN / Infinity SharedStats -> MUST NOT crash painter!
          viper.statsNotifier.value = SharedStats(
            outputPeakL: double.nan,
            outputPeakR: double.infinity,
            outputRmsL: double.negativeInfinity,
            truePeakDbL: double.infinity,
            truePeakDbR: double.nan,
            truePeakGrDb: double.nan,
            lufsMomentary: double.negativeInfinity,
          );
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'NaN crash at height $h',
          );
        }
      },
    );

    testWidgets(
      'MasterMeterBridge Control Room toggles MONO, SIDE, DIM, ØR cleanly',
      (tester) async {
        final viper = await pumpStudioWidget(
          tester,
          Align(
            alignment: Alignment.centerRight,
            child: MasterMeterBridge(
              systemVolume: 0.65,
              onSystemVolumeChanged: (_) {},
              onToggleMute: () {},
            ),
          ),
          size: const Size(400, 620),
        );

        await tester.tap(find.text('MONO'));
        await tester.pump();
        expect(viper.monitorMode, equals(1));
        await tester.tap(find.text('MONO'));
        await tester.pump();
        expect(viper.monitorMode, equals(0));

        await tester.tap(find.text('SIDE'));
        await tester.pump();
        expect(viper.monitorMode, equals(2));

        await tester.tap(find.text('DIM'));
        await tester.pump();
        expect(viper.monitorMode, equals(7));

        await tester.tap(find.text('ØR'));
        await tester.pump();
        expect(viper.monitorMode, equals(6));
      },
    );
  });

  group('Task 4 — Hero Mastering Equalizer & Docked Rotary Band Inspector', () {
    testWidgets(
      'EqualizerPage renders full-bleed GraphicEqCurve + EqBandInspector across 1000x580, 740x460, 640x380',
      (tester) async {
        for (final sz in const [
          Size(1000, 580),
          Size(740, 460),
          Size(640, 380),
        ]) {
          await pumpStudioWidget(tester, const EqualizerPage(), size: sz);
          expect(tester.takeException(), isNull, reason: 'Overflow at $sz');
          expect(find.byType(GraphicEqCurve), findsOneWidget);
          expect(find.byType(EqBandInspector), findsOneWidget);
          expect(
            tester.getSize(find.byType(EqBandInspector)).height,
            lessThan(sz.width < 680 ? 220.0 : 140.0),
          );
          expect(find.byType(StudioKnob), findsAtLeastNWidgets(3));
        }
      },
    );

    testWidgets(
      'EqualizerPage safely handles 0 bands, 1 band, band deletion, & PEQ/DynEQ/ArbEQ sub-tabs',
      (tester) async {
        final viper = await pumpStudioWidget(
          tester,
          const EqualizerPage(),
          size: const Size(1000, 580),
        );

        // Switch to Dynamic EQ -> DynEqBandInspector mounts with 6 rotary knobs
        await tester.tap(find.text('Dynamic EQ'));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(DynEqBandInspector), findsOneWidget);
        expect(find.byType(StudioKnob), findsAtLeastNWidgets(6));

        // Switch to Arbitrary FIR
        await tester.tap(find.text('Arbitrary FIR'));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Apply'), findsOneWidget);

        // Return to Parametric EQ and stress-test 0 bands & 1 band
        await tester.tap(find.text('Parametric EQ'));
        await tester.pump();
        viper.update((s) => s.eq.peqBands = []);
        await tester.pump();
        expect(tester.takeException(), isNull);

        viper.update(
          (s) => s.eq.peqBands = [
            PeqBand(frequency: 1000, gain: 3.0, q: 1.4, typeIndex: 5),
          ],
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(EqBandInspector), findsOneWidget);
      },
    );

    testWidgets(
      'EqualizerPage exposes EXACTLY ONE ON/OFF ToggleSwitch per engine (zero duplicate tab power buttons)',
      (tester) async {
        final viper = await pumpStudioWidget(
          tester,
          const EqualizerPage(),
          size: const Size(1000, 580),
        );

        // Zero duplicate tab power buttons!
        expect(find.byKey(const ValueKey('eq_tab_power_peq')), findsNothing);
        expect(find.byKey(const ValueKey('eq_tab_power_dyneq')), findsNothing);
        expect(find.byKey(const ValueKey('eq_tab_power_arbeq')), findsNothing);

        // 1. Parametric EQ — exactly ONE ToggleSwitch
        expect(find.byType(ToggleSwitch), findsOneWidget);
        expect(find.byKey(const ValueKey('peq_enable_switch')), findsOneWidget);
        final initialPeq = viper.active.eq.enabled;
        await tester.tap(find.byKey(const ValueKey('peq_enable_switch')));
        await tester.pump(const Duration(milliseconds: 150));
        expect(viper.active.eq.enabled, equals(!initialPeq));

        // 2. Dynamic EQ — exactly ONE ToggleSwitch
        await tester.tap(find.text('Dynamic EQ'));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(ToggleSwitch), findsOneWidget);
        expect(
          find.byKey(const ValueKey('dyneq_enable_switch')),
          findsOneWidget,
        );
        final initialDyn = viper.active.dynamicEq.enabled;
        await tester.tap(find.byKey(const ValueKey('dyneq_enable_switch')));
        await tester.pump(const Duration(milliseconds: 150));
        expect(viper.active.dynamicEq.enabled, equals(!initialDyn));

        // 3. Arbitrary FIR — exactly ONE ToggleSwitch
        await tester.tap(find.text('Arbitrary FIR'));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(ToggleSwitch), findsOneWidget);
        expect(
          find.byKey(const ValueKey('arbeq_enable_switch')),
          findsOneWidget,
        );
        final initialArb = viper.active.arbEq.enabled;
        await tester.tap(find.byKey(const ValueKey('arbeq_enable_switch')));
        await tester.pump(const Duration(milliseconds: 150));
        expect(viper.active.arbEq.enabled, equals(!initialArb));
      },
    );

    testWidgets(
      'LiveprogPage exposes explicit ON/OFF ToggleSwitch even before selecting a script',
      (tester) async {
        final viper = await pumpStudioWidget(
          tester,
          const LiveprogPage(),
          size: const Size(1000, 580),
        );
        expect(
          find.byKey(const ValueKey('liveprog_enable_switch')),
          findsOneWidget,
        );
        final before = viper.active.liveprog.enabled;
        await tester.tap(find.byKey(const ValueKey('liveprog_enable_switch')));
        await tester.pump(const Duration(milliseconds: 150));
        expect(viper.active.liveprog.enabled, equals(!before));
      },
    );
  });

  group('Task 5 — Collapsible Bottom Studio Analyzer Dock', () {
    test(
      'VisualizerPrefs roundtrips vizCollapsed and vizHeightPreset via toPrefsMap/applyPrefsMap',
      () {
        final prefs = VisualizerPrefs.instance;
        prefs.resetForTest();
        expect(prefs.vizCollapsed, isFalse);
        expect(prefs.vizHeightPreset, equals(0));

        prefs.update(() {
          prefs.vizCollapsed = true;
          prefs.vizHeightPreset = 2;
        });
        final map = prefs.toPrefsMap();
        expect(map['vizCollapsed'], isTrue);
        expect(map['vizHeightPreset'], equals(2));

        prefs.resetForTest();
        prefs.applyPrefsMap(map);
        expect(prefs.vizCollapsed, isTrue);
        expect(prefs.vizHeightPreset, equals(2));

        // Out-of-bounds clamping safety
        prefs.applyPrefsMap({'vizHeightPreset': 99, 'vizCollapsed': false});
        expect(prefs.vizHeightPreset, equals(2));
        expect(prefs.vizCollapsed, isFalse);
      },
    );

    testWidgets(
      'VisualizerBar renders at 800px & 620px in Spectrum + Freq Analysis, collapses to 26px removing CustomPaint',
      (tester) async {
        final prefs = VisualizerPrefs.instance;
        prefs.resetForTest();

        for (final width in const [800.0, 620.0]) {
          prefs.update(() {
            prefs.vizMode = 3;
            prefs.vizCollapsed = false;
            prefs.vizHeightPreset = 0;
          });
          await pumpStudioWidget(
            tester,
            const Align(
              alignment: Alignment.bottomCenter,
              child: VisualizerBar(),
            ),
            size: Size(width, 320),
          );
          expect(
            tester.takeException(),
            isNull,
            reason: 'Spectrum overflow at $width',
          );
          expect(find.byType(CustomPaint), findsWidgets);

          // Switch to Freq Analysis (mode 7) with HOLD [1..8] strip
          prefs.update(() => prefs.vizMode = 7);
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Freq Analysis overflow at $width',
          );
          expect(find.text('HOLD'), findsOneWidget);
        }

        // Cycle height preset 0 -> 1 -> 2 -> 0
        await tester.tap(find.byKey(const ValueKey('viz_height_cycle')));
        await tester.pump();
        expect(prefs.vizHeightPreset, equals(1));
        await tester.tap(find.byKey(const ValueKey('viz_height_cycle')));
        await tester.pump();
        expect(prefs.vizHeightPreset, equals(2));

        // Collapse dock -> 26px footer bar & zero analyzer canvas mounted inside VisualizerBar
        await tester.tap(find.byKey(const ValueKey('viz_collapse_toggle')));
        await tester.pumpAndSettle();
        expect(prefs.vizCollapsed, isTrue);
        expect(
          tester.getSize(find.byType(VisualizerBar)).height,
          closeTo(26.0, 0.5),
        );
        expect(find.byKey(const ValueKey('viz_analyzer_canvas')), findsNothing);
        final collapsedAnalyzerPainters = tester
            .widgetList<CustomPaint>(
              find.descendant(
                of: find.byType(VisualizerBar),
                matching: find.byType(CustomPaint),
              ),
            )
            .where(
              (cp) =>
                  cp.painter is PrecisionFreqAnalysisPainter ||
                  cp.painter is SpectrumPainter,
            );
        expect(collapsedAnalyzerPainters, isEmpty);

        // Clicking a mode pill while collapsed auto-expands and switches mode
        await tester.tap(find.text('Spectrum'));
        await tester.pumpAndSettle();
        expect(prefs.vizCollapsed, isFalse);
        expect(prefs.vizMode, equals(3));
        expect(
          find.byKey(const ValueKey('viz_analyzer_canvas')),
          findsOneWidget,
        );
        final expandedSpectrumPainters = tester
            .widgetList<CustomPaint>(
              find.descendant(
                of: find.byType(VisualizerBar),
                matching: find.byType(CustomPaint),
              ),
            )
            .where((cp) => cp.painter is SpectrumPainter);
        expect(expandedSpectrumPainters, isNotEmpty);
      },
    );
  });

  group('Task 6 — Studio Workstation Shell (Header, Sidebar & Layout)', () {
    testWidgets(
      'StudioHeader renders without overflow at 800px & 1440px under worst-case flags and drives transport',
      (tester) async {
        bool sidebarCollapsed = false;
        bool meterBridgeVisible = true;
        int presetOpened = 0;
        int driverOpened = 0;

        final viper = ViperState.forTest(
          settings: ThemeAwareSettingsService.inMemory(),
          wiredDeviceInfo: const WiredDeviceInfo(
            id: '{test-usb-dac}',
            name: 'Cyberdrive Feather DAC Pro Ultra Reference',
            enumerator: 'USB',
            sampleRate: 192000,
            validBits: 32,
            containerBits: 32,
            channels: 2,
            isFloat: true,
          ),
          presetFiles: const [
            'Mastering_Warm_Reference_Studio_Profile_v2_40Chars',
            'Broadcast_Flat_ZeroPhase',
          ],
        );
        addTearDown(viper.dispose);
        viper.setEqSoloBand(0);
        viper.setSignalGenerator(mode: 1);

        for (final w in const [800.0, 1000.0, 1440.0]) {
          await pumpStudioWidget(
            tester,
            StatefulBuilder(
              builder: (ctx, setState) => Align(
                alignment: Alignment.topCenter,
                child: StudioHeader(
                  sidebarCollapsed: sidebarCollapsed,
                  onToggleSidebar: () =>
                      setState(() => sidebarCollapsed = !sidebarCollapsed),
                  meterBridgeVisible: meterBridgeVisible,
                  onToggleMeterBridge: () =>
                      setState(() => meterBridgeVisible = !meterBridgeVisible),
                  onOpenPresets: () => presetOpened++,
                  onOpenDriver: () => driverOpened++,
                ),
              ),
            ),
            size: Size(w, 200),
            state: viper,
          );
          expect(
            tester.takeException(),
            isNull,
            reason: 'StudioHeader overflow at ${w}px',
          );
        }

        // Verify worst-case active flags can be cleared with 1 tap
        await tester.tap(find.byKey(const ValueKey('header_eq_solo_flag')));
        await tester.pump();
        expect(viper.eqSoloBandIndex, equals(-1));

        await tester.tap(find.byKey(const ValueKey('header_sig_gen_flag')));
        await tester.pump();
        expect(viper.signalGenMode, equals(0));

        // Toggle A/B slot
        expect(viper.abActiveIsB, isFalse);
        await tester.tap(find.byKey(const ValueKey('header_ab_b')));
        await tester.pump();
        expect(viper.abActiveIsB, isTrue);

        // Toggle HP / SPK
        viper.fxType = 0;
        await tester.pump();
        expect(viper.fxType, equals(0));
        await tester.tap(find.byKey(const ValueKey('header_fx_spk')));
        await tester.pump();
        expect(viper.fxType, equals(1));

        // Toggle Master Power
        final wasMaster = viper.masterEnabled;
        await tester.tap(find.byKey(const ValueKey('header_master_toggle')));
        await tester.pump();
        expect(viper.masterEnabled, equals(!wasMaster));

        // Toggle Meter Bridge & Sidebar callbacks
        await tester.tap(
          find.byKey(const ValueKey('header_meter_bridge_toggle')),
        );
        await tester.pump();
        expect(meterBridgeVisible, isFalse);

        await tester.tap(find.byKey(const ValueKey('header_sidebar_toggle')));
        await tester.pump();
        expect(sidebarCollapsed, isTrue);

        // Driver status & Presets triggers
        await tester.tap(find.byKey(const ValueKey('header_driver_trigger')));
        await tester.pump();
        expect(driverOpened, equals(1));

        await tester.tap(find.byKey(const ValueKey('header_preset_label')));
        await tester.pump();
        expect(presetOpened, equals(1));
      },
    );

    testWidgets(
      'StudioSidebar renders cleanly at 196x418 & 52x418 and switches nav + themes without unmounting state',
      (tester) async {
        ThemeController.instance.resetForTest(
          settings: ThemeAwareSettingsService.inMemory(),
          themeId: 'studioGraphite',
        );
        StudioNavItem selected = StudioNavItem.equalizer;
        int dockCalls = 0;
        int mountCount = 0;

        for (final collapsed in const [false, true]) {
          await pumpStudioWidget(
            tester,
            ViperThemeScope(
              controller: ThemeController.instance,
              child: Row(
                children: [
                  StudioSidebar(
                    selected: selected,
                    collapsed: collapsed,
                    onSelect: (item) => selected = item,
                    onPopOutDock: () => dockCalls++,
                    onOpenAllThemes: () => selected = StudioNavItem.output,
                  ),
                  Expanded(
                    child: _MountCounterWidget(onMount: () => mountCount++),
                  ),
                ],
              ),
            ),
            size: Size(collapsed ? 300 : 500, 418),
          );
          expect(
            tester.takeException(),
            isNull,
            reason: 'Sidebar overflow collapsed=$collapsed',
          );
        }

        // Pump expanded again to test navigation, Pop-Out Dock, and Theme Quick-Switch
        mountCount = 0;
        await pumpStudioWidget(
          tester,
          ViperThemeScope(
            controller: ThemeController.instance,
            child: StatefulBuilder(
              builder: (ctx, setState) => Row(
                children: [
                  StudioSidebar(
                    selected: selected,
                    collapsed: false,
                    onSelect: (item) => setState(() => selected = item),
                    onPopOutDock: () => dockCalls++,
                    onOpenAllThemes: () =>
                        setState(() => selected = StudioNavItem.output),
                  ),
                  Expanded(
                    child: _MountCounterWidget(onMount: () => mountCount++),
                  ),
                ],
              ),
            ),
          ),
          size: const Size(640, 620),
        );
        expect(mountCount, equals(1));

        await tester.tap(find.text('Dynamics & IR'));
        await tester.pump();
        expect(selected, equals(StudioNavItem.dynamics));

        await tester.tap(find.byKey(const ValueKey('sidebar_compact_dock')));
        await tester.pump();
        expect(dockCalls, equals(1));

        // Open Theme Quick-Switch Flyout & select Blood Red -> sibling stays mounted (mountCount == 1)
        await tester.tap(find.byKey(const ValueKey('sidebar_theme_switch')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Blood Red'));
        await tester.pumpAndSettle();
        expect(ThemeController.instance.current.id, equals('bloodRed'));
        expect(mountCount, equals(1));

        // Restore flagship Studio Graphite
        ThemeController.instance.resetForTest(
          settings: ThemeAwareSettingsService.inMemory(),
          themeId: 'studioGraphite',
        );
      },
    );

    testWidgets(
      'StudioWorkstationView lands on Hero Equalizer and auto-hides MeterBridge + VisualizerBar on Studio Tools',
      (tester) async {
        VisualizerPrefs.instance.resetForTest();
        ThemeController.instance.resetForTest(
          settings: ThemeAwareSettingsService.inMemory(),
          themeId: 'studioGraphite',
        );

        for (final sz in const [Size(1280, 720), Size(800, 600)]) {
          final errors = <String>[];
          final prevOnError = FlutterError.onError;
          FlutterError.onError = (details) {
            errors.add(details.toString());
          };
          try {
            await pumpStudioWidget(
              tester,
              ViperThemeScope(
                controller: ThemeController.instance,
                child: StudioWorkstationView(
                  systemVolume: 0.6,
                  onSystemVolumeChanged: (_) {},
                  onToggleMute: () {},
                  onPopOutDock: () {},
                ),
              ),
              size: sz,
            );
          } finally {
            FlutterError.onError = prevOnError;
          }
          expect(
            errors,
            isEmpty,
            reason: 'Shell overflow at $sz:\n${errors.join('\n')}',
          );
          expect(find.byType(EqualizerPage), findsOneWidget);
          expect(find.byType(VisualizerBar), findsOneWidget);
          if (sz.width >= 1040) {
            expect(find.byType(MasterMeterBridge), findsOneWidget);
          } else {
            expect(find.byType(MasterMeterBridge), findsNothing);
          }
        }

        // At 1280x720, navigating to a Studio Tool (Signal Gen) auto-hides MeterBridge & VisualizerBar
        await pumpStudioWidget(
          tester,
          ViperThemeScope(
            controller: ThemeController.instance,
            child: StudioWorkstationView(
              systemVolume: 0.6,
              onSystemVolumeChanged: (_) {},
              onToggleMute: () {},
              onPopOutDock: () {},
            ),
          ),
          size: const Size(1280, 720),
        );
        await tester.tap(find.text('Signal Gen'));
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.takeException(), isNull);
        expect(find.byType(MasterMeterBridge), findsNothing);
        expect(find.byType(VisualizerBar), findsNothing);
        expect(find.byKey(const ValueKey('tool_back_to_eq')), findsOneWidget);

        // Return to Equalizer via compact tool back bar -> MeterBridge & VisualizerBar restored
        await tester.tap(find.byKey(const ValueKey('tool_back_to_eq')));
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.takeException(), isNull);
        expect(find.byType(MasterMeterBridge), findsOneWidget);
        expect(find.byType(VisualizerBar), findsOneWidget);
      },
    );
  });

  group('Task 7 — Studio Rack Pages & All-14-Route 800x600 Hardening', () {
    testWidgets(
      'OutputPage groups all 4 theme families (16 themes) and shows dynamic bg hex',
      (tester) async {
        ThemeController.instance.resetForTest(
          settings: ThemeAwareSettingsService.inMemory(),
          themeId: 'studioConsole',
        );
        await pumpStudioWidget(
          tester,
          ViperThemeScope(
            controller: ThemeController.instance,
            child: const OutputPage(),
          ),
          size: const Size(1000, 700),
        );
        expect(tester.takeException(), isNull);
        expect(find.byType(StudioPageHeader), findsOneWidget);
        await tester.scrollUntilVisible(
          find.textContaining('MASTERING & RACK LAB'),
          300.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pump();
        expect(find.textContaining('PRO-AUDIO CONSOLE (4)'), findsOneWidget);
        expect(find.textContaining('PURE OLED BLACK (5)'), findsOneWidget);
        expect(find.textContaining('PASTEL STUDIO (4)'), findsOneWidget);
        expect(find.textContaining('MASTERING & RACK LAB (3)'), findsOneWidget);
        expect(find.textContaining('#16171B'), findsWidgets);
        expect(find.textContaining('/ #000000'), findsNothing);
      },
    );

    testWidgets(
      'TonePage, SpatialPage & DynamicsPage use StudioPageHeader + ResponsiveRackGrid',
      (tester) async {
        for (final page in const <Widget>[
          TonePage(),
          SpatialPage(),
          DynamicsPage(),
        ]) {
          await pumpStudioWidget(tester, page, size: const Size(1000, 640));
          expect(
            tester.takeException(),
            isNull,
            reason: 'Error on ${page.runtimeType}',
          );
          expect(find.byType(StudioPageHeader), findsOneWidget);
          expect(find.byType(ResponsiveRackGrid), findsWidgets);
        }
      },
    );

    testWidgets(
      'All 14 workspace & studio-tool routes render cleanly at narrow 800x600 & wide 1280x720 with zero overflow',
      (tester) async {
        ThemeController.instance.resetForTest(
          settings: ThemeAwareSettingsService.inMemory(),
          themeId: 'studioGraphite',
        );

        final routes = <(String, Widget, Size)>[
          ('EqualizerPage', const EqualizerPage(), const Size(748, 418)),
          ('DynamicsPage', const DynamicsPage(), const Size(748, 418)),
          ('TonePage', const TonePage(), const Size(748, 418)),
          ('SpatialPage', const SpatialPage(), const Size(748, 418)),
          ('LiveprogPage', const LiveprogPage(), const Size(748, 418)),
          ('OutputPage', const OutputPage(), const Size(748, 418)),
          ('PresetPage', const PresetPage(), const Size(748, 418)),
          ('AutoEqScreen', const AutoEqScreen(), const Size(748, 518)),
          ('DdcToolboxScreen', const DdcToolboxScreen(), const Size(748, 518)),
          (
            'ConvolverStudioScreen',
            const ConvolverStudioScreen(),
            const Size(748, 518),
          ),
          (
            'SignalChainScreen',
            const SignalChainScreen(),
            const Size(748, 518),
          ),
          (
            'SignalGeneratorScreen',
            const SignalGeneratorScreen(),
            const Size(748, 518),
          ),
          ('DevicesPage', const DevicesPage(), const Size(748, 418)),
          ('DriverPage', const DriverPage(), const Size(748, 418)),
        ];

        for (final (name, widget, narrowSize) in routes) {
          for (final sz in [narrowSize, const Size(1000, 640)]) {
            final errors = <String>[];
            final prev = FlutterError.onError;
            FlutterError.onError = (d) => errors.add(d.exceptionAsString());
            try {
              await pumpStudioWidget(
                tester,
                ViperThemeScope(
                  controller: ThemeController.instance,
                  child: widget,
                ),
                size: sz,
              );
            } finally {
              FlutterError.onError = prev;
            }
            expect(
              errors,
              isEmpty,
              reason: 'Overflow/Error in $name at $sz:\n${errors.join('\n')}',
            );
          }
        }
      },
    );
  });

  group('Code Review Regression Suite — Critical & Important Guards', () {
    testWidgets(
      'Sidebar toggle expands & collapses cleanly at default 1100x720 with zero mid-animation overflow',
      (tester) async {
        VisualizerPrefs.instance.resetForTest();
        ThemeController.instance.resetForTest(
          settings: ThemeAwareSettingsService.inMemory(),
          themeId: 'studioGraphite',
        );
        await pumpStudioWidget(
          tester,
          ViperThemeScope(
            controller: ThemeController.instance,
            child: StudioWorkstationView(
              systemVolume: 0.5,
              onSystemVolumeChanged: (_) {},
              onToggleMute: () {},
              onPopOutDock: () {},
            ),
          ),
          size: const Size(1100, 720),
        );
        expect(tester.takeException(), isNull);
        // At 1100px (< 1120px), sidebar starts compact (52px)
        expect(
          tester.getSize(find.byType(StudioSidebar)).width,
          closeTo(52.0, 0.5),
        );

        // Clicking header_sidebar_toggle MUST expand sidebar to 196px without mid-animation overflow
        await tester.tap(find.byKey(const ValueKey('header_sidebar_toggle')));
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          tester.takeException(),
          isNull,
          reason: 'Mid-animation sidebar overflow',
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byType(StudioSidebar)).width,
          closeTo(196.0, 0.5),
        );

        // Clicking again collapses cleanly back to 52px
        await tester.tap(find.byKey(const ValueKey('header_sidebar_toggle')));
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          tester.takeException(),
          isNull,
          reason: 'Mid-animation collapse overflow',
        );
        await tester.pumpAndSettle();
        expect(
          tester.getSize(find.byType(StudioSidebar)).width,
          closeTo(52.0, 0.5),
        );
      },
    );

    testWidgets(
      'Theme Quick-Switch shows all 8 curated themes and repaints cached const EqualizerPage + VisualizerBar',
      (tester) async {
        VisualizerPrefs.instance.resetForTest();
        ThemeController.instance.resetForTest(
          settings: ThemeAwareSettingsService.inMemory(),
          themeId: 'studioConsole',
        );
        await pumpStudioWidget(
          tester,
          ViperThemeScope(
            controller: ThemeController.instance,
            child: StudioWorkstationView(
              systemVolume: 0.5,
              onSystemVolumeChanged: (_) {},
              onToggleMute: () {},
              onPopOutDock: () {},
            ),
          ),
          size: const Size(1280, 720),
        );

        // Open Theme Quick-Switch Flyout & verify all 4 Console + 4 OLED curated themes appear
        await tester.tap(find.byKey(const ValueKey('sidebar_theme_switch')));
        await tester.pumpAndSettle();
        for (final name in const [
          'Studio Console',
          'Console Brushed Steel',
          'Studio Amber Graphite',
          'Studio Warm Titanium',
          'Blood Red',
          'Pure OLED White',
          'Electric Cyan',
          'Solar Amber',
        ]) {
          expect(
            find.text(name),
            findsWidgets,
            reason: 'Missing quick-switch theme "$name"',
          );
        }

        // Scroll Blood Red into view inside scrollable flyout and switch to Blood Red
        await tester.ensureVisible(find.text('Blood Red').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Blood Red').last);
        await tester.pumpAndSettle();
        expect(ThemeController.instance.current.id, equals('bloodRed'));
        expect(AppColors.meterWell, equals(const Color(0xFF000000)));
        final vizContainer = tester.widget<AnimatedContainer>(
          find
              .descendant(
                of: find.byType(VisualizerBar),
                matching: find.byType(AnimatedContainer),
              )
              .first,
        );
        expect(
          (vizContainer.decoration as BoxDecoration).color,
          equals(const Color(0xFF000000)),
        );

        // Restore Studio Graphite
        ThemeController.instance.resetForTest(
          settings: ThemeAwareSettingsService.inMemory(),
          themeId: 'studioGraphite',
        );
      },
    );

    testWidgets(
      'Deleting PEQ band 0 while band 2 is soloed shifts eqSoloBandIndex from 2 to 1',
      (tester) async {
        final viper = await pumpStudioWidget(
          tester,
          ViperThemeScope(
            controller: ThemeController.instance,
            child: const EqualizerPage(),
          ),
          size: const Size(1000, 580),
        );
        viper.setEqSoloBand(2);
        await tester.pump();
        expect(viper.eqSoloBandIndex, equals(2));

        final countBefore = viper.active.eq.peqBands.length;
        await tester.tap(find.byKey(const ValueKey('peq_delete_band_0')));
        await tester.pump();
        expect(viper.active.eq.peqBands.length, equals(countBefore - 1));
        expect(viper.eqSoloBandIndex, equals(1));
      },
    );

    test(
      'SettingsService.patchSync preserves unrelated top-level keys (themeId, masterEnabled)',
      () async {
        final store = ThemeAwareSettingsService.inMemory({
          'masterEnabled': true,
          'themeId': 'bloodRed',
        });
        VisualizerPrefs.instance.resetForTest(settings: store);
        VisualizerPrefs.instance.update(() {
          VisualizerPrefs.instance.vizCollapsed = true;
          VisualizerPrefs.instance.vizHeightPreset = 2;
        });
        final loaded = await store.load();
        expect(loaded?['masterEnabled'], isTrue);
        expect(loaded?['themeId'], equals('bloodRed'));
        expect(loaded?['vizCollapsed'], isTrue);
        expect(loaded?['vizHeightPreset'], equals(2));
      },
    );

    test(
      'ThemeAwareSettingsService.patch updates _preservedAuxKeys so later DSP saves never revert setTheme()',
      () async {
        final store = ThemeAwareSettingsService.inMemory({
          'themeId': 'studioConsole',
          'masterEnabled': true,
        });
        ThemeController.instance.resetForTest(
          settings: store,
          themeId: 'studioConsole',
        );
        await store.load();
        await ThemeController.instance.setTheme('bloodRed');
        // Now simulate ViperState.saveSettings() writing a full DSP map without themeId
        await store.save({'masterEnabled': false});
        final after = await store.load();
        expect(after?['themeId'], equals('bloodRed'));
        expect(after?['masterEnabled'], isFalse);
      },
    );
  });

  group('Pro-Audio DAW/VST Console Redesign & VirusTotal Cleanliness Suite', () {
    testWidgets(
      'StudioStripMeterDock renders cleanly at 1280x186, 820x136, 620x136, and 480x118 with NaN stats & genre switch',
      (tester) async {
        final prefs = VisualizerPrefs.instance;
        prefs.resetForTest();
        expect(prefs.vizMode, equals(10));
        expect(prefs.vizStripGenre, equals('EDM'));

        for (final sz in const [
          Size(1280, 186),
          Size(820, 136),
          Size(620, 136),
          Size(480, 118),
        ]) {
          final viper = await pumpStudioWidget(
            tester,
            const StudioStripMeterDock(),
            size: sz,
          );
          expect(
            tester.takeException(),
            isNull,
            reason: 'StudioStripMeterDock overflow at $sz',
          );

          // Inject toxic NaN / Infinity SharedStats -> MUST NOT crash
          viper.statsNotifier.value = SharedStats(
            outputPeakL: double.nan,
            outputPeakR: double.infinity,
            outputRmsL: double.negativeInfinity,
            outputRmsR: double.nan,
            lufsMomentary: double.nan,
            lufsShortTerm: double.negativeInfinity,
            truePeakDbL: double.infinity,
            truePeakDbR: double.nan,
            corrOverall: double.nan,
            visualizerBandsL: List.filled(128, double.nan),
            visualizerBandsR: List.filled(128, double.infinity),
            waveformL: List.filled(128, double.nan),
            waveformR: List.filled(128, double.infinity),
            stereoL: List.filled(128, double.nan),
            stereoR: List.filled(128, double.infinity),
          );
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'StudioStripMeterDock NaN crash at $sz',
          );
        }

        // Cycle genre corridor EDM -> Pop and verify persistence via ThemeAwareSettingsService
        final store = ThemeAwareSettingsService.inMemory({
          'masterEnabled': true,
        });
        prefs.resetForTest(settings: store);
        await pumpStudioWidget(
          tester,
          const StudioStripMeterDock(),
          size: const Size(1000, 140),
        );
        await tester.tap(find.byKey(const ValueKey('strip_tonal_genre_btn')));
        await tester.pump();
        expect(prefs.vizStripGenre, equals('Pop'));
        final saved = await store.load();
        expect(saved?['vizMode'], equals(10));
        expect(saved?['vizStripGenre'], equals('Pop'));
      },
    );

    testWidgets(
      'EqualizerPage switches to 10-Band Matrix keeping ToggleSwitch == 1 across 0..10 bands',
      (tester) async {
        final viper = await pumpStudioWidget(
          tester,
          ViperThemeScope(
            controller: ThemeController.instance,
            child: const EqualizerPage(),
          ),
          size: const Size(1000, 580),
        );
        expect(find.byType(ToggleSwitch), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('eq_view_matrix')));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('peq_10band_matrix')), findsOneWidget);
        // HARD INVARIANT: STILL EXACTLY ONE ToggleSwitch!
        expect(find.byType(ToggleSwitch), findsOneWidget);

        // Toggle Band 1 via illuminated matrix button
        final beforeEn = viper.active.eq.peqBands[0].enabled;
        await tester.tap(find.byKey(const ValueKey('matrix_band_toggle_0')));
        await tester.pump();
        expect(viper.active.eq.peqBands[0].enabled, equals(!beforeEn));

        // 0 bands safety in 10-Band Matrix
        viper.update((s) => s.eq.peqBands = []);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(ToggleSwitch), findsOneWidget);
      },
    );

    testWidgets(
      'MasterMeterBridge stays dedicated vertical LED/GR bridge with NO analog VU toggle across 306..720px and NaN stats',
      (tester) async {
        for (final h in const [306.0, 418.0, 520.0, 720.0]) {
          final viper = await pumpStudioWidget(
            tester,
            Align(
              alignment: Alignment.centerRight,
              child: SizedBox(
                height: h,
                child: MasterMeterBridge(
                  key: ValueKey('mmb_led_$h'),
                  systemVolume: 0.75,
                  onSystemVolumeChanged: (_) {},
                  onToggleMute: () {},
                ),
              ),
            ),
            size: Size(400, h),
          );
          // Right narrow vertical column must NEVER cram an analog VU dial toggle
          expect(
            find.byKey(const ValueKey('master_meter_mode_toggle')),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byType(MasterMeterBridge),
              matching: find.text('VU'),
            ),
            findsNothing,
          );
          expect(
            tester.takeException(),
            isNull,
            reason: 'MasterMeterBridge overflow at height $h',
          );

          viper.statsNotifier.value = SharedStats(
            outputVuL: double.nan,
            outputVuR: double.infinity,
            outputPeakL: double.nan,
            outputPeakR: double.infinity,
            outputRmsL: double.nan,
            outputRmsR: double.negativeInfinity,
            truePeakGrDb: double.nan,
          );
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'MasterMeterBridge NaN crash at height $h',
          );
        }
      },
    );

    testWidgets(
      'VuMeterPainter Cream Analog VU & Analog VU Needle keep arc & needle strictly inside bounds across all aspect ratios',
      (tester) async {
        expect(VisualizerPrefs.vuStyles, contains('Cream Analog VU'));

        // Pure mathematical invariant across landscape, medium, square, and narrow tall rects
        for (final rect in const [
          Rect.fromLTWH(0, 0, 400, 140),
          Rect.fromLTWH(0, 0, 240, 110),
          Rect.fromLTWH(0, 0, 140, 140),
          Rect.fromLTWH(0, 0, 92, 290),
        ]) {
          final g = VuMeterPainter.computeAnalogDialGeometry(rect);
          expect(g.radius, greaterThan(8.0), reason: 'Zero radius for $rect');
          for (final vuDb in const [-20.0, -10.0, -5.0, 0.0, 3.0]) {
            final a = VuMeterPainter.vuDbToAngle(vuDb);
            final arcPt = Offset(
              g.pivot.dx + math.cos(a) * g.radius,
              g.pivot.dy + math.sin(a) * g.radius,
            );
            final tipPt = Offset(
              g.pivot.dx + math.cos(a) * (g.radius + 2.0),
              g.pivot.dy + math.sin(a) * (g.radius + 2.0),
            );
            expect(
              g.inner.contains(arcPt),
              isTrue,
              reason:
                  'Arc point $arcPt at $vuDb VU fell outside ${g.inner} for rect $rect',
            );
            expect(
              g.inner.contains(tipPt),
              isTrue,
              reason:
                  'Needle tip $tipPt at $vuDb VU fell outside ${g.inner} for rect $rect',
            );
          }
        }

        // Live widget render in VisualizerBar bottom dock (landscape VU tab)
        final prefs = VisualizerPrefs.instance;
        for (final style in const ['Cream Analog VU', 'Analog VU Needle']) {
          prefs.resetForTest();
          prefs.vizMode = 0; // VU tab
          prefs.vuStyle = style;
          final viper = await pumpStudioWidget(
            tester,
            const VisualizerBar(height: 186),
            size: const Size(1000, 186),
          );
          expect(
            tester.takeException(),
            isNull,
            reason: 'Bottom VU $style render failed',
          );

          viper.statsNotifier.value = SharedStats(
            outputPeakL: 0.72,
            outputPeakR: 0.64,
            outputRmsL: 0.35,
            outputRmsR: 0.31,
            outputVuL: 0.28,
            outputVuR: 0.25,
          );
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Bottom VU $style active stats failed',
          );

          viper.statsNotifier.value = SharedStats(
            outputPeakL: double.nan,
            outputPeakR: double.infinity,
            outputRmsL: double.nan,
            outputRmsR: double.negativeInfinity,
            outputVuL: double.nan,
            outputVuR: double.infinity,
          );
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Bottom VU $style NaN stats failed',
          );
        }
      },
    );

    testWidgets(
      'SignalChainScreen switches APO Rack / Horizontal Strip & toggles Analysis Panel with zero overflow',
      (tester) async {
        await pumpStudioWidget(
          tester,
          ViperThemeScope(
            controller: ThemeController.instance,
            child: const SignalChainScreen(),
          ),
          size: const Size(820, 540),
        );
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('apo_analysis_panel')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('chain_view_horizontal')));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('horizontal_device_strip')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('chain_analysis_toggle')));
        await tester.pump();
        expect(find.byKey(const ValueKey('apo_analysis_panel')), findsNothing);
      },
    );

    test(
      'VirusTotal hygiene: zero PowerShell ExecutionPolicy Bypass, VBS WScript.Shell, sc.exe, or reg.exe in core Dart sources',
      () {
        const files = [
          'lib/services/apo_registration_service.dart',
          'lib/pages/driver_page.dart',
          'lib/app.dart',
          'lib/models/viper_state.dart',
        ];
        for (final rel in files) {
          final content = File(rel).readAsStringSync();
          expect(
            content,
            isNot(contains('ExecutionPolicy')),
            reason: 'ExecutionPolicy found in $rel',
          );
          expect(
            content,
            isNot(contains('WScript.Shell')),
            reason: 'WScript.Shell VBS dropper found in $rel',
          );
          expect(
            content,
            isNot(contains("Process.run('powershell'")),
            reason: 'PowerShell subprocess in $rel',
          );
          expect(
            content,
            isNot(contains("Process.run('sc.exe'")),
            reason: 'sc.exe subprocess in $rel',
          );
          expect(
            content,
            isNot(contains("Process.run('reg'")),
            reason: 'reg.exe subprocess in $rel',
          );
        }
      },
    );

    test(
      'Zero corporate branding inside lib/ & seamless legacy theme ID fallback',
      () {
        final banned = '${'enter'}prise';
        for (final entity in Directory('lib').listSync(recursive: true)) {
          if (entity is! File || !entity.path.endsWith('.dart')) continue;
          expect(
            entity.path.toLowerCase(),
            isNot(contains(banned)),
            reason: 'Banned corporate filename: ${entity.path}',
          );
          final text = entity.readAsStringSync().toLowerCase();
          expect(
            text,
            isNot(contains(banned)),
            reason: 'Banned corporate text found in ${entity.path}',
          );
        }
        // Existing settings.json using renamed legacy theme IDs resolves cleanly
        expect(
          ViperTheme.byId('${banned}Graphite')?.id,
          equals('studioConsole'),
        );
        expect(
          ViperTheme.byId('${banned}Cobalt')?.id,
          equals('consoleSteel'),
        );
        expect(
          ViperTheme.byId('${banned}Titanium')?.id,
          equals('studioWarmTitanium'),
        );
      },
    );
  });

  group(
    'Task 10 — Studio Strip Calibration, Geometry, DPI Scaling & Runtime Performance',
    () {
      test(
        'StudioStripMeterDock.fftMagToSpectrogramNorm calibrates realistic music dBFS & high-frequency tilt',
        () {
          // Silence, negative, NaN/Inf always map cleanly to 0.0
          expect(StudioStripMeterDock.fftMagToSpectrogramNorm(0.0, 0.5), equals(0.0));
          expect(
            StudioStripMeterDock.fftMagToSpectrogramNorm(-0.5, 0.5),
            equals(0.0),
          );
          expect(
            StudioStripMeterDock.fftMagToSpectrogramNorm(double.nan, 0.5),
            equals(0.0),
          );
          expect(
            StudioStripMeterDock.fftMagToSpectrogramNorm(double.infinity, 0.5),
            equals(0.0),
          );

          // Realistic -45 dBFS mid-band music (~0.00562 linear FFT mag) must be
          // clearly visible (> 0.25), NOT dropped to 0.0 as raw linear did!
          final mid45 = StudioStripMeterDock.fftMagToSpectrogramNorm(0.00562, 0.5);
          expect(mid45, greaterThan(0.25));
          expect(mid45, lessThan(0.80));

          // High-frequency -48 dBFS (~0.00398 linear) at 12 kHz (binFrac=0.90)
          // receives +2.5 dB/oct perceptual tilt so treble stays bright & legible.
          final hi48 = StudioStripMeterDock.fftMagToSpectrogramNorm(0.00398, 0.90);
          final lo48 = StudioStripMeterDock.fftMagToSpectrogramNorm(0.00398, 0.15);
          expect(hi48, greaterThan(0.28));
          expect(hi48, greaterThan(lo48));

          // 0 dBFS clamps cleanly to 1.0
          expect(
            StudioStripMeterDock.fftMagToSpectrogramNorm(1.0, 0.5),
            closeTo(1.0, 1e-6),
          );
        },
      );

      test(
        'StudioStripMeterDock.tonalBandRmsToNorm maps realistic pink-spectrum music inside Studio corridors',
        () {
          // Guard silence & non-finite inputs
          for (int b = 0; b < 4; b++) {
            expect(StudioStripMeterDock.tonalBandRmsToNorm(0.0, b), equals(0.0));
            expect(
              StudioStripMeterDock.tonalBandRmsToNorm(double.nan, b),
              equals(0.0),
            );
          }

          // Typical mastered pink-spectrum track RMS per band:
          // LOW ~-22 dBFS, L-MID ~-28 dBFS, H-MID ~-34 dBFS, HIGH ~-40 dBFS
          final pinkRms = <double>[
            math.pow(10.0, -22.0 / 20.0).toDouble(),
            math.pow(10.0, -28.0 / 20.0).toDouble(),
            math.pow(10.0, -34.0 / 20.0).toDouble(),
            math.pow(10.0, -40.0 / 20.0).toDouble(),
          ];
          final studio = StudioTonalGenre.byName('Studio');
          for (int b = 0; b < 4; b++) {
            final norm = StudioStripMeterDock.tonalBandRmsToNorm(pinkRms[b], b);
            expect(
              norm,
              greaterThanOrEqualTo(studio.bands[b].$1 - 0.08),
              reason:
                  'Band $b ($norm) fell below Studio corridor ${studio.bands[b].$1}',
            );
            expect(
              norm,
              lessThanOrEqualTo(studio.bands[b].$2 + 0.08),
              reason:
                  'Band $b ($norm) exceeded Studio corridor ${studio.bands[b].$2}',
            );
            // Monotonicity check
            final hotter = StudioStripMeterDock.tonalBandRmsToNorm(
              pinkRms[b] * 2.0,
              b,
            );
            expect(hotter, greaterThan(norm));
          }
        },
      );

      testWidgets(
        'StudioStripMeterDock falls back to sample peak dBFS when truePeakDb is sentinel -96 & uses momentary LUFS during warmup',
        (tester) async {
          final viper = await pumpStudioWidget(
            tester,
            const SizedBox(height: 140, child: StudioStripMeterDock()),
            size: const Size(1100, 150),
          );
          viper.statsNotifier.value = SharedStats(
            outputPeakL: 0.5, // -6.02 dBFS
            outputPeakR: 0.25,
            outputRmsL: 0.25, // -12.04 dBFS
            outputRmsR: 0.25,
            truePeakDbL: -96.0, // sentinel when ISP limiter off
            truePeakDbR: -96.0,
            lufsShortTerm: -70.0, // warmup sentinel
            lufsMomentary: -14.2,
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(find.text('-6.02'), findsOneWidget);
          expect(find.text('-14.20'), findsOneWidget);
          expect(find.text('-12.04'), findsOneWidget);
        },
      );

      testWidgets(
        'StudioStripMeterDock handles 150% DPI text scaling, full-scale mono/anti-phase Goniometer & singlePanel transitions without overflow',
        (tester) async {
          StudioStripPanel? panel;
          late StateSetter setPanel;
          final viper = await pumpStudioWidget(
            tester,
            MediaQuery(
              data: const MediaQueryData(
                size: Size(680, 136),
                textScaler: TextScaler.linear(1.5),
              ),
              child: StatefulBuilder(
                builder: (ctx, setState) {
                  setPanel = setState;
                  return SizedBox(
                    height: 136,
                    child: StudioStripMeterDock(singlePanel: panel),
                  );
                },
              ),
            ),
            size: const Size(680, 136),
          );
          expect(tester.takeException(), isNull);

          // Full-scale mono (L=1, R=1) + 192kHz stereoL/R sine wave
          final sineL = List<double>.generate(
            256,
            (i) => math.sin(i * 2.0 * math.pi * 4.0 / 256.0),
          );
          final sineR = List<double>.generate(
            256,
            (i) => math.sin(i * 2.0 * math.pi * 4.0 / 256.0),
          );
          viper.statsNotifier.value = SharedStats(
            outputPeakL: 1.0,
            outputPeakR: 1.0,
            outputRmsL: 0.707,
            outputRmsR: 0.707,
            corrOverall: 1.0,
            visualizerBandsL: List<double>.filled(128, 0.08),
            visualizerBandsR: List<double>.filled(128, 0.08),
            stereoL: sineL,
            stereoR: sineR,
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          // Switch singlePanel modes on same mounted State -> clears stale history cleanly
          for (final next in [
            StudioStripPanel.tonalBalance,
            StudioStripPanel.midSideWave,
            null,
          ]) {
            setPanel(() => panel = next);
            await tester.pump();
            // Anti-phase stress (L=1, R=-1)
            viper.statsNotifier.value = SharedStats(
              outputPeakL: 1.0,
              outputPeakR: 1.0,
              corrOverall: -1.0,
              stereoL: List<double>.filled(256, 1.0),
              stereoR: List<double>.filled(256, -1.0),
            );
            await tester.pump();
            expect(
              tester.takeException(),
              isNull,
              reason: 'StudioStripMeterDock failed on singlePanel=$next at 150% DPI',
            );
          }
        },
      );

      testWidgets(
        'VisualizerBar mounts StudioStripMeterDock directly on vizMode 10 and honors TickerMode offstage pausing',
        (tester) async {
          final prefs = VisualizerPrefs.instance;
          prefs.resetForTest();
          prefs.vizMode = 10;

          bool tickerOn = true;
          late StateSetter setTicker;
          final viper = await pumpStudioWidget(
            tester,
            StatefulBuilder(
              builder: (ctx, setState) {
                setTicker = setState;
                return TickerMode(
                  enabled: tickerOn,
                  child: const VisualizerBar(height: 150),
                );
              },
            ),
            size: const Size(1100, 180),
          );
          expect(tester.takeException(), isNull);
          expect(find.byType(StudioStripMeterDock), findsOneWidget);
          expect(
            find.byKey(const ValueKey('viz_analyzer_canvas')),
            findsOneWidget,
          );

          // Pause offstage via TickerMode(enabled: false) & pump hot stats
          setTicker(() => tickerOn = false);
          await tester.pump();
          viper.statsNotifier.value = SharedStats(
            outputPeakL: 0.5,
            outputPeakR: 0.5,
            lufsMomentary: -11.5,
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          // Must NOT ingest hot stats while offstage!
          expect(find.text('-11.50'), findsNothing);

          // Resume onstage -> immediately ingests & displays live LUFS/PEAK!
          setTicker(() => tickerOn = true);
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(find.text('-11.50'), findsOneWidget);

          // Collapse & expand VisualizerBar in Studio Strip mode (vizMode 10)
          // across intermediate 16 ms animation frames -> ZERO RenderFlex overflow!
          await tester.tap(find.byKey(const ValueKey('viz_collapse_toggle')));
          for (int f = 0; f < 10; f++) {
            await tester.pump(const Duration(milliseconds: 16));
            expect(tester.takeException(), isNull);
          }
          await tester.tap(find.byKey(const ValueKey('viz_collapse_toggle')));
          for (int f = 0; f < 12; f++) {
            await tester.pump(const Duration(milliseconds: 16));
            expect(
              tester.takeException(),
              isNull,
              reason: 'StudioStripMeterDock overflowed on expand frame $f',
            );
          }

          // Master bypass snaps LUFS/PEAK cleanly back to standby ('--.--'), never frozen mid-air!
          viper.masterEnabled = false;
          await tester.pump();
          expect(find.text('--.--'), findsAtLeastNWidgets(3));
        },
      );

      testWidgets(
        'MasterMeterBridge and OutputPage display negative C++ truePeakGrDb (-6.4 dB) live instead of 0.0',
        (tester) async {
          final viper = await pumpStudioWidget(
            tester,
            ViperThemeScope(
              controller: ThemeController.instance,
              child: Row(
                children: [
                  const Expanded(child: OutputPage()),
                  MasterMeterBridge(
                    systemVolume: 0.8,
                    onSystemVolumeChanged: (_) {},
                    onToggleMute: () {},
                  ),
                ],
              ),
            ),
            size: const Size(1100, 720),
          );
          viper.statsNotifier.value = SharedStats(
            outputPeakL: 0.8,
            outputPeakR: 0.8,
            truePeakDbL: -0.4,
            truePeakDbR: -0.6,
            truePeakGrDb: -6.4, // C++ SoftwareLimiter outputs negative dB GR!
            lufsMomentary: -12.5,
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(find.text('-6.4'), findsOneWidget);
          expect(find.textContaining('GR -6.4 dB'), findsOneWidget);
        },
      );

      test(
        'ViperState.setUiVisible toggles cleanly & SharedStats uses zero-boxing Float32List views',
        () {
          final viper = ViperState.forTest(
            settings: ThemeAwareSettingsService.inMemory(),
          );
          expect(viper.uiVisible, isTrue);
          viper.setUiVisible(false);
          expect(viper.uiVisible, isFalse);
          viper.setUiVisible(true);
          expect(viper.uiVisible, isTrue);
          viper.dispose();

          final stats = SharedStats(
            visualizerBandsL: List<double>.filled(128, 0.2),
            visualizerBandsR: List<double>.filled(128, 0.4),
            visualizerPeaksL: List<double>.filled(128, 0.3),
            visualizerPeaksR: List<double>.filled(128, 0.5),
            waveformL: List<double>.filled(128, 0.5),
            waveformR: List<double>.filled(128, -0.1),
          );
          final bands = stats.visualizerBands;
          final peaks = stats.visualizerPeaks;
          final wave = stats.waveform;
          expect(bands, isA<Float32List>());
          expect(peaks, isA<Float32List>());
          expect(wave, isA<Float32List>());
          expect(bands.length, equals(128));
          expect(bands[0], closeTo(0.3, 1e-5));
          expect(peaks[0], closeTo(0.4, 1e-5));
          expect(wave[0], closeTo(0.2, 1e-5));
        },
      );
    },
  );
}

class _MountCounterWidget extends StatefulWidget {
  final VoidCallback onMount;
  const _MountCounterWidget({required this.onMount});
  @override
  State<_MountCounterWidget> createState() => _MountCounterWidgetState();
}

class _MountCounterWidgetState extends State<_MountCounterWidget> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
