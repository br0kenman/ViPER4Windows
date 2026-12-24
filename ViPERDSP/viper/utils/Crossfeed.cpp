#ifndef _USE_MATH_DEFINES
#define _USE_MATH_DEFINES
#endif
#include "Crossfeed.h"
#include "../constants.h"
#include <cmath>
#include <cstring>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

// Basically Bauer-to-Stereophonic Binaural filter
// See: http://bs2b.sourceforge.net/

Crossfeed::Crossfeed() {
    this->a0_lo = 0.0;
    this->b1_lo = 0.0;
    this->a0_hi = 0.0;
    this->a1_hi = 0.0;
    this->b1_hi = 0.0;
    this->gain = 0.0;
    memset(&this->lfs, 0, sizeof(this->lfs));
    this->samplingRate = VIPER_DEFAULT_SAMPLING_RATE;
    this->preset.cutoff = 700;
    this->preset.feedback = 45;
}

#define lo_filter(in, out_1) (this->a0_lo * (in) + this->b1_lo * (out_1))
#define hi_filter(in, in_1, out_1)                                                       \
    (this->a0_hi * (in) + this->a1_hi * (in_1) + this->b1_hi * (out_1))

void Crossfeed::FilterSample(double *sample) {
    this->lfs.lo[0] = lo_filter(sample[0], this->lfs.lo[0]);
    this->lfs.lo[1] = lo_filter(sample[1], this->lfs.lo[1]);

    this->lfs.hi[0] = hi_filter(sample[0], this->lfs.asis[0], this->lfs.hi[0]);
    this->lfs.hi[1] = hi_filter(sample[1], this->lfs.asis[1], this->lfs.hi[1]);
    this->lfs.asis[0] = sample[0];
    this->lfs.asis[1] = sample[1];

    sample[0] = (this->lfs.hi[0] + this->lfs.lo[1]) * this->gain;
    sample[1] = (this->lfs.hi[1] + this->lfs.lo[0]) * this->gain;
}

uint16_t Crossfeed::GetCutoff() {
    return this->preset.cutoff;
}

float Crossfeed::GetFeedback() {
    return static_cast<float>(this->preset.feedback) / 10.0f;
}

float Crossfeed::GetLevelDelay() {
    if (this->preset.cutoff <= 1800) {
        return static_cast<float>((18700.0 / static_cast<double>(this->preset.cutoff)) * 10.0);
    } else {
        return 0.0f;
    }
}

struct Crossfeed::Preset Crossfeed::GetPreset() {
    return this->preset;
}

void Crossfeed::ProcessFrames(double *buffer, uint32_t size) {
    for (uint32_t i = 0; i < size * 2; i += 2) {
        FilterSample(buffer + i);
    }
}

void Crossfeed::Reset() {
    const uint16_t cutoff = this->preset.cutoff;
    const double level = static_cast<double>(this->preset.feedback) / 10.0;

    const double GB_lo = level * -5.0 / 6.0 - 3.0;
    const double GB_hi = level / 6.0 - 3.0;

    const double G_lo = std::pow(10.0, GB_lo / 20.0);
    const double G_hi = 1.0 - std::pow(10.0, GB_hi / 20.0);
    const double Fc_hi = cutoff * std::pow(2.0, (GB_lo - 20.0 * std::log10(G_hi)) / 12.0);

    double x = std::exp(-2.0 * M_PI * cutoff / static_cast<double>(this->samplingRate));
    this->b1_lo = x;
    this->a0_lo = G_lo * (1.0 - x);

    x = std::exp(-2.0 * M_PI * Fc_hi / static_cast<double>(this->samplingRate));
    this->b1_hi = x;
    this->a0_hi = 1.0 - G_hi * (1.0 - x);
    this->a1_hi = -x;

    this->gain = 1.0 / (1.0 - G_hi + G_lo);
    memset(&this->lfs, 0, sizeof(this->lfs));
}

void Crossfeed::SetCutoff(uint16_t cutoff) {
    this->preset.cutoff = cutoff;
    Reset();
}

void Crossfeed::SetFeedback(float feedback) {
    this->preset.feedback = static_cast<uint16_t>(feedback * 10.0f);
    Reset();
}

void Crossfeed::SetPreset(struct Crossfeed::Preset preset) {
    this->preset = preset;
    Reset();
}

void Crossfeed::SetSamplingRate(uint32_t samplingRate) {
    if (this->samplingRate != samplingRate) {
        this->samplingRate = samplingRate;
        Reset();
    }
}
