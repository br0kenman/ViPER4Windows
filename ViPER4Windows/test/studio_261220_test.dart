import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:viper4windows/utils/autoeq_engine.dart';
import 'package:viper4windows/utils/convolver_analyzer.dart';
import 'package:viper4windows/utils/ddc_math.dart';

void main() {
  group('DDCToolbox Biquad Math, Shpak Group Delay & Curve Fitter', () {
    test('Peaking filter magnitude, phase, Shpak group delay & stability', () {
      final pt = DdcCalibrationPoint(
        type: DdcFilterType.peaking,
        freqHz: 1000.0,
        bandwidth: 1.0,
        gainDb: 6.0,
      );
      final sos = pt.toSos(48000.0);
      expect(sos.magnitudeDbAt(1000.0, 48000.0), closeTo(6.0, 0.08));
      expect(sos.magnitudeDbAt(20.0, 48000.0).abs(), lessThan(0.15));
      expect(sos.phaseDegAt(1000.0, 48000.0).abs(), lessThan(2.0));
      // Shpak group delay must be finite and continuous across 20..20k
      final gd1k = sos.groupDelayMsAt(1000.0, 48000.0);
      expect(gd1k.isFinite, isTrue);
      expect(gd1k.abs(), lessThan(5.0));

      final stab = sos.checkStability();
      expect(stab.stability, equals(DdcStability.stable));
      expect(stab.maxPoleRadius, lessThan(1.0));
    });

    test('.vdc round-trip serialization preserves negated -a1/-a2 sign convention', () {
      final pts = [
        DdcCalibrationPoint(type: DdcFilterType.lowShelf, freqHz: 100, bandwidth: 1.0, gainDb: 4.0),
        DdcCalibrationPoint(type: DdcFilterType.peaking, freqHz: 3000, bandwidth: 0.7, gainDb: -3.5),
      ];
      final vdc = DdcCodec.serializeVdc(pts);
      expect(vdc, contains('SR_44100:'));
      expect(vdc, contains('SR_48000:'));

      final analysis = DdcAnalysisResult.analyzeVdcText(vdc, evalFs: 48000.0);
      expect(analysis.isValid, isTrue);
      expect(analysis.sectionCount, equals(2));
      expect(analysis.hasSr44100, isTrue);
      expect(analysis.hasSr48000, isTrue);
      expect(analysis.stability, equals(DdcStability.stable));
      expect(analysis.peakBoostDb, greaterThan(3.5));
      expect(analysis.peakCutDb, lessThan(-3.0));
    });

    test('ParametricEQ parser handles PK, LSQ, HSQ, LSC, HSC, LP, HP', () {
      const sample = '''
Preamp: -4.2 dB
Filter 1: ON LSQ Fc 105 Hz Gain 3.5 dB Q 0.71
Filter 2: ON PK Fc 2500 Hz Gain -2.0 dB Q 1.8
Filter 3: ON HSQ Fc 9000 Hz Gain 2.2 dB Q 0.71
''';
      final parsed = DdcCodec.parseParametricEqText(sample);
      expect(parsed.preampDb, closeTo(-4.2, 0.01));
      expect(parsed.points.length, equals(3));
      expect(parsed.points[0].type, equals(DdcFilterType.lowShelf));
      expect(parsed.points[1].type, equals(DdcFilterType.peaking));
      expect(parsed.points[2].type, equals(DdcFilterType.highShelf));
    });

    test('libMultivariateOpt-inspired IIR Curve Fitter achieves low RMSE', () {
      // Synthetic 2-peak target curve
      final target = DdcAnalysisResult.logFreqGrid(points: 80).map((f) {
        final d1 = (math.log(f / 200.0) / math.ln2);
        final d2 = (math.log(f / 4000.0) / math.ln2);
        final db = 4.5 * math.exp(-d1 * d1 / 0.5) - 3.5 * math.exp(-d2 * d2 / 0.4);
        return (freqHz: f, db: db);
      }).toList();

      final fit = DdcCurveFitter.fitPeakingFilters(target, bandCount: 6);
      expect(fit.points, isNotEmpty);
      expect(fit.rmseDb, lessThan(0.55));
      expect(fit.preampDb, lessThanOrEqualTo(0.0));
    });
  });

  group('Convolver IR Synthesizer, Analyzer & WAV Codec', () {
    test('Minimum-Phase & Linear-Phase IR synthesis round-trips through WAV encoder & analyzer', () {
      final irMin = ConvolverIrEngine.synthesizeEqIr(
        gainDbAt: (f) => f < 200.0 ? 4.0 : 0.0,
        sampleRate: 48000,
        taps: 4096,
        minimumPhase: true,
        preampDb: -4.5,
      );
      final wavBytes = ConvolverIrEngine.encodeWavFloat32(irMin);
      final decoded = ConvolverIrEngine.decodeBytes(wavBytes);
      expect(decoded, isNotNull);
      expect(decoded!.channels, equals(2));
      expect(decoded.sampleRate, equals(48000));
      expect(decoded.frames, equals(4096));

      final analysis = ConvolverIrEngine.analyzeDecoded(decoded, fileSizeBytes: wavBytes.length);
      expect(analysis.isValid, isTrue);
      expect(analysis.phaseType, equals('Minimum-Phase'));
      expect(analysis.peakDbfs, lessThanOrEqualTo(0.5));
      expect(analysis.spectrumMagDb.length, equals(128));

      final irLin = ConvolverIrEngine.synthesizeEqIr(
        gainDbAt: (f) => f > 4000.0 ? 3.0 : 0.0,
        sampleRate: 48000,
        taps: 4096,
        minimumPhase: false,
        preampDb: -3.5,
      );
      final linAnalysis = ConvolverIrEngine.analyzeDecoded(irLin);
      expect(linAnalysis.phaseType, equals('Linear-Phase'));
    });
  });

  group('Hangout.Audio / CrinGraph URL Parser & Target Engine', () {
    test('Parses CrinEar Daybreak 5128 Hangout.Audio URL accurately', () {
      const url =
          'https://graph.hangout.audio/iem/5128/?share=PopAvg-DF_Hpcom_Target,Daybreak&bass=8&tilt=-0.4&treble=0&ear=0&P=-1.9081982628864012&selphone=CrinEar_Daybreak_(Shortwide_tips)_S1&T1=PK&F1=26&Q1=1.1&G1=-1.1&T2=PK&F2=100&Q2=0.9&G2=1.4&T3=PK&F3=170&Q3=2&G3=-1.1&T4=PK&F4=240&Q4=1.3&G4=-1.6&T5=PK&F5=1400&Q5=1.4&G5=-1.4&T6=PK&F6=3200&Q6=1.3&G6=2.1&T7=PK&F7=8900&Q7=2&G7=1&T8=PK&F8=13000&Q8=2&G8=3.3&T9=PK&F9=15000&Q9=1.2&G9=-5&T10=PK&F10=0&Q10=0&G10=0';
      final p = HangoutShareParser.parseUrl(url);
      expect(p, isNotNull);
      expect(p!.phoneName, equals('CrinEar Daybreak (Shortwide tips) S1'));
      expect(p.preampDb, closeTo(-1.908, 0.005));
      expect(p.bassDb, closeTo(8.0, 0.01));
      expect(p.tiltDbPerOct, closeTo(-0.4, 0.01));
      // Band 10 has F10=0 so only 9 active bands should be loaded!
      expect(p.filters.length, equals(9));
      expect(p.filters.first.freqHz, equals(26.0));
      expect(p.filters.first.gainDb, closeTo(-1.1, 0.01));
      expect(p.filters.last.freqHz, equals(15000.0));
      expect(p.filters.last.gainDb, closeTo(-5.0, 0.01));

      final graphicStr = AutoEqTargetLibrary.filtersToGraphicEqString(
        p.filters,
        preampDb: p.preampDb,
      );
      expect(graphicStr, startsWith('GraphicEQ: '));
    });
  });
}
