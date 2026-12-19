// Ported from JDSP4Linux (bs2b.c) — BS2B by Boris Mikhaylov
#pragma once

#include <cstdint>

class BS2B {
public:
    BS2B();

    void Process(double *buffer, uint32_t frames);
    void Reset();
    void SetEnable(bool enabled);
    void SetFcut(uint32_t fcutHz);
    void SetFeedLevel(uint32_t feedX10);
    void SetSamplingRate(uint32_t samplingRate);

private:
    void RecalculateCoefficients();

    bool enabled;
    uint32_t samplingRate;
    uint32_t fcut; // Lowpass cut frequency (Hz), 300..2000
    uint32_t feed; // Feeding level at low frequencies (dB * 10), 10..150

    // Filter coefficients — double precision, exactly as in the reference
    double a0_lo, b1_lo;        // Lowpass IIR filter coefficients
    double a0_hi, a1_hi, b1_hi; // Highboost IIR filter coefficients
    double gain;                // Global gain against overloading
    // Buffer of last filtered sample: [0] left channel, [1] right channel
    struct {
        double asis[2], lo[2], hi[2];
    } lfs;
};
