import 'dart:io';
import 'dart:typed_data';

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
import 'package:viper4windows/pages/driver_page.dart';
import 'package:viper4windows/pages/dynamics_page.dart';
import 'package:viper4windows/pages/liveprog_page.dart';
import 'package:viper4windows/pages/output_page.dart';
import 'package:viper4windows/pages/preset_page.dart';
import 'package:viper4windows/pages/tone_page.dart';
import 'package:viper4windows/services/device_detection_service.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/convolver_analyzer.dart';
import 'package:viper4windows/widgets/effect_card.dart';
import 'package:viper4windows/widgets/file_analysis_panels.dart';
import 'package:viper4windows/widgets/searchable_picker.dart';

const String _sampleVdcShort = '''
SR_44100:0.9950,-1.9800,0.9852,1.9800,-0.9802
SR_48000:0.9955,-1.9820,0.9867,1.9820,-0.9822
''';

const String _sampleVdcMulti = '''
SR_44100:0.9920,-1.9700,0.9785,1.9700,-0.9705,1.0200,-1.9500,0.9350,1.9500,-0.9550,0.9880,-1.9100,0.9250,1.9100,-0.9130,1.0050,-1.8000,0.8100,1.8000,-0.8150
SR_48000:0.9925,-1.9720,0.9800,1.9720,-0.9725,1.0180,-1.9520,0.9380,1.9520,-0.9560,0.9890,-1.9140,0.9290,1.9140,-0.9180,1.0040,-1.8100,0.8180,1.8100,-0.8220
''';

Uint8List _makeSynthWav({
  required int sampleRate,
  required int taps,
  required bool minimumPhase,
  required double boostDb,
}) {
  final synth = ConvolverIrEngine.synthesizeEqIr(
    gainDbAt: (f) => f < 250.0 ? boostDb : 0.0,
    sampleRate: sampleRate,
    taps: taps,
    minimumPhase: minimumPhase,
    stereo: true,
  );
  return Uint8List.fromList(ConvolverIrEngine.encodeWavFloat32(synth));
}

Future<ViperState> _pumpScrollTest(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(1280, 760),
  ViperState? state,
  double textScale = 1.0,
}) async {
  FileLogger.shared.suppressDiskFlush = true;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final ownState = state == null;
  final memSettings = ThemeAwareSettingsService.inMemory();
  ThemeController.instance.resetForTest(settings: memSettings);
  final viper =
      state ??
      ViperState.forTest(
        settings: memSettings,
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
        presetFiles: const ['storm', 'Studio Reference'],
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

Future<void> _waitUntilIdle(WidgetTester tester, {int maxTries = 120}) async {
  for (int i = 0; i < maxTries; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    });
    await tester.pump();
    if (find.byType(ProgressRing).evaluate().isEmpty) {
      await tester.pump(const Duration(milliseconds: 120));
      return;
    }
  }
  await tester.pump(const Duration(milliseconds: 120));
  expect(
    find.byType(ProgressRing),
    findsNothing,
    reason: 'Timed out waiting for async ProgressRing to settle',
  );
}

Future<void> _waitForFinder(
  WidgetTester tester,
  Finder finder, {
  int maxTries = 120,
}) async {
  for (int i = 0; i < maxTries; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    });
    await tester.pump();
    if (finder.evaluate().isNotEmpty &&
        find.byType(ProgressRing).evaluate().isEmpty) {
      await tester.pump(const Duration(milliseconds: 120));
      return;
    }
  }
  await tester.pump(const Duration(milliseconds: 120));
  expect(
    finder,
    findsWidgets,
    reason: 'Timed out waiting for expected widget to render',
  );
  expect(
    find.byType(ProgressRing),
    findsNothing,
    reason: 'Timed out with active ProgressRing still spinning',
  );
}

void _safeDeleteDir(Directory dir) {
  try {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  } catch (_) {}
}

void main() {
  group('Inline Analysis Panel Height Stability (0.0px jump)', () {
    testWidgets(
      'ConvolverInlineAnalysisPanel keeps exact height across file switch, mid-load, corrupt IR, and Waveform<->FFT at 100% & 150% DPI',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('viper_ir_panel_');
        addTearDown(() => _safeDeleteDir(tempDir));

        final ir1 = File('${tempDir.path}\\storm_short.wav')
          ..writeAsBytesSync(
            _makeSynthWav(
              sampleRate: 44100,
              taps: 512,
              minimumPhase: true,
              boostDb: 2.0,
            ),
          );
        final ir2 = File('${tempDir.path}\\storm_long_linear.wav')
          ..writeAsBytesSync(
            _makeSynthWav(
              sampleRate: 48000,
              taps: 4096,
              minimumPhase: false,
              boostDb: 6.5,
            ),
          );
        final irBad = File('${tempDir.path}\\corrupt.irs')
          ..writeAsBytesSync(const [0x01, 0x02, 0x03, 0x04]);

        for (final scale in const [1.0, 1.5]) {
          final pathNotifier = ValueNotifier<String>(ir1.path);
          final errorNotifier = ValueNotifier<String?>(null);
          addTearDown(pathNotifier.dispose);
          addTearDown(errorNotifier.dispose);

          await _pumpScrollTest(
            tester,
            Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 720,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ValueListenableBuilder<String>(
                      valueListenable: pathNotifier,
                      builder: (_, path, _) => ValueListenableBuilder<String?>(
                        valueListenable: errorNotifier,
                        builder: (_, err, _) => ConvolverInlineAnalysisPanel(
                          filePath: path,
                          fallbackSampleRate: 48000,
                          errorMessage: err,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            textScale: scale,
          );
          await _waitForFinder(tester, find.text('FFT Spectrum'));
          expect(tester.takeException(), isNull);
          expect(find.text('IMPULSE RESPONSE ANALYSIS'), findsOneWidget);
          expect(find.textContaining('512 f'), findsOneWidget);

          final panelFinder = find.byType(ConvolverInlineAnalysisPanel);
          final hLoaded1 = tester.getSize(panelFinder).height;
          expect(hLoaded1, greaterThan(150.0));

          // Switch to IR #2 -> check height IMMEDIATELY mid-load before async completes
          pathNotifier.value = ir2.path;
          await tester.pump();
          final hMidLoad = tester.getSize(panelFinder).height;
          expect(
            (hMidLoad - hLoaded1).abs(),
            lessThanOrEqualTo(0.1),
            reason:
                'Convolver panel collapsed mid-load at scale=$scale: $hLoaded1 -> $hMidLoad',
          );

          // After IR #2 finishes loading, verify real new metrics rendered!
          await _waitUntilIdle(tester);
          expect(find.textContaining('4096 f'), findsOneWidget);
          final hLoaded2 = tester.getSize(panelFinder).height;
          expect(
            (hLoaded2 - hLoaded1).abs(),
            lessThanOrEqualTo(0.1),
            reason:
                'Convolver panel changed height between IR #1 and IR #2 at scale=$scale: $hLoaded1 -> $hLoaded2',
          );

          // Multi-line errorMessage inside _statChip must normalize to 1 line with 0.0px shift
          errorNotifier.value = 'Decode warning\nLine 2\n  ^ caret';
          await tester.pump();
          expect((tester.getSize(panelFinder).height - hLoaded1).abs(), lessThanOrEqualTo(0.1));
          expect(tester.takeException(), isNull);
          errorNotifier.value = null;
          await tester.pump();

          // Toggle FFT Spectrum <-> Waveform -> 0.0px height delta
          await tester.tap(find.text('FFT Spectrum'));
          await tester.pump();
          final hFft = tester.getSize(panelFinder).height;
          expect(
            (hFft - hLoaded1).abs(),
            lessThanOrEqualTo(0.1),
            reason:
                'Convolver panel jumped on Waveform->FFT toggle at scale=$scale: $hLoaded1 -> $hFft',
          );

          await tester.tap(find.text('Waveform'));
          await tester.pump();
          final hWave = tester.getSize(panelFinder).height;
          expect((hWave - hLoaded1).abs(), lessThanOrEqualTo(0.1));

          // Corrupt IR -> must NOT collapse to 0px and must recover cleanly on valid IR
          pathNotifier.value = irBad.path;
          await tester.pump();
          await _waitUntilIdle(tester);
          final hBad = tester.getSize(panelFinder).height;
          expect(
            (hBad - hLoaded1).abs(),
            lessThanOrEqualTo(0.1),
            reason:
                'Convolver panel collapsed on corrupt IR at scale=$scale: $hLoaded1 -> $hBad',
          );
          expect(find.text('STATUS '), findsOneWidget);

          // Corrupt -> Empty -> Valid recovery
          pathNotifier.value = '';
          await tester.pump();
          expect(tester.getSize(panelFinder).height, 0.0);
          pathNotifier.value = ir1.path;
          await tester.pump();
          await _waitForFinder(tester, find.textContaining('512 f'));
          expect((tester.getSize(panelFinder).height - hLoaded1).abs(), lessThanOrEqualTo(0.1));
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      'DdcInlineAnalysisPanel keeps exact height across file switch, mid-load, invalid .vdc, and plot mode tabs at 100% & 150% DPI',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('viper_ddc_panel_');
        addTearDown(() => _safeDeleteDir(tempDir));

        final vdc1 = File('${tempDir.path}\\a_short.vdc')
          ..writeAsStringSync(_sampleVdcShort);
        final vdc2 = File('${tempDir.path}\\b_multi.vdc')
          ..writeAsStringSync(_sampleVdcMulti);
        final vdcBad = File('${tempDir.path}\\c_bad.vdc')
          ..writeAsStringSync('not a valid vdc file');

        for (final scale in const [1.0, 1.5]) {
          final pathNotifier = ValueNotifier<String>(vdc1.path);
          addTearDown(pathNotifier.dispose);

          await _pumpScrollTest(
            tester,
            Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 720,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ValueListenableBuilder<String>(
                      valueListenable: pathNotifier,
                      builder: (_, path, _) => DdcInlineAnalysisPanel(
                        filePath: path,
                        activeSampleRate: 48000,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            textScale: scale,
          );
          await _waitForFinder(tester, find.text('Phase'));
          expect(tester.takeException(), isNull);
          expect(find.text('DDC TRANSFER ANALYSIS'), findsOneWidget);
          expect(find.text('1 SOS'), findsOneWidget);

          final panelFinder = find.byType(DdcInlineAnalysisPanel);
          final h1 = tester.getSize(panelFinder).height;
          expect(h1, greaterThan(160.0));

          // Switch to VDC #2 -> check mid-load height
          pathNotifier.value = vdc2.path;
          await tester.pump();
          final hMid = tester.getSize(panelFinder).height;
          expect(
            (hMid - h1).abs(),
            lessThanOrEqualTo(0.1),
            reason:
                'DDC panel collapsed mid-load at scale=$scale: $h1 -> $hMid',
          );

          await _waitUntilIdle(tester);
          expect(find.text('4 SOS'), findsOneWidget);
          final h2 = tester.getSize(panelFinder).height;
          expect(
            (h2 - h1).abs(),
            lessThanOrEqualTo(0.1),
            reason:
                'DDC panel changed height between VDC #1 and VDC #2 at scale=$scale: $h1 -> $h2',
          );

          for (final tab in const ['Phase', 'Group Delay', 'Magnitude']) {
            await tester.tap(find.text(tab));
            await tester.pump();
            expect((tester.getSize(panelFinder).height - h1).abs(), lessThanOrEqualTo(0.1));
          }

          // Invalid VDC -> must NOT collapse to 0px and must recover cleanly on valid VDC
          pathNotifier.value = vdcBad.path;
          await tester.pump();
          await _waitUntilIdle(tester);
          final hBad = tester.getSize(panelFinder).height;
          expect(
            (hBad - h1).abs(),
            lessThanOrEqualTo(0.1),
            reason: 'DDC panel collapsed on invalid VDC at scale=$scale: $h1 -> $hBad',
          );
          expect(find.text('Unable to analyze DDC file'), findsOneWidget);

          pathNotifier.value = '';
          await tester.pump();
          expect(tester.getSize(panelFinder).height, 0.0);

          pathNotifier.value = vdc1.path;
          await tester.pump();
          await _waitForFinder(tester, find.text('1 SOS'));
          expect((tester.getSize(panelFinder).height - h1).abs(), lessThanOrEqualTo(0.1));
          expect(tester.takeException(), isNull);
        }
      },
    );
  });

  group('End-to-End Page Scroll Stability on Next / Prev & Mode Switches', () {
    testWidgets(
      'DynamicsPage scrolled to bottom keeps 0.0px scroll offset and keeps IMPULSE RESPONSE ANALYSIS visible across Convolver Next/Prev and DDC Next/Prev',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('viper_dyn_scroll_');
        addTearDown(() => _safeDeleteDir(tempDir));

        final fm = ProfileFileManager(customBaseDir: tempDir.path);
        File(fm.filePath('Storm Standard.irs', ProfileFileType.kernel))
            .writeAsBytesSync(
          _makeSynthWav(
            sampleRate: 44100,
            taps: 1024,
            minimumPhase: true,
            boostDb: 2.5,
          ),
        );
        File(fm.filePath('Storm Unity II v6.5.irs', ProfileFileType.kernel))
            .writeAsBytesSync(
          _makeSynthWav(
            sampleRate: 48000,
            taps: 4096,
            minimumPhase: false,
            boostDb: 5.0,
          ),
        );
        File(fm.filePath('Corrupt Kernel.irs', ProfileFileType.kernel))
            .writeAsBytesSync(const [0xFF, 0x00, 0xAA]);

        File(fm.filePath('StormProaudio DDC.vdc', ProfileFileType.ddc))
            .writeAsStringSync(_sampleVdcShort);
        File(fm.filePath('Studio Multi DDC.vdc', ProfileFileType.ddc))
            .writeAsStringSync(_sampleVdcMulti);

        final memSettings = ThemeAwareSettingsService.inMemory();
        ThemeController.instance.resetForTest(settings: memSettings);
        final state = ViperState.forTest(
          settings: memSettings,
          fileManager: fm,
          kernelFiles: const [
            'Storm Standard.irs',
            'Storm Unity II v6.5.irs',
            'Corrupt Kernel.irs',
          ],
          ddcFiles: const ['StormProaudio DDC.vdc', 'Studio Multi DDC.vdc'],
        );
        addTearDown(state.dispose);
        state.active.ddc.enabled = true;
        state.active.ddc.device = 'StormProaudio DDC.vdc';
        state.active.convolver.enabled = true;
        state.active.convolver.kernel = 'Storm Standard.irs';

        await _pumpScrollTest(
          tester,
          const DynamicsPage(),
          state: state,
          size: const Size(1280, 760),
        );

        // Expand ViPER-DDC and Convolver cards
        await tester.tap(find.text('ViPER-DDC'));
        await tester.pump();
        await tester.ensureVisible(find.text('Convolver'));
        await tester.pump();
        await tester.tap(find.text('Convolver'));
        await tester.pump();
        await _waitForFinder(tester, find.text('IMPULSE RESPONSE ANALYSIS'));
        expect(find.text('DDC TRANSFER ANALYSIS'), findsOneWidget);
        expect(find.text('IMPULSE RESPONSE ANALYSIS'), findsOneWidget);

        final scrollableFinder = find.byType(Scrollable).first;
        final scrollableState = tester.state<ScrollableState>(scrollableFinder);
        final pos = scrollableState.position;
        expect(pos.maxScrollExtent, greaterThan(100.0));

        // Scroll all the way to the bottom so Convolver & IMPULSE RESPONSE ANALYSIS are fully visible
        pos.jumpTo(pos.maxScrollExtent);
        await tester.pump();
        final initialOffset = pos.pixels;
        final analysisFinder = find.byType(ConvolverInlineAnalysisPanel);
        final rectBefore = tester.getRect(analysisFinder);
        expect(rectBefore.height, greaterThan(150.0));
        expect(
          rectBefore.bottom,
          lessThanOrEqualTo(760.0),
          reason: 'Precondition: full IMPULSE RESPONSE ANALYSIS panel must be visible before clicking Next',
        );

        // Find Convolver's Next (>) and Prev (<) buttons inside the Convolver EffectCard
        final convolverCard = find.ancestor(
          of: analysisFinder,
          matching: find.byType(EffectCard),
        );
        final nextBtn = find.descendant(
          of: convolverCard,
          matching: find.byIcon(FluentIcons.chevron_right),
        );
        final prevBtn = find.descendant(
          of: convolverCard,
          matching: find.byIcon(FluentIcons.chevron_left),
        );

        // Click Next (>) -> Storm Unity II v6.5.irs
        await tester.tap(nextBtn);
        await tester.pump(); // mid-load!
        expect(
          (pos.pixels - initialOffset).abs(),
          lessThanOrEqualTo(0.1),
          reason:
              'DynamicsPage jumped upward mid-load on Convolver Next: $initialOffset -> ${pos.pixels}',
        );

        await _waitUntilIdle(tester);
        expect(state.active.convolver.kernel, 'Storm Unity II v6.5.irs');
        expect(
          (pos.pixels - initialOffset).abs(),
          lessThanOrEqualTo(0.1),
          reason:
              'DynamicsPage scroll drifted after Convolver Next load: $initialOffset -> ${pos.pixels}',
        );
        final rectAfterNext = tester.getRect(analysisFinder);
        expect((rectAfterNext.top - rectBefore.top).abs(), lessThanOrEqualTo(0.1));
        expect(rectAfterNext.bottom, lessThanOrEqualTo(760.0));

        // Click Next (>) -> Corrupt Kernel.irs (must STILL keep 0.0px scroll offset!)
        await tester.tap(nextBtn);
        await tester.pump();
        await _waitUntilIdle(tester);
        expect(state.active.convolver.kernel, 'Corrupt Kernel.irs');
        expect(
          (pos.pixels - initialOffset).abs(),
          lessThanOrEqualTo(0.1),
          reason:
              'DynamicsPage scroll jumped when stepping onto corrupt IR: $initialOffset -> ${pos.pixels}',
        );

        // Click Prev (<) back to Storm Unity II v6.5.irs
        await tester.tap(prevBtn);
        await tester.pump();
        await _waitUntilIdle(tester);
        expect(state.active.convolver.kernel, 'Storm Unity II v6.5.irs');
        expect((pos.pixels - initialOffset).abs(), lessThanOrEqualTo(0.1));

        // Now test ViPER-DDC Next (>) while scrolled so DDC is visible
        final ddcCard = find.ancestor(
          of: find.byType(DdcInlineAnalysisPanel),
          matching: find.byType(EffectCard),
        );
        pos.jumpTo((pos.maxScrollExtent - 260.0).clamp(0.0, pos.maxScrollExtent));
        await tester.pump();
        final ddcScrollBefore = pos.pixels;

        final ddcNextBtn = find.descendant(
          of: ddcCard,
          matching: find.byIcon(FluentIcons.chevron_right),
        );
        await tester.tap(ddcNextBtn);
        await tester.pump();
        expect(
          (pos.pixels - ddcScrollBefore).abs(),
          lessThanOrEqualTo(0.1),
          reason:
              'DynamicsPage scroll jumped mid-load on ViPER-DDC Next: $ddcScrollBefore -> ${pos.pixels}',
        );
        await _waitUntilIdle(tester);
        expect(state.active.ddc.device, 'Studio Multi DDC.vdc');
        expect((pos.pixels - ddcScrollBefore).abs(), lessThanOrEqualTo(0.1));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'DynamicsPage MBC band Air keeps 0.0px card height & Dynamic System user preset keeps 0.0px ComboBox width',
      (tester) async {
        final state = await _pumpScrollTest(
          tester,
          const DynamicsPage(),
          size: const Size(1280, 760),
        );

        // Expand Multiband Compressor
        await tester.tap(find.text('Multiband Compressor'));
        await tester.pump();
        final mbcCard = find.ancestor(
          of: find.text('Air'),
          matching: find.byType(EffectCard),
        );
        final mbcHeightSub = tester.getSize(mbcCard).height;

        await tester.tap(find.text('Air'));
        await tester.pump();
        final mbcHeightAir = tester.getSize(mbcCard).height;
        expect(
          (mbcHeightAir - mbcHeightSub).abs(),
          lessThanOrEqualTo(0.1),
          reason:
              'MBC card height shifted when switching Sub -> Air: $mbcHeightSub -> $mbcHeightAir',
        );

        // Expand Dynamic System and verify ComboBox width doesn't shift when a user preset is selected
        state.saveDsPreset('My Custom DS');
        await tester.pump();
        await tester.tap(find.text('Dynamic System'));
        await tester.pump();
        final dsCard = find.ancestor(
          of: find.text('Dynamic System'),
          matching: find.byType(EffectCard),
        );
        final dsCombo = find.descendant(
          of: dsCard,
          matching: find.byType(ComboBox<int>),
        );
        final comboWidthBuiltin = tester.getSize(dsCombo).width;

        await tester.tap(dsCombo);
        await tester.pumpAndSettle();
        await tester.tap(find.text('My Custom DS').last);
        await tester.pumpAndSettle();
        final comboWidthUser = tester.getSize(dsCombo).width;
        expect(
          (comboWidthUser - comboWidthBuiltin).abs(),
          lessThanOrEqualTo(0.1),
          reason:
              'Dynamic System ComboBox width shifted when selecting user preset: $comboWidthBuiltin -> $comboWidthUser',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'TonePage ViPER Bass & ViPER Bass Mono keep 0.0px card height when switching Natural <-> Subwoofer',
      (tester) async {
        final state = await _pumpScrollTest(
          tester,
          const TonePage(),
          size: const Size(1280, 760),
        );

        await tester.tap(find.text('ViPER Bass'));
        await tester.pump();
        await tester.tap(find.text('ViPER Bass Mono'));
        await tester.pump();

        final bassCard = find.ancestor(
          of: find.text('ViPER Bass'),
          matching: find.byType(EffectCard),
        );
        final bassMonoCard = find.ancestor(
          of: find.text('ViPER Bass Mono'),
          matching: find.byType(EffectCard),
        );
        final bassH0 = tester.getSize(bassCard).height;
        final bassMonoH0 = tester.getSize(bassMonoCard).height;

        state.update((s) {
          s.bass.mode = 2; // Subwoofer
          s.bassMono.mode = 2; // Subwoofer
        });
        await tester.pump();

        final bassHSub = tester.getSize(bassCard).height;
        final bassMonoHSub = tester.getSize(bassMonoCard).height;
        expect(
          (bassHSub - bassH0).abs(),
          lessThanOrEqualTo(0.1),
          reason: 'ViPER Bass card shrank in Subwoofer mode: $bassH0 -> $bassHSub',
        );
        expect(
          (bassMonoHSub - bassMonoH0).abs(),
          lessThanOrEqualTo(0.1),
          reason:
              'ViPER Bass Mono card shrank in Subwoofer mode: $bassMonoH0 -> $bassMonoHSub',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'SearchableFileSelector Prev/Next never nudges scroll position and locks index counter width (1/5523 -> 3714/5523)',
      (tester) async {
        final items = List<String>.generate(
          5523,
          (i) => 'Impulse_${(i + 1).toString().padLeft(4, '0')}.irs',
        );
        final selected = ValueNotifier<String>(items[0]);
        addTearDown(selected.dispose);
        final sc = ScrollController();
        addTearDown(sc.dispose);

        await _pumpScrollTest(
          tester,
          SingleChildScrollView(
            controller: sc,
            child: Column(
              children: [
                const SizedBox(height: 500),
                ValueListenableBuilder<String>(
                  valueListenable: selected,
                  builder: (_, cur, _) => SearchableFileSelector(
                    title: 'Convolver',
                    selectedItem: cur,
                    items: items,
                    onSelected: (v) => selected.value = v,
                  ),
                ),
                const SizedBox(height: 500),
              ],
            ),
          ),
          size: const Size(800, 400),
        );

        // Scroll so selector sits right near the top edge (where focus ensureVisible would nudge it!)
        sc.jumpTo(492.0);
        await tester.pump();
        final scrollBefore = sc.offset;
        final nameRectAt1 = tester.getRect(find.text(items[0]));

        // Tap Next -> verify 0.0px scroll nudge
        await tester.tap(find.byIcon(FluentIcons.chevron_right));
        await tester.pumpAndSettle();
        expect(selected.value, items[1]);
        expect(
          (sc.offset - scrollBefore).abs(),
          lessThanOrEqualTo(0.1),
          reason: 'SearchableFileSelector Next nudged scroll: $scrollBefore -> ${sc.offset}',
        );

        // Jump to #3714/5523 -> verify filename width did NOT shrink due to wider index counter
        selected.value = items[3713];
        await tester.pump();
        final nameRectAt3714 = tester.getRect(find.text(items[3713]));
        expect(
          (nameRectAt3714.width - nameRectAt1.width).abs(),
          lessThanOrEqualTo(0.1),
          reason:
              'SearchableFileSelector filename width shifted across index digits (1/5523 -> 3714/5523): ${nameRectAt1.width} -> ${nameRectAt3714.width}',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'SearchableFileSelector keeps width constant when assigning/clearing preset',
      (tester) async {
        final selected = ValueNotifier<String>('');
        addTearDown(selected.dispose);
        await _pumpScrollTest(
          tester,
          Center(
            child: SizedBox(
              width: 360,
              child: ValueListenableBuilder<String>(
                valueListenable: selected,
                builder: (_, val, _) => SearchableFileSelector(
                  title: 'Select Preset',
                  items: const ['storm', 'studio_flat', 'edm_reference'],
                  selectedItem: val,
                  emptyLabel: 'None',
                  onSelected: (v) => selected.value = v,
                ),
              ),
            ),
          ),
          size: const Size(800, 400),
        );
        final selectorFinder = find.byType(SearchableFileSelector).first;
        final wEmpty = tester.getSize(selectorFinder).width;

        selected.value = 'storm';
        await tester.pump();
        final wAssigned = tester.getSize(selectorFinder).width;
        expect(
          (wAssigned - wEmpty).abs(),
          lessThanOrEqualTo(0.1),
          reason:
              'SearchableFileSelector width shifted on assign: $wEmpty -> $wAssigned',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'PresetPage Apply-to toggle stays horizontally locked across Headphone <-> Speaker',
      (tester) async {
        final state = await _pumpScrollTest(
          tester,
          const PresetPage(),
          size: const Size(1280, 760),
        );

        final labelBefore = find.textContaining('Apply to ');
        final labelRectBefore = tester.getRect(labelBefore);
        final toggleFinder = find.byType(ToggleSwitch).first;
        final rectBefore = tester.getRect(toggleFinder);

        state.fxType = state.fxType == 0 ? 1 : 0;
        await tester.pump();
        final labelAfter = find.textContaining('Apply to ');
        final labelRectAfter = tester.getRect(labelAfter);
        final rectAfter = tester.getRect(toggleFinder);
        expect(
          (rectAfter.left - rectBefore.left).abs(),
          lessThanOrEqualTo(0.1),
          reason:
              'PresetPage Apply-to ToggleSwitch shifted on HP<->SPK: ${rectBefore.left} -> ${rectAfter.left}',
        );
        expect(
          (labelRectAfter.left - labelRectBefore.left).abs(),
          lessThanOrEqualTo(0.1),
          reason:
              'PresetPage Apply-to label shifted horizontally on HP<->SPK: ${labelRectBefore.left} -> ${labelRectAfter.left}',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'ConvolverInlineAnalysisPanel keeps previous analysis during reload, survives rapid switching, corrupt files, and clearing to empty path without sync setState crash',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('viper_conv_panel_');
        addTearDown(() => _safeDeleteDir(tempDir));

        final wav1 = File('${tempDir.path}\\wf1.wav')
          ..writeAsBytesSync(
            _makeSynthWav(
              sampleRate: 44100,
              taps: 512,
              minimumPhase: true,
              boostDb: 2.0,
            ),
          );
        final wav2 = File('${tempDir.path}\\wf2.wav')
          ..writeAsBytesSync(
            _makeSynthWav(
              sampleRate: 48000,
              taps: 1024,
              minimumPhase: false,
              boostDb: 5.0,
            ),
          );
        final wavBad = File('${tempDir.path}\\bad.wav')
          ..writeAsBytesSync(const [0x01, 0x02]);

        final pathNotifier = ValueNotifier<String>(wav1.path);
        addTearDown(pathNotifier.dispose);

        await _pumpScrollTest(
          tester,
          Center(
            child: SizedBox(
              width: 560,
              child: ValueListenableBuilder<String>(
                valueListenable: pathNotifier,
                builder: (_, path, _) => ConvolverInlineAnalysisPanel(
                  filePath: path,
                  fallbackSampleRate: 48000,
                ),
              ),
            ),
          ),
        );
        await _waitUntilIdle(tester);
        expect(find.text('IMPULSE RESPONSE ANALYSIS'), findsOneWidget);
        final initialH = tester.getSize(find.byType(ConvolverInlineAnalysisPanel)).height;

        // Rapid switching: wav1 -> wav2 -> wav1 without awaiting intermediate load
        pathNotifier.value = wav2.path;
        await tester.pump();
        expect(
          tester.getSize(find.byType(ConvolverInlineAnalysisPanel)).height,
          closeTo(initialH, 0.1),
        );
        pathNotifier.value = wav1.path;
        await tester.pump();
        await _waitUntilIdle(tester);
        expect(tester.takeException(), isNull);

        // Valid -> corrupt -> valid keeps identical height
        pathNotifier.value = wavBad.path;
        await tester.pump();
        await _waitUntilIdle(tester);
        expect(
          tester.getSize(find.byType(ConvolverInlineAnalysisPanel)).height,
          closeTo(initialH, 0.1),
        );

        pathNotifier.value = wav2.path;
        await tester.pump();
        await _waitUntilIdle(tester);

        // Transitioning to '' inside didUpdateWidget must not throw sync setState error
        pathNotifier.value = '';
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'DriverPage, OutputPage & TonePage Fletcher-Munson keep zero overflow and 0.0px height stability at narrow width & 150% DPI',
      (tester) async {
        // Seed FileLogger with ERR + WARN entries to exercise Diagnostics header badges
        final testLog = AppLogger('ScrollAudit');
        testLog.warning('Test narrow header warning');
        testLog.error('Test narrow header error');

        for (final scale in const [1.0, 1.5]) {
          await _pumpScrollTest(
            tester,
            const DriverPage(),
            size: const Size(748, 620),
            textScale: scale,
          );
          await tester.pump(const Duration(milliseconds: 50));
          expect(tester.takeException(), isNull);

          await _pumpScrollTest(
            tester,
            const OutputPage(),
            size: const Size(748, 620),
            textScale: scale,
          );
          await tester.pump(const Duration(milliseconds: 50));
          expect(tester.takeException(), isNull);

          final toneState = await _pumpScrollTest(
            tester,
            const TonePage(),
            size: const Size(748, 620),
            textScale: scale,
          );
          await tester.tap(find.textContaining('Fletcher-Munson'));
          await tester.pump();
          final fmCard = find.ancestor(
            of: find.textContaining('Fletcher-Munson'),
            matching: find.byType(EffectCard),
          );
          final hAtHigh = tester.getSize(fmCard).height;
          toneState.active.fletcherMunson.enabled = true;
          toneState.update((_) {});
          await tester.pump();
          expect(
            (tester.getSize(fmCard).height - hAtHigh).abs(),
            lessThanOrEqualTo(0.1),
          );
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      'LiveprogPage script row selection does not yank sidebar scroll offset',
      (tester) async {
        final scripts = List<String>.generate(
          60,
          (i) => 'script_${(i + 1).toString().padLeft(3, '0')}.eel',
        );
        final memSettings = ThemeAwareSettingsService.inMemory();
        ThemeController.instance.resetForTest(settings: memSettings);
        final state = ViperState.forTest(
          settings: memSettings,
          liveprogFiles: scripts,
        );
        addTearDown(state.dispose);

        await _pumpScrollTest(
          tester,
          const LiveprogPage(),
          state: state,
          size: const Size(1100, 620),
        );
        await tester.pump(const Duration(milliseconds: 80));

        final listFinder = find.byType(ListView).first;
        final scrollState = tester.state<ScrollableState>(
          find.descendant(of: listFinder, matching: find.byType(Scrollable)),
        );
        scrollState.position.jumpTo(450.0);
        await tester.pump();
        final offsetBefore = scrollState.position.pixels;

        final targetRow = find.text('script_018.eel');
        expect(targetRow, findsOneWidget);
        await tester.tap(targetRow);
        await tester.pump(const Duration(milliseconds: 150));
        expect(
          (scrollState.position.pixels - offsetBefore).abs(),
          lessThanOrEqualTo(0.1),
          reason:
              'LiveprogPage sidebar jumped on script row click: $offsetBefore -> ${scrollState.position.pixels}',
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
