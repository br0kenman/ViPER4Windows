#include "FletcherMunson.h"
#include "../constants.h"
#include <algorithm>
#include <cmath>

FletcherMunson::FletcherMunson() :
    enable(false),
    samplingRate(VIPER_DEFAULT_SAMPLING_RATE),
    volumePct(80),
    strengthPct(65),
    currentBassDb(0.0f),
    currentTrebleDb(0.0f),
    currentMidDipDb(0.0f) {
    Reset();
}

void FletcherMunson::Reset() {
    this->lowShelfL.Reset();
    this->lowShelfR.Reset();
    this->highShelfL.Reset();
    this->highShelfR.Reset();
    this->midDipL.Reset();
    this->midDipR.Reset();
    RefreshFilters();
}

void FletcherMunson::SetEnable(bool en) {
    if (this->enable != en) {
        this->enable = en;
        Reset();
    }
}

void FletcherMunson::SetSamplingRate(uint32_t sr) {
    if (sr >= 8000u && this->samplingRate != sr) {
        this->samplingRate = sr;
        RefreshFilters();
    }
}

void FletcherMunson::SetVolumePercent(uint32_t vol) {
    const uint32_t clamped = std::min<uint32_t>(vol, 100u);
    if (this->volumePct != clamped) {
        this->volumePct = clamped;
        RefreshFilters();
    }
}

void FletcherMunson::SetStrength(uint32_t str) {
    const uint32_t clamped = std::min<uint32_t>(str, 100u);
    if (this->strengthPct != clamped) {
        this->strengthPct = clamped;
        RefreshFilters();
    }
}

void FletcherMunson::RefreshFilters() {
    // Reference listening level: >= 80% volume = 0 dB flat transparent!
    // Below 80%, approximate ISO 226:2003 equal-loudness delta relative to 80 phon:
    // At 10% volume (~-28 dB SPL drop), ear loses ~11.5 dB @ 70 Hz & ~4.5 dB @ 10 kHz.
    const float atten = (this->volumePct >= 80u)
        ? 0.0f
        : std::clamp((80.0f - static_cast<float>(this->volumePct)) / 72.0f, 0.0f, 1.0f);
    // Gentle convex curve matching logarithmic phon sensitivity
    const float shaped = std::pow(atten, 1.15f) * (static_cast<float>(this->strengthPct) / 100.0f);

    this->currentBassDb = 11.5f * shaped;
    this->currentTrebleDb = 4.5f * shaped;
    this->currentMidDipDb = -1.6f * shaped;

    const uint32_t sr = (this->samplingRate >= 8000u) ? this->samplingRate : 48000u;
    this->lowShelfL.RefreshFilter(MultiBiquad::LOW_SHELF, this->currentBassDb, 78.0f, sr, 0.65f, false);
    this->lowShelfR.RefreshFilter(MultiBiquad::LOW_SHELF, this->currentBassDb, 78.0f, sr, 0.65f, false);
    this->highShelfL.RefreshFilter(MultiBiquad::HIGH_SHELF, this->currentTrebleDb, 9500.0f, sr, 0.65f, false);
    this->highShelfR.RefreshFilter(MultiBiquad::HIGH_SHELF, this->currentTrebleDb, 9500.0f, sr, 0.65f, false);
    this->midDipL.RefreshFilter(MultiBiquad::PEAK, this->currentMidDipDb, 3100.0f, sr, 0.90f, false);
    this->midDipR.RefreshFilter(MultiBiquad::PEAK, this->currentMidDipDb, 3100.0f, sr, 0.90f, false);
}

void FletcherMunson::Process(float *samples, uint32_t size) {
    if (!this->enable || size == 0 || this->currentBassDb < 0.02f) return;

    for (uint32_t i = 0; i < size * 2; i += 2) {
        double l = static_cast<double>(samples[i]);
        double r = static_cast<double>(samples[i + 1]);
        l = this->lowShelfL.ProcessSample(l);
        r = this->lowShelfR.ProcessSample(r);
        l = this->midDipL.ProcessSample(l);
        r = this->midDipR.ProcessSample(r);
        l = this->highShelfL.ProcessSample(l);
        r = this->highShelfR.ProcessSample(r);
        samples[i] = static_cast<float>(l);
        samples[i + 1] = static_cast<float>(r);
    }
}
