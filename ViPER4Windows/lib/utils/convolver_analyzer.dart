import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

/// Complete Convolver `.wav` / `.irs` Audio Analyzer, Real-Cepstrum Minimum-Phase
/// & Linear-Phase FIR Synthesizer, IR Editor (Trim / Normalize / Fade / Delay /
/// Stereo Width / Invert / Reverse / MPS), and IEEE Float32 WAV Encoder.
///
/// Serves both:
/// - Inline Convolver file acoustic analysis inside DynamicsPage
/// - Full in-app Convolver IR Studio (build & edit custom IRs!)

class ConvolverAnalysisResult {
  final String fileName;
  final int fileSizeBytes;
  final String formatLabel; // e.g. "WAV IEEE Float 32-bit", "WAV PCM 24-bit", "Raw IRS Float32"
  final int sampleRate;
  final int channels;
  final int bitDepth;
  final int frames;
  final double durationMs;
  final double peakDbfs;
  final double peakTimeMs;
  final double rmsDbfs;
  final double crestFactorDb;
  final double dcOffsetDb;
  final double integratedGainDb;
  final double estimatedRt60Ms;
  final String phaseType; // Minimum-Phase | Linear-Phase | Mixed-Phase
  final List<double> waveformPeaks; // 180 normalized buckets
  final List<double> spectrumFreqsHz; // 128 log-spaced freqs 20..20k
  final List<double> spectrumMagDb; // 128 magnitude points (dB)
  final String? error;

  const ConvolverAnalysisResult({
    required this.fileName,
    required this.fileSizeBytes,
    required this.formatLabel,
    required this.sampleRate,
    required this.channels,
    required this.bitDepth,
    required this.frames,
    required this.durationMs,
    required this.peakDbfs,
    required this.peakTimeMs,
    required this.rmsDbfs,
    required this.crestFactorDb,
    required this.dcOffsetDb,
    required this.integratedGainDb,
    required this.estimatedRt60Ms,
    required this.phaseType,
    required this.waveformPeaks,
    required this.spectrumFreqsHz,
    required this.spectrumMagDb,
    this.error,
  });

  bool get isValid => error == null && frames > 0;

  String get channelLabel => switch (channels) {
        1 => '1ch Mono',
        2 => '2ch Stereo',
        4 => '4ch True Stereo',
        _ => '${channels}ch',
      };
}

class DecodedIrData {
  final Float32List samples; // interleaved
  final int channels;
  final int sampleRate;
  final int bitDepth;
  final String formatLabel;

  const DecodedIrData({
    required this.samples,
    required this.channels,
    required this.sampleRate,
    required this.bitDepth,
    required this.formatLabel,
  });

  int get frames => channels > 0 ? samples.length ~/ channels : 0;
}

class ConvolverIrEngine {
  static DecodedIrData? decodeBytes(
    Uint8List data, {
    int fallbackSampleRate = 48000,
  }) {
    if (data.length < 16) return null;
    final bd = ByteData.sublistView(data);
    final isRiff =
        data[0] == 0x52 && data[1] == 0x49 && data[2] == 0x46 && data[3] == 0x46;
    final isRf64 =
        data[0] == 0x52 && data[1] == 0x46 && data[2] == 0x36 && data[3] == 0x34;

    if (isRiff || isRf64) {
      int audioFormat = 1;
      int channels = 2;
      int sampleRate = fallbackSampleRate;
      int bitDepth = 16;
      int pos = 12;
      while (pos + 8 <= data.length) {
        final id = String.fromCharCodes(data.sublist(pos, pos + 4));
        final chunkSize = bd.getUint32(pos + 4, Endian.little);
        if (id == 'fmt ' && pos + 8 + 16 <= data.length) {
          audioFormat = bd.getUint16(pos + 8, Endian.little);
          channels = bd.getInt16(pos + 10, Endian.little);
          sampleRate = bd.getUint32(pos + 12, Endian.little);
          bitDepth = bd.getInt16(pos + 22, Endian.little);
          if (audioFormat == 0xFFFE &&
              chunkSize >= 40 &&
              pos + 8 + 26 <= data.length) {
            audioFormat = bd.getUint16(pos + 8 + 24, Endian.little);
          }
        } else if (id == 'data') {
          if (channels < 1 || channels > 4) return null;
          if (bitDepth != 16 && bitDepth != 24 && bitDepth != 32) return null;
          final dataStart = pos + 8;
          final avail = data.length - dataStart;
          final eff = math.min(chunkSize, avail);
          final bps = bitDepth ~/ 8;
          final count = eff ~/ bps;
          final out = Float32List(count);
          int off = dataStart;
          if (bitDepth == 16) {
            for (int i = 0; i < count && off + 2 <= data.length; i++, off += 2) {
              out[i] = bd.getInt16(off, Endian.little) / 32768.0;
            }
          } else if (bitDepth == 24) {
            for (int i = 0; i < count && off + 3 <= data.length; i++, off += 3) {
              int v = data[off] | (data[off + 1] << 8) | (data[off + 2] << 16);
              if ((v & 0x800000) != 0) v |= 0xFF000000;
              out[i] = v.toSigned(32) / 8388608.0;
            }
          } else {
            final isFlt = audioFormat == 3;
            for (int i = 0; i < count && off + 4 <= data.length; i++, off += 4) {
              final v = isFlt
                  ? bd.getFloat32(off, Endian.little)
                  : bd.getInt32(off, Endian.little) / 2147483648.0;
              out[i] = v.isFinite ? v : 0.0;
            }
          }
          final fmtName = audioFormat == 3
              ? 'WAV IEEE Float $bitDepth-bit'
              : 'WAV PCM $bitDepth-bit';
          return DecodedIrData(
            samples: out,
            channels: channels,
            sampleRate: sampleRate > 0 ? sampleRate : fallbackSampleRate,
            bitDepth: bitDepth,
            formatLabel: fmtName,
          );
        }
        pos += 8 + chunkSize;
        if (chunkSize.isOdd) pos++;
      }
      return null;
    }

    // Raw float32 .irs fallback
    if (data.length % 4 == 0 && data.length >= 64) {
      final n = data.length ~/ 4;
      final out = Float32List(n);
      double pk = 0.0;
      for (int i = 0; i < n; i++) {
        final v = bd.getFloat32(i * 4, Endian.little);
        if (!v.isFinite || v.abs() > 16.0) return null;
        if (v.abs() > pk) pk = v.abs();
        out[i] = v;
      }
      if (pk < 1e-6) return null;
      final ch = (data.length % 8 == 0) ? 2 : 1;
      return DecodedIrData(
        samples: out,
        channels: ch,
        sampleRate: fallbackSampleRate,
        bitDepth: 32,
        formatLabel: 'Raw IRS Float32',
      );
    }
    return null;
  }

  static const int _maxAnalysisFileBytes = 64 * 1024 * 1024;

  // Non-async static isolate trampolines guarantee zero closure context capture!
  static Future<DecodedIrData?> _runDecodeFileIsolate(
    String filePath,
    int fallbackSampleRate,
  ) {
    return Isolate.run(() {
      final f = File(filePath);
      final len = f.lengthSync();
      if (len <= 0 || len > _maxAnalysisFileBytes) return null;
      final bytes = f.readAsBytesSync();
      return decodeBytes(bytes, fallbackSampleRate: fallbackSampleRate);
    });
  }

  static Future<ConvolverAnalysisResult> _runAnalyzeFileIsolate(
    String filePath,
    String name,
    int fallbackSampleRate,
  ) {
    return Isolate.run(() {
      final f = File(filePath);
      final len = f.lengthSync();
      if (len <= 0) return _err(name, 0, 'Empty IR file');
      if (len > _maxAnalysisFileBytes) {
        return _err(name, len, 'IR exceeds 64 MB analysis limit');
      }
      final bytes = f.readAsBytesSync();
      final decoded = decodeBytes(bytes, fallbackSampleRate: fallbackSampleRate);
      if (decoded == null || decoded.frames == 0) {
        return _err(name, bytes.length, 'Unsupported or corrupt WAV/IRS format');
      }
      return analyzeDecoded(decoded, fileName: name, fileSizeBytes: bytes.length);
    });
  }

  static Future<DecodedIrData?> decodeFileAsync(
    String filePath, {
    int fallbackSampleRate = 48000,
  }) async {
    if (filePath.isEmpty) return null;
    try {
      final file = File(filePath);
      if (!await file.exists()) return null;
      return await _runDecodeFileIsolate(filePath, fallbackSampleRate);
    } catch (_) {
      return null;
    }
  }

  static Future<ConvolverAnalysisResult> analyzeFile(
    String filePath, {
    int fallbackSampleRate = 48000,
  }) async {
    final name = filePath.split(RegExp(r'[/\\]')).last;
    if (filePath.isEmpty) return _err(name, 0, 'Empty path');
    try {
      final file = File(filePath);
      if (!await file.exists()) {
        return _err(name, 0, 'File not found');
      }
      return await _runAnalyzeFileIsolate(filePath, name, fallbackSampleRate);
    } catch (e) {
      return _err(name, 0, 'Analysis failed: $e');
    }
  }

  static ConvolverAnalysisResult analyzeDecoded(
    DecodedIrData ir, {
    String fileName = 'Custom IR',
    int fileSizeBytes = 0,
  }) {
    final frames = ir.frames;
    final ch = ir.channels;
    final sr = ir.sampleRate > 0 ? ir.sampleRate : 48000;
    final samples = ir.samples;

    double peak = 0.0;
    int peakFrame = 0;
    double sumSq = 0.0;
    double sumVal = 0.0;
    double preEnergy = 0.0;
    double totalEnergy = 0.0;

    // Pass 1: peak, RMS, DC, energy
    for (int f = 0; f < frames; f++) {
      double framePeak = 0.0;
      double frameSq = 0.0;
      for (int c = 0; c < ch; c++) {
        final s = samples[f * ch + c];
        final a = s.abs();
        if (a > framePeak) framePeak = a;
        frameSq += s * s;
        sumVal += s;
      }
      if (framePeak > peak) {
        peak = framePeak;
        peakFrame = f;
      }
      sumSq += frameSq;
    }

    final nTotal = math.max(1, frames * ch);
    final rms = math.sqrt(sumSq / nTotal);
    final dc = (sumVal / nTotal).abs();
    final peakDb = peak > 1e-12 ? 20.0 * math.log(peak) / math.ln10 : -120.0;
    final rmsDb = rms > 1e-12 ? 20.0 * math.log(rms) / math.ln10 : -120.0;
    final crestDb = (peakDb - rmsDb).clamp(0.0, 120.0);
    final dcDb = dc > 1e-12 ? 20.0 * math.log(dc) / math.ln10 : -120.0;
    // Convolution broadband power gain (sum of squares of channel 0)
    double ch0Energy = 0.0;
    double postEnergy = 0.0;
    for (int f = 0; f < frames; f++) {
      final s = samples[f * ch];
      final sq = s * s;
      ch0Energy += sq;
      if (f < peakFrame) {
        preEnergy += sq;
      } else if (f > peakFrame) {
        postEnergy += sq;
      }
    }
    totalEnergy = math.max(1e-18, ch0Energy);
    final gainDb = 10.0 * math.log(totalEnergy) / math.ln10;

    // Phase type heuristic: compare peak location & pre/post symmetry around peak
    final peakFrac = peakFrame / math.max(1, frames);
    final preRatio = preEnergy / totalEnergy;
    final sideEnergy = preEnergy + postEnergy;
    final symDiff = sideEnergy > 1e-15
        ? ((preEnergy - postEnergy).abs() / sideEnergy)
        : 0.0;
    String phaseType;
    if (peakFrac < 0.08 && preRatio < 0.06) {
      phaseType = 'Minimum-Phase';
    } else if ((peakFrac - 0.5).abs() < 0.08 && symDiff < 0.25) {
      phaseType = 'Linear-Phase';
    } else {
      phaseType = 'Mixed-Phase';
    }

    // Schroeder backward integration RT60 estimate (T20: -5 dB to -25 dB * 3)
    double rt60Ms = 0.0;
    if (frames >= 64) {
      final schroeder = Float64List(frames);
      double acc = 0.0;
      for (int f = frames - 1; f >= 0; f--) {
        double e = 0.0;
        for (int c = 0; c < ch; c++) {
          final s = samples[f * ch + c];
          e += s * s;
        }
        acc += e;
        schroeder[f] = acc;
      }
      final e0 = math.max(1e-24, schroeder[0]);
      int idx5 = -1;
      int idx25 = -1;
      for (int f = peakFrame; f < frames; f++) {
        final db = 10.0 * math.log(math.max(1e-24, schroeder[f]) / e0) / math.ln10;
        if (idx5 < 0 && db <= -5.0) idx5 = f;
        if (idx5 >= 0 && db <= -25.0) {
          idx25 = f;
          break;
        }
      }
      if (idx5 >= 0 && idx25 > idx5) {
        rt60Ms = ((idx25 - idx5) * 3.0) * 1000.0 / sr;
      } else {
        rt60Ms = frames * 1000.0 / sr;
      }
    }

    // Waveform preview (180 buckets)
    const int buckets = 180;
    final int outCount = math.min(buckets, frames);
    final wavePeaks = List<double>.filled(outCount, 0.0);
    double wMax = 0.0;
    for (int i = 0; i < outCount; i++) {
      final s0 = (i * frames) ~/ outCount;
      final s1 = math.max(s0 + 1, ((i + 1) * frames) ~/ outCount);
      final stride = math.max(1, (s1 - s0) ~/ 32);
      double m = 0.0;
      for (int f = s0; f < s1; f += stride) {
        final a = samples[f * ch].abs();
        if (a > m) m = a;
      }
      wavePeaks[i] = m;
      if (m > wMax) wMax = m;
    }
    if (wMax > 1e-9) {
      for (int i = 0; i < wavePeaks.length; i++) {
        wavePeaks[i] = (wavePeaks[i] / wMax).clamp(0.0, 1.0);
      }
    }

    // FFT Frequency Response (up to 16384 pts on channel 0)
    int fftN = 2048;
    while (fftN < frames && fftN < 16384) {
      fftN <<= 1;
    }
    final re = Float64List(fftN);
    final im = Float64List(fftN);
    final copyN = math.min(frames, fftN);
    for (int i = 0; i < copyN; i++) {
      re[i] = samples[i * ch];
    }
    fftInPlace(re, im, inverse: false);

    const int nSpec = 128;
    final double fMax = math.min(20000.0, sr * 0.49);
    final freqs = List<double>.generate(
      nSpec,
      (i) => 20.0 * math.pow(fMax / 20.0, i / (nSpec - 1)).toDouble(),
    );
    final magsDb = List<double>.filled(nSpec, 0.0);
    final halfN = fftN ~/ 2;
    for (int i = 0; i < nSpec; i++) {
      final f0 = i == 0 ? freqs[0] : math.sqrt(freqs[i - 1] * freqs[i]);
      final f1 = i == nSpec - 1 ? freqs.last : math.sqrt(freqs[i] * freqs[i + 1]);
      int b0 = (f0 * fftN / sr).floor().clamp(1, halfN - 1);
      int b1 = (f1 * fftN / sr).ceil().clamp(b0 + 1, halfN);
      double sumP = 0.0;
      for (int b = b0; b < b1; b++) {
        sumP += re[b] * re[b] + im[b] * im[b];
      }
      final avgMag = math.sqrt(sumP / math.max(1, b1 - b0));
      magsDb[i] = (20.0 * math.log(math.max(1e-9, avgMag)) / math.ln10).clamp(-48.0, 36.0);
    }

    return ConvolverAnalysisResult(
      fileName: fileName,
      fileSizeBytes: fileSizeBytes,
      formatLabel: ir.formatLabel,
      sampleRate: sr,
      channels: ch,
      bitDepth: ir.bitDepth,
      frames: frames,
      durationMs: frames * 1000.0 / sr,
      peakDbfs: peakDb,
      peakTimeMs: peakFrame * 1000.0 / sr,
      rmsDbfs: rmsDb,
      crestFactorDb: crestDb,
      dcOffsetDb: dcDb,
      integratedGainDb: gainDb,
      estimatedRt60Ms: rt60Ms,
      phaseType: phaseType,
      waveformPeaks: wavePeaks,
      spectrumFreqsHz: freqs,
      spectrumMagDb: magsDb,
    );
  }

  static ConvolverAnalysisResult _err(String name, int bytes, String msg) =>
      ConvolverAnalysisResult(
        fileName: name,
        fileSizeBytes: bytes,
        formatLabel: 'Unknown',
        sampleRate: 0,
        channels: 0,
        bitDepth: 0,
        frames: 0,
        durationMs: 0,
        peakDbfs: -120,
        peakTimeMs: 0,
        rmsDbfs: -120,
        crestFactorDb: 0,
        dcOffsetDb: -120,
        integratedGainDb: 0,
        estimatedRt60Ms: 0,
        phaseType: 'Unknown',
        waveformPeaks: const [],
        spectrumFreqsHz: const [],
        spectrumMagDb: const [],
        error: msg,
      );

  /// Iterative Radix-2 Cooley-Tukey FFT / IFFT (power-of-2 length).
  static void fftInPlace(
    Float64List re,
    Float64List im, {
    required bool inverse,
  }) {
    final n = re.length;
    if (n <= 1) return;

    // Bit-reversal permutation
    int j = 0;
    for (int i = 1; i < n; i++) {
      int bit = n >> 1;
      for (; (j & bit) != 0; bit >>= 1) {
        j ^= bit;
      }
      j ^= bit;
      if (i < j) {
        final tr = re[i];
        re[i] = re[j];
        re[j] = tr;
        final ti = im[i];
        im[i] = im[j];
        im[j] = ti;
      }
    }

    final double sign = inverse ? 1.0 : -1.0;
    for (int len = 2; len <= n; len <<= 1) {
      final half = len >> 1;
      final ang = sign * 2.0 * math.pi / len;
      final wStepRe = math.cos(ang);
      final wStepIm = math.sin(ang);
      for (int i = 0; i < n; i += len) {
        double wRe = 1.0;
        double wIm = 0.0;
        for (int k = 0; k < half; k++) {
          final uRe = re[i + k];
          final uIm = im[i + k];
          final vRe = re[i + k + half] * wRe - im[i + k + half] * wIm;
          final vIm = re[i + k + half] * wIm + im[i + k + half] * wRe;
          re[i + k] = uRe + vRe;
          im[i + k] = uIm + vIm;
          re[i + k + half] = uRe - vRe;
          im[i + k + half] = uIm - vIm;
          final nextRe = wRe * wStepRe - wIm * wStepIm;
          wIm = wRe * wStepIm + wIm * wStepRe;
          wRe = nextRe;
        }
      }
    }

    if (inverse) {
      final invN = 1.0 / n;
      for (int i = 0; i < n; i++) {
        re[i] *= invN;
        im[i] *= invN;
      }
    }
  }

  /// Synthesizes a precision **Minimum-Phase** (via Real Cepstrum / Hilbert
  /// Transform) or **Linear-Phase** (windowed zero-phase IFFT) stereo FIR
  /// Impulse Response from any arbitrary magnitude response function `gainDbAt(freqHz)`!
  static DecodedIrData synthesizeEqIr({
    required double Function(double freqHz) gainDbAt,
    int sampleRate = 48000,
    int taps = 8192,
    bool minimumPhase = true,
    double preampDb = 0.0,
    bool stereo = true,
  }) {
    // Ensure power-of-2 FFT size >= taps
    int fftN = 2048;
    while (fftN < taps) {
      fftN <<= 1;
    }
    if (minimumPhase && fftN < taps * 2) {
      fftN <<= 1; // 2x oversampled cepstrum prevents time-aliasing
    }
    final half = fftN ~/ 2;
    final re = Float64List(fftN);
    final im = Float64List(fftN);

    final magLin = Float64List(half + 1);
    for (int k = 0; k <= half; k++) {
      final f = math.max(10.0, k * sampleRate / fftN);
      final gDb = (gainDbAt(f) + preampDb).clamp(-48.0, 30.0);
      magLin[k] = math.pow(10.0, gDb / 20.0).toDouble();
    }

    final mono = Float32List(taps);

    if (minimumPhase) {
      // Exact Real-Cepstrum Minimum-Phase Reconstruction:
      // log|H(k)| -> IFFT -> real cepstrum c[n]
      for (int k = 0; k <= half; k++) {
        final lg = math.log(math.max(1e-7, magLin[k]));
        re[k] = lg;
        if (k > 0 && k < half) re[fftN - k] = lg;
      }
      fftInPlace(re, im, inverse: true);

      // Causal fold: c[0] stays, 1..N/2-1 doubled, N/2 stays, >N/2 zeroed
      im.fillRange(0, fftN, 0.0);
      for (int n = 1; n < half; n++) {
        re[n] *= 2.0;
      }
      for (int n = half + 1; n < fftN; n++) {
        re[n] = 0.0;
      }

      // FFT -> complex exp(re + j*im) -> IFFT -> causal minimum-phase IR!
      fftInPlace(re, im, inverse: false);
      for (int k = 0; k < fftN; k++) {
        final mag = math.exp(re[k]);
        final ph = im[k];
        re[k] = mag * math.cos(ph);
        im[k] = mag * math.sin(ph);
      }
      fftInPlace(re, im, inverse: true);

      // Apply gentle right-half Hann tail taper on final 10% so IR decays smoothly to 0
      final taperStart = (taps * 0.90).floor();
      final taperLen = math.max(1, taps - taperStart);
      for (int i = 0; i < taps; i++) {
        double w = 1.0;
        if (i >= taperStart) {
          final t = (i - taperStart) / taperLen;
          w = 0.5 * (1.0 + math.cos(math.pi * t));
        }
        mono[i] = (re[i] * w).toDouble();
      }
    } else {
      // Linear-Phase: zero-phase symmetric spectrum -> IFFT -> circular shift by taps/2 + Blackman window
      for (int k = 0; k <= half; k++) {
        re[k] = magLin[k];
        if (k > 0 && k < half) re[fftN - k] = magLin[k];
      }
      fftInPlace(re, im, inverse: true);

      final center = taps ~/ 2;
      for (int i = 0; i < taps; i++) {
        final srcIdx = (i - center) % fftN;
        final wrapped = srcIdx < 0 ? srcIdx + fftN : srcIdx;
        // 3-term Blackman window for -58 dB sidelobe suppression
        final x = 2.0 * math.pi * i / (taps - 1);
        final w = 0.42 - 0.5 * math.cos(x) + 0.08 * math.cos(2.0 * x);
        mono[i] = (re[wrapped] * w).toDouble();
      }
    }

    if (!stereo) {
      return DecodedIrData(
        samples: mono,
        channels: 1,
        sampleRate: sampleRate,
        bitDepth: 32,
        formatLabel: 'WAV IEEE Float 32-bit (${minimumPhase ? "Min-Phase" : "Lin-Phase"})',
      );
    }

    final stereoSamples = Float32List(taps * 2);
    for (int i = 0; i < taps; i++) {
      stereoSamples[i * 2] = mono[i];
      stereoSamples[i * 2 + 1] = mono[i];
    }
    return DecodedIrData(
      samples: stereoSamples,
      channels: 2,
      sampleRate: sampleRate,
      bitDepth: 32,
      formatLabel: 'WAV IEEE Float 32-bit (${minimumPhase ? "Min-Phase" : "Lin-Phase"})',
    );
  }

  /// Processes an existing IR (Trim silence by custom start/end dB, Normalize,
  /// Fade In/Out ms, Stereo Width, Polarity Invert, Reverse, Convert to Minimum-Phase).
  static DecodedIrData processIr(
    DecodedIrData src, {
    bool trimSilence = false,
    double startCutDb = -80.0,
    double endCutDb = -100.0,
    bool normalizePeak = false,
    double targetPeakDb = -0.5,
    double fadeInMs = 0.0,
    double fadeOutMs = 0.0,
    double stereoWidthPct = 100.0,
    bool invertPolarity = false,
    bool reverse = false,
    bool convertToMinPhase = false,
  }) {
    final ch = src.channels;
    final sr = src.sampleRate > 0 ? src.sampleRate : 48000;
    var samples = Float32List.fromList(src.samples);
    int frames = samples.length ~/ ch;

    if (trimSilence && frames > 32) {
      final startThr = math.pow(10.0, startCutDb / 20.0).toDouble();
      final endThr = math.pow(10.0, endCutDb / 20.0).toDouble();
      int s = 0;
      while (s < frames - 16) {
        double p = 0.0;
        for (int c = 0; c < ch; c++) {
          final a = samples[s * ch + c].abs();
          if (a > p) p = a;
        }
        if (p >= startThr) break;
        s++;
      }
      int e = frames - 1;
      while (e > s + 16) {
        double p = 0.0;
        for (int c = 0; c < ch; c++) {
          final a = samples[e * ch + c].abs();
          if (a > p) p = a;
        }
        if (p >= endThr) break;
        e--;
      }
      final newFrames = e - s + 1;
      final trimmed = Float32List(newFrames * ch);
      trimmed.setRange(0, trimmed.length, samples, s * ch);
      samples = trimmed;
      frames = newFrames;
    }

    if (convertToMinPhase && frames >= 16) {
      int fftN = 256;
      while (fftN < frames * 2 && fftN < 65536) {
        fftN <<= 1;
      }
      final half = fftN ~/ 2;
      for (int c = 0; c < ch; c++) {
        final re = Float64List(fftN);
        final im = Float64List(fftN);
        final copyN = math.min(frames, fftN);
        for (int f = 0; f < copyN; f++) {
          re[f] = samples[f * ch + c];
        }
        fftInPlace(re, im, inverse: false);
        for (int k = 0; k < fftN; k++) {
          final mag = math.sqrt(re[k] * re[k] + im[k] * im[k]);
          re[k] = math.log(math.max(1e-7, mag));
          im[k] = 0.0;
        }
        fftInPlace(re, im, inverse: true);
        im.fillRange(0, fftN, 0.0);
        for (int n = 1; n < half; n++) {
          re[n] *= 2.0;
        }
        for (int n = half + 1; n < fftN; n++) {
          re[n] = 0.0;
        }
        fftInPlace(re, im, inverse: false);
        for (int k = 0; k < fftN; k++) {
          final mag = math.exp(re[k]);
          final ph = im[k];
          re[k] = mag * math.cos(ph);
          im[k] = mag * math.sin(ph);
        }
        fftInPlace(re, im, inverse: true);
        for (int f = 0; f < copyN; f++) {
          samples[f * ch + c] = re[f].isFinite ? re[f] : 0.0;
        }
      }
    }

    if (ch == 2 && (stereoWidthPct - 100.0).abs() > 0.5) {
      final w = (stereoWidthPct / 100.0).clamp(0.0, 2.5);
      for (int f = 0; f < frames; f++) {
        final l = samples[f * 2];
        final r = samples[f * 2 + 1];
        final mid = (l + r) * 0.5;
        final side = (l - r) * 0.5 * w;
        samples[f * 2] = mid + side;
        samples[f * 2 + 1] = mid - side;
      }
    }

    if (reverse && frames > 1) {
      for (int f = 0; f < frames ~/ 2; f++) {
        final opp = frames - 1 - f;
        for (int c = 0; c < ch; c++) {
          final tmp = samples[f * ch + c];
          samples[f * ch + c] = samples[opp * ch + c];
          samples[opp * ch + c] = tmp;
        }
      }
    }

    if (fadeInMs > 0.0) {
      final fadeFrames = math.min(frames, (fadeInMs * sr / 1000.0).round());
      for (int f = 0; f < fadeFrames; f++) {
        final g = f / math.max(1, fadeFrames);
        for (int c = 0; c < ch; c++) {
          samples[f * ch + c] *= g;
        }
      }
    }

    if (fadeOutMs > 0.0) {
      final fadeFrames = math.min(frames, (fadeOutMs * sr / 1000.0).round());
      final start = frames - fadeFrames;
      for (int f = 0; f < fadeFrames; f++) {
        final g = 1.0 - (f / math.max(1, fadeFrames));
        for (int c = 0; c < ch; c++) {
          samples[(start + f) * ch + c] *= g;
        }
      }
    }

    if (invertPolarity) {
      for (int i = 0; i < samples.length; i++) {
        samples[i] = -samples[i];
      }
    }

    if (normalizePeak) {
      double maxAbs = 0.0;
      for (int i = 0; i < samples.length; i++) {
        final a = samples[i].abs();
        if (a > maxAbs) maxAbs = a;
      }
      if (maxAbs > 1e-8) {
        final targetLin = math.pow(10.0, targetPeakDb / 20.0).toDouble();
        final scale = targetLin / maxAbs;
        for (int i = 0; i < samples.length; i++) {
          samples[i] *= scale;
        }
      }
    }

    return DecodedIrData(
      samples: samples,
      channels: ch,
      sampleRate: sr,
      bitDepth: 32,
      formatLabel: 'WAV IEEE Float 32-bit (Processed)',
    );
  }

  /// Encodes interleaved float32 samples into a standard RIFF IEEE-Float32 `.wav` file!
  static Uint8List encodeWavFloat32(DecodedIrData ir) {
    final dataBytes = ir.samples.length * 4;
    final totalBytes = 44 + dataBytes;
    final out = Uint8List(totalBytes);
    final bd = ByteData.sublistView(out);

    void writeAscii(int off, String s) {
      for (int i = 0; i < s.length; i++) {
        out[off + i] = s.codeUnitAt(i);
      }
    }

    writeAscii(0, 'RIFF');
    bd.setUint32(4, totalBytes - 8, Endian.little);
    writeAscii(8, 'WAVE');
    writeAscii(12, 'fmt ');
    bd.setUint32(16, 16, Endian.little); // PCM/Float fmt chunk size
    bd.setUint16(20, 3, Endian.little); // 3 = WAVE_FORMAT_IEEE_FLOAT
    bd.setUint16(22, ir.channels, Endian.little);
    bd.setUint32(24, ir.sampleRate, Endian.little);
    bd.setUint32(28, ir.sampleRate * ir.channels * 4, Endian.little); // byteRate
    bd.setUint16(32, ir.channels * 4, Endian.little); // blockAlign
    bd.setUint16(34, 32, Endian.little); // bitsPerSample
    writeAscii(36, 'data');
    bd.setUint32(40, dataBytes, Endian.little);

    for (int i = 0; i < ir.samples.length; i++) {
      final v = ir.samples[i];
      bd.setFloat32(44 + i * 4, v.isFinite ? v : 0.0, Endian.little);
    }
    return out;
  }

  /// Encodes interleaved float32 samples into a standard RIFF 16-bit signed PCM `.wav` file
  /// (matching `autoeq.app` Convolution Eq 16-bit export for hardware/mobile convolvers).
  static Uint8List encodeWavPcm16(DecodedIrData ir) {
    final dataBytes = ir.samples.length * 2;
    final totalBytes = 44 + dataBytes;
    final out = Uint8List(totalBytes);
    final bd = ByteData.sublistView(out);

    void writeAscii(int off, String s) {
      for (int i = 0; i < s.length; i++) {
        out[off + i] = s.codeUnitAt(i);
      }
    }

    writeAscii(0, 'RIFF');
    bd.setUint32(4, totalBytes - 8, Endian.little);
    writeAscii(8, 'WAVE');
    writeAscii(12, 'fmt ');
    bd.setUint32(16, 16, Endian.little);
    bd.setUint16(20, 1, Endian.little); // 1 = WAVE_FORMAT_PCM
    bd.setUint16(22, ir.channels, Endian.little);
    bd.setUint32(24, ir.sampleRate, Endian.little);
    bd.setUint32(28, ir.sampleRate * ir.channels * 2, Endian.little); // byteRate
    bd.setUint16(32, ir.channels * 2, Endian.little); // blockAlign
    bd.setUint16(34, 16, Endian.little); // bitsPerSample
    writeAscii(36, 'data');
    bd.setUint32(40, dataBytes, Endian.little);

    for (int i = 0; i < ir.samples.length; i++) {
      final v = ir.samples[i];
      final safe = v.isFinite ? v.clamp(-1.0, 1.0) : 0.0;
      final pcm = (safe * 32767.0).round().clamp(-32768, 32767);
      bd.setInt16(44 + i * 2, pcm, Endian.little);
    }
    return out;
  }
}
