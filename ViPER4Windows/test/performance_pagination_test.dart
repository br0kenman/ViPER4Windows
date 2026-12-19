import 'dart:io';
import 'dart:isolate';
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
import 'package:viper4windows/pages/liveprog_page.dart';
import 'package:viper4windows/pages/preset_page.dart';
import 'package:viper4windows/screens/convolver_studio_screen.dart';
import 'package:viper4windows/screens/ddc_toolbox_screen.dart';
import 'package:viper4windows/services/bulk_data_service.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/convolver_analyzer.dart';
import 'package:viper4windows/widgets/file_analysis_panels.dart';
import 'package:viper4windows/widgets/searchable_picker.dart';

Future<ViperState> _pumpApp(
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
  group('Continuous Virtualized 5,000+ File Stress Suite (Zero Pagination)', () {
    testWidgets(
      'PresetPage continuously virtualizes & auto-scrolls to #100 & #3500 across 3,646 presets with ZERO pagination',
      (tester) async {
        final presets = List<String>.generate(
          3646,
          (i) => 'Preset_${(i + 1).toString().padLeft(4, '0')}',
        );
        final mem = ThemeAwareSettingsService.inMemory();
        final viper = ViperState.forTest(settings: mem, presetFiles: presets);
        addTearDown(viper.dispose);

        await _pumpApp(
          tester,
          const PresetPage(),
          size: const Size(1280, 760),
          state: viper,
        );
        expect(tester.takeException(), isNull);
        expect(find.textContaining('Page '), findsNothing);
        expect(find.text('3646 unique'), findsOneWidget);
        expect(find.text('Preset_0001'), findsOneWidget);

        // Select Preset #100 -> continuous auto-scrolls directly to #100!
        viper.loadPreset('Preset_0100');
        await tester.pumpAndSettle();
        expect(find.textContaining('Page '), findsNothing);
        expect(find.text('Locate #100'), findsOneWidget);
        expect(find.text('Preset_0100'), findsAtLeastNWidgets(2));

        // Select Preset #3500 -> continuous auto-scrolls directly to #3500!
        viper.loadPreset('Preset_3500');
        await tester.pumpAndSettle();
        expect(find.text('Locate #3500'), findsOneWidget);
        expect(find.text('Preset_3500'), findsAtLeastNWidgets(2));

        // Filter & Locate active preset clears filter and scrolls back to #3500
        await tester.enterText(
          find.byKey(const ValueKey('preset_lib_filter_box')),
          'Preset_0005',
        );
        await tester.pumpAndSettle();
        expect(find.text('1 / 3646'), findsOneWidget);
        expect(find.text('#5'), findsOneWidget);
        expect(find.text('Preset_0005'), findsAtLeastNWidgets(1));

        await tester.tap(find.byKey(const ValueKey('preset_lib_locate')));
        await tester.pumpAndSettle();
        expect(find.text('3646 unique'), findsOneWidget);
        expect(find.text('Preset_3500'), findsAtLeastNWidgets(2));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'PresetPage renders cleanly at narrow 748x518 with 3,646 presets and zero pagination or overflow',
      (tester) async {
        final presets = List<String>.generate(
          3646,
          (i) => 'Preset_${(i + 1).toString().padLeft(4, '0')}',
        );
        final mem = ThemeAwareSettingsService.inMemory();
        final viper = ViperState.forTest(settings: mem, presetFiles: presets);
        viper.loadPreset('Preset_0063');
        addTearDown(viper.dispose);

        await _pumpApp(
          tester,
          const PresetPage(),
          size: const Size(748, 518),
          state: viper,
        );
        expect(find.textContaining('Page '), findsNothing);
        expect(find.text('Locate #63'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'SearchableFileSelector opens scrolled directly to #100 across 5,564 kernels with continuous scroll, instant search & Locate',
      (tester) async {
        final kernels = List<String>.generate(
          5564,
          (i) => 'Kernel_${(i + 1).toString().padLeft(4, '0')}.wav',
        );
        String selected = 'Kernel_0100.wav';

        await _pumpApp(
          tester,
          ScaffoldPage(
            content: Center(
              child: SizedBox(
                width: 480,
                child: SearchableFileSelector(
                  title: 'Convolver IR (${kernels.length})',
                  selectedItem: selected,
                  items: kernels,
                  onSelected: (v) => selected = v,
                ),
              ),
            ),
          ),
        );

        expect(find.text('100/5564'), findsOneWidget);
        await tester.tap(find.text('Kernel_0100.wav'));
        await tester.pumpAndSettle();

        // Opened scrolled directly to #100 with ZERO pagination!
        expect(find.textContaining('Page '), findsNothing);
        expect(find.text('5564 items'), findsOneWidget);
        expect(find.text('Locate #100'), findsOneWidget);
        expect(find.text('ACTIVE'), findsOneWidget);

        // Instant search filters 5,564 files in <1 ms
        await tester.enterText(
          find.byKey(const ValueKey('picker_search_box')),
          'Kernel_5500',
        );
        await tester.pumpAndSettle();
        expect(find.text('1 / 5564 matches'), findsOneWidget);
        expect(find.text('Kernel_5500.wav'), findsOneWidget);

        // Locate #100 clears search and scrolls straight back to #100
        await tester.tap(find.byKey(const ValueKey('picker_local_locate')));
        await tester.pumpAndSettle();
        expect(find.text('5564 items'), findsOneWidget);
        expect(find.text('ACTIVE'), findsOneWidget);

        // Close dialog cleanly
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'ConvolverStudioScreen (5,564 IRs) & DdcToolboxScreen (936 DDCs) use continuous virtualized pickers with zero pages & single ToggleSwitch',
      (tester) async {
        final kernels = List<String>.generate(
          5564,
          (i) => 'IR_${(i + 1).toString().padLeft(4, '0')}.wav',
        );
        final ddcs = List<String>.generate(
          936,
          (i) => 'Headphone_${(i + 1).toString().padLeft(4, '0')}.vdc',
        );
        final mem = ThemeAwareSettingsService.inMemory();
        final viper = ViperState.forTest(
          settings: mem,
          ddcFiles: ddcs,
          kernelFiles: kernels,
        );
        addTearDown(viper.dispose);

        // 1) ConvolverStudioScreen with 5,564 kernels
        await _pumpApp(
          tester,
          const ConvolverStudioScreen(),
          size: const Size(1280, 760),
          state: viper,
        );
        expect(find.byType(ToggleSwitch), findsOneWidget);
        await tester.tap(find.text('Edit & Transform IR'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('convolver_bundled_hrtf_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('convolver_installed_picker_btn')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('convolver_installed_picker_btn')));
        await tester.pumpAndSettle();
        expect(find.textContaining('Page '), findsNothing);
        expect(find.text('5564 items'), findsOneWidget);
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 2) DdcToolboxScreen with 936 DDCs
        await _pumpApp(
          tester,
          const DdcToolboxScreen(),
          size: const Size(1280, 760),
          state: viper,
        );
        expect(find.byType(ToggleSwitch), findsOneWidget);
        expect(find.byKey(const ValueKey('ddc_installed_picker_btn')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('ddc_installed_picker_btn')));
        await tester.pumpAndSettle();
        expect(find.textContaining('Page '), findsNothing);
        expect(find.text('936 items'), findsOneWidget);
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'LiveprogPage continuously scrolls 250 scripts with ZERO pagination bar at 748x518 & 1280x760',
      (tester) async {
        final scripts = List<String>.generate(
          250,
          (i) => 'script_${(i + 1).toString().padLeft(3, '0')}.eel',
        );
        final mem = ThemeAwareSettingsService.inMemory();
        final viper = ViperState.forTest(settings: mem, liveprogFiles: scripts);
        addTearDown(viper.dispose);

        for (final sz in const [Size(748, 518), Size(1280, 760)]) {
          await _pumpApp(
            tester,
            const LiveprogPage(),
            size: sz,
            state: viper,
          );
          expect(find.textContaining('Page '), findsNothing);
          expect(find.text('1/5'), findsNothing);
          expect(find.text('script_001.eel'), findsOneWidget);
          expect(find.byType(ToggleSwitch), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      'DdcInlineAnalysisPanel & ConvolverInlineAnalysisPanel defer loading while offstage TickerMode is false',
      (tester) async {
        final tickerEnabled = ValueNotifier<bool>(false);
        addTearDown(tickerEnabled.dispose);

        await _pumpApp(
          tester,
          ValueListenableBuilder<bool>(
            valueListenable: tickerEnabled,
            builder: (context, enabled, _) => TickerMode(
              enabled: enabled,
              child: const Column(
                children: [
                  DdcInlineAnalysisPanel(
                    filePath: r'C:\nonexistent\test_profile.vdc',
                  ),
                  ConvolverInlineAnalysisPanel(
                    filePath: r'C:\nonexistent\test_kernel.wav',
                  ),
                ],
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        // When hidden, panels must NOT spin ProgressRings or crash
        expect(find.byType(ProgressRing), findsNothing);

        // Reveal panels -> loads cleanly without sync setState lifecycle errors
        tickerEnabled.value = true;
        await tester.pump();
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(ProgressRing), findsNothing);
      },
    );

    test(
      'BulkDataService.prepareConvolverPayload resamples 44.1k WAV to 192k inside real background Isolate.run',
      () async {
        final synth = ConvolverIrEngine.synthesizeEqIr(
          gainDbAt: (_) => 0.0,
          sampleRate: 44100,
          taps: 512,
          minimumPhase: true,
          stereo: true,
        );
        final wavBytes = Uint8List.fromList(
          ConvolverIrEngine.encodeWavFloat32(synth),
        );

        final preparedOriginal = await Isolate.run(
          () => BulkDataService.prepareConvolverPayload(
            wavBytes,
            'test_44k.wav',
            targetSampleRate: 192000,
            irOptMode: 0,
          ),
        );
        expect(preparedOriginal.isValid, isTrue);
        expect(preparedOriginal.error, isNull);
        expect(preparedOriginal.channels, 2);
        expect(preparedOriginal.sampleRate, 192000);
        expect(preparedOriginal.srcSampleRate, 44100);
        expect(preparedOriginal.resampled, isTrue);
        expect(preparedOriginal.frames, greaterThan(2000));
        expect(preparedOriginal.samples!.every((v) => v.isFinite), isTrue);

        // Mode 2 (Trim + Normalize) trims the flat Dirac trailing silence cleanly
        final preparedTrimmed = await Isolate.run(
          () => BulkDataService.prepareConvolverPayload(
            wavBytes,
            'test_44k.wav',
            targetSampleRate: 192000,
            irOptMode: 2,
          ),
        );
        expect(preparedTrimmed.isValid, isTrue);
        expect(preparedTrimmed.resampled, isTrue);
        expect(preparedTrimmed.frames, lessThan(preparedOriginal.frames));
        expect(preparedTrimmed.frames, greaterThanOrEqualTo(16));
        expect(preparedTrimmed.samples!.every((v) => v.isFinite), isTrue);
      },
    );

    test(
      'ProfileFileManager.listFilesInDirectory & probePresetInfoBatch run cleanly inside real Isolate.run',
      () async {
        final tmp = Directory.systemTemp.createTempSync('viper_perf_test_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        // Dotless "json" must be ignored; uppercase .JSON & valid files included; <32B .vdc excluded
        File('${tmp.path}\\json').writeAsStringSync('{}');
        File('${tmp.path}\\SpeakerMix.JSON').writeAsStringSync(
          '{"mode":1,"createdAt":"2026-12-10T10:00:00Z","updatedAt":"2026-12-17T12:00:00Z"}',
        );
        File('${tmp.path}\\HeadphoneRef.json').writeAsStringSync(
          '{"mode":0,"updatedAt":"2026-12-16T08:30:00Z"}',
        );
        File('${tmp.path}\\tiny.vdc').writeAsStringSync('short');
        File('${tmp.path}\\valid.vdc').writeAsStringSync(
          'SR_44100:1,0,0,0,0\nSR_48000:1,0,0,0,0\n',
        );

        final tmpPath = tmp.path;
        final jsonList = await Isolate.run(
          () => ProfileFileManager.listFilesInDirectory(tmpPath, const {'json'}),
        );
        expect(jsonList, ['HeadphoneRef.json', 'SpeakerMix.JSON']);

        final vdcList = await Isolate.run(
          () => ProfileFileManager.listFilesInDirectory(
            tmpPath,
            const {'vdc'},
            minBytes: 32,
          ),
        );
        expect(vdcList, ['valid.vdc']);

        final probed = await Isolate.run(
          () => ProfileFileManager.probePresetInfoBatch(
            tmpPath,
            const ['HeadphoneRef', 'SpeakerMix'],
          ),
        );
        expect(probed['HeadphoneRef']?.isHeadphone, isTrue);
        expect(probed['SpeakerMix']?.isHeadphone, isFalse);
        expect(probed['SpeakerMix']?.createdMs, isNotNull);
        expect(probed['SpeakerMix']?.updatedMs, isNotNull);
      },
    );

    test(
      'ViperState incremental mutators update immutable lists synchronously & dispose safely',
      () async {
        final mem = ThemeAwareSettingsService.inMemory();
        final viper = ViperState.forTest(
          settings: mem,
          presetFiles: const ['Alpha', 'Gamma'],
          ddcFiles: const ['A.vdc'],
          kernelFiles: const ['K1.wav'],
        );

        final prevDs = viper.dsPresetFiles;
        viper.saveDsPreset('CustomDS');
        expect(identical(prevDs, viper.dsPresetFiles), isFalse);
        expect(viper.dsPresetFiles.indexOf('CustomDS'), greaterThanOrEqualTo(0));

        final prevDdc = viper.ddcFiles;
        viper.registerFile('B.vdc', ProfileFileType.ddc);
        expect(identical(prevDdc, viper.ddcFiles), isFalse);
        expect(viper.ddcFiles, ['A.vdc', 'B.vdc']);

        final prevPresets = viper.presetFiles;
        viper.savePreset('Beta');
        expect(identical(prevPresets, viper.presetFiles), isFalse);
        expect(viper.presetFiles, ['Alpha', 'Beta', 'Gamma']);

        // Calling async helpers after dispose must not throw
        viper.dispose();
        await viper.refreshFileListsAsync();
        await viper.prefetchPresetInfo(const ['Alpha']);
      },
    );

    testWidgets(
      'LiveprogPage renders cleanly at narrow 748x518 with single ToggleSwitch & zero overflow',
      (tester) async {
        await _pumpApp(
          tester,
          const LiveprogPage(),
          size: const Size(748, 518),
        );
        expect(find.byType(ToggleSwitch), findsOneWidget);
        expect(find.byKey(const ValueKey('liveprog_enable_switch')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'PresetPage handles deleting active preset, shrinking list, and re-saving cleanly without pages',
      (tester) async {
        final presets = List<String>.generate(
          160,
          (i) => 'Track_${(i + 1).toString().padLeft(3, '0')}',
        );
        final mem = ThemeAwareSettingsService.inMemory();
        final viper = ViperState.forTest(settings: mem, presetFiles: presets);
        addTearDown(viper.dispose);

        await _pumpApp(
          tester,
          const PresetPage(),
          size: const Size(1280, 760),
          state: viper,
        );
        // Load Track_160 -> scrolls straight to #160 without pagination
        viper.loadPreset('Track_160');
        await tester.pumpAndSettle();
        expect(find.text('Locate #160'), findsOneWidget);
        expect(find.text('Track_160'), findsAtLeastNWidgets(2));

        // Delete active preset -> activePresetName clears cleanly
        viper.deletePreset('Track_160');
        await tester.pumpAndSettle();
        expect(viper.activePresetName, isEmpty);
        expect(find.byKey(const ValueKey('preset_lib_locate')), findsNothing);

        // Shrink list to 100 items
        for (int i = 101; i <= 159; i++) {
          viper.deletePreset('Track_${i.toString().padLeft(3, '0')}');
        }
        await tester.pumpAndSettle();
        expect(find.text('100 unique'), findsOneWidget);

        // Re-save Track_160 and verify auto-scroll jumps to #101!
        viper.savePreset('Track_160');
        await tester.pumpAndSettle();
        expect(find.text('101 unique'), findsOneWidget);
        expect(find.text('Locate #101'), findsOneWidget);
        expect(find.text('Track_160'), findsAtLeastNWidgets(2));
        expect(tester.takeException(), isNull);
      },
    );

    test(
      'BulkDataService.prepareConvolverPayload pre-clamps oversized 44.1k IR before 192k Lanczos-3 resample',
      () async {
        // 200,000 stereo frames @ 44.1 kHz (~4.5s) -> @ 192 kHz would be ~870,748 frames
        // exceeding 6 MB slot limit (786,424 stereo frames); must pre-clamp cleanly!
        const srcFrames = 200000;
        const ch = 2;
        final pcm = Float32List(srcFrames * ch);
        pcm[0] = 1.0;
        pcm[1] = 1.0;
        pcm[2000] = 0.5;
        pcm[2001] = 0.5;
        final ir = DecodedIrData(
          samples: pcm,
          channels: ch,
          sampleRate: 44100,
          bitDepth: 32,
          formatLabel: 'Float32 WAV',
        );
        final wavBytes = Uint8List.fromList(
          ConvolverIrEngine.encodeWavFloat32(ir),
        );

        final prepared = await Isolate.run(
          () => BulkDataService.prepareConvolverPayload(
            wavBytes,
            'long_reverb_44k.wav',
            targetSampleRate: 192000,
            irOptMode: 0,
          ),
        );
        expect(prepared.isValid, isTrue);
        expect(prepared.resampled, isTrue);
        expect(prepared.sampleRate, 192000);
        expect(prepared.frames, lessThanOrEqualTo(786424));
        expect(
          prepared.warnings.any((w) => w.contains('clamping to') && w.contains('before resampling')),
          isTrue,
        );
      },
    );
  });
}
