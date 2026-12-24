import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/app.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/device_detection_service.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/wired_status_card.dart';

void main() {
  group('v2.1.1 APO Driver Version Compatibility Check', () {
    test('isApoDriverOutdated parses semantic versions numerically', () {
      expect(isApoDriverOutdated(''), isFalse);
      expect(isApoDriverOutdated('   '), isFalse);

      // Legacy v1.x and v2.0.x drivers are outdated (require >= 2.1.0)
      expect(isApoDriverOutdated('1.1.0(200101)'), isTrue);
      expect(isApoDriverOutdated('1.9.9(250101)'), isTrue);
      expect(isApoDriverOutdated('2.0.0(260000)'), isTrue);
      expect(isApoDriverOutdated('2.0.2(261224)'), isTrue);
      expect(isApoDriverOutdated('invalid-version'), isTrue);

      // Current & newer 64-bit DSP drivers must NEVER be flagged outdated
      expect(isApoDriverOutdated('2.1.0(261225)'), isFalse);
      expect(isApoDriverOutdated('2.1.1(261226)'), isFalse);
      expect(isApoDriverOutdated('2.1.2(261227)'), isFalse);
      expect(isApoDriverOutdated('2.1.3(261228)'), isFalse);
      expect(isApoDriverOutdated('2.1.1'), isFalse);
      expect(isApoDriverOutdated('2.2.0(270101)'), isFalse);
      expect(isApoDriverOutdated('2.10.0(280101)'), isFalse);
      expect(isApoDriverOutdated('3.0.0(300101)'), isFalse);
    });

    testWidgets(
      'StudioWorkstationView hides outdated banner for v2.1.0 / v2.1.1 and shows it for v2.0.2',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final currentState = ViperState.forTest(apoVersion: '2.1.1(261226)');
        addTearDown(currentState.dispose);

        await tester.pumpWidget(
          ChangeNotifierProvider<ViperState>.value(
            value: currentState,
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
        expect(find.byKey(const ValueKey('driver_mismatch_banner')), findsNothing);
        expect(find.textContaining('outdated'), findsNothing);

        final legacyState = ViperState.forTest(apoVersion: '2.0.2(261224)');
        addTearDown(legacyState.dispose);

        await tester.pumpWidget(
          ChangeNotifierProvider<ViperState>.value(
            value: legacyState,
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
        expect(find.byKey(const ValueKey('driver_mismatch_banner')), findsOneWidget);
        expect(find.textContaining('requires 2.1.0+'), findsOneWidget);
      },
    );
  });

  group('v2.1.1 64-bit Double DSP & Runtime SIMD Telemetry', () {
    test('SharedStats decodes streamFlags bits 7..10 accurately', () {
      final idle = SharedStats(streamFlags: 0x00);
      expect(idle.isDouble64Dsp, isFalse);
      expect(idle.isSimdAvx2, isFalse);
      expect(idle.isSimdAvx512, isFalse);
      expect(idle.isSimdNeon, isFalse);
      expect(idle.internalDspLabel, 'Idle');

      final legacy32 = SharedStats(streamFlags: 0x45);
      expect(legacy32.isDouble64Dsp, isFalse);
      expect(legacy32.internalDspLabel, '32-bit Float');

      final sse2 = SharedStats(streamFlags: 0xC5); // 0x45 | 0x80
      expect(sse2.isDouble64Dsp, isTrue);
      expect(sse2.isSimdAvx2, isFalse);
      expect(sse2.isSimdAvx512, isFalse);
      expect(sse2.isSimdNeon, isFalse);
      expect(sse2.internalDspLabel, '64-bit Double (SSE2)');

      final avx2 = SharedStats(streamFlags: 0x1C5); // 0x45 | 0x80 | 0x100
      expect(avx2.isDouble64Dsp, isTrue);
      expect(avx2.isSimdAvx2, isTrue);
      expect(avx2.isSimdAvx512, isFalse);
      expect(avx2.isSimdNeon, isFalse);
      expect(avx2.internalDspLabel, '64-bit Double (AVX2+FMA)');

      final avx512 = SharedStats(streamFlags: 0x2C5); // 0x45 | 0x80 | 0x200
      expect(avx512.isDouble64Dsp, isTrue);
      expect(avx512.isSimdAvx2, isFalse);
      expect(avx512.isSimdAvx512, isTrue);
      expect(avx512.isSimdNeon, isFalse);
      expect(avx512.internalDspLabel, '64-bit Double (AVX-512)');

      final neon = SharedStats(streamFlags: 0x4C5); // 0x45 | 0x80 | 0x400
      expect(neon.isDouble64Dsp, isTrue);
      expect(neon.isSimdAvx2, isFalse);
      expect(neon.isSimdAvx512, isFalse);
      expect(neon.isSimdNeon, isTrue);
      expect(neon.internalDspLabel, '64-bit Double (ARM64 NEON)');
    });

    test('formatPipelineFlags appends FLOAT64_DSP and mutually exclusive SIMD tier', () {
      expect(
        formatPipelineFlags(SharedStats(streamFlags: 0xC5), 10.0),
        'ACTIVE | FLOAT32_MIX | FLOAT64_DSP | SSE2 | STD_BUFFER',
      );
      expect(
        formatPipelineFlags(SharedStats(streamFlags: 0x1C5), 10.0),
        'ACTIVE | FLOAT32_MIX | FLOAT64_DSP | AVX2+FMA | STD_BUFFER',
      );
      expect(
        formatPipelineFlags(SharedStats(streamFlags: 0x2D5), 2.67),
        'ACTIVE | FLOAT32_MIX | FLOAT64_DSP | AVX512 | LOW_LATENCY',
      );
      expect(
        formatPipelineFlags(SharedStats(streamFlags: 0x4C5), 10.0),
        'ACTIVE | FLOAT32_MIX | FLOAT64_DSP | NEON | STD_BUFFER',
      );
      expect(
        formatPipelineFlags(SharedStats(streamFlags: 0x1E5), 10.0),
        'ACTIVE | FLOAT32_MIX | FLOAT64_DSP | AVX2+FMA | STD_BUFFER | BYPASS',
      );
    });

    for (final dpr in const [1.0, 1.25, 1.5]) {
      testWidgets(
        'AudioPipelineCard maintains 0.0px layout stability across DSP/SIMD state changes at ${(dpr * 100).round()}% DPI',
        (tester) async {
          tester.view.physicalSize = Size(1280 * dpr, 800 * dpr);
          tester.view.devicePixelRatio = dpr;
          addTearDown(tester.view.reset);

          const dev = WiredDeviceInfo(
            id: 'usb-dac-64',
            name: 'Studio USB Audio DAC',
            enumerator: 'USB',
            sampleRate: 192000,
            channels: 2,
            containerBits: 32,
            validBits: 32,
            isFloat: true,
          );

          final state = ViperState.forTest(
            wiredDeviceInfo: dev,
            apoSampleRate: 192000,
          );
          addTearDown(state.dispose);

          final modes = <SharedStats>[
            SharedStats(streamSampleRate: 192000, streamFlags: 0x00),
            SharedStats(
              streamSampleRate: 192000,
              streamChannels: 2,
              blockFrames: 1920,
              cpuMicroseconds: 310,
              streamFlags: 0x45,
            ),
            SharedStats(
              streamSampleRate: 192000,
              streamChannels: 2,
              blockFrames: 1920,
              cpuMicroseconds: 310,
              streamFlags: 0xC5,
            ),
            SharedStats(
              streamSampleRate: 192000,
              streamChannels: 2,
              blockFrames: 1920,
              cpuMicroseconds: 310,
              streamFlags: 0x1C5,
            ),
            SharedStats(
              streamSampleRate: 192000,
              streamChannels: 2,
              blockFrames: 1920,
              cpuMicroseconds: 310,
              streamFlags: 0x2C5,
            ),
            SharedStats(
              streamSampleRate: 192000,
              streamChannels: 2,
              blockFrames: 1920,
              cpuMicroseconds: 310,
              streamFlags: 0x4C5,
            ),
          ];

          state.statsNotifier.value = modes.first;

          await tester.pumpWidget(
            ChangeNotifierProvider<ViperState>.value(
              value: state,
              child: ViperThemeScope(
                controller: ThemeController.instance,
                child: FluentApp(
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      textScaler: TextScaler.linear(dpr),
                    ),
                    child: child!,
                  ),
                  home: ScaffoldPage(
                    content: SingleChildScrollView(
                      child: SizedBox(
                        width: 900,
                        child: AudioPipelineCard(deviceInfoOverride: dev),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final cardFinder = find.byKey(const ValueKey('audio_pipeline_card'));
          final baselineSize = tester.getSize(cardFinder);
          final baselineDspRect = tester.getRect(
            find.byKey(const ValueKey('pipeline_internal_dsp_value')),
          );
          final baselineQuantumRect = tester.getRect(
            find.byKey(const ValueKey('pipeline_quantum_value')),
          );
          final baselineDspTimeRect = tester.getRect(
            find.byKey(const ValueKey('pipeline_dsp_time_value')),
          );
          expect(find.text('Internal DSP'), findsOneWidget);

          for (final stats in modes) {
            state.statsNotifier.value = stats;
            await tester.pump();
            final dspValue = tester.widget<Text>(
              find.byKey(const ValueKey('pipeline_internal_dsp_value')),
            );
            expect(dspValue.data, stats.internalDspLabel);
            final currentSize = tester.getSize(cardFinder);
            expect(
              currentSize.height,
              baselineSize.height,
              reason:
                  'AudioPipelineCard height shifted on "${stats.internalDspLabel}" at ${(dpr * 100).round()}% DPI',
            );
            expect(
              currentSize.width,
              baselineSize.width,
              reason:
                  'AudioPipelineCard width shifted on "${stats.internalDspLabel}" at ${(dpr * 100).round()}% DPI',
            );
            expect(
              tester.getRect(find.byKey(const ValueKey('pipeline_internal_dsp_value'))).topLeft,
              baselineDspRect.topLeft,
            );
            expect(
              tester.getRect(find.byKey(const ValueKey('pipeline_quantum_value'))).topLeft,
              baselineQuantumRect.topLeft,
            );
            expect(
              tester.getRect(find.byKey(const ValueKey('pipeline_dsp_time_value'))).topLeft,
              baselineDspTimeRect.topLeft,
            );
          }
        },
      );
    }
  });

  group('Windows Runner PE Loader Mitigation Guard', () {
    test(
      'runner CMakeLists.txt uses /DEPENDENTLOADFLAG:0xA00 (never 0x800 alone)',
      () {
        final cmakeFile = File('windows/runner/CMakeLists.txt');
        expect(cmakeFile.existsSync(), isTrue);
        final content = cmakeFile.readAsStringSync();
        expect(
          content,
          contains('/DEPENDENTLOADFLAG:0xA00'),
          reason:
              'ViPER4Windows.exe must allow Application Dir + System32 (0xA00) so side-by-side Flutter plugin DLLs load cleanly.',
        );
        expect(
          content,
          isNot(contains('/DEPENDENTLOADFLAG:0x800')),
          reason:
              '/DEPENDENTLOADFLAG:0x800 restricts loader to System32 only and breaks loading flutter_*_plugin.dll.',
        );
      },
    );
  });
}
