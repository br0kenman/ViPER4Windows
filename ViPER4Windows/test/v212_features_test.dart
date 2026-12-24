import 'dart:convert';
import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:viper4windows/app.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/device_settings.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/pages/devices_page.dart';
import 'package:viper4windows/pages/output_page.dart';
import 'package:viper4windows/pages/preset_page.dart';
import 'package:viper4windows/services/device_detection_service.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/services/settings_service.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/services/studio_backup_service.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/db_format.dart';
import 'package:viper4windows/widgets/master_meter_bridge.dart';
import 'package:viper4windows/widgets/number_input_dialog.dart';
import 'package:viper4windows/widgets/studio_slider.dart';
import 'package:viper4windows/widgets/visualizer_bar.dart';
import 'package:viper4windows/widgets/wired_status_card.dart';

void main() {
  group('v2.1.2 Neutral 0.0 dB Formatting & Keyboard Arrow Controls', () {
    test('formatSignedDb keeps zero strictly neutral (no +0.0 dB or -0.0 dB)', () {
      expect(formatSignedDb(0.0), '0.0 dB');
      expect(formatSignedDb(-0.0), '0.0 dB');
      expect(formatSignedDb(0.04), '0.0 dB');
      expect(formatSignedDb(-0.04), '0.0 dB');
      expect(formatSignedDb(0.06), '+0.1 dB');
      expect(formatSignedDb(-0.06), '-0.1 dB');
      expect(formatSignedDb(6.0, suffix: 'dB'), '+6.0dB');
      expect(formatSignedDb(0.0, suffix: 'dB'), '0.0dB');
      expect(formatSignedDb(-96.0, floorInfinityDb: -69.5, suffix: ''), '-∞');
      expect(formatSignedDb(double.negativeInfinity), '-∞ dB');
      expect(formatSignedDb(double.infinity), '+∞ dB');
      expect(formatSignedDb(double.nan), '-∞ dB');
    });

    testWidgets(
      'MasterMeterBridge OUT renders neutral 0.0dB (never +0.0dB) and steps cleanly with arrow & reset keys',
      (tester) async {
        final state = ViperState.forTest(apoVersion: '2.1.2(261227)');
        addTearDown(state.dispose);
        state.active.out.volume = 100;

        await tester.pumpWidget(
          ChangeNotifierProvider<ViperState>.value(
            value: state,
            child: ViperThemeScope(
              controller: ThemeController.instance,
              child: FluentApp(
                localizationsDelegates: S.localizationsDelegates,
                supportedLocales: S.supportedLocales,
                home: ScaffoldPage(
                  content: SizedBox(
                    width: 132,
                    height: 600,
                    child: MasterMeterBridge(
                      systemVolume: 0.5,
                      onSystemVolumeChanged: (_) {},
                      onToggleMute: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('0.0dB'), findsWidgets);
        expect(find.text('+0.0dB'), findsNothing);

        // Focus the OUT slider (first StudioSlider in MasterMeterBridge)
        final outSlider = find.byType(StudioSlider).first;
        await tester.tap(outSlider);
        await tester.pump();

        // Set to 99 then press ArrowRight -> must land on exact 100 (0.0dB)
        state.update((s) => s.out.volume = 99);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(state.active.out.volume, 100);
        expect(find.text('+0.0dB'), findsNothing);

        // PageUp steps up, pressing 0 resets right back to neutral 100 (0.0dB)
        await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
        await tester.pump();
        expect(state.active.out.volume, greaterThan(100));

        await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
        await tester.pump();
        expect(state.active.out.volume, 100);
      },
    );

    testWidgets('OutputPage Gain renders neutral 0.0 dB (never +0.0 dB)', (
      tester,
    ) async {
      final state = ViperState.forTest(apoVersion: '2.1.2(261227)');
      addTearDown(state.dispose);
      state.active.out.volume = 100;

      await tester.pumpWidget(
        ChangeNotifierProvider<ViperState>.value(
          value: state,
          child: ViperThemeScope(
            controller: ThemeController.instance,
            child: const FluentApp(
              localizationsDelegates: S.localizationsDelegates,
              supportedLocales: S.supportedLocales,
              home: OutputPage(),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('0.0 dB'), findsWidgets);
      expect(find.text('+0.0 dB'), findsNothing);
    });

    testWidgets('NumberInputDialog supports ArrowUp and ArrowDown stepping', (
      tester,
    ) async {
      double? committed;
      await tester.pumpWidget(
        FluentApp(
          localizationsDelegates: S.localizationsDelegates,
          supportedLocales: S.supportedLocales,
          home: Builder(
            builder: (ctx) => Button(
              onPressed: () => NumberInputDialog.show(
                ctx,
                label: 'Output Gain',
                value: 0.0,
                min: -60.0,
                max: 6.0,
                decimals: 1,
                unit: 'dB',
                onCommit: (v) => committed = v,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();

      expect(committed, closeTo(0.2, 1e-6));
    });
  });

  group('v2.1.2 Live Header Badge & 32K Hi-Res Tooltip', () {
    testWidgets(
      'AudioPipelineHeaderBadge shows real live ms + dBFS with 0.0px jitter across updates',
      (tester) async {
        const dev = WiredDeviceInfo(
          id: '{1e96aa1a-9914-4802-bccd-220795379f12}',
          name: 'Speakers (Cyberdrive)',
          enumerator: 'USB',
          sampleRate: 192000,
          validBits: 24,
          containerBits: 32,
          channels: 2,
          isFloat: true,
        );
        final state = ViperState.forTest(
          wiredDeviceInfo: dev,
          apoSampleRate: 192000,
          apoVersion: '2.1.2(261227)',
        );
        addTearDown(state.dispose);
        state.statsNotifier.value = SharedStats(
          cpuMicroseconds: 380,
          outputPeakL: 0.25,
          outputPeakR: 0.18,
          streamSampleRate: 192000,
          streamFlags: 0x285,
        );

        await tester.pumpWidget(
          ChangeNotifierProvider<ViperState>.value(
            value: state,
            child: ViperThemeScope(
              controller: ThemeController.instance,
              child: FluentApp(
                home: ScaffoldPage(
                  content: Center(
                    child: AudioPipelineHeaderBadge(
                      onTap: () {},
                      showLivePeak: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final badgeFinder = find.byKey(const ValueKey('header_pipeline_badge'));
        final baseline = tester.getSize(badgeFinder);
        expect(find.text('24b/192k · 9,216 kbps'), findsOneWidget);
        expect(find.text('0.38 ms'), findsOneWidget);
        expect(find.text('-12.0 dBFS'), findsOneWidget);

        // Live telemetry changes must update text cleanly with 0.0px geometry shift
        state.statsNotifier.value = SharedStats(
          cpuMicroseconds: 1420,
          outputPeakL: 0.0,
          outputPeakR: 0.0,
          streamSampleRate: 192000,
          streamFlags: 0x285,
        );
        await tester.pump();
        expect(find.text('1.42 ms'), findsOneWidget);
        expect(find.text('-∞ dBFS'), findsOneWidget);
        expect(tester.getSize(badgeFinder), baseline);
      },
    );

    testWidgets(
      'Spectrum Settings 32K button exposes explicit Hi-Res recommendation tooltip at 192 kHz',
      (tester) async {
        VisualizerPrefs.instance.resetForTest();
        addTearDown(VisualizerPrefs.instance.resetForTest);
        final state = ViperState.forTest(
          apoSampleRate: 192000,
          apoVersion: '2.1.2(261227)',
        );
        addTearDown(state.dispose);
        VisualizerPrefs.instance.vizMode = 3; // Spectrum (0 is VU)

        await tester.pumpWidget(
          ChangeNotifierProvider<ViperState>.value(
            value: state,
            child: ViperThemeScope(
              controller: ThemeController.instance,
              child: const FluentApp(
                localizationsDelegates: S.localizationsDelegates,
                supportedLocales: S.supportedLocales,
                home: ScaffoldPage(
                  content: SizedBox(
                    width: 1000,
                    height: 240,
                    child: VisualizerBar(height: 186, isProcessing: true),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // Open Spectrum Settings flyout (settings gear icon)
        final gear = find.byIcon(FluentIcons.settings);
        expect(gear, findsOneWidget);
        await tester.tap(gear);
        await tester.pumpAndSettle();

        final btn32k = find.byKey(const ValueKey('fft_res_32K'));
        expect(btn32k, findsOneWidget);
        final tooltipFinder = find.descendant(
          of: btn32k,
          matching: find.byType(Tooltip),
        );
        expect(tooltipFinder, findsOneWidget);
        final tipWidget = tester.widget<Tooltip>(tooltipFinder);
        expect(tipWidget.message, contains('Recommended for Hi-Res'));
        expect(tipWidget.message, contains('Hz/bin'));
      },
    );
  });

  group('v2.1.2 Features 6.1–6.4 (Debounce, Missing Asset Toast, ZIP Backup, Auto-Endpoint)', () {
    test('6.1 stepPreset debounces BulkData reload by 100 ms across rapid steps', () async {
      final state = ViperState.forTest(
        presetFiles: const ['P1', 'P2', 'P3', 'P4', 'P5'],
        apoVersion: '2.1.2(261227)',
      );
      addTearDown(state.dispose);
      state.bulkReloadDispatchCount = 0;

      // Rapidly step 5 times within a few milliseconds
      state.stepPreset(1);
      state.stepPreset(1);
      state.stepPreset(1);
      state.stepPreset(1);
      state.stepPreset(1);
      expect(state.activePresetName, 'P5');
      expect(
        state.bulkReloadDispatchCount,
        0,
        reason: 'Rapid stepping must wait for 100ms debounce before heavy BulkData sync',
      );

      await Future<void>.delayed(const Duration(milliseconds: 140));
      expect(
        state.bulkReloadDispatchCount,
        1,
        reason: 'Exactly ONE debounced BulkData reload must execute for final preset',
      );
    });

    testWidgets(
      '6.2 Missing IR/DDC notice displays non-intrusive warning InfoBar in StudioWorkstationView',
      (tester) async {
        final state = ViperState.forTest(apoVersion: '2.1.2(261227)');
        addTearDown(state.dispose);

        await tester.pumpWidget(
          ChangeNotifierProvider<ViperState>.value(
            value: state,
            child: ViperThemeScope(
              controller: ThemeController.instance,
              child: FluentApp(
                localizationsDelegates: S.localizationsDelegates,
                supportedLocales: S.supportedLocales,
                home: StudioWorkstationView(
                  systemVolume: 0.5,
                  onSystemVolumeChanged: (_) {},
                  onToggleMute: () {},
                  onPopOutDock: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        state.missingAssetNotifier.value = (
          id: 1,
          title: 'Missing Convolver IR',
          detail: 'File "missing_ir.wav" was not found in Kernel/ folder.',
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(const ValueKey('missing_asset_infobar')), findsOneWidget);
        expect(find.text('Missing Convolver IR'), findsOneWidget);
        expect(find.textContaining('missing_ir.wav'), findsOneWidget);
      },
    );

    test('6.3 StudioBackupService round-trips cleanly and blocks Zip-Slip / CRC tampering', () async {
      final tmp = await Directory.systemTemp.createTemp('v4w_backup_test_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });

      final srcApp = Directory(p.join(tmp.path, 'src_app'));
      final srcSup = Directory(p.join(tmp.path, 'src_sup'));
      await Directory(p.join(srcApp.path, 'Preset')).create(recursive: true);
      await Directory(p.join(srcApp.path, 'devices')).create(recursive: true);
      await srcSup.create(recursive: true);

      await File(p.join(srcApp.path, 'settings.json')).writeAsString(
        jsonEncode({'masterEnabled': true, 'autoRememberEndpointProfile': true}),
      );
      await File(p.join(srcApp.path, 'Preset', 'StudioMix.json')).writeAsString(
        jsonEncode({'mode': 0, 'eq': {'enabled': true}}),
      );
      await File(p.join(srcApp.path, 'devices', 'usb_dac.json')).writeAsString(
        jsonEncode({
          'deviceId': 'usb_dac',
          'deviceName': 'USB DAC',
          'fxType': 0,
          'activePresetName': 'StudioMix',
          'settings': {'mode': 0},
        }),
      );
      await File(p.join(srcSup.path, 'autoeq_sound_profiles.json')).writeAsString(
        jsonEncode([{'name': 'Warm IEM', 'bassBoostGain': 4.0}]),
      );

      final zipPath = p.join(tmp.path, 'studio_backup.zip');
      final exported = await StudioBackupService.exportBackup(
        zipPath,
        appDataDirOverride: srcApp.path,
        supportDirOverride: srcSup.path,
      );
      expect(exported.includedSettings, isTrue);
      expect(exported.includedAutoEqProfiles, isTrue);
      expect(exported.presetCount, 1);
      expect(exported.deviceCount, 1);
      expect(exported.archiveBytes, greaterThan(100));

      // Restore into clean target directories
      final dstApp = Directory(p.join(tmp.path, 'dst_app'));
      final dstSup = Directory(p.join(tmp.path, 'dst_sup'));
      final restored = await StudioBackupService.restoreBackup(
        zipPath,
        appDataDirOverride: dstApp.path,
        supportDirOverride: dstSup.path,
      );
      expect(restored.restoredSettings, isTrue);
      expect(restored.restoredAutoEqProfiles, isTrue);
      expect(restored.presetCount, 1);
      expect(restored.deviceCount, 1);
      expect(restored.sourceAppVersion, StudioBackupService.appVersion);
      expect(
        await File(p.join(dstApp.path, 'Preset', 'StudioMix.json')).exists(),
        isTrue,
      );
      expect(
        await File(p.join(dstSup.path, 'autoeq_sound_profiles.json')).exists(),
        isTrue,
      );

      // Security: Zip-Slip traversal entry must throw and write NOTHING
      final evilZipBytes = StudioBackupService.encodeZip({
        'manifest.json': Uint8List.fromList(
          utf8.encode(jsonEncode({'format': StudioBackupService.formatId})),
        ),
        '../pwn.json': Uint8List.fromList(utf8.encode('{}')),
      });
      final evilZip = File(p.join(tmp.path, 'evil.zip'));
      await evilZip.writeAsBytes(evilZipBytes);
      expect(
        () => StudioBackupService.restoreBackup(
          evilZip.path,
          appDataDirOverride: p.join(tmp.path, 'evil_out'),
          supportDirOverride: p.join(tmp.path, 'evil_sup'),
        ),
        throwsFormatException,
      );
      expect(await File(p.join(tmp.path, 'pwn.json')).exists(), isFalse);

      // Security: Disallowed executable entry must throw
      final exeZipBytes = StudioBackupService.encodeZip({
        'manifest.json': Uint8List.fromList(
          utf8.encode(jsonEncode({'format': StudioBackupService.formatId})),
        ),
        'presets/dropper.exe': Uint8List.fromList([0x4D, 0x5A, 0x90, 0x00]),
      });
      expect(
        () => StudioBackupService.decodeZip(exeZipBytes),
        throwsFormatException,
      );

      // Security: CRC-32 corruption must throw
      final tampered = Uint8List.fromList(await File(zipPath).readAsBytes());
      tampered[45] ^= 0xFF;
      expect(
        () => StudioBackupService.decodeZip(tampered),
        throwsFormatException,
      );
    });

    test('6.4 Auto-Remember Profile per Audio Endpoint saves & restores HP/SPK + preset + hardens path', () async {
      final tmp = await Directory.systemTemp.createTemp('v4w_devices_test_');
      DeviceSettingsManager.testDirectoryOverride = tmp.path;
      addTearDown(() async {
        DeviceSettingsManager.testDirectoryOverride = null;
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });

      // Path traversal deviceId stays strictly inside tmp.path
      final sanitized = DeviceSettingsManager.sanitizeDeviceId(
        '../../Windows/System32/evil',
      );
      expect(sanitized.contains('..'), isFalse);
      expect(sanitized.contains('/'), isFalse);
      expect(sanitized.contains('\\'), isFalse);

      const usbDac = WiredDeviceInfo(
        id: '{11111111-2222-3333-4444-555555555555}',
        name: 'USB DAC',
        isHeadphone: false,
      );
      final state = ViperState.forTest(
        settings: SettingsService.inMemory(),
        wiredDeviceInfo: usbDac,
        presetFiles: const ['IEM_Studio', 'BT_Chill'],
        apoVersion: '2.1.2(261227)',
      );
      addTearDown(state.dispose);

      // User overrides USB DAC to Headphone mode (0) + preset IEM_Studio + Bass ON
      state.fxType = 0;
      state.loadPreset('IEM_Studio');
      state.update((s) => s.bass.enabled = true);

      // Switch to Bluetooth endpoint (Speaker mode 1 + preset BT_Chill + Bass OFF)
      state.simulateEndpointSwitchForTest(
        '{AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE}',
        'Bluetooth Headset',
        false,
      );
      state.fxType = 1;
      state.loadPreset('BT_Chill');
      state.update((s) => s.bass.enabled = false);

      // Switch back to USB DAC -> must automatically restore Headphone mode (0),
      // preset IEM_Studio, AND Bass ON even though Windows reports isHeadphone=false!
      state.simulateEndpointSwitchForTest(
        '{11111111-2222-3333-4444-555555555555}',
        'USB DAC',
        false,
      );
      expect(state.fxType, 0);
      expect(state.activePresetName, 'IEM_Studio');
      expect(state.active.bass.enabled, isTrue);

      // Switch back to Bluetooth -> restores Speaker mode (1), BT_Chill, Bass OFF
      state.simulateEndpointSwitchForTest(
        '{AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE}',
        'Bluetooth Headset',
        false,
      );
      expect(state.fxType, 1);
      expect(state.activePresetName, 'BT_Chill');
      expect(state.active.bass.enabled, isFalse);
    });

    testWidgets('PresetPage & DevicesPage render new v2.1.2 cards cleanly', (
      tester,
    ) async {
      final state = ViperState.forTest(
        presetFiles: const ['StudioMix'],
        apoVersion: '2.1.2(261227)',
      );
      addTearDown(state.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<ViperState>.value(
          value: state,
          child: ViperThemeScope(
            controller: ThemeController.instance,
            child: const FluentApp(
              localizationsDelegates: S.localizationsDelegates,
              supportedLocales: S.supportedLocales,
              home: PresetPage(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('studio_backup_card')), findsOneWidget);
      expect(find.byKey(const ValueKey('backup_export_btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('backup_restore_btn')), findsOneWidget);

      await tester.pumpWidget(
        ChangeNotifierProvider<ViperState>.value(
          value: state,
          child: ViperThemeScope(
            controller: ThemeController.instance,
            child: const FluentApp(
              localizationsDelegates: S.localizationsDelegates,
              supportedLocales: S.supportedLocales,
              home: DevicesPage(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('auto_remember_endpoint_card')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('auto_remember_endpoint_toggle')),
        findsOneWidget,
      );
    });
  });

  group('v2.1.2 Security & Audit Hardening Regressions', () {
    test('StudioBackupService rejects DOS reserved names, case duplicates, wrong root types, and sanitizes traversal fields', () async {
      expect(StudioBackupService.isAllowedBackupEntry('presets/CON.json'), isFalse);
      expect(StudioBackupService.isAllowedBackupEntry('presets/COM1.json'), isFalse);
      expect(StudioBackupService.isAllowedBackupEntry('presets/NUL.foo.json'), isFalse);
      expect(StudioBackupService.isAllowedBackupEntry('presets/foo..json'), isFalse);
      expect(StudioBackupService.isAllowedBackupEntry("presets/Crinacle's IEM +10%.json"), isTrue);

      // Case-insensitive duplicate rejection
      final dupZip = StudioBackupService.encodeZip({
        'manifest.json': Uint8List.fromList(utf8.encode(jsonEncode({
          'format': StudioBackupService.formatId,
          'version': 1,
        }))),
        'presets/A.json': Uint8List.fromList(utf8.encode('{}')),
        'presets/a.json': Uint8List.fromList(utf8.encode('{}')),
      });
      expect(
        () => StudioBackupService.decodeZip(dupZip),
        throwsA(isA<FormatException>()),
      );

      // Wrong JSON root type (List for settings.json) & traversal sanitization
      final tmp = await Directory.systemTemp.createTemp('v4w_sec_test_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final badRootZip = File(p.join(tmp.path, 'bad_root.zip'));
      await badRootZip.writeAsBytes(StudioBackupService.encodeZip({
        'manifest.json': Uint8List.fromList(utf8.encode(jsonEncode({
          'format': StudioBackupService.formatId,
          'version': 1,
        }))),
        'settings.json': Uint8List.fromList(utf8.encode('[]')),
      }));
      await expectLater(
        StudioBackupService.restoreBackup(
          badRootZip.path,
          appDataDirOverride: p.join(tmp.path, 'dst1'),
          supportDirOverride: p.join(tmp.path, 'sup1'),
        ),
        throwsA(isA<FormatException>()),
      );

      final evilZip = File(p.join(tmp.path, 'evil_paths.zip'));
      await evilZip.writeAsBytes(StudioBackupService.encodeZip({
        'manifest.json': Uint8List.fromList(utf8.encode(jsonEncode({
          'format': StudioBackupService.formatId,
          'version': 1,
        }))),
        'settings.json': Uint8List.fromList(utf8.encode(jsonEncode({
          'headphonePreset': {
            'ddcFilePath': r'..\..\..\Windows\win.ini',
            'convolutionKernelPath': r'..\..\secret.wav',
            'selectedScriptPath': r'C:\Users\victim\Desktop\notes.txt',
          },
        }))),
      }));
      final dst2 = p.join(tmp.path, 'dst2');
      await StudioBackupService.restoreBackup(
        evilZip.path,
        appDataDirOverride: dst2,
        supportDirOverride: p.join(tmp.path, 'sup2'),
      );
      final restoredSettings = jsonDecode(
        await File(p.join(dst2, 'settings.json')).readAsString(),
      ) as Map<String, dynamic>;
      final hp = restoredSettings['headphonePreset'] as Map<String, dynamic>;
      expect(hp['ddcFilePath'], '');
      expect(hp['convolutionKernelPath'], '');
      expect(hp['selectedScriptPath'], 'notes.txt');
    });

    test('DeviceSettingsManager.sanitizeDeviceId prevents reserved names, brace/dot collisions & UTF-8 collisions', () {
      expect(DeviceSettingsManager.sanitizeDeviceId('speaker'), 'speaker');
      expect(DeviceSettingsManager.sanitizeDeviceId('{speaker}'), isNot('speaker'));
      expect(DeviceSettingsManager.sanitizeDeviceId(' speaker '), isNot('speaker'));
      expect(DeviceSettingsManager.sanitizeDeviceId('CON'), startsWith('ep_'));
      expect(DeviceSettingsManager.sanitizeDeviceId('COM1'), startsWith('ep_'));
      final dotSanitized = DeviceSettingsManager.sanitizeDeviceId('foo.');
      expect(dotSanitized.contains('..'), isFalse);
      expect(
        StudioBackupService.isAllowedBackupEntry('devices/$dotSanitized.json'),
        isTrue,
      );
      expect(
        DeviceSettingsManager.sanitizeDeviceId('a\u0120b'),
        isNot(DeviceSettingsManager.sanitizeDeviceId('a\u0220b')),
      );
    });

    test('ProfileFileManager rejects traversal in filePath and unsafe filenames', () {
      final fm = ProfileFileManager.inMemory();
      expect(
        () => fm.filePath(r'..\..\evil.vdc', ProfileFileType.ddc),
        throwsArgumentError,
      );
      expect(
        () => fm.filePath('CON.json', ProfileFileType.preset),
        throwsArgumentError,
      );
      expect(ProfileFileManager.isSafeLeafFilename('my_ir.wav'), isTrue);
      expect(ProfileFileManager.isSafeLeafFilename(r'..\evil.wav'), isFalse);
    });

    test('MultibandCompressorState, DynamicEqState & OutputState clamp corrupt JSON safely', () {
      final mode = ModeState();
      mode.loadFromJson({
        'outputVolume': 999999,
        'channelPan': -5000,
        'limiter': 0,
        'mbcThresholds': <dynamic>[],
        'mbcCrossovers': <dynamic>[10],
        'dynEqBandCount': 99,
        'dynEqFreqs': <dynamic>[],
        'peqBands': List.generate(25, (i) => {'f': double.nan, 'g': 500, 'q': -1, 't': 99}),
      });
      expect(mode.out.volume, 200);
      expect(mode.out.channelPan, -100);
      expect(mode.out.limiter, 30);
      expect(mode.mbc.thresholds.length, 5);
      expect(mode.mbc.crossovers.length, 4);
      expect(mode.dynamicEq.bandCount, 8);
      expect(mode.dynamicEq.freqs.length, 8);
      expect(mode.eq.peqBands.length, 10);
      expect(mode.eq.peqBands.first.frequency.isFinite, isTrue);
    });
  });
}
