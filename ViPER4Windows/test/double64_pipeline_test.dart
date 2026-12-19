import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/device_detection_service.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/wired_status_card.dart';

void main() {
  group('v2.1.0 64-bit Double DSP & Runtime SIMD Telemetry', () {
    test('SharedStats decodes streamFlags bits 7..9 accurately', () {
      final idle = SharedStats(streamFlags: 0x00);
      expect(idle.isDouble64Dsp, isFalse);
      expect(idle.isSimdAvx2, isFalse);
      expect(idle.isSimdAvx512, isFalse);
      expect(idle.internalDspLabel, 'Idle');

      final legacy32 = SharedStats(streamFlags: 0x45);
      expect(legacy32.isDouble64Dsp, isFalse);
      expect(legacy32.internalDspLabel, '32-bit Float');

      final sse2 = SharedStats(streamFlags: 0xC5); // 0x45 | 0x80
      expect(sse2.isDouble64Dsp, isTrue);
      expect(sse2.isSimdAvx2, isFalse);
      expect(sse2.isSimdAvx512, isFalse);
      expect(sse2.internalDspLabel, '64-bit Double (SSE2)');

      final avx2 = SharedStats(streamFlags: 0x1C5); // 0x45 | 0x80 | 0x100
      expect(avx2.isDouble64Dsp, isTrue);
      expect(avx2.isSimdAvx2, isTrue);
      expect(avx2.isSimdAvx512, isFalse);
      expect(avx2.internalDspLabel, '64-bit Double (AVX2+FMA)');

      final avx512 = SharedStats(streamFlags: 0x2C5); // 0x45 | 0x80 | 0x200
      expect(avx512.isDouble64Dsp, isTrue);
      expect(avx512.isSimdAvx2, isFalse);
      expect(avx512.isSimdAvx512, isTrue);
      expect(avx512.internalDspLabel, '64-bit Double (AVX-512)');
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
          ];

          state.statsNotifier.value = modes.first;

          await tester.pumpWidget(
            ChangeNotifierProvider<ViperState>.value(
              value: state,
              child: ViperThemeScope(
                controller: ThemeController.instance,
                child: FluentApp(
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
          }
        },
      );
    }
  });
}
