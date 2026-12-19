import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/pages/driver_page.dart';
import 'package:viper4windows/pages/dynamics_page.dart';
import 'package:viper4windows/pages/liveprog_ide.dart';
import 'package:viper4windows/pages/liveprog_page.dart';
import 'package:viper4windows/pages/preset_page.dart';
import 'package:viper4windows/screens/convolver_studio_screen.dart';
import 'package:viper4windows/screens/ddc_toolbox_screen.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/liveprog_console_service.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/eel_parser.dart';
import 'package:viper4windows/utils/folder_launcher.dart';
import 'package:viper4windows/widgets/searchable_picker.dart';
import 'package:viper4windows/widgets/studio_header.dart';
import 'package:viper4windows/widgets/studio_slider.dart';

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

/// Flushes multi-hop real `dart:io` Futures (`open` -> `read` -> `close`)
/// scheduled from inside a `testWidgets` `FakeAsync` zone so file handles close
/// deterministically before assertions and temp directory cleanup.
Future<void> _pumpRealIo(WidgetTester tester, {int hops = 8}) async {
  for (int i = 0; i < hops; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Uint8List _encodeUtf16LeWithBom(String text) {
  final units = text.codeUnits;
  final out = Uint8List(2 + units.length * 2);
  out[0] = 0xFF;
  out[1] = 0xFE;
  for (int i = 0; i < units.length; i++) {
    out[2 + i * 2] = units[i] & 0xFF;
    out[2 + i * 2 + 1] = (units[i] >> 8) & 0xFF;
  }
  return out;
}

Uint8List _encodeUtf16BeWithBom(String text) {
  final units = text.codeUnits;
  final out = Uint8List(2 + units.length * 2);
  out[0] = 0xFE;
  out[1] = 0xFF;
  for (int i = 0; i < units.length; i++) {
    out[2 + i * 2] = (units[i] >> 8) & 0xFF;
    out[2 + i * 2 + 1] = units[i] & 0xFF;
  }
  return out;
}

void main() {
  group('EelFileCodec & EelParser (JDSP4Linux + Encoding Hardening)', () {
    test('decodes UTF-8, UTF-8 BOM, UTF-16 LE BOM, UTF-16 BE BOM, and Latin-1 safely', () {
      const sample = 'desc: Café Filter\ngain:1<-6,6,0.5>Gain (dB)\n@init\ngain=1;\n@sample\nspl0*=1;\n';

      // UTF-8 BOM
      final utf8Bom = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(sample)]);
      final dUtf8Bom = EelFileCodec.decodeBytes(utf8Bom);
      expect(dUtf8Bom.startsWith('\uFEFF'), isFalse);
      expect(EelParser.parse(dUtf8Bom).description, equals('Café Filter'));
      expect(EelParser.parse(dUtf8Bom).parameters.length, equals(1));

      // UTF-16 LE BOM
      final dUtf16Le = EelFileCodec.decodeBytes(_encodeUtf16LeWithBom(sample));
      expect(dUtf16Le.startsWith('\uFEFF'), isFalse);
      expect(EelParser.parse(dUtf16Le).description, equals('Café Filter'));
      expect(EelParser.parse(dUtf16Le).parameters.first.key, equals('gain'));

      // UTF-16 BE BOM
      final dUtf16Be = EelFileCodec.decodeBytes(_encodeUtf16BeWithBom(sample));
      expect(dUtf16Be.startsWith('\uFEFF'), isFalse);
      expect(EelParser.parse(dUtf16Be).description, equals('Café Filter'));
      expect(EelParser.parse(dUtf16Be).parameters.first.key, equals('gain'));

      // Latin-1 / Windows-1252 bytes (invalid UTF-8 0xE9 = é, 0xB0 = °)
      final latinBytes = Uint8List.fromList([
        ...latin1.encode('desc: '),
        0x43, 0x61, 0x66, 0xE9, // Café in Latin-1
        ...latin1.encode(' 90'),
        0xB0, // ° in Latin-1
        ...latin1.encode('\ngain:0<-12,12,1>Gain\n@init\ngain=0;\n@sample\nspl0*=1;\n'),
      ]);
      final dLatin = EelFileCodec.decodeBytes(latinBytes);
      expect(dLatin, contains('Caf\u00E9 90\u00B0'));
      expect(EelParser.parse(dLatin).parameters.length, equals(1));

      // Odd-length UTF-16 LE BOM + embedded NUL code units are safely stripped
      final oddUtf16 = Uint8List.fromList([
        ..._encodeUtf16LeWithBom('desc: Safe\u0000Script\n@sample\nspl0=spl0;\n'),
        0x41, // trailing odd byte
      ]);
      final dOdd = EelFileCodec.decodeBytes(oddUtf16);
      expect(dOdd.contains('\u0000'), isFalse);
      expect(EelParser.parse(dOdd).description, equals('SafeScript'));
    });

    test('parses comma-without-step lists, preserves CRLF, injects {v1,v2} headers, and never corrupts @sample', () {
      const crlfScript =
          'desc: Section Safety\r\n'
          '//fftsize:{64,128,256,512}FFT Size\r\n'
          'slider1:0<0,2,{Off,Soft,Hard}>Mode\r\n'
          'gain:1<-12,12,0.5>Gain\r\n'
          '@slider\r\n'
          'notAHeader:5<0,10,1>Ignored\r\n'
          '@init\r\n'
          'fftsize = 256; tiny = 1e-3;\r\n'
          '/* gain = 99; */\r\n'
          '@sample\r\n'
          'gain = 0;\r\n'
          'spl0 = spl0;\r\n';

      final parsed = EelParser.parse(crlfScript);
      expect(
        parsed.parameters.map((e) => e.key).toList(),
        equals(['fftsize', 'slider1', 'gain']),
      );
      expect(parsed.parameters[1].isList, isTrue);
      expect(parsed.parameters[1].options, equals(['Off', 'Soft', 'Hard']));

      final initVals = EelParser.extractInitValues(crlfScript);
      expect(initVals['fftsize'], equals(256.0));
      expect(initVals['tiny'], closeTo(0.001, 1e-9));
      expect(initVals.containsKey('gain'), isFalse);

      final injected = EelParser.injectParameters(crlfScript, {
        'fftsize': 512.0,
        'slider1': 2.0,
        'gain': 6.0,
      });
      // Preserves CRLF
      expect(injected, contains('\r\n'));
      // Updates header `{...}` and `<...>` declarations
      expect(injected, contains('//fftsize:512{64,128,256,512}FFT Size\r\n'));
      expect(injected, contains('slider1:2<0,2,{Off,Soft,Hard}>Mode\r\n'));
      expect(injected, contains('gain:6<-12,12,0.5>Gain\r\n'));
      // Updates @init multi-statement assignment
      expect(injected, contains('fftsize = 512; tiny = 1e-3;\r\n'));
      // NEVER corrupts @sample `gain = 0;` or block-commented `/* gain = 99; */`
      expect(injected, contains('/* gain = 99; */\r\n'));
      expect(injected, contains('@sample\r\ngain = 0;\r\n'));
    });

    test('parses JDSP4Linux //-commented parameter headers and {v1,v2,...} value lists', () {
      const autopeakSample = '''desc: FFT Peak-Following Filter
//fftsize:{64,128,256,512,1024,2048,4096}FFT Size
//lowestFc:60<0,24000,10>Minimum Center Freq (Hz)
//highestFc:8000<0,24000,10>Maximum Center Freq (Hz)
//normal comment: not a param
//mode:1<0,2,1{Off,Soft,Hard}>Filter Mode

@init
fftsize=2048;
lowestFc = 800;
highestFc = 4000;
mode = 1;

@sample
spl0 = spl0;
''';
      final parsed = EelParser.parse(autopeakSample);
      expect(parsed.description, equals('FFT Peak-Following Filter'));
      expect(parsed.parameters.map((e) => e.key).toList(), equals([
        'fftsize',
        'lowestFc',
        'highestFc',
        'mode',
      ]));

      final fftParam = parsed.parameters[0];
      expect(fftParam.isList, isTrue);
      expect(fftParam.options, equals(['64', '128', '256', '512', '1024', '2048', '4096']));
      expect(fftParam.optionValues, equals([64.0, 128.0, 256.0, 512.0, 1024.0, 2048.0, 4096.0]));
      expect(fftParam.defaultValue, equals(2048.0));
      expect(fftParam.optionIndexForValue(2048.0), equals(5));
      expect(fftParam.valueForOptionIndex(4), equals(1024.0));

      final modeParam = parsed.parameters[3];
      expect(modeParam.isList, isTrue);
      expect(modeParam.options, equals(['Off', 'Soft', 'Hard']));
      expect(modeParam.valueForOptionIndex(2), equals(2.0));

      // Inject updated values & verify non-finite values are ignored
      final injected = EelParser.injectParameters(autopeakSample, {
        'fftsize': 1024.0,
        'lowestFc': 120.0,
        'highestFc': double.nan,
        'mode': 2.0,
      });
      expect(injected, contains('fftsize=1024;'));
      expect(injected, contains('//lowestFc:120<0,24000,10>'));
      expect(injected, contains('lowestFc = 120;'));
      expect(injected, contains('//highestFc:8000<0,24000,10>')); // NaN ignored
      expect(injected, contains('//mode:2<0,2,1{Off,Soft,Hard}>'));
      expect(injected, contains('mode = 2;'));
    });
  });

  group('ProfileFileManager Liveprog + Real Isolate.run Trampolines', () {
    test('lists liveprog .eel/.EEL/.eel2/.txt via real Isolate.run, protects self-copy, and resolves paths safely', () async {
      final tempRoot = await Directory.systemTemp.createTemp('v4w_lp_fm_');
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });

      final fm = ProfileFileManager(customBaseDir: tempRoot.path);
      expect(fm.baseDirectoryPath, equals(tempRoot.path));
      final lpDir = fm.directoryPath(ProfileFileType.liveprog);
      expect(Directory(lpDir).existsSync(), isTrue);

      File(p.join(lpDir, 'zScript.eel')).writeAsStringSync('desc: Z\n@sample\nspl0=spl0;\n');
      File(p.join(lpDir, 'Alpha.EEL')).writeAsStringSync('desc: A\n@sample\nspl0=spl0;\n');
      File(p.join(lpDir, '#MarbleStereoControl3.eel')).writeAsStringSync('desc: M\n@sample\nspl0=spl0;\n');
      File(p.join(lpDir, '_Worked_OT.eel2')).writeAsStringSync('desc: W\n@sample\nspl0=spl0;\n');
      File(p.join(lpDir, 'notes.txt')).writeAsStringSync('desc: N\n@sample\nspl0=spl0;\n');
      File(p.join(lpDir, 'desktop.ini')).writeAsStringSync('[.ShellClassInfo]\n');
      File(p.join(lpDir, 'empty.eel')).writeAsBytesSync(const []);

      // Prove real Isolate.run succeeds even when a real VM _Timer is active in scope
      final realTimer = Timer.periodic(const Duration(seconds: 60), (_) {});
      addTearDown(realTimer.cancel);
      final syncList = fm.listFiles(ProfileFileType.liveprog);
      final asyncList = await fm.listFilesAsync(ProfileFileType.liveprog);
      final allMap = await fm.listAllFilesAsync();

      expect(syncList, equals(asyncList));
      expect(allMap[ProfileFileType.liveprog], equals(syncList));
      expect(syncList, containsAll([
        '#MarbleStereoControl3.eel',
        '_Worked_OT.eel2',
        'Alpha.EEL',
        'notes.txt',
        'zScript.eel',
      ]));
      expect(syncList, isNot(contains('desktop.ini')));
      expect(syncList, isNot(contains('empty.eel')));

      // Case-insensitive sort order: '#' < '_' < 'Alpha' < 'notes' < 'zScript'
      expect(syncList.indexOf('Alpha.EEL'), lessThan(syncList.indexOf('notes.txt')));
      expect(syncList.indexOf('notes.txt'), lessThan(syncList.indexOf('zScript.eel')));

      // Anti-self-copy: importing a file already inside destination must NOT truncate it
      final existingPath = p.join(lpDir, 'zScript.eel');
      final origLen = File(existingPath).lengthSync();
      final importedName = fm.importFile(existingPath, ProfileFileType.liveprog);
      expect(importedName, equals('zScript.eel'));
      expect(File(existingPath).lengthSync(), equals(origLen));

      // resolveLiveprogPath safety (rejects UNC, relative traversal, non-script extensions)
      expect(fm.resolveLiveprogPath(''), isNull);
      expect(fm.resolveLiveprogPath('.'), isNull);
      expect(fm.resolveLiveprogPath('..'), isNull);
      expect(fm.resolveLiveprogPath('does_not_exist.eel'), isNull);
      expect(fm.resolveLiveprogPath(r'\\attacker\share\evil.eel'), isNull);
      expect(fm.resolveLiveprogPath('//attacker/share/evil.eel'), isNull);
      expect(fm.resolveLiveprogPath(r'..\..\settings.json'), isNull);
      expect(fm.resolveLiveprogPath(r'C:\Windows\win.ini'), isNull);
      expect(fm.resolveLiveprogPath('desktop.ini'), isNull);
      expect(fm.resolveLiveprogPath('Alpha.EEL'), equals(p.join(lpDir, 'Alpha.EEL')));
      expect(fm.resolveLiveprogPath(existingPath), equals(existingPath));

      final memFm = ProfileFileManager.inMemory();
      expect(memFm.baseDirectoryPath, isEmpty);
      expect(memFm.directoryPath(ProfileFileType.liveprog), isEmpty);
      expect(memFm.resolveLiveprogPath('Alpha.EEL'), isNull);
    });
  });

  group('FolderLauncher Safety & Normalization', () {
    tearDown(() {
      FolderLauncher.debugOpenHandler = null;
    });

    test('rejects invalid paths & existing files, normalizes directories, and respects createIfMissing', () async {
      final opened = <({String path, bool createIfMissing})>[];
      FolderLauncher.debugOpenHandler = (path, {required bool createIfMissing}) {
        opened.add((path: path, createIfMissing: createIfMissing));
        return true;
      };

      final tempRoot = await Directory.systemTemp.createTemp('v4w_fl_');
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });

      final filePath = p.join(tempRoot.path, 'not_a_dir.txt');
      File(filePath).writeAsStringSync('hello');

      expect(FolderLauncher.openDirectory(''), isFalse);
      expect(FolderLauncher.openDirectory('   '), isFalse);
      expect(FolderLauncher.openDirectory('C:\\bad\u0000path'), isFalse);
      expect(FolderLauncher.openDirectory('https://example.com'), isFalse);
      expect(FolderLauncher.openDirectory('file:///C:/Windows'), isFalse);
      expect(FolderLauncher.openDirectory('shell:Desktop'), isFalse);
      expect(FolderLauncher.openDirectory(r'\\attacker\share'), isFalse);
      expect(FolderLauncher.openDirectory('//attacker/share'), isFalse);
      expect(FolderLauncher.openDirectory(r'\\?\C:\Windows'), isFalse);
      expect(FolderLauncher.openDirectory(r'..\Windows'), isFalse);
      expect(FolderLauncher.openDirectory(r'foo\bar'), isFalse);
      expect(FolderLauncher.openDirectory('C:relative'), isFalse);
      expect(FolderLauncher.openDirectory(filePath), isFalse);
      expect(opened, isEmpty);

      final missingDir = p.join(tempRoot.path, 'missing_no_create');
      expect(FolderLauncher.openDirectory(missingDir, createIfMissing: false), isFalse);
      expect(Directory(missingDir).existsSync(), isFalse);
      expect(opened, isEmpty);

      final createDir = p.join(tempRoot.path, 'created_folder');
      expect(FolderLauncher.openDirectory(createDir, createIfMissing: true), isTrue);
      expect(Directory(createDir).existsSync(), isTrue);
      expect(opened.length, equals(1));
      expect(p.equals(opened.single.path, createDir), isTrue);
    });
  });

  group('LiveprogPage Real Isolate.run Repro & End-to-End Flow', () {
    tearDown(() {
      FolderLauncher.debugOpenHandler = null;
    });

    testWidgets(
      'loads real Liveprog directory with active Timer on ViperState via Isolate.run, parses non-UTF-8 & //-commented scripts, clears cleanly, and shows missing-file error',
      (tester) async {
        final tempRoot = Directory.systemTemp.createTempSync('v4w_lp_ui_');
        addTearDown(() {
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        });

        final fm = ProfileFileManager(customBaseDir: tempRoot.path);
        final lpDir = fm.directoryPath(ProfileFileType.liveprog);

        // Populate diverse real-world scripts (matching Screenshot 2 + JDSP4Linux)
        File(p.join(lpDir, '#MarbleStereoControl3.eel')).writeAsStringSync('''
desc: Marble Stereo Control
width:100<0,200,1>Stereo Width (%)
@init
width = 100;
@sample
spl0 = spl0;
''');
        File(p.join(lpDir, 'autopeakfilter.eel')).writeAsStringSync('''
desc: FFT Peak-Following Filter
//fftsize:{64,128,256,512,1024,2048,4096}FFT Size
//lowestFc:60<0,24000,10>Minimum Center Freq (Hz)
@init
fftsize = 2048;
lowestFc = 800;
@sample
spl0 = spl0;
''');
        File(p.join(lpDir, 'latin1_legacy.EEL')).writeAsBytesSync([
          ...latin1.encode('desc: Legacy Caf'),
          0xE9,
          ...latin1.encode('\ngain:3<-12,12,0.5>Output Gain\n@init\ngain=3;\n@sample\nspl0=spl0;\n'),
        ]);
        File(p.join(lpDir, 'utf16_script.eel')).writeAsBytesSync(
          _encodeUtf16LeWithBom(
            'desc: UTF16 Effect\ndrive:2<0,10,0.5>Drive\n@init\ndrive=2;\n@sample\nspl0=spl0;\n',
          ),
        );

        final openedDirs = <String>[];
        FolderLauncher.debugOpenHandler = (path, {required bool createIfMissing}) {
          openedDirs.add(path);
          return true;
        };

        final mem = ThemeAwareSettingsService.inMemory();
        final viper = ViperState.forTest(settings: mem, fileManager: fm);
        addTearDown(viper.dispose);

        // Ensure headless mode returns null by default for readLiveprogConsole (no OS SHM leak)
        expect(viper.readLiveprogConsole(), isNull);
        viper.debugLiveprogConsoleReader = () => const LiveprogConsoleSnapshot(
          compileSeq: 42,
          statusCode: 0,
          initTimeUs: 350,
          compileTimeUs: 1200,
          errorMsg: '',
          consoleText: 'Ready',
        );

        // Keep an active real Timer in scope to prove Isolate.run never captures unsendable _Timer!
        final activeTimer = Timer.periodic(const Duration(seconds: 60), (_) {});
        addTearDown(activeTimer.cancel);

        // Pre-populate state via real async isolate scan
        await tester.runAsync(() => viper.refreshFileListsAsync(onlyType: ProfileFileType.liveprog));

        await _pumpApp(
          tester,
          const LiveprogPage(),
          size: const Size(1280, 760),
          state: viper,
        );
        expect(tester.takeException(), isNull);

        // Spinner must NOT be stuck; all 4 scripts must appear!
        expect(find.byType(ProgressRing), findsNothing);
        expect(find.text('EEL2 Scripts (4)'), findsOneWidget);
        expect(find.text('#MarbleStereoControl3.eel'), findsOneWidget);
        expect(find.text('autopeakfilter.eel'), findsOneWidget);
        expect(find.text('latin1_legacy.EEL'), findsOneWidget);
        expect(find.text('utf16_script.eel'), findsOneWidget);

        // Single canonical ToggleSwitch rule
        expect(find.byType(ToggleSwitch), findsOneWidget);

        // Open Liveprog folder button works
        await tester.tap(find.byKey(const ValueKey('liveprog_open_folder_btn')));
        await tester.pump();
        expect(openedDirs.length, equals(1));
        expect(p.equals(openedDirs.last, lpDir), isTrue);

        // Select //-commented autopeakfilter.eel -> parses both FFT Size dropdown & lowestFc slider!
        await tester.tap(find.text('autopeakfilter.eel'));
        await _pumpRealIo(tester);
        expect(find.text('FFT Peak-Following Filter'), findsOneWidget);
        expect(find.text('FFT Size'), findsOneWidget);
        expect(find.text('Minimum Center Freq (Hz)'), findsOneWidget);
        expect(find.byType(ToggleSwitch), findsOneWidget);

        // Select Latin-1 script -> no crash, parses Output Gain slider!
        await tester.tap(find.text('latin1_legacy.EEL'));
        await _pumpRealIo(tester);
        expect(find.text('Output Gain'), findsOneWidget);

        // Select UTF-16 LE BOM script -> no crash, parses Drive slider!
        await tester.tap(find.text('utf16_script.eel'));
        await _pumpRealIo(tester);
        expect(find.text('Drive'), findsOneWidget);

        // Clear button unloads active script cleanly
        await tester.tap(find.byKey(const ValueKey('liveprog_clear_btn')));
        await tester.pumpAndSettle();
        expect(viper.active.liveprog.selectedScriptPath, isEmpty);
        expect(find.byType(ToggleSwitch), findsOneWidget);

        // Reload button runs real Isolate.run cleanly without hanging spinner
        await tester.tap(find.byKey(const ValueKey('liveprog_reload_btn')));
        await _pumpRealIo(tester, hops: 10);
        expect(find.byType(ProgressRing), findsNothing);
        expect(find.text('EEL2 Scripts (4)'), findsOneWidget);

        // Missing script path in state surfaces explicit error banner
        viper.update((s) {
          s.liveprog.selectedScriptPath = p.join(lpDir, 'missing_deleted.eel');
        });
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('liveprog_script_error')), findsOneWidget);
      },
    );

    testWidgets('LiveprogPage compact 748x518 shows compact header count and zero overflow', (tester) async {
      final mem = ThemeAwareSettingsService.inMemory();
      final viper = ViperState.forTest(
        settings: mem,
        liveprogFiles: const ['a.eel', 'b.eel', 'c.eel'],
      );
      addTearDown(viper.dispose);

      await _pumpApp(
        tester,
        const LiveprogPage(),
        size: const Size(748, 518),
        state: viper,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('EEL2 (3)'), findsOneWidget);
      expect(find.byType(ToggleSwitch), findsOneWidget);
    });

    test('ViperState.loadLiveprogScript A->B->A revert cancels stale B debounce timer', () async {
      final viper = ViperState.forTest();
      addTearDown(viper.dispose);
      final sent = <String>[];
      viper.debugLoadLiveprogHandler = (script) {
        sent.add(script);
        return true;
      };

      viper.loadLiveprogScript('SCRIPT_A', force: true);
      expect(sent, equals(['SCRIPT_A']));

      // Schedule debounced B, then revert back to A before 120ms expires
      viper.loadLiveprogScript('SCRIPT_B');
      viper.loadLiveprogScript('SCRIPT_A');
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(sent, equals(['SCRIPT_A']));
    });

    testWidgets('LiveprogIde Run code preserves edited @init values and fits at 748x518 with Find/Replace open', (tester) async {
      final tempRoot = Directory.systemTemp.createTempSync('v4w_ide_');
      addTearDown(() {
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      });
      final fm = ProfileFileManager(customBaseDir: tempRoot.path);
      final scriptPath = p.join(fm.directoryPath(ProfileFileType.liveprog), 'edit_me.eel');
      File(scriptPath).writeAsStringSync('''
desc: Editable Script
gainDb:0<-12,12,0.5>Gain (dB)
@init
gainDb = 6;
@sample
spl0 = spl0;
''');

      final mem = ThemeAwareSettingsService.inMemory();
      final viper = ViperState.forTest(
        settings: mem,
        fileManager: fm,
        liveprogFiles: const ['edit_me.eel'],
      );
      addTearDown(viper.dispose);
      final dispatched = <String>[];
      viper.debugLoadLiveprogHandler = (script) {
        dispatched.add(script);
        return true;
      };

      await _pumpApp(
        tester,
        LiveprogIde(initialFilePath: scriptPath, onSave: () {}),
        size: const Size(748, 518),
        state: viper,
      );
      expect(tester.takeException(), isNull);

      // Open Find/Replace bar at narrow 748x518 -> zero overflow
      await tester.tap(find.text('Find/Replace'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Run code -> must dispatch edited `gainDb = 6;` intact (NOT overwritten with header default 0!)
      await tester.tap(find.text('Run code'));
      await tester.pumpAndSettle();
      expect(dispatched, isNotEmpty);
      expect(dispatched.last, contains('gainDb = 6;'));
      expect(viper.active.liveprog.paramValues['gainDb'], equals(6.0));
    });
  });

  group('Studio Data Folders Navigation Across All Screens', () {
    tearDown(() {
      FolderLauncher.debugOpenHandler = null;
    });

    testWidgets(
      'StudioHeader Data Folders flyout fits at 800x600 with worst-case flags and opens every AppData subfolder',
      (tester) async {
        final tempRoot = Directory.systemTemp.createTempSync('v4w_hdr_');
        addTearDown(() {
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        });
        final fm = ProfileFileManager(customBaseDir: tempRoot.path);
        final opened = <String>[];
        FolderLauncher.debugOpenHandler = (path, {required bool createIfMissing}) {
          opened.add(path);
          return true;
        };

        final mem = ThemeAwareSettingsService.inMemory();
        final viper = ViperState.forTest(
          settings: mem,
          fileManager: fm,
          ddcFiles: const ['hd650.vdc'],
          kernelFiles: const ['room.wav'],
          presetFiles: const ['Studio'],
          liveprogFiles: const ['autopeakfilter.eel'],
        );
        addTearDown(viper.dispose);
        viper.setEqSoloBand(0);
        viper.setSignalGenerator(mode: 1);

        await _pumpApp(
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
          size: const Size(800, 600),
          state: viper,
        );
        expect(tester.takeException(), isNull);

        final targets = <({String key, String expectedDir})>[
          (key: 'folder_item_root', expectedDir: fm.baseDirectoryPath),
          (key: 'folder_item_kernel', expectedDir: fm.directoryPath(ProfileFileType.kernel)),
          (key: 'folder_item_ddc', expectedDir: fm.directoryPath(ProfileFileType.ddc)),
          (key: 'folder_item_liveprog', expectedDir: fm.directoryPath(ProfileFileType.liveprog)),
          (key: 'folder_item_preset', expectedDir: fm.directoryPath(ProfileFileType.preset)),
        ];

        for (final t in targets) {
          await tester.tap(find.byKey(const ValueKey('header_data_folders_btn')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.tap(find.byKey(ValueKey(t.key)));
          await tester.pumpAndSettle();
          expect(opened, isNotEmpty);
          expect(p.equals(opened.last, t.expectedDir), isTrue, reason: 'Mismatch for ${t.key}');
        }
      },
    );

    testWidgets(
      'DynamicsPage, DdcToolboxScreen, ConvolverStudioScreen, PresetPage, DriverPage & SearchablePicker expose working Open Folder actions with zero overflow',
      (tester) async {
        final tempRoot = Directory.systemTemp.createTempSync('v4w_all_fld_');
        addTearDown(() {
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        });
        final fm = ProfileFileManager(customBaseDir: tempRoot.path);
        final opened = <String>[];
        FolderLauncher.debugOpenHandler = (path, {required bool createIfMissing}) {
          opened.add(path);
          return true;
        };

        final mem = ThemeAwareSettingsService.inMemory();
        final viper = ViperState.forTest(
          settings: mem,
          fileManager: fm,
          ddcFiles: const ['Test.vdc'],
          kernelFiles: const ['Test.wav'],
          presetFiles: const ['StudioRef'],
          liveprogFiles: const ['test.eel'],
        );
        addTearDown(viper.dispose);

        // 1. DynamicsPage (expand DDC & Convolver EffectCards, then click Folder buttons)
        await _pumpApp(tester, const DynamicsPage(), size: const Size(800, 600), state: viper);
        expect(tester.takeException(), isNull);
        await tester.scrollUntilVisible(
          find.text('ViPER-DDC'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('ViPER-DDC'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const ValueKey('ddc_card_open_folder_btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('ddc_card_open_folder_btn')));
        await tester.pump();
        expect(p.equals(opened.last, fm.directoryPath(ProfileFileType.ddc)), isTrue);

        await tester.scrollUntilVisible(
          find.text('Convolver'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Convolver'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('convolver_card_open_folder_btn')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.byKey(const ValueKey('convolver_card_open_folder_btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('convolver_card_open_folder_btn')));
        await tester.pump();
        expect(p.equals(opened.last, fm.directoryPath(ProfileFileType.kernel)), isTrue);

        // 2. DdcToolboxScreen
        await _pumpApp(tester, const DdcToolboxScreen(), size: const Size(800, 600), state: viper);
        expect(tester.takeException(), isNull);
        expect(find.byType(ToggleSwitch), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('ddc_toolbox_open_folder_btn')));
        await tester.pump();
        expect(p.equals(opened.last, fm.directoryPath(ProfileFileType.ddc)), isTrue);

        // 3. ConvolverStudioScreen
        await _pumpApp(tester, const ConvolverStudioScreen(), size: const Size(800, 600), state: viper);
        expect(tester.takeException(), isNull);
        expect(find.byType(ToggleSwitch), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('convolver_studio_open_folder_btn')));
        await tester.pump();
        expect(p.equals(opened.last, fm.directoryPath(ProfileFileType.kernel)), isTrue);

        // 4. PresetPage
        await _pumpApp(tester, const PresetPage(), size: const Size(800, 600), state: viper);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('preset_open_folder_btn')));
        await tester.pump();
        expect(p.equals(opened.last, fm.directoryPath(ProfileFileType.preset)), isTrue);

        // 5. DriverPage no longer duplicates the Studio Data Folders card
        await _pumpApp(tester, const DriverPage(), size: const Size(800, 600), state: viper);
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('driver_folder_root')), findsNothing);
        expect(find.byKey(const ValueKey('driver_folder_kernel')), findsNothing);
        expect(find.byKey(const ValueKey('driver_folder_ddc')), findsNothing);
        expect(find.byKey(const ValueKey('driver_folder_liveprog')), findsNothing);
        expect(find.byKey(const ValueKey('driver_folder_preset')), findsNothing);

        // 6. SearchableFileSelector dialog Open Folder button at narrow 748x518
        final driverScrollErr = tester.takeException();
        expect(driverScrollErr, isNull, reason: driverScrollErr?.toString());
        await _pumpApp(
          tester,
          Center(
            child: SizedBox(
              width: 340,
              child: SearchableFileSelector(
                title: 'Convolver IR',
                selectedItem: 'Test.wav',
                items: const ['Test.wav'],
                onSelected: (_) {},
                onOpenFolder: () => FolderLauncher.openDirectory(
                  fm.directoryPath(ProfileFileType.kernel),
                ),
              ),
            ),
          ),
          size: const Size(748, 518),
          state: viper,
        );
        final selectorErr = tester.takeException();
        expect(selectorErr, isNull, reason: selectorErr?.toString());
        await tester.tap(find.text('Test.wav'));
        await tester.pumpAndSettle();
        final dialogErr = tester.takeException();
        expect(dialogErr, isNull, reason: dialogErr?.toString());
        await tester.tap(find.byKey(const ValueKey('picker_open_folder_btn')));
        await tester.pumpAndSettle();
        expect(p.equals(opened.last, fm.directoryPath(ProfileFileType.kernel)), isTrue);
      },
    );
  });

  group('StudioSlider onChangeEnd Regression', () {
    testWidgets('tap, press-hold-drag, and horizontal scroll behave accurately', (tester) async {
      double val = 0.0;
      double? lastEnd;
      int endCount = 0;

      await _pumpApp(
        tester,
        Center(
          child: SizedBox(
            width: 240,
            child: StatefulBuilder(
              builder: (ctx, setState) => StudioSlider(
                value: val,
                min: 0.0,
                max: 100.0,
                divisions: 100,
                onChanged: (v) => setState(() => val = v),
                onChangeEnd: (v) {
                  lastEnd = v;
                  endCount++;
                },
              ),
            ),
          ),
        ),
      );

      final rect = tester.getRect(find.byType(StudioSlider));
      // Tap near 75% width -> onChangeEnd fires once with updated val (~75), NOT stale 0.0!
      await tester.tapAt(Offset(rect.left + rect.width * 0.75, rect.center.dy));
      await tester.pump();
      expect(val, greaterThan(60.0));
      expect(lastEnd, equals(val));
      expect(endCount, equals(1));

      // Press-hold (>150ms) then drag to ~25% -> onChangeEnd fires ONCE at drag end (never prematurely in onTapDown!)
      endCount = 0;
      lastEnd = null;
      final g = await tester.startGesture(
        Offset(rect.left + rect.width * 0.75, rect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 160));
      expect(endCount, equals(0));
      await g.moveBy(Offset(-rect.width * 0.50, 0));
      await tester.pump();
      expect(endCount, equals(0));
      await g.up();
      await tester.pump();
      expect(val, lessThan(40.0));
      expect(lastEnd, equals(val));
      expect(endCount, equals(1));

      // Pure horizontal scroll (dy == 0) must NOT change slider value
      final valBeforeScroll = val;
      final scrollEndBefore = endCount;
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: rect.center,
          scrollDelta: const Offset(40, 0),
        ),
      );
      await tester.pump();
      expect(val, equals(valBeforeScroll));
      expect(endCount, equals(scrollEndBefore));
    });
  });
}
