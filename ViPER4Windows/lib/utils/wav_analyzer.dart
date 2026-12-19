import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

class FFT {
  static void transform(Float32List re, Float32List im) {
    final int n = re.length;
    if (n <= 1) return;

    int j = 0;
    for (int i = 0; i < n; i++) {
      if (i < j) {
        final tempRe = re[i];
        re[i] = re[j];
        re[j] = tempRe;
        final tempIm = im[i];
        im[i] = im[j];
        im[j] = tempIm;
      }
      int m = n >> 1;
      while (m >= 1 && j >= m) {
        j -= m;
        m >>= 1;
      }
      j += m;
    }

    for (int len = 2; len <= n; len <<= 1) {
      final double angle = -2.0 * math.pi / len;
      final double wlenRe = math.cos(angle);
      final double wlenIm = math.sin(angle);
      for (int i = 0; i < n; i += len) {
        double wRe = 1.0;
        double wIm = 0.0;
        final int halfLen = len >> 1;
        for (int k = 0; k < halfLen; k++) {
          final int uIdx = i + k;
          final int vIdx = i + k + halfLen;
          final double tRe = re[vIdx] * wRe - im[vIdx] * wIm;
          final double tIm = re[vIdx] * wIm + im[vIdx] * wRe;
          re[vIdx] = re[uIdx] - tRe;
          im[vIdx] = im[uIdx] - tIm;
          re[uIdx] += tRe;
          im[uIdx] += tIm;

          final double nextWRe = wRe * wlenRe - wIm * wlenIm;
          wIm = wRe * wlenIm + wIm * wlenRe;
          wRe = nextWRe;
        }
      }
    }
  }
}

/// Pure-Dart WAV Target Curve analyzer matching ViPERDSP's `Visualizer.cpp`
/// (`4.0 / 4096` Hann coherent-gain normalization + RMS power averaging +
/// peak-preserving logarithmic band mapping across 20 Hz .. min(20 kHz, sr/2)).
///
/// Uses chunked `RandomAccessFile` reads (zero 2× RAM copy) and runs inside a
/// dedicated non-`async` `static` `Isolate.run` trampoline so large WAVs never
/// stall the 60 fps UI isolate.
class WavAnalyzer {
  static const int _fftSize = 4096;
  static const int _numBins = _fftSize ~/ 2 + 1;
  static const int _maxBlocks = 128;
  static const int _maxInputBytes = 256 * 1024 * 1024; // 256 MB cap

  /// Dedicated non-async static trampoline for Isolate.run (never inside an async
  /// or instance method to avoid Dart closure-context hoisting traps).
  static Future<List<double>?> _analyzeInIsolate(String filePath) =>
      Isolate.run(() => analyzeSync(filePath));

  static Future<List<double>?> analyze(String filePath) {
    return _analyzeInIsolate(filePath);
  }

  /// Decodes a signed 24-bit little-endian integer into `[-1.0, 1.0]`.
  /// Uses exact 2's-complement subtraction (`- 0x1000000`) safe on 64-bit Dart ints.
  static double decodeInt24Sample(Uint8List bytes, int offset) {
    int v = bytes[offset] | (bytes[offset + 1] << 8) | (bytes[offset + 2] << 16);
    if ((v & 0x800000) != 0) {
      v -= 0x1000000;
    }
    return v / 8388608.0;
  }

  static List<double>? analyzeSync(String filePath) {
    final file = File(filePath);
    if (!file.existsSync()) return null;

    RandomAccessFile? raf;
    try {
      final int fileLen = file.lengthSync();
      if (fileLen < 44 || fileLen > _maxInputBytes) return null;

      raf = file.openSync(mode: FileMode.read);
      final header12 = raf.readSync(12);
      if (header12.length < 12) return null;
      final riff = String.fromCharCodes(header12.sublist(0, 4));
      final wave = String.fromCharCodes(header12.sublist(8, 12));
      if (riff != 'RIFF' || wave != 'WAVE') return null;

      int formatCode = 0;
      int numChannels = 0;
      int sampleRate = 0;
      int bitsPerSample = 0;
      int dataOffset = -1;
      int dataChunkSize = 0;

      int cursor = 12;
      while (cursor + 8 <= fileLen) {
        raf.setPositionSync(cursor);
        final chunkHdr = raf.readSync(8);
        if (chunkHdr.length < 8) break;
        final chunkId = String.fromCharCodes(chunkHdr.sublist(0, 4));
        final chunkSize =
            ByteData.sublistView(chunkHdr, 4, 8).getUint32(0, Endian.little);
        final int bodyStart = cursor + 8;

        if (chunkId == 'fmt ' && chunkSize >= 16 && bodyStart + 16 <= fileLen) {
          final int readLen = math.min(chunkSize, 40);
          final fmtBytes = raf.readSync(readLen);
          if (fmtBytes.length >= 16) {
            final bd = ByteData.sublistView(fmtBytes);
            formatCode = bd.getUint16(0, Endian.little);
            numChannels = bd.getUint16(2, Endian.little);
            sampleRate = bd.getUint32(4, Endian.little);
            bitsPerSample = bd.getUint16(14, Endian.little);
            if (formatCode == 0xFFFE && fmtBytes.length >= 26) {
              formatCode = bd.getUint16(24, Endian.little);
            }
          }
        } else if (chunkId == 'data') {
          dataOffset = bodyStart;
          dataChunkSize = math.min(chunkSize, fileLen - bodyStart);
          break;
        }

        final int advance = 8 + chunkSize + (chunkSize.isOdd ? 1 : 0);
        if (advance <= 0) break;
        cursor += advance;
      }

      if (formatCode != 1 && formatCode != 3) return null;
      if (numChannels <= 0 ||
          numChannels > 32 ||
          sampleRate < 8000 ||
          (bitsPerSample != 16 && bitsPerSample != 24 && bitsPerSample != 32)) {
        return null;
      }
      if (dataOffset < 0 || dataChunkSize <= 0) return null;

      final int bytesPerSample = bitsPerSample ~/ 8;
      final int frameSize = numChannels * bytesPerSample;
      final int totalFrames = dataChunkSize ~/ frameSize;
      if (totalFrames < _fftSize) return null;

      final int blockByteSize = _fftSize * frameSize;
      final int numBlocks =
          math.min(_maxBlocks, math.max(1, totalFrames ~/ _fftSize));
      final double frameStep = numBlocks > 1
          ? (totalFrames - _fftSize) / (numBlocks - 1)
          : 0.0;

      final hann = Float32List(_fftSize);
      for (int i = 0; i < _fftSize; i++) {
        hann[i] = 0.5 * (1.0 - math.cos(2.0 * math.pi * i / (_fftSize - 1)));
      }

      final re = Float32List(_fftSize);
      final im = Float32List(_fftSize);
      final powerSum = Float64List(_numBins);
      final double invCh = 1.0 / numChannels;
      const double normFactor = 4.0 / _fftSize;
      int analyzed = 0;

      for (int b = 0; b < numBlocks; b++) {
        final int startFrame = (b * frameStep).floor();
        final int bytePos = dataOffset + startFrame * frameSize;
        if (bytePos + blockByteSize > dataOffset + dataChunkSize) break;
        raf.setPositionSync(bytePos);
        final blockBytes = raf.readSync(blockByteSize);
        if (blockBytes.length < blockByteSize) break;
        final bd = ByteData.sublistView(blockBytes);

        double mean = 0.0;
        for (int i = 0; i < _fftSize; i++) {
          double sumCh = 0.0;
          final int frameOff = i * frameSize;
          for (int c = 0; c < numChannels; c++) {
            final int sOff = frameOff + c * bytesPerSample;
            double s = 0.0;
            if (formatCode == 1) {
              if (bitsPerSample == 16) {
                s = bd.getInt16(sOff, Endian.little) / 32768.0;
              } else if (bitsPerSample == 24) {
                s = decodeInt24Sample(blockBytes, sOff);
              } else if (bitsPerSample == 32) {
                s = bd.getInt32(sOff, Endian.little) / 2147483648.0;
              }
            } else {
              final rawF = bd.getFloat32(sOff, Endian.little);
              s = rawF.isFinite ? rawF : 0.0;
            }
            sumCh += s;
          }
          final mono = sumCh * invCh;
          re[i] = mono;
          mean += mono;
        }
        mean /= _fftSize;

        for (int i = 0; i < _fftSize; i++) {
          re[i] = (re[i] - mean) * hann[i];
          im[i] = 0.0;
        }

        FFT.transform(re, im);

        for (int k = 0; k < _numBins; k++) {
          final double r = re[k];
          final double imVal = k < _fftSize ~/ 2 ? im[k] : 0.0;
          final double mag = math.sqrt(r * r + imVal * imVal) * normFactor;
          powerSum[k] += mag * mag;
        }
        analyzed++;
      }

      if (analyzed == 0) return null;

      final rmsMag = Float64List(_numBins);
      for (int k = 0; k < _numBins; k++) {
        rmsMag[k] = math.sqrt(powerSum[k] / analyzed);
      }

      // Exact match to Visualizer::mapMagnitudesToBands (Visualizer.cpp:135-180)
      const double fMin = 20.0;
      double fMax = math.min(20000.0, sampleRate * 0.5);
      if (fMax <= fMin) fMax = fMin + 1.0;
      final double logRatio = fMax / fMin;
      final double binWidth = sampleRate / _fftSize;

      final targetBands = List<double>.filled(128, 0.0);
      for (int i = 0; i < 128; i++) {
        final double r1 = i / 128.0;
        final double r2 = (i + 1) / 128.0;
        final double f1 = fMin * math.pow(logRatio, r1).toDouble();
        final double f2 = fMin * math.pow(logRatio, r2).toDouble();
        final double fWidth = f2 - f1;
        double val = 0.0;

        if (fWidth < binWidth) {
          final double fCenter = math.sqrt(f1 * f2);
          final double binIdx = fCenter * _fftSize / sampleRate;
          final int idxLo = binIdx.floor().clamp(0, _numBins - 1);
          final int idxHi = (idxLo + 1).clamp(0, _numBins - 1);
          final double frac = binIdx - binIdx.floor();
          val = rmsMag[idxLo] * (1.0 - frac) + rmsMag[idxHi] * frac;
        } else {
          final int binStart = (f1 * _fftSize / sampleRate).floor().clamp(0, _numBins - 1);
          final int binEnd = (f2 * _fftSize / sampleRate).ceil().clamp(binStart + 1, _numBins);
          double maxMag = 0.0;
          for (int k = binStart; k < binEnd; k++) {
            if (rmsMag[k] > maxMag) maxMag = rmsMag[k];
          }
          val = maxMag;
        }
        targetBands[i] = val.clamp(0.0, 4.0);
      }

      return targetBands;
    } catch (_) {
      return null;
    } finally {
      try {
        raf?.closeSync();
      } catch (_) {}
    }
  }
}
