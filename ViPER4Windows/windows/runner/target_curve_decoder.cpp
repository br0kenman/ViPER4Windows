#include "target_curve_decoder.h"

#include <windows.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cwctype>
#include <memory>
#include <vector>

#ifdef _MSC_VER
#pragma warning(push, 0)
#endif
#define DR_WAV_IMPLEMENTATION
#include "dr_wav.h"
#define DR_FLAC_IMPLEMENTATION
#include "dr_flac.h"
#define DR_MP3_IMPLEMENTATION
#include "dr_mp3.h"
#ifdef _MSC_VER
#pragma warning(pop)
#endif

namespace {

constexpr int kFftSize = 4096;
constexpr int kNumBins = kFftSize / 2 + 1;
constexpr int kNumBands = 128;
constexpr int kMaxAnalyzedBlocks = 128;
constexpr uint64_t kMaxInputBytes = 256ULL * 1024ULL * 1024ULL;  // 256 MB cap
constexpr double kPi = 3.14159265358979323846;

void Radix2Fft(std::vector<double>& re, std::vector<double>& im) {
  const size_t n = re.size();
  if (n <= 1) return;

  size_t j = 0;
  for (size_t i = 0; i < n; ++i) {
    if (i < j) {
      std::swap(re[i], re[j]);
      std::swap(im[i], im[j]);
    }
    size_t m = n >> 1;
    while (m >= 1 && j >= m) {
      j -= m;
      m >>= 1;
    }
    j += m;
  }

  for (size_t len = 2; len <= n; len <<= 1) {
    const double angle = -2.0 * kPi / static_cast<double>(len);
    const double wlenRe = std::cos(angle);
    const double wlenIm = std::sin(angle);
    const size_t halfLen = len >> 1;
    for (size_t i = 0; i < n; i += len) {
      double wRe = 1.0;
      double wIm = 0.0;
      for (size_t k = 0; k < halfLen; ++k) {
        const size_t u = i + k;
        const size_t v = u + halfLen;
        const double tRe = re[v] * wRe - im[v] * wIm;
        const double tIm = re[v] * wIm + im[v] * wRe;
        re[v] = re[u] - tRe;
        im[v] = im[u] - tIm;
        re[u] += tRe;
        im[u] += tIm;
        const double nextWRe = wRe * wlenRe - wIm * wlenIm;
        wIm = wRe * wlenIm + wIm * wlenRe;
        wRe = nextWRe;
      }
    }
  }
}

struct SpectrumAccumulator {
  std::vector<double> hann;
  std::vector<double> re;
  std::vector<double> im;
  std::vector<double> powerSum;
  int blocksAccumulated = 0;

  SpectrumAccumulator()
      : hann(kFftSize),
        re(kFftSize, 0.0),
        im(kFftSize, 0.0),
        powerSum(kNumBins, 0.0) {
    for (int i = 0; i < kFftSize; ++i) {
      hann[static_cast<size_t>(i)] =
          0.5 * (1.0 - std::cos(2.0 * kPi * static_cast<double>(i) /
                                static_cast<double>(kFftSize - 1)));
    }
  }

  void PushMonoBlock(const float* interleaved, int frames, int channels) {
    if (frames < kFftSize || channels <= 0) return;
    double mean = 0.0;
    const double invCh = 1.0 / static_cast<double>(channels);
    for (int i = 0; i < kFftSize; ++i) {
      double s = 0.0;
      const int base = i * channels;
      for (int c = 0; c < channels; ++c) {
        const float v = interleaved[base + c];
        if (std::isfinite(v)) {
          s += static_cast<double>(v);
        }
      }
      const double mono = s * invCh;
      re[static_cast<size_t>(i)] = mono;
      mean += mono;
    }
    mean /= static_cast<double>(kFftSize);

    for (int i = 0; i < kFftSize; ++i) {
      const size_t idx = static_cast<size_t>(i);
      re[idx] = (re[idx] - mean) * hann[idx];
      im[idx] = 0.0;
    }

    Radix2Fft(re, im);

    // Exact match to Visualizer.cpp:213 (Hann coherent-gain 4.0 / N).
    const double normFactor = 4.0 / static_cast<double>(kFftSize);
    for (int b = 0; b < kNumBins; ++b) {
      const size_t idx = static_cast<size_t>(b);
      const double mag = std::hypot(re[idx], im[idx]) * normFactor;
      powerSum[idx] += mag * mag;
    }
    blocksAccumulated++;
  }

  bool Finalize(int sampleRate, std::vector<double>& outBands128) const {
    if (blocksAccumulated <= 0 || sampleRate < 8000) return false;
    std::vector<double> rmsMag(kNumBins, 0.0);
    const double invBlocks = 1.0 / static_cast<double>(blocksAccumulated);
    for (int b = 0; b < kNumBins; ++b) {
      rmsMag[static_cast<size_t>(b)] =
          std::sqrt(powerSum[static_cast<size_t>(b)] * invBlocks);
    }

    // Exact match to Visualizer::mapMagnitudesToBands (Visualizer.cpp:135-180).
    const double fMin = 20.0;
    double fMax = std::min(20000.0, static_cast<double>(sampleRate) * 0.5);
    if (fMax <= fMin) fMax = fMin + 1.0;
    const double logRatio = fMax / fMin;
    const double binWidth =
        static_cast<double>(sampleRate) / static_cast<double>(kFftSize);

    outBands128.assign(kNumBands, 0.0);
    for (int i = 0; i < kNumBands; ++i) {
      const double r1 = static_cast<double>(i) / static_cast<double>(kNumBands);
      const double r2 =
          static_cast<double>(i + 1) / static_cast<double>(kNumBands);
      const double f1 = fMin * std::pow(logRatio, r1);
      const double f2 = fMin * std::pow(logRatio, r2);
      const double fWidth = f2 - f1;
      double val = 0.0;

      if (fWidth < binWidth) {
        const double fCenter = std::sqrt(f1 * f2);
        const double binIdx = fCenter * static_cast<double>(kFftSize) /
                              static_cast<double>(sampleRate);
        int idxLo = static_cast<int>(std::floor(binIdx));
        int idxHi = idxLo + 1;
        const double frac = binIdx - static_cast<double>(idxLo);
        idxLo = std::clamp(idxLo, 0, kNumBins - 1);
        idxHi = std::clamp(idxHi, 0, kNumBins - 1);
        val = rmsMag[static_cast<size_t>(idxLo)] * (1.0 - frac) +
              rmsMag[static_cast<size_t>(idxHi)] * frac;
      } else {
        int binStart = static_cast<int>(
            std::floor(f1 * static_cast<double>(kFftSize) /
                       static_cast<double>(sampleRate)));
        int binEnd = static_cast<int>(
            std::ceil(f2 * static_cast<double>(kFftSize) /
                      static_cast<double>(sampleRate)));
        binStart = std::clamp(binStart, 0, kNumBins - 1);
        binEnd = std::clamp(binEnd, binStart + 1, kNumBins);
        double maxMag = 0.0;
        for (int b = binStart; b < binEnd; ++b) {
          if (rmsMag[static_cast<size_t>(b)] > maxMag) {
            maxMag = rmsMag[static_cast<size_t>(b)];
          }
        }
        val = maxMag;
      }

      outBands128[static_cast<size_t>(i)] = std::clamp(val, 0.0, 4.0);
    }
    return true;
  }
};

std::wstring LowerExtension(const std::wstring& path) {
  const size_t dot = path.find_last_of(L'.');
  if (dot == std::wstring::npos) return {};
  std::wstring ext = path.substr(dot);
  for (wchar_t& ch : ext) {
    ch = static_cast<wchar_t>(std::towlower(ch));
  }
  return ext;
}

template <typename ReadFn, typename SeekFn>
bool StreamDecodeBlocks(int sampleRate,
                        int channels,
                        uint64_t estimatedTotalFrames,
                        uint64_t fileSizeBytes,
                        ReadFn&& readFrames,
                        SeekFn&& seekFrame,
                        std::vector<double>& outBands128,
                        std::string& outError,
                        const std::atomic<bool>& cancelFlag) {
  if (channels <= 0 || channels > 32 || sampleRate < 8000 || sampleRate > 768000) {
    outError = "Unsupported channel count or sample rate";
    return false;
  }
  SpectrumAccumulator acc;
  std::vector<float> buf(static_cast<size_t>(kFftSize) *
                         static_cast<size_t>(channels));

  // Clamp untrusted container frame counts against file size so spoofed headers
  // cannot cause uint64_t multiplication overflow or absurd seek offsets.
  constexpr uint64_t kMaxSaneFramesCap = 1ULL << 38;
  const uint64_t maxFramesForFile =
      std::min<uint64_t>(fileSizeBytes * 32ULL, kMaxSaneFramesCap);
  const uint64_t safeTotalFrames =
      std::min<uint64_t>(estimatedTotalFrames, maxFramesForFile);

  // Stride evenly across long tracks without buffering the whole file in RAM.
  uint64_t blockStride = 1;
  const uint64_t analyzedWindowFrames =
      static_cast<uint64_t>(kFftSize) * kMaxAnalyzedBlocks;
  if (safeTotalFrames > analyzedWindowFrames) {
    blockStride = std::max<uint64_t>(1, safeTotalFrames / analyzedWindowFrames);
  }

  uint64_t blockIndex = 0;
  // Cap total streamed blocks for unknown-length VBR MP3 files (~15 minutes @ 48k).
  constexpr uint64_t kMaxScannedBlocks = 10000;
  while (blockIndex < kMaxScannedBlocks &&
         acc.blocksAccumulated < kMaxAnalyzedBlocks) {
    if (cancelFlag.load(std::memory_order_relaxed)) {
      outError = "Cancelled";
      return false;
    }
    if (blockStride > 1 && blockIndex > 0) {
      const uint64_t blockOffset =
          static_cast<uint64_t>(acc.blocksAccumulated) * blockStride;
      if (blockOffset <= (UINT64_MAX / static_cast<uint64_t>(kFftSize))) {
        const uint64_t targetFrame =
            blockOffset * static_cast<uint64_t>(kFftSize);
        if (targetFrame < safeTotalFrames && seekFrame(targetFrame)) {
          const uint64_t got =
              readFrames(buf.data(), static_cast<uint64_t>(kFftSize));
          if (got < static_cast<uint64_t>(kFftSize)) {
            break;
          }
          acc.PushMonoBlock(buf.data(), kFftSize, channels);
          blockIndex++;
          continue;
        }
      }
    }
    const uint64_t got = readFrames(buf.data(), static_cast<uint64_t>(kFftSize));
    if (got < static_cast<uint64_t>(kFftSize)) {
      break;
    }
    if ((blockIndex % blockStride) == 0) {
      acc.PushMonoBlock(buf.data(), kFftSize, channels);
    }
    blockIndex++;
  }
  if (!acc.Finalize(sampleRate, outBands128)) {
    outError = "Audio stream too short (<4096 frames)";
    return false;
  }
  return true;
}

size_t Mp3FileRead(void* pUserData, void* pBufferOut, size_t bytesToRead) {
  FILE* fp = static_cast<FILE*>(pUserData);
  return fp ? std::fread(pBufferOut, 1, bytesToRead, fp) : 0;
}

drmp3_bool32 Mp3FileSeek(void* pUserData, int offset, drmp3_seek_origin origin) {
  FILE* fp = static_cast<FILE*>(pUserData);
  if (!fp) return DRMP3_FALSE;
  const int whence = (origin == drmp3_seek_origin_start) ? SEEK_SET : SEEK_CUR;
  return _fseeki64(fp, static_cast<__int64>(offset), whence) == 0
             ? DRMP3_TRUE
             : DRMP3_FALSE;
}

}  // namespace

bool AnalyzeAudioTargetCurve(const std::wstring& filePath,
                             std::vector<double>& outBands128,
                             std::string& outError,
                             const std::atomic<bool>& cancelFlag) {
  outBands128.clear();
  outError.clear();

  WIN32_FILE_ATTRIBUTE_DATA attr{};
  if (!GetFileAttributesExW(filePath.c_str(), GetFileExInfoStandard, &attr)) {
    outError = "File not found or inaccessible";
    return false;
  }
  if ((attr.dwFileAttributes &
       (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) != 0) {
    outError = "Path must reference a regular local file";
    return false;
  }
  const uint64_t fileSize =
      (static_cast<uint64_t>(attr.nFileSizeHigh) << 32) | attr.nFileSizeLow;
  if (fileSize < 44 || fileSize > kMaxInputBytes) {
    outError = "Audio file must be between 44 bytes and 256 MB";
    return false;
  }

  const std::wstring ext = LowerExtension(filePath);
  if (ext == L".wav") {
    drwav wav{};
    if (!drwav_init_file_w(&wav, filePath.c_str(), nullptr)) {
      outError = "Failed to decode WAV file";
      return false;
    }
    const bool ok = StreamDecodeBlocks(
        static_cast<int>(wav.sampleRate), static_cast<int>(wav.channels),
        wav.totalPCMFrameCount, fileSize,
        [&](float* dst, uint64_t frames) -> uint64_t {
          return drwav_read_pcm_frames_f32(&wav, frames, dst);
        },
        [&](uint64_t targetFrame) -> bool {
          return drwav_seek_to_pcm_frame(&wav, targetFrame) != DRWAV_FALSE;
        },
        outBands128, outError, cancelFlag);
    drwav_uninit(&wav);
    return ok;
  }

  if (ext == L".flac") {
    drflac* flac = drflac_open_file_w(filePath.c_str(), nullptr);
    if (!flac) {
      outError = "Failed to decode FLAC file";
      return false;
    }
    const bool ok = StreamDecodeBlocks(
        static_cast<int>(flac->sampleRate), static_cast<int>(flac->channels),
        flac->totalPCMFrameCount, fileSize,
        [&](float* dst, uint64_t frames) -> uint64_t {
          return drflac_read_pcm_frames_f32(flac, frames, dst);
        },
        [&](uint64_t targetFrame) -> bool {
          return drflac_seek_to_pcm_frame(flac, targetFrame) != DRFLAC_FALSE;
        },
        outBands128, outError, cancelFlag);
    drflac_close(flac);
    return ok;
  }

  if (ext == L".mp3") {
    // Open FILE* with RAII so dr_mp3 v0.6.15 cannot leak a handle on corrupt MP3 headers.
    FILE* rawFp = nullptr;
    if (_wfopen_s(&rawFp, filePath.c_str(), L"rb") != 0 || !rawFp) {
      outError = "Failed to open MP3 file";
      return false;
    }
    std::unique_ptr<FILE, decltype(&std::fclose)> fp(rawFp, &std::fclose);
    drmp3 mp3{};
    if (!drmp3_init(&mp3, Mp3FileRead, Mp3FileSeek, fp.get(), nullptr)) {
      outError = "Failed to decode MP3 file";
      return false;
    }
    // Estimate frames from file size at ~192 kbps for streaming stride without full-file scan.
    const uint64_t estFrames =
        (fileSize / 24000ULL) * static_cast<uint64_t>(mp3.sampleRate > 0 ? mp3.sampleRate : 44100);
    const bool ok = StreamDecodeBlocks(
        static_cast<int>(mp3.sampleRate), static_cast<int>(mp3.channels),
        estFrames, fileSize,
        [&](float* dst, uint64_t frames) -> uint64_t {
          return drmp3_read_pcm_frames_f32(&mp3, frames, dst);
        },
        [](uint64_t) -> bool { return false; },
        outBands128, outError, cancelFlag);
    drmp3_uninit(&mp3);
    return ok;
  }

  outError = "Unsupported audio format (use WAV, MP3, or FLAC)";
  return false;
}
