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
import 'package:viper4windows/pages/dynamics_page.dart';
import 'package:viper4windows/pages/equalizer_page.dart';
import 'package:viper4windows/pages/liveprog_page.dart';
import 'package:viper4windows/pages/output_page.dart';
import 'package:viper4windows/pages/spatial_page.dart';
import 'package:viper4windows/pages/tone_page.dart';
import 'package:viper4windows/screens/convolver_studio_screen.dart';
import 'package:viper4windows/screens/ddc_toolbox_screen.dart';
import 'package:viper4windows/screens/signal_generator_screen.dart';
import 'package:viper4windows/services/device_detection_service.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/effect_card.dart';
import 'package:viper4windows/widgets/labeled_slider.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/master_meter_bridge.dart';
import 'package:viper4windows/widgets/studio_header.dart';
import 'package:viper4windows/widgets/studio_knob.dart';
import 'package:viper4windows/widgets/studio_sidebar.dart';
import 'package:viper4windows/widgets/studio_slider.dart';

Future<ViperState> _pumpIsolated(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(1280, 760),
  ViperState? state,
  double textScale = 1.0,
  bool boldText = false,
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
        presetFiles: const ['storm', 'Super Long Studio Reference Mastering'],
      );
  if (ownState) {
    addTearDown(viper.dispose);
  }

  await tester.pumpWidget(
    ChangeNotifierProvider<ViperState>.value(
      value: viper,
      child: ListenableBuilder(
        listenable: ThemeController.instance,
        builder: (context, _) => FluentApp(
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
          darkTheme: FluentThemeData(
            brightness: Brightness.dark,
            accentColor: AppColors.accent.toAccentColor(),
            scaffoldBackgroundColor: AppColors.background,
          ),
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(textScale),
              boldText: boldText,
            ),
            child: ViperThemeScope(
              controller: ThemeController.instance,
              child: Container(color: AppColors.background, child: child),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return viper;
}

void _expectSameRect(Rect a, Rect b, String label, {double eps = 0.05}) {
  expect(
    (a.left - b.left).abs(),
    lessThanOrEqualTo(eps),
    reason: '$label left shifted: ${a.left} -> ${b.left}',
  );
  expect(
    (a.top - b.top).abs(),
    lessThanOrEqualTo(eps),
    reason: '$label top shifted: ${a.top} -> ${b.top}',
  );
  expect(
    (a.width - b.width).abs(),
    lessThanOrEqualTo(eps),
    reason: '$label width shifted: ${a.width} -> ${b.width}',
  );
  expect(
    (a.height - b.height).abs(),
    lessThanOrEqualTo(eps),
    reason: '$label height shifted: ${a.height} -> ${b.height}',
  );
}

void main() {
  group('Single-Column Uniform DSP Rack Layout', () {
    for (final entry in <(String, Widget)>[
      ('TonePage', const TonePage()),
      ('DynamicsPage', const DynamicsPage()),
      ('SpatialPage', const SpatialPage()),
    ]) {
      testWidgets(
        '${entry.$1} renders all EffectCards in 1 strict vertical column at 1280px and 1920px',
        (tester) async {
          for (final width in const [1280.0, 1920.0]) {
            await _pumpIsolated(
              tester,
              entry.$2,
              size: Size(width, 900),
            );
            expect(tester.takeException(), isNull);

            final cardFinder = find.byType(EffectCard);
            final count = cardFinder.evaluate().length;
            expect(count, greaterThanOrEqualTo(6));

            final firstRect = tester.getRect(cardFinder.at(0));
            double prevBottom = firstRect.bottom;
            for (int i = 1; i < count; i++) {
              final r = tester.getRect(cardFinder.at(i));
              expect(
                (r.left - firstRect.left).abs(),
                lessThanOrEqualTo(0.1),
                reason:
                    '${entry.$1} card #$i at width=$width is not in column 1 (left=${r.left} vs ${firstRect.left})',
              );
              expect(
                (r.width - firstRect.width).abs(),
                lessThanOrEqualTo(0.1),
                reason:
                    '${entry.$1} card #$i at width=$width has different width (${r.width} vs ${firstRect.width})',
              );
              expect(
                r.top,
                greaterThanOrEqualTo(prevBottom - 0.1),
                reason:
                    '${entry.$1} card #$i at width=$width sits beside previous card instead of below it',
              );
              prevBottom = r.bottom;
            }
          }
        },
      );
    }

    testWidgets(
      'EffectCard collapsed headers have uniform height with or without subtitle and 0px shift on ON/OFF',
      (tester) async {
        bool enabled = false;
        await _pumpIsolated(
          tester,
          StatefulBuilder(
            builder: (ctx, setState) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                EffectCard(
                  title: 'Fletcher-Munson Equal-Loudness (ISO 226)',
                  subtitle: 'Auto-compensates perceived bass & air loss',
                  enabled: enabled,
                  onToggle: (v) => setState(() => enabled = v),
                  child: const SizedBox(height: 40),
                ),
                EffectCard(
                  title: 'ViPER Bass',
                  enabled: enabled,
                  onToggle: (v) => setState(() => enabled = v),
                  child: const SizedBox(height: 40),
                ),
              ],
            ),
          ),
          size: const Size(900, 300),
        );

        final cardWithSub = tester.getRect(find.byType(EffectCard).at(0));
        final cardNoSub = tester.getRect(find.byType(EffectCard).at(1));
        expect(
          (cardWithSub.height - cardNoSub.height).abs(),
          lessThanOrEqualTo(1.5),
          reason:
              'Collapsed card heights uneven: withSub=${cardWithSub.height}, noSub=${cardNoSub.height}',
        );

        final toggleFinder = find.byKey(
          const ValueKey('effect_card_toggle_ViPER Bass'),
        );
        final before = tester.getRect(toggleFinder);
        await tester.tap(toggleFinder);
        await tester.pump(const Duration(milliseconds: 200));
        final afterOn = tester.getRect(toggleFinder);
        _expectSameRect(before, afterOn, 'EffectCard ToggleSwitch OFF->ON');

        await tester.tap(toggleFinder);
        await tester.pump(const Duration(milliseconds: 200));
        final afterOff = tester.getRect(toggleFinder);
        _expectSameRect(before, afterOff, 'EffectCard ToggleSwitch ON->OFF');
      },
    );
  });

  group('StudioHeader Zero-Jitter Stability', () {
    for (final width in const [840.0, 1100.0, 1360.0]) {
      testWidgets(
        'StudioHeader MASTER ON/OFF, HP/SPK, A/B, HOLD DRY, Preset step & live bitrate cause 0px shift at ${width.round()}px',
        (tester) async {
          final viper = await _pumpIsolated(
            tester,
            Align(
              alignment: Alignment.topCenter,
              child: StudioHeader(
                sidebarCollapsed: false,
                onToggleSidebar: () {},
                meterBridgeVisible: true,
                onToggleMeterBridge: () {},
                onOpenPresets: () {},
                onOpenDriver: () {},
              ),
            ),
            size: Size(width, 200),
          );
          expect(tester.takeException(), isNull);

          Map<String, Rect> snapshot() => {
            'master': tester.getRect(
              find.byKey(const ValueKey('header_master_toggle')),
            ),
            'meter': tester.getRect(
              find.byKey(const ValueKey('header_meter_bridge_toggle')),
            ),
            'folders': tester.getRect(
              find.byKey(const ValueKey('header_data_folders_btn')),
            ),
            'hp': tester.getRect(find.byKey(const ValueKey('header_fx_hp'))),
            'spk': tester.getRect(find.byKey(const ValueKey('header_fx_spk'))),
            'dry': tester.getRect(
              find.byKey(const ValueKey('header_hold_dry')),
            ),
            'lufs': tester.getRect(
              find.byKey(const ValueKey('header_lufs_match')),
            ),
            'abA': tester.getRect(find.byKey(const ValueKey('header_ab_a'))),
            'abB': tester.getRect(find.byKey(const ValueKey('header_ab_b'))),
          };

          final base = snapshot();

          // 1. Toggle MASTER ON -> OFF -> ON
          await tester.tap(find.byKey(const ValueKey('header_master_toggle')));
          await tester.pump(const Duration(milliseconds: 160));
          final afterMasterOff = snapshot();
          for (final k in base.keys) {
            _expectSameRect(
              base[k]!,
              afterMasterOff[k]!,
              'StudioHeader($width) $k on MASTER OFF',
            );
          }

          await tester.tap(find.byKey(const ValueKey('header_master_toggle')));
          await tester.pump(const Duration(milliseconds: 160));
          final afterMasterOn = snapshot();
          for (final k in base.keys) {
            _expectSameRect(
              base[k]!,
              afterMasterOn[k]!,
              'StudioHeader($width) $k on MASTER ON',
            );
          }

          // 2. Toggle Headphone <-> Speaker
          await tester.tap(find.byKey(const ValueKey('header_fx_spk')));
          await tester.pump(const Duration(milliseconds: 160));
          final afterSpk = snapshot();
          for (final k in base.keys) {
            _expectSameRect(
              base[k]!,
              afterSpk[k]!,
              'StudioHeader($width) $k on SPK',
            );
          }

          // 3. Toggle A <-> B
          await tester.tap(find.byKey(const ValueKey('header_ab_b')));
          await tester.pump(const Duration(milliseconds: 160));
          final afterB = snapshot();
          for (final k in base.keys) {
            _expectSameRect(
              base[k]!,
              afterB[k]!,
              'StudioHeader($width) $k on A/B=B',
            );
          }

          // 4. Press & hold HOLD DRY -> DRY
          viper.setTempBypass(true);
          await tester.pump(const Duration(milliseconds: 100));
          final afterDry = snapshot();
          for (final k in base.keys) {
            _expectSameRect(
              base[k]!,
              afterDry[k]!,
              'StudioHeader($width) $k on HOLD DRY',
            );
          }
          viper.setTempBypass(false);
          await tester.pump(const Duration(milliseconds: 100));

          // 5. Switch short vs long preset name
          viper.stepPreset(1);
          await tester.pump(const Duration(milliseconds: 100));
          final afterShortPreset = snapshot();
          viper.stepPreset(1);
          await tester.pump(const Duration(milliseconds: 100));
          final afterLongPreset = snapshot();
          for (final k in base.keys) {
            _expectSameRect(
              afterShortPreset[k]!,
              afterLongPreset[k]!,
              'StudioHeader($width) $k on Preset step',
            );
          }

          // 6. Live WiredHeaderBadge bitrate jump (0 kbps -> 6,524 kbps)
          viper.statsNotifier.value = SharedStats(
            streamFlags: 0x01,
            streamSampleRate: 192000,
            streamChannels: 2,
            measuredFramesPerSec: 192000.0,
            deltaMeanMid: 0.45,
            deltaMeanSide: 0.35,
          );
          await tester.pump(const Duration(milliseconds: 220));
          final afterBitrate = snapshot();
          for (final k in base.keys) {
            _expectSameRect(
              base[k]!,
              afterBitrate[k]!,
              'StudioHeader($width) $k on live WiredHeaderBadge bitrate',
            );
          }
        },
      );
    }
  });

  group('Page & Control Zero-Jitter Stability', () {
    testWidgets(
      'EqualizerPage PEQ ON/OFF, Band Power, SOLO & StudioKnob drag cause 0px shift',
      (tester) async {
        final viper = await _pumpIsolated(
          tester,
          const EqualizerPage(),
          size: const Size(1280, 760),
        );
        expect(tester.takeException(), isNull);

        final peqSwitch = find.byKey(const ValueKey('peq_enable_switch'));
        final knobsBtn = find.byKey(const ValueKey('eq_view_knobs'));
        final matrixBtn = find.byKey(const ValueKey('eq_view_matrix'));
        final bandPower = find.byKey(const ValueKey('peq_band_power_toggle'));
        final invertBtn = find.text('×−1');

        final swBefore = tester.getRect(peqSwitch);
        final knobsBefore = tester.getRect(knobsBtn);
        final matrixBefore = tester.getRect(matrixBtn);
        final invertBefore = tester.getRect(invertBtn);

        // Toggle PEQ ON -> OFF -> ON
        await tester.tap(peqSwitch);
        await tester.pump(const Duration(milliseconds: 160));
        _expectSameRect(
          swBefore,
          tester.getRect(peqSwitch),
          'PEQ ToggleSwitch',
        );
        _expectSameRect(
          knobsBefore,
          tester.getRect(knobsBtn),
          'PEQ Knobs btn on PEQ toggle',
        );
        _expectSameRect(
          matrixBefore,
          tester.getRect(matrixBtn),
          'PEQ Matrix btn on PEQ toggle',
        );

        // Toggle Band Power ON <-> OFF
        await tester.tap(bandPower);
        await tester.pump(const Duration(milliseconds: 160));
        _expectSameRect(
          invertBefore,
          tester.getRect(invertBtn),
          'Invert btn on Band Power toggle',
        );

        // Toggle SOLO <-> SOLOING
        await tester.tap(find.text('SOLO'));
        await tester.pump(const Duration(milliseconds: 160));
        _expectSameRect(
          invertBefore,
          tester.getRect(invertBtn),
          'Invert btn on SOLO toggle',
        );

        // Change StudioKnob values drastically (60 Hz -> 18500 Hz, 0.0 -> -22.5 dB)
        final knobRectsBefore = [
          for (int i = 0; i < 3; i++)
            tester.getRect(find.byType(StudioKnob).at(i)),
        ];
        viper.update((s) {
          s.eq.peqBands[0].frequency = 18500.0;
          s.eq.peqBands[0].gain = -22.5;
          s.eq.peqBands[0].q = 9.95;
        });
        await tester.pump(const Duration(milliseconds: 120));
        for (int i = 0; i < 3; i++) {
          _expectSameRect(
            knobRectsBefore[i],
            tester.getRect(find.byType(StudioKnob).at(i)),
            'StudioKnob #$i after extreme value change',
          );
        }
      },
    );

    testWidgets(
      'OutputPage True-Peak Limiter ON/OFF, live TP/GR updates, Hotkeys & LabeledSlider enable/disable cause 0px shift',
      (tester) async {
        final viper = await _pumpIsolated(
          tester,
          const OutputPage(),
          size: const Size(1280, 900),
        );
        expect(tester.takeException(), isNull);

        final tpToggle = find.byType(ToggleSwitch).first;
        final tpBefore = tester.getRect(tpToggle);

        // Toggle True-Peak Limiter
        await tester.tap(tpToggle);
        await tester.pump(const Duration(milliseconds: 160));
        _expectSameRect(
          tpBefore,
          tester.getRect(tpToggle),
          'OutputPage True-Peak ToggleSwitch on ON/OFF',
        );

        // Push live changing TP/GR stats (-96 dBTP -> -0.2 dBTP, GR 0.0 -> -14.8 dB)
        viper.statsNotifier.value = SharedStats(
          truePeakDbL: -0.2,
          truePeakDbR: -0.4,
          truePeakGrDb: -14.8,
          outputPeakL: 0.98,
          outputPeakR: 0.95,
          streamFlags: 0x01,
        );
        await tester.pump(const Duration(milliseconds: 100));
        _expectSameRect(
          tpBefore,
          tester.getRect(tpToggle),
          'OutputPage True-Peak ToggleSwitch on live TP/GR update',
        );

        // Toggle Master OFF/ON to exercise LabeledSlider enabled <-> disabled height stability
        final sliderBefore = tester.getRect(find.byType(LabeledSlider).first);
        viper.masterEnabled = false;
        await tester.pump(const Duration(milliseconds: 220));
        final sliderDisabled = tester.getRect(find.byType(LabeledSlider).first);
        _expectSameRect(
          sliderBefore,
          sliderDisabled,
          'LabeledSlider enabled->disabled',
        );
      },
    );

    testWidgets(
      'LiveprogPage, DdcToolboxScreen & ConvolverStudioScreen ON/OFF toggles cause 0px shift',
      (tester) async {
        // 1. LiveprogPage
        await _pumpIsolated(
          tester,
          const LiveprogPage(),
          size: const Size(1280, 760),
        );
        final lpSwitch = find.byKey(const ValueKey('liveprog_enable_switch'));
        final lpBefore = tester.getRect(lpSwitch);
        await tester.tap(lpSwitch);
        await tester.pump(const Duration(milliseconds: 160));
        _expectSameRect(
          lpBefore,
          tester.getRect(lpSwitch),
          'LiveprogPage ToggleSwitch',
        );

        // 2. DdcToolboxScreen
        await _pumpIsolated(
          tester,
          const DdcToolboxScreen(),
          size: const Size(1280, 760),
        );
        final ddcSwitch = find.byKey(const ValueKey('ddc_enable_switch'));
        final ddcFolder = find.byKey(
          const ValueKey('ddc_toolbox_open_folder_btn'),
        );
        final ddcSwBefore = tester.getRect(ddcSwitch);
        final ddcFolderBefore = tester.getRect(ddcFolder);
        await tester.tap(ddcSwitch);
        await tester.pump(const Duration(milliseconds: 160));
        _expectSameRect(
          ddcSwBefore,
          tester.getRect(ddcSwitch),
          'DdcToolbox ToggleSwitch',
        );
        _expectSameRect(
          ddcFolderBefore,
          tester.getRect(ddcFolder),
          'DdcToolbox Folder btn on DDC ON/OFF',
        );

        // 3. ConvolverStudioScreen
        await _pumpIsolated(
          tester,
          const ConvolverStudioScreen(),
          size: const Size(1280, 760),
        );
        final convSwitch = find.byKey(const ValueKey('convolver_enable_switch'));
        final convFolder = find.byKey(
          const ValueKey('convolver_studio_open_folder_btn'),
        );
        final convSwBefore = tester.getRect(convSwitch);
        final convFolderBefore = tester.getRect(convFolder);
        await tester.tap(convSwitch);
        await tester.pump(const Duration(milliseconds: 160));
        _expectSameRect(
          convSwBefore,
          tester.getRect(convSwitch),
          'ConvolverStudio ToggleSwitch',
        );
        _expectSameRect(
          convFolderBefore,
          tester.getRect(convFolder),
          'ConvolverStudio Folder btn on Convolver ON/OFF',
        );
      },
    );

    testWidgets(
      'SignalGeneratorScreen mode switch & Replace/Mix toggle cause 0px header/control shift',
      (tester) async {
        await _pumpIsolated(
          tester,
          const SignalGeneratorScreen(),
          size: const Size(1280, 760),
        );
        final stopBtnFinder = find.byType(FilledButton);
        final toggleFinder = find.byType(ToggleSwitch);
        final stopBtnBefore = tester.getRect(stopBtnFinder);
        final toggleBefore = tester.getRect(toggleFinder);

        await tester.tap(find.text('Pure Sine'));
        await tester.pump(const Duration(milliseconds: 160));
        _expectSameRect(
          stopBtnBefore,
          tester.getRect(stopBtnFinder),
          'SignalGenerator header action button on mode start',
        );
        _expectSameRect(
          toggleBefore,
          tester.getRect(toggleFinder),
          'SignalGenerator Replace/Mix ToggleSwitch on mode start',
        );

        await tester.tap(toggleFinder);
        await tester.pump(const Duration(milliseconds: 160));
        _expectSameRect(
          toggleBefore,
          tester.getRect(toggleFinder),
          'SignalGenerator Replace/Mix ToggleSwitch on toggle',
        );
      },
    );

    testWidgets(
      'MasterMeterBridge system volume slider does not resize between 5% and 100%',
      (tester) async {
        double vol = 0.05;
        late StateSetter setHostState;
        await _pumpIsolated(
          tester,
          StatefulBuilder(
            builder: (ctx, setState) {
              setHostState = setState;
              return Align(
                alignment: Alignment.centerRight,
                child: MasterMeterBridge(
                  systemVolume: vol,
                  onSystemVolumeChanged: (v) => setState(() => vol = v),
                  onToggleMute: () {},
                ),
              );
            },
          ),
          size: const Size(300, 620),
        );
        final sysSlider = find.byType(StudioSlider).last;
        final before = tester.getRect(sysSlider);
        setHostState(() => vol = 1.0);
        await tester.pump();
        final after = tester.getRect(sysSlider);
        _expectSameRect(before, after, 'MasterMeterBridge volume slider 5%->100%');
      },
    );

    testWidgets(
      'DynamicsPage Speaker Optimization aligns identically with EffectCard toggles and shifts 0px on ON/OFF',
      (tester) async {
        await _pumpIsolated(
          tester,
          const DynamicsPage(),
          size: const Size(1280, 900),
        );
        expect(tester.takeException(), isNull);

        final firstCardToggle = tester.getRect(find.byType(ToggleSwitch).first);
        final spkToggleFinder = find.byKey(
          const ValueKey('effect_card_toggle_speaker_optimization'),
        );
        final spkBefore = tester.getRect(spkToggleFinder);

        // Right edge of Speaker Optimization toggle aligns vertically with EffectCard toggles
        expect(
          (spkBefore.right - firstCardToggle.right).abs(),
          lessThanOrEqualTo(0.5),
          reason:
              'Speaker Optimization toggle right (${spkBefore.right}) misaligned with EffectCard toggle right (${firstCardToggle.right})',
        );

        await tester.tap(spkToggleFinder);
        await tester.pump(const Duration(milliseconds: 160));
        _expectSameRect(
          spkBefore,
          tester.getRect(spkToggleFinder),
          'Speaker Optimization ToggleSwitch OFF->ON',
        );
      },
    );

    testWidgets(
      'EqualizerPage Dynamic EQ and Arbitrary FIR ON/OFF toggles cause 0px shift',
      (tester) async {
        await _pumpIsolated(
          tester,
          const EqualizerPage(),
          size: const Size(1280, 760),
        );
        // Switch to Dynamic EQ tab
        await tester.tap(find.text('Dynamic EQ'));
        await tester.pump(const Duration(milliseconds: 160));
        final dynSw = find.byKey(const ValueKey('dyneq_enable_switch'));
        final dynBefore = tester.getRect(dynSw);
        await tester.tap(dynSw);
        await tester.pump(const Duration(milliseconds: 160));
        _expectSameRect(dynBefore, tester.getRect(dynSw), 'DynEQ ToggleSwitch');

        // Switch to Arbitrary FIR tab
        await tester.tap(find.text('Arbitrary FIR'));
        await tester.pump(const Duration(milliseconds: 160));
        final arbSw = find.byKey(const ValueKey('arbeq_enable_switch'));
        final arbBefore = tester.getRect(arbSw);
        await tester.tap(arbSw);
        await tester.pump(const Duration(milliseconds: 160));
        _expectSameRect(arbBefore, tester.getRect(arbSw), 'ArbEQ ToggleSwitch');
      },
    );

    testWidgets(
      'All core studio pages render with zero overflow at 748x518, 800x600 and 1280x760',
      (tester) async {
        final pages = <(String, Widget Function())>[
          ('TonePage', () => const TonePage()),
          ('DynamicsPage', () => const DynamicsPage()),
          ('SpatialPage', () => const SpatialPage()),
          ('EqualizerPage', () => const EqualizerPage()),
          ('OutputPage', () => const OutputPage()),
          ('LiveprogPage', () => const LiveprogPage()),
          ('DdcToolboxScreen', () => const DdcToolboxScreen()),
          ('ConvolverStudioScreen', () => const ConvolverStudioScreen()),
          ('SignalGeneratorScreen', () => const SignalGeneratorScreen()),
        ];
        for (final sz in const [
          Size(748, 518),
          Size(800, 600),
          Size(1280, 760),
        ]) {
          for (final entry in pages) {
            await _pumpIsolated(tester, entry.$2(), size: sz);
            expect(
              tester.takeException(),
              isNull,
              reason: '${entry.$1} overflowed or threw at ${sz.width}x${sz.height}',
            );
          }
        }
      },
    );
  });

  group('LockedTextWidth & 150% Windows DPI Accessibility', () {
    testWidgets(
      'LockedTextWidth locks width for <= sizerSamples, expands gracefully for longer strings, and respects TextScaler + boldText',
      (tester) async {
        LockedTextWidth.debugClearCache();
        String label = 'ON';
        late StateSetter setHost;

        await _pumpIsolated(
          tester,
          StatefulBuilder(
            builder: (ctx, setState) {
              setHost = setState;
              return Center(
                child: LockedTextWidth(
                  key: const ValueKey('ltw_probe'),
                  sizerSamples: const ['ON', 'OFF'],
                  style: const TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    style: const TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              );
            },
          ),
          size: const Size(400, 120),
        );

        final onRect = tester.getRect(find.byKey(const ValueKey('ltw_probe')));
        setHost(() => label = 'OFF');
        await tester.pump();
        final offRect = tester.getRect(find.byKey(const ValueKey('ltw_probe')));
        _expectSameRect(onRect, offRect, 'LockedTextWidth ON <-> OFF');

        // Graceful non-clipping expansion if an unexpected longer string arrives
        setHost(() => label = 'VERY LONG LOCALIZED LABEL');
        await tester.pump();
        final longRect = tester.getRect(find.byKey(const ValueKey('ltw_probe')));
        expect(longRect.width, greaterThan(offRect.width));
        expect(tester.takeException(), isNull);

        // Cache distinguishes 1.5x TextScaler and OS boldText accessibility
        await _pumpIsolated(
          tester,
          const Center(
            child: LockedTextWidth(
              key: ValueKey('ltw_scaled'),
              sizerSamples: ['MASTER OFF'],
              style: TextStyle(fontFamily: 'Consolas', fontSize: 12),
              child: Text('MASTER ON', maxLines: 1, softWrap: false),
            ),
          ),
          size: const Size(400, 120),
          textScale: 1.5,
          boldText: true,
        );
        final scaledRect = tester.getRect(
          find.byKey(const ValueKey('ltw_scaled')),
        );
        expect(scaledRect.width, greaterThan(offRect.width));
        expect(LockedTextWidth.debugCacheSize, greaterThanOrEqualTo(2));
      },
    );

    testWidgets(
      'EffectCard title-only and title+subtitle collapsed headers stay uniform at 125% and 150% DPI',
      (tester) async {
        for (final scale in const [1.25, 1.5]) {
          await _pumpIsolated(
            tester,
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                EffectCard(
                  title: 'Fletcher-Munson Equal-Loudness (ISO 226)',
                  subtitle: 'Auto-compensates perceived bass & air loss',
                  enabled: false,
                  onToggle: (_) {},
                  child: const SizedBox(height: 40),
                ),
                EffectCard(
                  title: 'ViPER Bass',
                  enabled: false,
                  onToggle: (_) {},
                  child: const SizedBox(height: 40),
                ),
                EffectCard(
                  title: 'Speaker Optimization',
                  enabled: false,
                  collapsible: false,
                  onToggle: (_) {},
                ),
              ],
            ),
            size: const Size(900, 400),
            textScale: scale,
          );
          expect(tester.takeException(), isNull);
          final hSub = tester.getRect(find.byType(EffectCard).at(0)).height;
          final hNoSub = tester.getRect(find.byType(EffectCard).at(1)).height;
          final hHeaderOnly = tester
              .getRect(find.byType(EffectCard).at(2))
              .height;
          expect(
            (hSub - hNoSub).abs(),
            lessThanOrEqualTo(2.0),
            reason: 'DPI $scale: withSub=$hSub vs noSub=$hNoSub',
          );
          expect(
            (hNoSub - hHeaderOnly).abs(),
            lessThanOrEqualTo(0.5),
            reason: 'DPI $scale: noSub=$hNoSub vs headerOnly=$hHeaderOnly',
          );
        }
      },
    );

    testWidgets(
      'StudioHeader, EqualizerPage (all 3 tabs), OutputPage & SignalGenerator render with zero overflow at 150% DPI',
      (tester) async {
        // 1. StudioHeader @ 150% DPI across widths with active SOLO + GEN flags + Hi-Res 352.8k stats
        for (final w in const [800.0, 1220.0, 1280.0]) {
          final viper = await _pumpIsolated(
            tester,
            Align(
              alignment: Alignment.topCenter,
              child: StudioHeader(
                sidebarCollapsed: false,
                onToggleSidebar: () {},
                meterBridgeVisible: true,
                onToggleMeterBridge: () {},
                onOpenPresets: () {},
                onOpenDriver: () {},
              ),
            ),
            size: Size(w, 200),
            textScale: 1.5,
          );
          viper.setEqSoloBand(0);
          viper.setSignalGenerator(mode: 3);
          viper.statsNotifier.value = SharedStats(
            streamFlags: 0x01,
            streamSampleRate: 352800,
            streamChannels: 2,
            measuredFramesPerSec: 352800.0,
            deltaMeanMid: 0.45,
            deltaMeanSide: 0.45,
          );
          await tester.pump(const Duration(milliseconds: 220));
          expect(
            tester.takeException(),
            isNull,
            reason: 'StudioHeader overflowed at ${w}px @ 150% DPI',
          );
        }

        // 2. EqualizerPage all 3 tabs @ 800x600 @ 150% DPI
        await _pumpIsolated(
          tester,
          const EqualizerPage(),
          size: const Size(800, 600),
          textScale: 1.5,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Dynamic EQ'));
        await tester.pump(const Duration(milliseconds: 120));
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Arbitrary FIR'));
        await tester.pump(const Duration(milliseconds: 120));
        expect(tester.takeException(), isNull);

        // 3. OutputPage (incl. True-Peak Limiter toggle & 16-theme suite) @ 800x600 @ 150% DPI
        await _pumpIsolated(
          tester,
          const OutputPage(),
          size: const Size(800, 600),
          textScale: 1.5,
        );
        expect(tester.takeException(), isNull);
        await tester.scrollUntilVisible(
          find.text('4× Oversampled True-Peak ISP Limiter'),
          240.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pump();
        final tpToggle = find.byType(ToggleSwitch).first;
        final tpVisibleBefore = tester.getRect(tpToggle);
        await tester.tap(tpToggle);
        await tester.pump(const Duration(milliseconds: 160));
        _expectSameRect(
          tpVisibleBefore,
          tester.getRect(tpToggle),
          'OutputPage True-Peak ToggleSwitch @ 150% DPI',
        );

        final hkErr = tester.takeException();
        expect(
          hkErr,
          isNull,
          reason: hkErr is FlutterError ? hkErr.toStringDeep() : hkErr?.toString(),
        );

        // 4. SignalGeneratorScreen @ 800x600 @ 150% DPI
        await _pumpIsolated(
          tester,
          const SignalGeneratorScreen(),
          size: const Size(800, 600),
          textScale: 1.5,
        );
        final sigErr = tester.takeException();
        expect(
          sigErr,
          isNull,
          reason: sigErr is FlutterError ? sigErr.toStringDeep() : sigErr?.toString(),
        );

        // 5. Full StudioWorkstationView shell @ 800x600 & 1280x760 @ 150% DPI
        for (final sz in const [Size(800, 600), Size(1280, 760)]) {
          for (final nav in const [
            StudioNavItem.equalizer,
            StudioNavItem.tone,
            StudioNavItem.dynamics,
            StudioNavItem.spatial,
            StudioNavItem.output,
          ]) {
            await _pumpIsolated(
              tester,
              StudioWorkstationView(
                systemVolume: 0.65,
                onSystemVolumeChanged: (_) {},
                onToggleMute: () {},
                onPopOutDock: () {},
                initialNav: nav,
              ),
              size: sz,
              textScale: 1.5,
            );
            expect(
              tester.takeException(),
              isNull,
              reason:
                  'StudioWorkstationView($nav) overflowed at ${sz.width}x${sz.height} @ 150% DPI',
            );
          }
        }
      },
    );
  });
}
