import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:viper4windows/models/shared_params.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/services/v4a_preset_converter.dart';
import 'package:viper4windows/utils/autoeq_engine.dart';
import 'package:viper4windows/utils/ddc_math.dart';
import 'package:viper4windows/widgets/graphic_eq_curve.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Build 261224 Parametric Mastering EQ & V4A Auto-Converter Verification', () {
    test('SharedParamsLayout ABI matches C++ SharedParams.h (1392 bytes)', () {
      expect(SharedParamsLayout.peqProFlags, equals(1356));
      expect(SharedParamsLayout.peqBandEnabledMask, equals(1360));
      expect(SharedParamsLayout.peqGainScalePct, equals(1364));
      expect(SharedParamsLayout.peqBandSlopes, equals(1368));
      expect(SharedParamsLayout.totalSize, equals(1392));
    });

    test('ModeState JSON roundtrip preserves all Build 261224 Mastering EQ fields', () {
      final src = ModeState();
      src.eq.gainScalePct = 135;
      src.eq.autoGain = true;
      src.eq.invertCurve = true;
      src.eq.peqBands[0].enabled = false;
      src.eq.peqBands[0].slope = 4; // 48 dB/oct
      src.eq.peqBands[1].typeIndex = 8; // Baxandall Tilt Shelf
      src.eq.peqBands[1].frequency = 1200.0;
      src.eq.peqBands[1].gain = 4.5;
      src.eq.peqBands[2].slope = 1; // 6 dB/oct

      final json = src.toJson();
      final dst = ModeState();
      dst.loadFromJson(json);

      expect(dst.eq.gainScalePct, equals(135));
      expect(dst.eq.autoGain, isTrue);
      expect(dst.eq.invertCurve, isTrue);
      expect(dst.eq.peqBands[0].enabled, isFalse);
      expect(dst.eq.peqBands[0].slope, equals(4));
      expect(dst.eq.peqBands[1].typeIndex, equals(8));
      expect(dst.eq.peqBands[1].frequency, closeTo(1200.0, 0.01));
      expect(dst.eq.peqBands[1].gain, closeTo(4.5, 0.01));
      expect(dst.eq.peqBands[2].slope, equals(1));
    });

    test('Parametric EQ Canvas Math: 6/12/24/48 dB/oct slopes, Baxandall Tilt, Bypass, Scale, Auto-Gain & Pitch Snap', () {
      const hpf6 = StudioEqNode(
        frequency: 200.0,
        gain: 0.0,
        q: 0.707,
        filterType: DdcFilterType.highPass,
        slope: 1,
      );
      const hpf12 = StudioEqNode(
        frequency: 200.0,
        gain: 0.0,
        q: 0.707,
        filterType: DdcFilterType.highPass,
        slope: 0,
      );
      const hpf24 = StudioEqNode(
        frequency: 200.0,
        gain: 0.0,
        q: 0.707,
        filterType: DdcFilterType.highPass,
        slope: 2,
      );
      const hpf48 = StudioEqNode(
        frequency: 200.0,
        gain: 0.0,
        q: 0.707,
        filterType: DdcFilterType.highPass,
        slope: 4,
      );

      final db6 = GraphicEqCurve.evaluateCompositeDb([hpf6], 50.0, 48000.0);
      final db12 = GraphicEqCurve.evaluateCompositeDb([hpf12], 50.0, 48000.0);
      final db24 = GraphicEqCurve.evaluateCompositeDb([hpf24], 50.0, 48000.0);
      final db48 = GraphicEqCurve.evaluateCompositeDb([hpf48], 50.0, 48000.0);

      expect(db6, lessThan(-10.0));
      expect(db12, lessThan(db6 - 8.0));
      expect(db24, lessThan(db12 - 18.0));
      expect(db48, lessThan(db24 - 36.0));

      // Baxandall Tilt Shelf (+6 dB @ 1 kHz)
      const tilt = StudioEqNode(
        frequency: 1000.0,
        gain: 6.0,
        q: 0.65,
        filterType: DdcFilterType.peaking,
        isTilt: true,
      );
      expect(GraphicEqCurve.evaluateCompositeDb([tilt], 80.0, 48000.0), lessThan(-2.0));
      expect(GraphicEqCurve.evaluateCompositeDb([tilt], 1000.0, 48000.0).abs(), lessThan(0.4));
      expect(GraphicEqCurve.evaluateCompositeDb([tilt], 10000.0, 48000.0), greaterThan(2.0));

      // Per-Band Bypass
      const muted = StudioEqNode(
        frequency: 1000.0,
        gain: 9.0,
        q: 1.414,
        filterType: DdcFilterType.peaking,
        enabled: false,
      );
      expect(GraphicEqCurve.evaluateCompositeDb([muted], 1000.0, 48000.0).abs(), lessThan(0.001));

      // Master EQ Scale & Invert
      const pk = StudioEqNode(
        frequency: 1000.0,
        gain: 4.0,
        q: 1.414,
        filterType: DdcFilterType.peaking,
      );
      expect(
        GraphicEqCurve.evaluateCompositeDb([pk], 1000.0, 48000.0, gainScale: 1.5),
        closeTo(6.0, 0.1),
      );
      expect(
        GraphicEqCurve.evaluateCompositeDb([pk], 1000.0, 48000.0, invertCurve: true),
        closeTo(-4.0, 0.1),
      );

      // Perceptual Auto-Gain
      const boostStack = [
        StudioEqNode(frequency: 250.0, gain: 6.0, q: 0.707, filterType: DdcFilterType.lowShelf),
        StudioEqNode(frequency: 250.0, gain: 6.0, q: 0.707, filterType: DdcFilterType.highShelf),
      ];
      final autoGain = GraphicEqCurve.computeAutoGainDb(boostStack, 48000.0);
      expect(autoGain, lessThan(-4.5));
      expect(autoGain, greaterThan(-7.5));

      // Musical Pitch Snap (A4 = 440 Hz)
      expect(GraphicEqCurve.snapToNearestMusicalFreq(436.0), closeTo(440.0, 0.1));
    });

    test('V4A 2.5.0.5 XML translates VDCIndex hash, Bass freq-15, 10-band FIREQ, VSE, Cure & Reverb', () async {
      await V4aPresetConverter.ensureVdcIndexLoaded();
      const v4a25Xml = '''<?xml version='1.0' encoding='utf-8' standalone='yes' ?>
<map>
  <boolean name="viper4android.headphonefx.enable" value="true" />
  <boolean name="viper4android.headphonefx.viperddc.enable" value="true" />
  <string name="viper4android.headphonefx.viperddc.device">3789203160</string>
  <boolean name="viper4android.headphonefx.fidelity.bass.enable" value="true" />
  <string name="viper4android.headphonefx.fidelity.bass.mode">1</string>
  <string name="viper4android.headphonefx.fidelity.bass.freq">60</string>
  <string name="viper4android.headphonefx.fidelity.bass.gain">300</string>
  <boolean name="viper4android.headphonefx.fidelity.clarity.enable" value="true" />
  <string name="viper4android.headphonefx.fidelity.clarity.mode">2</string>
  <string name="viper4android.headphonefx.fidelity.clarity.gain">200</string>
  <boolean name="viper4android.headphonefx.fireq.enable" value="true" />
  <string name="viper4android.headphonefx.fireq.custom">3.0;2.0;1.0;0.0;-1.0;-1.0;0.5;1.5;2.5;3.5;</string>
  <boolean name="viper4android.headphonefx.vse.enable" value="true" />
  <string name="viper4android.headphonefx.vse.value">0.4</string>
  <boolean name="viper4android.headphonefx.cure.enable" value="true" />
  <string name="viper4android.headphonefx.cure.crossfeed">2</string>
  <string name="viper4android.headphonefx.outvol">120</string>
</map>''';

      expect(V4aPresetConverter.detectFormat(v4a25Xml), equals(V4aPresetFormat.v4a25Xml));
      final res = V4aPresetConverter.translateText(
        v4a25Xml,
        sourceNameHint: 'MyStudio_2505/com.vipercn.viper4android_v2.headset.xml',
      );
      expect(res.presetName, equals('MyStudio_2505_headset'));
      expect(res.state.mode, equals(0));
      expect(res.state.ddc.enabled, isTrue);
      expect(res.state.ddc.device.toLowerCase(), contains('k3003'));
      expect(res.state.bass.enabled, isTrue);
      expect(res.state.bass.mode, equals(1));
      expect(res.state.bass.frequency, equals(45)); // 60 Hz - 15 Hz offset
      expect(res.state.bass.gain, equals(300));
      expect(res.state.clarity.enabled, isTrue);
      expect(res.state.clarity.mode, equals(2));
      expect(res.state.clarity.gain, equals(200));
      expect(res.state.eq.enabled, isTrue);
      expect(res.state.eq.peqBands.length, equals(10));
      expect(res.state.eq.peqBands[0].gain, closeTo(3.0, 0.01));
      expect(res.state.eq.peqBands[9].gain, closeTo(3.5, 0.01));
      expect(res.state.vse.enabled, isTrue);
      expect(res.state.cure.enabled, isTrue);
      expect(res.state.cure.strength, equals(2));
      expect(res.state.out.volume, equals(120));
    });

    test('V4A 2.5.0.5 TXT translates key=value format cleanly', () {
      const v4a25Txt = '''
enable=true
vse.enable=true
vse.value=280;0
convolver.enable=true
convolver.kernel=Dolby_Headphone_DH1.irs
convolver.crosschannel=25
speaker.optimize=true
''';
      expect(V4aPresetConverter.detectFormat(v4a25Txt), equals(V4aPresetFormat.v4a25Txt));
      final res = V4aPresetConverter.translateText(
        v4a25Txt,
        sourceNameHint: 'ClubSpeaker/speaker.txt',
      );
      expect(res.state.mode, equals(1));
      expect(res.state.vse.enabled, isTrue);
      expect(res.state.convolver.enabled, isTrue);
      expect(res.state.convolver.kernel, equals('Dolby_Headphone_DH1.irs'));
      expect(res.state.convolver.crossChannel, equals(25));
      expect(res.state.speakerCorrection.enabled, isTrue);
    });

    test('V4A 2.7.0.1 Legacy XML translates old numeric IDs & raw scale values', () {
      const v4a2701Xml = '''<?xml version='1.0' encoding='utf-8' standalone='yes' ?>
<map>
  <boolean name="32774" value="true" />
  <boolean name="65604" value="true" />
  <int name="65605" value="100" />
  <int name="65606" value="70" />
  <int name="65607" value="300" />
  <int name="65608" value="100" />
  <int name="65587" value="0" />
  <int name="65609" value="90" />
  <boolean name="65574" value="true" />
  <int name="65576" value="55" />
  <int name="65577" value="250" />
</map>''';
      expect(V4aPresetConverter.detectFormat(v4a2701Xml), equals(V4aPresetFormat.v4a27LegacyXml));
      final res = V4aPresetConverter.translateText(
        v4a2701Xml,
        sourceNameHint: 'OldPhone_2701/speaker.xml',
      );
      expect(res.state.agc.enabled, isTrue);
      expect(res.state.agc.strength, equals(100));
      expect(res.state.agc.outputThreshold, equals(70));
      expect(res.state.agc.maxGain, equals(300));
      expect(res.state.out.volume, equals(100));
      expect(res.state.out.channelPan, equals(0)); // Must stay CENTER (0), NOT -100!
      expect(res.state.out.limiter, equals(90));
      expect(res.state.bass.enabled, isTrue);
      expect(res.state.bass.frequency, equals(55));
      expect(res.state.bass.gain, equals(250));
    });

    test('Deep Active-DSP Content Deduplicator removes duplicates with DIFFERENT names & empty stubs', () async {
      final tempDir = await Directory.systemTemp.createTemp('v4w_dedupe_test_');
      try {
        final srcDir = Directory('${tempDir.path}\\src')..createSync(recursive: true);
        final fm = ProfileFileManager(customBaseDir: '${tempDir.path}\\appdata');

        // Two presets with DIFFERENT names & different dormant (disabled) slider values,
        // but 100% identical active DSP settings (Bass ON + Clarity ON)
        const presetA = '''
enable=true
fidelity.bass.enable=true
fidelity.bass.mode=1
fidelity.bass.freq=60
fidelity.bass.gain=300
reverb.enable=false
reverb.roomsize=10
''';
        const presetB = '''
enable=true
fidelity.bass.enable=true
fidelity.bass.mode=1
fidelity.bass.freq=60
fidelity.bass.gain=300
reverb.enable=false
reverb.roomsize=90
''';
        // Empty all-OFF stub preset (should be skipped!)
        const emptyStub = '''
enable=false
fidelity.bass.enable=false
''';
        // Distinct preset (Bass + Clarity)
        const presetDistinct = '''
enable=true
fidelity.bass.enable=true
fidelity.bass.mode=1
fidelity.bass.freq=60
fidelity.bass.gain=300
fidelity.clarity.enable=true
fidelity.clarity.mode=0
fidelity.clarity.gain=150
''';

        File('${srcDir.path}\\DeepBass_Clean.txt').writeAsStringSync(presetA);
        File('${srcDir.path}\\MegaBass_Copy_Legacy.txt').writeAsStringSync(presetB);
        File('${srcDir.path}\\Blank_Stub.txt').writeAsStringSync(emptyStub);
        File('${srcDir.path}\\BassAndClarity.txt').writeAsStringSync(presetDistinct);

        final report = await V4aPresetConverter.convertDirectory(srcDir.path, fm);
        expect(report.convertedCount, equals(2)); // Only DeepBass_Clean + BassAndClarity!
        expect(report.duplicateContentCount, equals(1)); // MegaBass_Copy_Legacy skipped!
        expect(report.skippedEmptyCount, equals(1)); // Blank_Stub skipped!
        expect(fm.listFiles(ProfileFileType.preset).length, equals(2));

        // Now manually drop a duplicate under a brand-new name and run deduplicateExistingPresets()
        final keeper = fm.listFiles(ProfileFileType.preset).first;
        final raw = File(fm.filePath(keeper, ProfileFileType.preset)).readAsStringSync();
        File(fm.filePath('Totally_Different_Name__bt_a2dp.json', ProfileFileType.preset))
            .writeAsStringSync(raw);
        final emptyJson = jsonEncode(ModeState().toJson());
        File(fm.filePath('Empty_NoOp.json', ProfileFileType.preset)).writeAsStringSync(emptyJson);

        final dedupe = await V4aPresetConverter.deduplicateExistingPresets(fm);
        expect(dedupe.scannedCount, equals(4));
        expect(dedupe.keptCount, equals(2));
        expect(dedupe.removedDuplicateCount, equals(1));
        expect(dedupe.removedEmptyCount, equals(1));
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test('Complete AutoEQ Suite: 33 Hangout Multi-Rig Targets, 46 Offline Profiles & Universal Text/Wavelet/FR Parser', () {
      expect(AutoEqTargetLibrary.targetNames.length, equals(33));
      expect(AutoEqBuiltinCatalog.entries.length, equals(46));

      // Wavelet 127-band GraphicEQ string -> auto-fits PEQ
      final waveletTxt = AutoEqTargetLibrary.filtersToGraphicEqString(
        AutoEqBuiltinCatalog.entries.first.toCalibrationPoints(),
        preampDb: -6.0,
        wavelet127: true,
      );
      expect(waveletTxt.startsWith('GraphicEQ:'), isTrue);
      final parsedWavelet = AutoEqTextParser.parseAny(waveletTxt);
      expect(parsedWavelet, isNotNull);
      expect(parsedWavelet!.filters.length, greaterThanOrEqualTo(5));

      // EqualizerAPO / Oratory1990 text
      const apoTxt = '''
Preamp: -5.4 dB
Filter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.71
Filter 2: ON PK Fc 3500 Hz Gain -2.4 dB Q 2.6
''';
      final parsedApo = AutoEqTextParser.parseAny(apoTxt);
      expect(parsedApo, isNotNull);
      expect(parsedApo!.preampDb, closeTo(-5.4, 0.01));
      expect(parsedApo.filters.length, equals(2));

      // Raw Jaakko Pasanen FR CSV
      const csvTxt = '''
frequency,raw,error
20,85.0,0.0
100,88.0,0.0
500,82.0,0.0
1000,80.0,0.0
3000,86.0,0.0
10000,78.0,0.0
''';
      final parsedFr = AutoEqTextParser.parseAny(csvTxt);
      expect(parsedFr, isNotNull);
      expect(parsedFr!.measuredFr, isNotNull);
      expect(parsedFr.measuredFr!.length, equals(6));
      // Aligned to 0 dB @ 1000 Hz
      final pt1k = parsedFr.measuredFr!.firstWhere((p) => p.freqHz == 1000.0);
      expect(pt1k.db, closeTo(0.0, 0.001));
    });

    test('Real Reference V4A 2.7.2+ XML, JSON_V1 and JSON_V2 produce consistent translated presets', () async {
      final refBase = (Platform.environment['V4A_PRESET_REF_DIR'] ?? '').trim();
      if (refBase.isEmpty) {
        // Optional local-corpus verification when V4A_PRESET_REF_DIR is provided.
        return;
      }
      final xmlFile = File('$refBase\\XML\\60s_Radio-bluetooth.xml');
      final j1File = File('$refBase\\JSON_V1\\60s_Radio-bluetooth.json');
      final j2File = File('$refBase\\JSON_V2\\60s_Radio-bluetooth.json');

      if (!xmlFile.existsSync() || !j1File.existsSync() || !j2File.existsSync()) {
        return;
      }

      final xmlRes = V4aPresetConverter.translateText(
        await xmlFile.readAsString(),
        sourceNameHint: xmlFile.path,
      );
      final j1Res = V4aPresetConverter.translateText(
        await j1File.readAsString(),
        sourceNameHint: j1File.path,
      );
      final j2Res = V4aPresetConverter.translateText(
        await j2File.readAsString(),
        sourceNameHint: j2File.path,
      );

      expect(xmlRes.sourceFormat, equals(V4aPresetFormat.v4a27CanonicalXml));
      expect(j1Res.sourceFormat, equals(V4aPresetFormat.v4aJsonV1));
      expect(j2Res.sourceFormat, equals(V4aPresetFormat.v4aJsonV2));

      // All three representations of 60s_Radio-bluetooth must match core DSP state
      expect(xmlRes.state.eq.enabled, equals(j2Res.state.eq.enabled));
      expect(j1Res.state.eq.enabled, equals(j2Res.state.eq.enabled));
      expect(xmlRes.state.out.volume, equals(j2Res.state.out.volume));
      expect(j1Res.state.out.volume, equals(j2Res.state.out.volume));
      expect(xmlRes.state.bass.enabled, equals(j2Res.state.bass.enabled));
      expect(j1Res.state.bass.enabled, equals(j2Res.state.bass.enabled));
      expect(xmlRes.state.reverb.enabled, equals(j2Res.state.reverb.enabled));
      expect(j1Res.state.reverb.enabled, equals(j2Res.state.reverb.enabled));

      // Verify end-to-end auto-save into isolated ProfileFileManager (simulating AppData)
      final tempDir = await Directory.systemTemp.createTemp('v4w_converter_test_');
      try {
        final fm = ProfileFileManager(customBaseDir: tempDir.path);
        final saved = await V4aPresetConverter.convertAndSaveFile(j2File.path, fm);
        expect(saved.savedPath, isNotNull);
        expect(File(saved.savedPath!).existsSync(), isTrue);
        expect(fm.listFiles(ProfileFileType.preset), contains('${saved.presetName}.json'));

        // Batch-convert the real Recommended folder into isolated temp dir
        final batch = await V4aPresetConverter.convertDirectory(refBase, fm);
        expect(batch.convertedCount, greaterThan(5));
        expect(batch.failedCount, equals(0));
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });
}
