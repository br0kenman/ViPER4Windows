import 'package:flutter_test/flutter_test.dart';
import 'package:viper4windows/models/shared_params.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/studio_automation_service.dart';
import 'package:viper4windows/utils/ddc_math.dart';
import 'package:viper4windows/widgets/graphic_eq_curve.dart';

void main() {
  group('Build 261223 Pro-12 Studio Feature Verification', () {
    test('SharedParamsLayout ABI matches C++ SharedParams.h (1392 bytes)', () {
      expect(SharedParamsLayout.truePeakLimiterMode, equals(1240));
      expect(SharedParamsLayout.outputDitherMode, equals(1244));
      expect(SharedParamsLayout.peqChannelModes, equals(1248));
      expect(SharedParamsLayout.loudnessMatchBypass, equals(1288));
      expect(SharedParamsLayout.dryBypassActive, equals(1292));
      expect(SharedParamsLayout.fletcherMunsonEnabled, equals(1296));
      expect(SharedParamsLayout.fletcherMunsonVolumePct, equals(1300));
      expect(SharedParamsLayout.fletcherMunsonStrength, equals(1304));
      expect(SharedParamsLayout.peqPhaseMode, equals(1308));
      expect(SharedParamsLayout.bassMonoEnabled, equals(1312));
      expect(SharedParamsLayout.bassMonoCutoffHz, equals(1316));
      expect(SharedParamsLayout.dspChainOrder, equals(1320));
      expect(SharedParamsLayout.eqSoloBandIndex, equals(1336));
      expect(SharedParamsLayout.signalGenMode, equals(1340));
      expect(SharedParamsLayout.signalGenFreqHz, equals(1344));
      expect(SharedParamsLayout.signalGenLevelDb, equals(1348));
      expect(SharedParamsLayout.signalGenReplaceAudio, equals(1352));
      expect(SharedParamsLayout.totalSize, equals(1392));
    });

    test('ModeState JSON roundtrip preserves all Build 261223 studio fields', () {
      final src = ModeState();
      src.out.truePeakLimiter = true;
      src.out.ditherMode = 3; // Noise-Shaped 16-bit
      src.eq.phaseMode = 2; // Linear Phase FIR
      src.eq.peqBands[0].channelMode = 1; // Mid
      src.eq.peqBands[1].channelMode = 2; // Side
      src.fletcherMunson.enabled = true;
      src.fletcherMunson.strength = 82;
      src.stereoImager.bassMonoEnabled = true;
      src.stereoImager.bassMonoCutoffHz = 140;
      src.dspChainOrder = [2, 0, 3, 1, 4, 5, 6, 7];

      final json = src.toJson();
      final dst = ModeState();
      dst.loadFromJson(json);

      expect(dst.out.truePeakLimiter, isTrue);
      expect(dst.out.ditherMode, equals(3));
      expect(dst.eq.phaseMode, equals(2));
      expect(dst.eq.peqBands[0].channelMode, equals(1));
      expect(dst.eq.peqBands[1].channelMode, equals(2));
      expect(dst.fletcherMunson.enabled, isTrue);
      expect(dst.fletcherMunson.strength, equals(82));
      expect(dst.stereoImager.bassMonoEnabled, isTrue);
      expect(dst.stereoImager.bassMonoCutoffHz, equals(140));
      expect(dst.dspChainOrder, equals([2, 0, 3, 1, 4, 5, 6, 7]));
    });

    test('ModeState copyFrom clones dspChainOrder independently', () {
      final a = ModeState();
      a.dspChainOrder = [1, 0, 2, 3, 4, 5, 6, 7];
      final b = a.clone();
      a.dspChainOrder[0] = 7;
      expect(b.dspChainOrder[0], equals(1));
    });

    test('StudioEqNode retains M/S channelMode metadata', () {
      const node = StudioEqNode(
        frequency: 250.0,
        gain: 3.5,
        q: 1.2,
        filterType: DdcFilterType.peaking,
        channelMode: 2, // Side
      );
      expect(node.channelMode, equals(2));
    });

    test('Global Studio Hotkeys define all 9 Win32 Ctrl+Alt bindings', () {
      expect(StudioAutomationService.defaultHotkeys.length, equals(9));
      expect(StudioAutomationService.defaultHotkeys.first.id, equals(1));
      expect(StudioAutomationService.defaultHotkeys.last.id, equals(9));
      final uniqueVks =
          StudioAutomationService.defaultHotkeys.map((h) => h.vk).toSet();
      expect(uniqueVks.length, equals(9));
    });
  });
}
