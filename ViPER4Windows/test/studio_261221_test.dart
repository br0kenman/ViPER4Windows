import 'package:flutter_test/flutter_test.dart';
import 'package:viper4windows/models/shared_params.dart';
import 'package:viper4windows/utils/ddc_math.dart';
import 'package:viper4windows/utils/monitor_mode_labels.dart';
import 'package:viper4windows/widgets/graphic_eq_curve.dart';

void main() {
  group('Build 261221 ABI & Studio Preview Verification', () {
    test('SharedParamsLayout ABI matches SharedParams.h (1392 bytes, monitorMode @ 1236)', () {
      expect(SharedParamsLayout.apoSampleRate, equals(1144));
      expect(SharedParamsLayout.bs2bEnabled, equals(1204));
      expect(SharedParamsLayout.tubeSimulatorModel, equals(1216));
      expect(SharedParamsLayout.convolverGainDb100, equals(1228));
      expect(SharedParamsLayout.spectrumFftSize, equals(1232));
      expect(SharedParamsLayout.monitorMode, equals(1236));
      expect(SharedParamsLayout.totalSize, equals(1392));
    });

    test('Interactive Mastering EQ evaluates exact complex RBJ biquad curve', () {
      final peak = StudioEqNode(
        frequency: 1000.0,
        gain: 6.0,
        q: 1.414,
        filterType: DdcFilterType.peaking,
      );
      final atCenter = GraphicEqCurve.evaluateCompositeDb([peak], 1000.0, 48000.0);
      final atSub = GraphicEqCurve.evaluateCompositeDb([peak], 40.0, 48000.0);
      final atAir = GraphicEqCurve.evaluateCompositeDb([peak], 16000.0, 48000.0);

      expect(atCenter, closeTo(6.0, 0.05));
      expect(atSub.abs(), lessThan(0.15));
      expect(atAir.abs(), lessThan(0.15));

      final stack = [
        StudioEqNode(
          frequency: 100.0,
          gain: 6.0,
          q: 0.707,
          filterType: DdcFilterType.lowShelf,
        ),
        StudioEqNode(
          frequency: 4000.0,
          gain: -6.0,
          q: 2.0,
          filterType: DdcFilterType.peaking,
        ),
      ];
      expect(GraphicEqCurve.evaluateCompositeDb(stack, 25.0, 48000.0), greaterThan(5.0));
      expect(GraphicEqCurve.evaluateCompositeDb(stack, 4000.0, 48000.0), closeTo(-6.0, 0.2));
    });

    test('PEQ and Dynamic EQ filter type indices map cleanly', () {
      expect(StudioEqNode.fromPeqTypeIndex(0), equals(DdcFilterType.lowPass));
      expect(StudioEqNode.fromPeqTypeIndex(1), equals(DdcFilterType.highPass));
      expect(StudioEqNode.fromPeqTypeIndex(5), equals(DdcFilterType.peaking));
      expect(StudioEqNode.fromPeqTypeIndex(6), equals(DdcFilterType.lowShelf));
      expect(StudioEqNode.fromPeqTypeIndex(7), equals(DdcFilterType.highShelf));

      expect(StudioEqNode.fromDynEqTypeIndex(0), equals(DdcFilterType.peaking));
      expect(StudioEqNode.fromDynEqTypeIndex(1), equals(DdcFilterType.lowShelf));
      expect(StudioEqNode.fromDynEqTypeIndex(2), equals(DdcFilterType.highShelf));
      expect(StudioEqNode.fromDynEqTypeIndex(6), equals(DdcFilterType.notch));
    });

    test('monitorModeName covers all 11 DSP monitor modes', () {
      expect(monitorModeName(0), equals('ST'));
      expect(monitorModeName(1), equals('MONO'));
      expect(monitorModeName(2), equals('SIDE'));
      expect(monitorModeName(3), equals('SWAP'));
      expect(monitorModeName(4), equals('L'));
      expect(monitorModeName(5), equals('R'));
      expect(monitorModeName(6), equals('ØR'));
      expect(monitorModeName(7), equals('DIM'));
      expect(monitorModeName(8), equals('LOW SOLO'));
      expect(monitorModeName(9), equals('MID SOLO'));
      expect(monitorModeName(10), equals('HIGH SOLO'));
    });
  });
}
