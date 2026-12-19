// Ported from JDSP4Linux (bs2b.c) — BS2B by Boris Mikhaylov
#include "BS2B.h"
#include "../constants.h"
#include <cmath>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

// Minimum/maximum cut frequency (Hz)
#define BS2B_MINFCUT 300
#define BS2B_MAXFCUT 2000
// Minimum/maximum feed level (dB * 10 @ low frequencies)
#define BS2B_MINFEED 10  /* 1 dB */
#define BS2B_MAXFEED 150 /* 15 dB */
// Default crossfeed level: fcut 700 Hz, feed 4.5 dB
#define BS2B_DEFAULT_CLEVEL ((uint32_t) 700 | ((uint32_t) 45 << 16))

BS2B::BS2B() {
    this->enabled = false;
    this->samplingRate = VIPER_DEFAULT_SAMPLING_RATE;
    this->fcut = 700;
    this->feed = 45;
    RecalculateCoefficients();
    Reset();
}

void BS2B::Process(float *buffer, uint32_t frames) {
    if (!this->enabled) return;

    for (uint32_t i = 0; i < frames * 2; i += 2) {
        double sampleL = buffer[i];
        double sampleR = buffer[i + 1];

        /* Single pole IIR filter.
         * O[n] = a0*I[n] + a1*I[n-1] + b1*O[n-1]
         */
        /* Lowpass filter */
        this->lfs.lo[0] = this->a0_lo * sampleL + this->b1_lo * this->lfs.lo[0];
        this->lfs.lo[1] = this->a0_lo * sampleR + this->b1_lo * this->lfs.lo[1];

        /* Highboost filter */
        this->lfs.hi[0] = this->a0_hi * sampleL + this->a1_hi * this->lfs.asis[0]
                          + this->b1_hi * this->lfs.hi[0];
        this->lfs.hi[1] = this->a0_hi * sampleR + this->a1_hi * this->lfs.asis[1]
                          + this->b1_hi * this->lfs.hi[1];
        this->lfs.asis[0] = sampleL;
        this->lfs.asis[1] = sampleR;

        /* Crossfeed */
        sampleL = this->lfs.hi[0] + this->lfs.lo[1];
        sampleR = this->lfs.hi[1] + this->lfs.lo[0];

        /* Bass boost cause allpass attenuation */
        buffer[i] = (float) (sampleL * this->gain);
        buffer[i + 1] = (float) (sampleR * this->gain);
    }
}

void BS2B::Reset() {
    this->lfs.asis[0] = 0.0;
    this->lfs.asis[1] = 0.0;
    this->lfs.lo[0] = 0.0;
    this->lfs.lo[1] = 0.0;
    this->lfs.hi[0] = 0.0;
    this->lfs.hi[1] = 0.0;
}

void BS2B::SetEnable(bool enabled) {
    if (this->enabled != enabled) {
        // Always reset on any enable/disable transition so filter state is
        // cleared immediately when disabled (same pattern as Cure).
        Reset();
        this->enabled = enabled;
    }
}

void BS2B::SetFcut(uint32_t fcutHz) {
    if (this->fcut != fcutHz) {
        this->fcut = fcutHz;
        RecalculateCoefficients();
    }
}

void BS2B::SetFeedLevel(uint32_t feedX10) {
    if (this->feed != feedX10) {
        this->feed = feedX10;
        RecalculateCoefficients();
    }
}

void BS2B::SetSamplingRate(uint32_t samplingRate) {
    if (this->samplingRate != samplingRate) {
        this->samplingRate = samplingRate;
        RecalculateCoefficients();
        Reset();
    }
}

// Mirrors BS2BInit() from the reference: fcut and feed are encoded together
// as flevel = fcut | (feedX10 << 16) and validated as a pair — out-of-range
// combinations fall back to the default level (700 Hz / 4.5 dB).
void BS2B::RecalculateCoefficients() {
    double Fc_lo; /* Lowpass filter cut frequency (Hz) */
    double Fc_hi; /* Highboost filter cut frequency (Hz) */
    double G_lo;  /* Lowpass filter gain (multiplier) */
    double G_hi;  /* Highboost filter gain (multiplier) */
    double GB_lo; /* Lowpass filter gain (dB) */
    double GB_hi; /* Highboost filter gain (dB) ( 0 dB is highs ) */
    double level; /* Feeding level (dB) ( level = GB_lo - GB_hi ) */
    double x;

    uint32_t flevel = this->fcut | (this->feed << 16);
    Fc_lo = (double) (flevel & 0xffff);
    level = (double) ((flevel & 0xffff0000) >> 16);
    if ((Fc_lo > BS2B_MAXFCUT) || (Fc_lo < BS2B_MINFCUT) || (level > BS2B_MAXFEED)
        || (level < BS2B_MINFEED)) {
        flevel = BS2B_DEFAULT_CLEVEL;
        Fc_lo = (double) (flevel & 0xffff);
        level = (double) ((flevel & 0xffff0000) >> 16);
    }

    level /= 10.0;
    GB_lo = level * -5.0 / 6.0 - 3.0;
    GB_hi = level / 6.0 - 3.0;
    G_lo = pow(10, GB_lo / 20.0);
    G_hi = 1.0 - pow(10, GB_hi / 20.0);
    Fc_hi = Fc_lo * pow(2.0, (GB_lo - 20.0 * log10(G_hi)) / 12.0);

    x = exp(-2.0 * M_PI * Fc_lo / this->samplingRate);
    this->b1_lo = x;
    this->a0_lo = G_lo * (1.0 - x);

    x = exp(-2.0 * M_PI * Fc_hi / this->samplingRate);
    this->b1_hi = x;
    this->a0_hi = 1.0 - G_hi * (1.0 - x);
    this->a1_hi = -x;

    this->gain = 1.0 / (1.0 - G_hi + G_lo);
}
