import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

/// Shared proprietary commercial trademark scanner used across `lib/`,
/// `windows/runner/`, `README.md`, `Installer/`, `ViPER4WindowsAPO/`, and
/// `ViPERDSP/`.
///
/// Open-source projects (`EqualizerAPO`, `JamesDSP`/`JDSP4Linux`, `DDCToolbox`,
/// `AutoEq`, `BS2B`, `Freeverb`, `Rockbox`, `EasyEffects`, `Peace`, `WDL`/`EEL2`),
/// acoustic standards (`ITU-R BS.1770-4`, `ISO 226`, `RBJ`, `LR4`, `Harman`),
/// AutoEq compatibility export formats, headphone model names, and ViPER's
/// original 2013 `clarityOZone` (`OZone`) mode remain allowed.
class _TrademarkScanner {
  // Case-insensitive whole-word / hyphen / space matches for prose & labels
  static final RegExp prosePattern = RegExp(
    r'\b(Waves|Scheps|Q10|Ableton|FL[\s_-]+Studio|FL[\s_-]+Limiter|Fruity|Wave[\s_-]*Candy|Mini[\s_-]*Meters|Vital|Fab[\s_-]*Filter|Pro-?Q|iZotope|Maximus|EQ[\s_-]+Eight|SSL|Adobe[\s_-]+Audition|Adobe|Photoshop|AURA)\b',
    caseSensitive: false,
  );

  // Case-SENSITIVE camelCase / PascalCase / snake_case identifier detector.
  // Avoids the Dart RegExp trap where `(?![a-z])` with `caseSensitive: false`
  // rejects uppercase letters and silently misses camelCase identifiers.
  static final RegExp identifierPattern = RegExp(
    r'(?<![a-zA-Z])'
    r'(?:waves|Waves|scheps|Scheps|q10|Q10|ableton|Ableton|flStudio|FlStudio|flLimiter|FlLimiter|fruity|Fruity|waveCandy|WaveCandy|miniMeters|MiniMeters|minimeters|vital|Vital|fabFilter|FabFilter|fabfilter|proQ|ProQ|izotope|iZotope|Izotope|maximus|Maximus|eqEight|EqEight|ssl|SSL|adobe|Adobe|photoshop|Photoshop|aura|Aura|auditionStudio|AuditionStudio|auditionStereo|AuditionStereo|auditionFrequency|AuditionFrequency)'
    r'(?=[A-Z0-9_]|[^a-zA-Z]|$)'
    r'|(?:Waves|Scheps|Ableton|FlStudio|FlLimiter|Fruity|WaveCandy|MiniMeters|FabFilter|ProQ|Izotope|Maximus|EqEight|Photoshop|AuditionStudio|AuditionStereo|AuditionFrequency|Aura)(?=[A-Z0-9_]|[^a-zA-Z]|$)',
  );

  static final RegExp auditionUiPattern = RegExp(
    r'\b(Audition\s+Studio|Audition\s+Stereo|Audition\s+Frequency|Audition\s+level|Audition\s+red|Audition\s+graph|Audition\s+look|Audition\s+emerald|Audition\s+Green)\b',
  );

  static final RegExp ozonePattern = RegExp(
    r'(?<![a-zA-Z])(?:ozone|Ozone|OZONE)(?=[A-Z0-9_]|[^a-zA-Z]|$)|Ozone(?=[A-Z0-9_]|[^a-zA-Z]|$)',
  );

  static final RegExp ozoneAllowedLine = RegExp(
    r'''clarityOZone|'OZone'|"OZone"|ClarityMode::OZONE|OZONE\s*=''',
  );

  static final RegExp filenamePattern = RegExp(
    r'(waves|scheps|q10|ableton|fruity|candy|minimeters|vital|fabfilter|proq|izotope|aura|audition|photoshop|ssl)',
    caseSensitive: false,
  );

  static String? matchLine(String line, {String relPath = ''}) {
    final mProse = prosePattern.firstMatch(line);
    if (mProse != null) return mProse.group(0);

    final mIdent = identifierPattern.firstMatch(line);
    if (mIdent != null) return mIdent.group(0);

    final mAud = auditionUiPattern.firstMatch(line);
    if (mAud != null) return mAud.group(0);

    final mOz = ozonePattern.firstMatch(line);
    if (mOz != null && !ozoneAllowedLine.hasMatch(line)) {
      return mOz.group(0);
    }
    return null;
  }
}

void main() {
  group('Proprietary Trademark & Copyright Hygiene (Zero Commercial Brands)', () {
    test('Scanner self-test catches camelCase, snake_case & prose regressions without false positives', () {
      const mustCatch = [
        'wavesSteel',
        'abletonGraphite',
        'minimetersIce',
        'auraDock',
        'fabFilterProQ',
        'izotopeOzone',
        'ozoneMeter',
        'flLimiter',
        'flStudioStyle',
        'scheps73Knob',
        'sslMeter',
        'photoshopPicker',
        'q10Matrix',
        'waves_q10_matrix',
        'vitalTheme',
        'eqEightBand',
        'fruityComp',
        'waveCandyDialog',
        'maximusBand',
        'Adobe Audition',
        'Audition Green',
        'Photoshop-style HEX Picker',
      ];
      for (final sample in mustCatch) {
        expect(
          _TrademarkScanner.matchLine(sample),
          isNotNull,
          reason: 'Scanner failed to catch synthetic regression "$sample"',
        );
      }

      const mustAllow = [
        'EqualizerAPO numbered rack',
        'JamesDSP JDSP4Linux DDCToolbox AutoEq BS2B Freeverb Rockbox EasyEffects Peace',
        'class WaveSlice { final double peak; }',
        'WaveformPainter and Wavelet exporter',
        'binaural inter-aural time delay',
        'String get clarityOZone => \'OZone\';',
        'case ClarityMode::OZONE:',
        'static void _applyFireq10ToPeq(ModeState s)',
        'Press & hold to audition dry audio',
        'Band Solo Audition',
      ];
      for (final sample in mustAllow) {
        expect(
          _TrademarkScanner.matchLine(sample),
          isNull,
          reason: 'Scanner falsely flagged allowed text "$sample"',
        );
      }
    });

    test('Zero proprietary DAW/plugin/meter trademarks across lib/, l10n, windows/runner, README, Installer & C++ APO/DSP', () {
      final scanDirs = <Directory>[
        Directory('lib'),
        Directory('windows/runner'),
        Directory('../Installer'),
        Directory('../ViPER4WindowsAPO'),
        Directory('../ViPERDSP'),
      ];
      final allowedExtensions = {
        '.dart',
        '.arb',
        '.h',
        '.hpp',
        '.cpp',
        '.c',
        '.iss',
        '.rc',
      };

      // Upstream third-party C files with unrelated technical tokens:
      // - ViPERDSP/viper/effects/eel/s_str.c:7 ("This information is vital")
      // - ViPERDSP/viper/utils/pffft.c (ARM NEON register "q10")
      bool isKnownAllowedCppLine(String relPath, String line) {
        if (relPath.endsWith('ViPERClarity.h') && line.trim() == 'OZONE,') {
          return true; // Original 2013 ViPER4Windows ClarityMode::OZONE enum
        }
        if (relPath.endsWith('eel/s_str.c') &&
            line.contains('This information is vital')) {
          return true;
        }
        if (relPath.endsWith('utils/pffft.c') &&
            line.contains('q10') &&
            (line.contains('vmul') ||
                line.contains('vmls') ||
                line.contains('vmla') ||
                line.contains('"q10"'))) {
          return true;
        }
        return false;
      }

      final violations = <String>[];
      void scanFile(File file) {
        final relPath = file.path.replaceAll('\\', '/');
        final fileName = relPath.split('/').last;
        if (_TrademarkScanner.filenamePattern.hasMatch(fileName)) {
          violations.add('FILENAME: $relPath');
        }
        final lines = file.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          final line = lines[i];
          if (isKnownAllowedCppLine(relPath, line)) continue;
          final hit = _TrademarkScanner.matchLine(line, relPath: relPath);
          if (hit != null) {
            violations.add('$relPath:${i + 1}: matched "$hit" -> ${line.trim()}');
          }
        }
      }

      for (final dir in scanDirs) {
        if (!dir.existsSync()) continue;
        for (final entity in dir.listSync(recursive: true)) {
          if (entity is! File) continue;
          final lower = entity.path.toLowerCase();
          final dot = lower.lastIndexOf('.');
          if (dot < 0 || !allowedExtensions.contains(lower.substring(dot))) {
            continue;
          }
          scanFile(entity);
        }
      }

      for (final docPath in const [
        '../README.md',
        '../CREDITS.md',
        '../docs/ARCHITECTURE.md',
      ]) {
        final doc = File(docPath);
        if (doc.existsSync()) {
          scanFile(doc);
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Found ${violations.length} proprietary commercial trademark hit(s):\n${violations.take(25).join('\n')}',
      );
    });

    test('ViperTheme.byId migrates exact legacy IDs via FNV-1a and rejects unknown suffix collisions', () {
      expect(ViperTheme.byId('wavesSteel')?.id, 'consoleSteel');
      expect(ViperTheme.byId('wavesChampagne')?.id, 'studioWarmTitanium');
      expect(ViperTheme.byId('abletonGraphite')?.id, 'studioAmberGraphite');
      expect(ViperTheme.byId('minimetersIce')?.id, 'electricCyan');
      expect(ViperTheme.byId('enterpriseGraphite')?.id, 'studioConsole');
      expect(ViperTheme.byId('enterpriseCobalt')?.id, 'consoleSteel');
      expect(ViperTheme.byId('enterpriseTitanium')?.id, 'studioWarmTitanium');

      // Unknown / corrupt IDs sharing a suffix MUST return null (no false-positive match)
      expect(ViperTheme.byId('fooIce'), isNull);
      expect(ViperTheme.byId('badGraphite'), isNull);
      expect(ViperTheme.byId('mySteel'), isNull);
      expect(ViperTheme.byId('fakeTitanium'), isNull);
      expect(ViperTheme.byId('randomCobalt'), isNull);
      expect(ViperTheme.byId('unknownChampagne'), isNull);

      // All active theme names & IDs must be trademark-free
      for (final t in ViperTheme.themes) {
        expect(
          _TrademarkScanner.matchLine('${t.id} ${t.name}'),
          isNull,
          reason: 'Theme "${t.id}" ("${t.name}") still contains a forbidden brand name',
        );
      }
    });

    test('Legacy themeId & viz* keys migrate cleanly and are purged from persisted settings.json', () async {
      final legacyStore = ThemeAwareSettingsService.inMemory({
        'masterEnabled': true,
        'themeId': 'wavesSteel',
        'vizMiniDockTab': 3,
        'vizAuraDockTab': 4,
        'vizAuraGenre': 'Rock',
        'vuStyle': 'Waves Analog VU',
        'vuColorTheme': 'Audition Green',
        'spectrumStyle': 'MiniMeters Fill',
      });

      // 1) Init ThemeController + load VisualizerPrefs from legacy settings
      await ThemeController.instance.init(legacyStore);
      expect(ThemeController.instance.current.id, 'consoleSteel');

      final prefs = VisualizerPrefs.instance;
      prefs.resetForTest(settings: legacyStore);
      final rawLoaded = await legacyStore.load();
      prefs.applyPrefsMap(rawLoaded!);
      expect(prefs.vizCompactDockTab, 3);
      expect(prefs.vizStripDockTab, 4);
      expect(prefs.vizStripGenre, 'Rock');
      expect(prefs.vuStyle, 'Cream Analog VU');
      expect(prefs.vuColorTheme, 'Broadcast');
      expect(prefs.spectrumStyle, 'Precision Fill');

      // 2) Simulate subsequent DSP save -> ONLY canonical keys & values survive on disk
      await legacyStore.save({'masterEnabled': false});
      final saved = await legacyStore.load();
      expect(saved?['themeId'], 'consoleSteel');
      expect(saved?['vizCompactDockTab'], 3);
      expect(saved?['vizStripDockTab'], 4);
      expect(saved?['vizStripGenre'], 'Rock');
      expect(saved?['vuStyle'], 'Cream Analog VU');
      expect(saved?['vuColorTheme'], 'Broadcast');
      expect(saved?['spectrumStyle'], 'Precision Fill');
      expect(saved?.containsKey('vizMiniDockTab'), isFalse);
      expect(saved?.containsKey('vizAuraDockTab'), isFalse);
      expect(saved?.containsKey('vizAuraGenre'), isFalse);

      // 3) Calling setTheme with a legacy ID persists ONLY the canonical ID
      await ThemeController.instance.setTheme('abletonGraphite');
      final afterSet = await legacyStore.load();
      expect(ThemeController.instance.current.id, 'studioAmberGraphite');
      expect(afterSet?['themeId'], 'studioAmberGraphite');
    });

    test('VisualizerPrefs.applyPrefsMap migrates all legacy styles & resetForTest resets every field', () {
      final prefs = VisualizerPrefs.instance;
      prefs.resetForTest();
      prefs.applyPrefsMap({
        'spectrumStyle': 'MiniMeters Fill',
        'spectrumColorMode': 'MiniMeters Gradient',
        'vuStyle': 'Waves Analog VU',
        'vuColorTheme': 'MiniMeters Cyan',
        'waveStyle': 'Audition Stereo',
        'vizSpectrogramPalette': 'MiniMeters Magma',
        'vizSpectrogramLoopMode': 'Static',
        'vizOscStyle': 'MiniMeters Glow',
        'vizOscColor': 0xFFFF00FF,
        'vizFreqStyle': 'Bars',
        'stereoDisplayMode': 'Lissajous',
        'vizLoudnessMode': 'RMS: Slow',
        'vizMiniDockTab': 3,
        'vizAuraDockTab': 4,
        'vizAuraGenre': 'Rock',
        'miniPane0Content': 'Oscilloscope',
        'miniPane0Style': 'MiniMeters Glow',
        'miniPane1Content': 'Spectrogram',
        'miniPane1Style': 'MiniMeters Ice',
        'miniPane2Content': 'Spectrum',
        'miniPane2Style': 'MiniMeters Fill',
        'miniPane3Content': 'VU',
        'miniPane3Style': 'MiniMeters Peak+RMS',
      });

      expect(prefs.spectrumStyle, 'Precision Fill');
      expect(prefs.spectrumColorMode, 'Spectrum Gradient');
      expect(prefs.vuStyle, 'Cream Analog VU');
      expect(prefs.vuColorTheme, 'Studio Cyan');
      expect(prefs.waveStyle, 'Dual-Lane Stereo');
      expect(prefs.vizSpectrogramPalette, 'Magma');
      expect(prefs.vizOscStyle, 'Neon Glow');
      expect(prefs.vizCompactDockTab, 3);
      expect(prefs.vizStripDockTab, 4);
      expect(prefs.vizStripGenre, 'Rock');
      expect(prefs.miniPaneStyle[0], 'Neon Glow');
      expect(prefs.miniPaneStyle[1], 'Frost Ice');
      expect(prefs.miniPaneStyle[2], 'Precision Fill');
      expect(prefs.miniPaneStyle[3], 'Peak + RMS');

      // Also test Broadcast Level Meter, Audition Green, Thermal Heat & Frost Ice migrations
      prefs.applyPrefsMap({
        'vuStyle': 'Audition Studio Meter',
        'vuColorTheme': 'Audition Green',
        'waveStyle': 'MiniMeters Heat',
        'spectrumColorMode': 'MiniMeters Ice',
      });
      expect(prefs.vuStyle, 'Broadcast Level Meter');
      expect(prefs.vuColorTheme, 'Broadcast');
      expect(prefs.waveStyle, 'Thermal Heat');
      expect(prefs.spectrumColorMode, 'Frost Ice');

      // resetForTest must restore EVERY singleton field to its clean default
      prefs.resetForTest();
      expect(prefs.vuColorTheme, 'Studio Cyan');
      expect(prefs.vizSpectrogramPalette, 'Magma');
      expect(prefs.vizSpectrogramLoopMode, 'Scrolling');
      expect(prefs.vizOscStyle, 'Neon Glow');
      expect(prefs.vizOscColor, const Color(0xFF38BDF8));
      expect(prefs.vizFreqStyle, 'Lines');
      expect(prefs.stereoDisplayMode, 'Linear');
      expect(prefs.vizLoudnessMode, 'LUFS: Momentary');
    });
  });
}
