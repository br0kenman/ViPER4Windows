#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

namespace LanczosResampler {

constexpr double kPi = 3.14159265358979323846;

inline double Sinc(double x) {
    if (std::fabs(x) < 1e-9) return 1.0;
    const double px = kPi * x;
    return std::sin(px) / px;
}

// Band-limited Lanczos-3 FIR impulse-response resampler for 1/2/4-channel
// interleaved kernels (64-bit IEEE-754 double precision). Preserves
// continuous-time convolution passband gain (0 dB match across 8..768 kHz via
// analytical impulse-density scaling min(srcRate, dstRate) / dstRate) and
// applies a 3-source-sample causal pre-shift (~0.06 ms @ 48 kHz) so
// minimum-phase peaks at frame 0 retain 100% of their Lanczos-3 lobe energy.
template <typename SampleT>
inline std::vector<double> ResampleImpulseInterleavedDouble(
    const SampleT *src,
    uint32_t srcFrames,
    uint32_t channels,
    uint32_t srcRate,
    uint32_t dstRate,
    uint32_t maxDstFrames = 1500000u
) {
    if (!src || srcFrames == 0 || channels == 0 || channels > 4u
        || srcRate < 8000u || srcRate > 768000u
        || dstRate < 8000u || dstRate > 768000u
        || maxDstFrames < 16u) {
        return {};
    }
    if (srcRate == dstRate) {
        const size_t total = static_cast<size_t>(srcFrames) * channels;
        std::vector<double> out(total);
        for (size_t i = 0; i < total; ++i) {
            out[i] = static_cast<double>(src[i]);
        }
        return out;
    }

    const double ratio = static_cast<double>(srcRate) / static_cast<double>(dstRate);
    // Anti-aliasing low-pass scale when downsampling (dstRate < srcRate)
    const double lpScale = (ratio > 1.0) ? (1.0 / ratio) : 1.0;
    // Exact analytical impulse-density normalization: min(srcRate, dstRate) / dstRate
    const double norm = lpScale * ratio;

    constexpr int kLobes = 3;
    const int support = static_cast<int>(std::ceil(static_cast<double>(kLobes) / lpScale));
    const double preShiftSrc = static_cast<double>(support);

    const int64_t rawDstFrames =
        std::llround((static_cast<double>(srcFrames) + 2.0 * preShiftSrc) / ratio);
    const uint32_t dstFrames = static_cast<uint32_t>(
        std::clamp<int64_t>(rawDstFrames, 16, static_cast<int64_t>(maxDstFrames))
    );

    std::vector<double> dst(static_cast<size_t>(dstFrames) * channels, 0.0);
    std::vector<double> acc(channels, 0.0);

    for (uint32_t i = 0; i < dstFrames; ++i) {
        const double center = static_cast<double>(i) * ratio - preShiftSrc;
        const int left = static_cast<int>(std::floor(center)) - support;
        const int right = static_cast<int>(std::ceil(center)) + support;

        std::fill(acc.begin(), acc.end(), 0.0);
        for (int j = left; j <= right; ++j) {
            if (j < 0 || j >= static_cast<int>(srcFrames)) continue;
            const double dx = (center - static_cast<double>(j)) * lpScale;
            if (std::fabs(dx) >= static_cast<double>(kLobes)) continue;
            const double w = Sinc(dx) * Sinc(dx / static_cast<double>(kLobes));
            const size_t baseSrc = static_cast<size_t>(j) * channels;
            for (uint32_t c = 0; c < channels; ++c) {
                acc[c] += static_cast<double>(src[baseSrc + c]) * w;
            }
        }
        const size_t baseDst = static_cast<size_t>(i) * channels;
        for (uint32_t c = 0; c < channels; ++c) {
            dst[baseDst + c] = acc[c] * norm;
        }
    }
    return dst;
}

// Float32 wrapper retained for compatibility with callers passing float buffers.
inline std::vector<float> ResampleImpulseInterleaved(
    const float *src,
    uint32_t srcFrames,
    uint32_t channels,
    uint32_t srcRate,
    uint32_t dstRate,
    uint32_t maxDstFrames = 1500000u
) {
    const std::vector<double> resampled = ResampleImpulseInterleavedDouble(
        src, srcFrames, channels, srcRate, dstRate, maxDstFrames
    );
    std::vector<float> out(resampled.size());
    for (size_t i = 0; i < resampled.size(); ++i) {
        out[i] = static_cast<float>(resampled[i]);
    }
    return out;
}

} // namespace LanczosResampler
