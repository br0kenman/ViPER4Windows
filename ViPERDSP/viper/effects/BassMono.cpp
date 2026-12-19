#include "BassMono.h"
#include "../constants.h"
#include <algorithm>

BassMono::BassMono() :
    enable(false),
    samplingRate(VIPER_DEFAULT_SAMPLING_RATE),
    cutoffHz(120) {
    Reset();
}

void BassMono::Reset() {
    this->lp1L.Reset(); this->lp2L.Reset();
    this->lp1R.Reset(); this->lp2R.Reset();
    this->hp1L.Reset(); this->hp2L.Reset();
    this->hp1R.Reset(); this->hp2R.Reset();
    RefreshFilters();
}

void BassMono::SetEnable(bool en) {
    if (this->enable != en) {
        this->enable = en;
        Reset();
    }
}

void BassMono::SetSamplingRate(uint32_t sr) {
    if (sr >= 8000u && this->samplingRate != sr) {
        this->samplingRate = sr;
        RefreshFilters();
    }
}

void BassMono::SetCutoffHz(uint32_t hz) {
    const uint32_t clamped = std::clamp(hz, 40u, 300u);
    if (this->cutoffHz != clamped) {
        this->cutoffHz = clamped;
        RefreshFilters();
    }
}

void BassMono::RefreshFilters() {
    constexpr float kQ = 0.70710678f;
    const uint32_t sr = (this->samplingRate >= 8000u) ? this->samplingRate : 48000u;
    const float fc = static_cast<float>(this->cutoffHz);

    this->lp1L.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, fc, sr, kQ, false);
    this->lp2L.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, fc, sr, kQ, false);
    this->lp1R.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, fc, sr, kQ, false);
    this->lp2R.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, fc, sr, kQ, false);

    this->hp1L.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, fc, sr, kQ, false);
    this->hp2L.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, fc, sr, kQ, false);
    this->hp1R.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, fc, sr, kQ, false);
    this->hp2R.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, fc, sr, kQ, false);
}

void BassMono::Process(float *samples, uint32_t size) {
    if (!this->enable || size == 0) return;

    for (uint32_t i = 0; i < size * 2; i += 2) {
        const double l = static_cast<double>(samples[i]);
        const double r = static_cast<double>(samples[i + 1]);

        const double loL = this->lp2L.ProcessSample(this->lp1L.ProcessSample(l));
        const double loR = this->lp2R.ProcessSample(this->lp1R.ProcessSample(r));
        const double hiL = this->hp2L.ProcessSample(this->hp1L.ProcessSample(l));
        const double hiR = this->hp2R.ProcessSample(this->hp1R.ProcessSample(r));

        const double loMono = 0.5 * (loL + loR);
        samples[i] = static_cast<float>(loMono + hiL);
        samples[i + 1] = static_cast<float>(loMono + hiR);
    }
}
