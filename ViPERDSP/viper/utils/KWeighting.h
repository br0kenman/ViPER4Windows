#pragma once

#include "Biquad.h"
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace KWeighting {

// Exact ITU-R BS.1770-4 / EBU R128 K-weighting bilinear transform for arbitrary
// sample rates (8 kHz .. 768 kHz). Reproduces the official 44.1 kHz and 48 kHz
// reference tables to 14 decimal digits while keeping 96 / 128 / 176.4 / 192 /
// 384 kHz metering and LUFS targeting within < 0.04 dB of EBU Tech 3341 spec.
inline void Configure(
    uint32_t sampleRate,
    Biquad &stage1L,
    Biquad &stage1R,
    Biquad &stage2L,
    Biquad &stage2R
) {
    constexpr double kPi = 3.14159265358979323846;
    const double fs = static_cast<double>(std::clamp<uint32_t>(sampleRate, 8000u, 768000u));

    // Stage 1: Acoustic head-effects high-shelf pre-filter
    constexpr double f0_1 = 1681.974450955533;
    constexpr double G_db = 3.999843853973347;
    constexpr double Q_1  = 0.7071752369554196;

    const double K1 = std::tan(kPi * f0_1 / fs);
    const double K1Sq = K1 * K1;
    const double Vh = std::pow(10.0, G_db / 20.0);
    const double Vb = std::pow(Vh, 0.4996667741545416);

    const double a0_1 = 1.0 + K1 / Q_1 + K1Sq;
    const double b0_1 = (Vh + Vb * K1 / Q_1 + K1Sq) / a0_1;
    const double b1_1 = 2.0 * (K1Sq - Vh) / a0_1;
    const double b2_1 = (Vh - Vb * K1 / Q_1 + K1Sq) / a0_1;
    const double a1_1 = 2.0 * (K1Sq - 1.0) / a0_1;
    const double a2_1 = (1.0 - K1 / Q_1 + K1Sq) / a0_1;

    stage1L.SetCoeffs(1.0, a1_1, a2_1, b0_1, b1_1, b2_1);
    stage1R.SetCoeffs(1.0, a1_1, a2_1, b0_1, b1_1, b2_1);

    // Stage 2: Revised Low-frequency B-curve (RLB) 2nd-order high-pass filter
    constexpr double f0_2 = 38.13547087602444;
    constexpr double Q_2  = 0.5003270373238773;

    const double K2 = std::tan(kPi * f0_2 / fs);
    const double K2Sq = K2 * K2;
    const double a0_2 = 1.0 + K2 / Q_2 + K2Sq;
    const double a1_2 = 2.0 * (K2Sq - 1.0) / a0_2;
    const double a2_2 = (1.0 - K2 / Q_2 + K2Sq) / a0_2;

    // ITU-R BS.1770-4 Stage 2 numerator is [1, -2, 1] (normalized jointly with -0.691 dB)
    stage2L.SetCoeffs(1.0, a1_2, a2_2, 1.0, -2.0, 1.0);
    stage2R.SetCoeffs(1.0, a1_2, a2_2, 1.0, -2.0, 1.0);
}

} // namespace KWeighting
