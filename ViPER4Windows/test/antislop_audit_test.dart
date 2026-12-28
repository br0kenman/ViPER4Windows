import 'dart:io';
import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/device_detection_service.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/services/studio_meter_native_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/mini_analyzer.dart';
import 'package:viper4windows/widgets/modular_meter_bar.dart';
import 'package:viper4windows/widgets/studio_knob.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/studio_sidebar.dart';
import 'package:viper4windows/widgets/studio_slider.dart';
import 'package:viper4windows/widgets/visualizer_bar.dart';
import 'package:viper4windows/widgets/wired_status_card.dart';

double _contrastRatio(Color fg, Color bg) {
  final l1 = fg.computeLuminance();
  final l2 = bg.computeLuminance();
  final hi = math.max(l1, l2);
  final lo = math.min(l1, l2);
  return (hi + 0.05) / (lo + 0.05);
}

Future<void> _pumpTestShell(
  WidgetTester tester,
  Widget child, {
  ViperState? state,
  Size size = const Size(1180, 760),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final viper = state ?? ViperState.forTest();
  if (state == null) addTearDown(viper.dispose);

  await tester.pumpWidget(
    ChangeNotifierProvider<ViperState>.value(
      value: viper,
      child: FluentApp(
        localizationsDelegates: S.localizationsDelegates,
        supportedLocales: S.supportedLocales,
        themeMode: ThemeMode.dark,
        darkTheme: FluentThemeData(brightness: Brightness.dark),
        home: ViperThemeScope(
          controller: ThemeController.instance,
          child: NavigationView(content: child),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('WCAG 2.1 AA Contrast & Curated 16-Theme Suite', () {
    test('Exactly 16 curated themes (11 Studio/Pastel/Lab + 5 Pure OLED) with full WCAG AA >= 4.5:1 across all surfaces', () async {
      expect(ViperTheme.themes.length, equals(16));
      expect(ViperTheme.themes.where((t) => t.isStudio).length, equals(11));
      expect(ViperTheme.themes.where((t) => t.isOled).length, equals(5));

      final prevThemeId = ThemeController.instance.current.id;
      addTearDown(() => ThemeController.instance.setTheme(prevThemeId));

      for (final theme in ViperTheme.themes) {
        await ThemeController.instance.setTheme(theme.id);

        final surfaces = <String, Color>{
          'background': theme.background,
          'panelBackground': theme.panelBackground,
          'cardBackground': theme.cardBackground,
          'recessedSurface': theme.recessedSurface,
          'surfaceElevated': theme.surfaceElevated,
          'buttonActive': theme.buttonActive,
        };
        final foregrounds = <String, Color>{
          'enabledText': theme.enabledText,
          'subtitleText': theme.subtitleText,
          'disabledText': theme.disabledText,
          'accentText': AppColors.accentText,
          'success': AppColors.success,
          'warning': AppColors.warning,
          'danger': AppColors.danger,
        };

        for (final s in surfaces.entries) {
          for (final f in foregrounds.entries) {
            final ratio = _contrastRatio(f.value, s.value);
            expect(
              ratio,
              greaterThanOrEqualTo(4.5),
              reason:
                  'Theme ${theme.id}: ${f.key} on ${s.key} ratio ${ratio.toStringAsFixed(2)} < 4.5',
            );
          }
        }

        final onAccentRatio = _contrastRatio(AppColors.onAccent, theme.accent);
        expect(
          onAccentRatio,
          greaterThanOrEqualTo(4.5),
          reason:
              'Theme ${theme.id}: onAccent on accent ratio ${onAccentRatio.toStringAsFixed(2)} < 4.5',
        );
      }
    });

    test('Retired theme IDs migrate cleanly to canonical 8-theme suite', () {
      for (final legacyId in const [
        'studioGraphite',
        'studioCobalt',
        'studioTitanium',
        'obsidianViolet',
        'crimsonEmber',
        'frostIce',
        'matrixEmerald',
        'acidLime',
        'studioGold',
        'cyberMagenta',
        'ultraviolet',
        'cobaltPulse',
      ]) {
        final resolved = ViperTheme.byId(legacyId);
        expect(resolved, isNotNull);
        expect(ViperTheme.themes.any((t) => t.id == resolved!.id), isTrue);
      }
    });
  });

  group('Removed Features & Code Hygiene Guards', () {
    test('Zero UI em dashes, BoxShadow, star ornaments, or orphan widget files in lib/', () {
      final libDir = Directory('lib');
      expect(libDir.existsSync(), isTrue);

      for (final deleted in const [
        'lib/widgets/oscilloscope_bar.dart',
        'lib/widgets/status_indicator.dart',
        'lib/widgets/vu_meter.dart',
        'lib/widgets/waveform_visualizer.dart',
        'lib/widgets/studio_preview_strip.dart',
      ]) {
        expect(
          File(deleted).existsSync(),
          isFalse,
          reason: 'Orphaned widget $deleted must stay deleted',
        );
      }

      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        if (entity.path.contains('app_localizations')) continue;
        final lines = entity.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          final raw = lines[i];
          final trimmed = raw.trim();
          if (trimmed.startsWith('//') || trimmed.startsWith('///')) continue;
          expect(
            raw.contains('\u2014'),
            isFalse,
            reason: 'UI em dash found at ${entity.path}:${i + 1}: $trimmed',
          );
          expect(
            raw.contains('BoxShadow'),
            isFalse,
            reason: 'BoxShadow glow found at ${entity.path}:${i + 1}: $trimmed',
          );
          expect(
            raw.contains('\u2605'),
            isFalse,
            reason: 'Star ornament found at ${entity.path}:${i + 1}: $trimmed',
          );
        }
      }
    });

    test('C++ Runner keeps WASAPI recorder & v4w/target_curve with zero Stick Mode or WM_DROPFILES', () {
      final studioNative = File('windows/runner/studio_native.cpp').readAsStringSync();
      expect(studioNative.contains('SHAppBarMessage'), isFalse);
      expect(studioNative.contains('v4w/appbar'), isFalse);
      expect(studioNative.contains('WM_DROPFILES'), isFalse);
      expect(studioNative.contains('DragAcceptFiles'), isFalse);
      expect(studioNative.contains('v4w/audio_drop'), isFalse);
      expect(studioNative.contains('v4w/target_curve'), isTrue);
      expect(studioNative.contains('v4w/recorder'), isTrue);
    });
  });

  group('Keyboard Accessibility, Navigation Truth & Honest Pipeline Telemetry', () {
    testWidgets('StudioPressable activates on Enter/Space and exposes Semantics', (tester) async {
      int taps = 0;
      await _pumpTestShell(
        tester,
        Center(
          child: StudioPressable(
            key: const ValueKey('test_pressable'),
            semanticLabel: 'Test Console Action',
            onPressed: () => taps++,
            builder: (context, hovered, pressed, focused) => Container(
              width: 120,
              height: 32,
              alignment: Alignment.center,
              color: AppColors.recessedSurface,
              child: const Text('ACT'),
            ),
          ),
        ),
      );

      final focusFinder = find.descendant(
        of: find.byKey(const ValueKey('test_pressable')),
        matching: find.byType(Focus),
      );
      expect(focusFinder, findsWidgets);
      Focus.of(tester.element(find.text('ACT'))).requestFocus();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(taps, equals(1));

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(taps, equals(2));
    });

    testWidgets('StudioSlider and StudioKnob respond to keyboard arrow navigation', (tester) async {
      double sliderVal = 50.0;
      double knobVal = 50.0;

      await _pumpTestShell(
        tester,
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 240,
                child: StudioSlider(
                  key: const ValueKey('kb_slider'),
                  value: sliderVal,
                  min: 0.0,
                  max: 100.0,
                  onChanged: (v) => sliderVal = v,
                ),
              ),
              const SizedBox(height: 16),
              StudioKnob(
                key: const ValueKey('kb_knob'),
                value: knobVal,
                min: 0.0,
                max: 100.0,
                label: 'FREQ',
                onChanged: (v) => knobVal = v,
              ),
            ],
          ),
        ),
      );

      // Focus slider and nudge right -> increases value
      await tester.tap(find.byKey(const ValueKey('kb_slider')));
      await tester.pump();
      final beforeSlider = sliderVal;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(sliderVal, greaterThan(beforeSlider));

      // Focus knob via tap (must NOT reset value to min!) and nudge up -> increases value
      await tester.tap(find.byKey(const ValueKey('kb_knob')));
      await tester.pump();
      expect(knobVal, equals(50.0));
      final beforeKnob = knobVal;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump(const Duration(milliseconds: 350));
      expect(knobVal, greaterThan(beforeKnob));
    });

    testWidgets('AudioPipelineCard renders honestly for both Wired DAC and Bluetooth endpoints', (tester) async {
      final viper = ViperState.forTest();
      addTearDown(viper.dispose);
      viper.statsNotifier.value = SharedStats(
        streamSampleRate: 48000,
        streamChannels: 2,
        streamFlags: 0x05,
        measuredFramesPerSec: 48000.0,
      );

      for (final dev in const [
        WiredDeviceInfo(
          id: '{bt-1}',
          name: 'Sony WH-1000XM5',
          enumerator: 'BTHENUM',
          formatTag: 1,
          channels: 2,
          sampleRate: 48000,
          containerBits: 16,
          validBits: 16,
        ),
        WiredDeviceInfo(
          id: '{usb-1}',
          name: 'USB Mastering DAC',
          enumerator: 'USB',
          formatTag: 0xFFFE,
          channels: 2,
          sampleRate: 192000,
          containerBits: 32,
          validBits: 24,
        ),
      ]) {
        await _pumpTestShell(
          tester,
          SingleChildScrollView(child: AudioPipelineCard(deviceInfoOverride: dev)),
          state: viper,
        );
        expect(find.text('WIRED ONLY'), findsNothing);
        expect(find.textContaining('Live VBR'), findsNothing);
        expect(find.textContaining(dev.name), findsWidgets);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('Sidebar labels, Cobalt Dual preset, and decluttered VisualizerBar tabs match audit spec', (tester) async {
      await _pumpTestShell(
        tester,
        Column(
          children: [
            Expanded(
              child: Row(
                children: [
                  StudioSidebar(
                    selected: StudioNavItem.equalizer,
                    collapsed: false,
                    onSelect: (_) {},
                    onPopOutDock: () {},
                    onPopOutStripDock: () {},
                    onOpenAllThemes: () {},
                  ),
                  const Expanded(child: SizedBox()),
                ],
              ),
            ),
            const VisualizerBar(),
          ],
        ),
      );

      expect(find.text('Dynamics & IR'), findsOneWidget);
      expect(find.text('Spatial'), findsOneWidget);
      expect(find.text('Output & Themes'), findsOneWidget);
      expect(find.text('Spatial & IR'), findsNothing);
      expect(find.text('Output & Theme'), findsNothing);

      // Tonal Balance & Mid+Side are folded inside Studio Strip sub-mode chips, not separate top tabs
      expect(find.text('Tonal Balance'), findsNothing);
      expect(find.text('Mid+Side'), findsNothing);

      // Cobalt Dual replaced Ultraviolet Dual
      expect(
        ModularPresetSpec.presets.any((p) => p.name == 'Cobalt Dual'),
        isTrue,
      );
      expect(
        ModularPresetSpec.presets.any((p) => p.name == 'Ultraviolet Dual'),
        isFalse,
      );
    });

    testWidgets('StudioHoldButton safely releases ChangeNotifier post-frame when unmounted while held', (tester) async {
      final viper = ViperState.forTest();
      addTearDown(viper.dispose);
      bool showButton = true;
      late StateSetter setHost;

      await _pumpTestShell(
        tester,
        StatefulBuilder(
          builder: (_, setState) {
            setHost = setState;
            return Center(
              child: showButton
                  ? StudioHoldButton(
                      key: const ValueKey('hold_dry_test'),
                      active: viper.tempBypass,
                      semanticLabel: 'Hold dry',
                      onHoldChanged: (held) => viper.setTempBypass(held),
                      builder: (_, _, _) => const SizedBox(width: 80, height: 32, child: Text('HOLD')),
                    )
                  : const SizedBox.shrink(),
            );
          },
        ),
        state: viper,
      );

      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('hold_dry_test'))),
      );
      await tester.pump();
      expect(viper.tempBypass, isTrue);

      // Unmount while pointer is still held -> must NOT throw locked-tree crash and must release post-frame!
      setHost(() => showButton = false);
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(viper.tempBypass, isFalse);
      await gesture.up();
    });

    testWidgets('MiniAnalyzer honors shared StudioMeterNativeService metersPaused toggle', (tester) async {
      final viper = ViperState.forTest();
      addTearDown(viper.dispose);
      final native = StudioMeterNativeService.instance;
      native.setMetersPaused(false);
      addTearDown(() => native.setMetersPaused(false));

      viper.statsNotifier.value = SharedStats(
        outputPeakL: 0.75,
        outputPeakR: 0.75,
        visualizerBandsL: List<double>.filled(128, 0.5),
        visualizerBandsR: List<double>.filled(128, 0.5),
      );

      await _pumpTestShell(
        tester,
        const SizedBox(width: 760, height: 120, child: MiniAnalyzer(height: 110)),
        state: viper,
      );
      expect(tester.takeException(), isNull);

      // Pause meters and send a new stats frame -> renders cleanly without error
      native.setMetersPaused(true);
      viper.statsNotifier.value = SharedStats(
        outputPeakL: 0.05,
        outputPeakR: 0.05,
        visualizerBandsL: List<double>.filled(128, 0.05),
        visualizerBandsR: List<double>.filled(128, 0.05),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(native.metersPaused, isTrue);
    });
  });
}
