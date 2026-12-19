#include "Subwoofer.h"
#include "../constants.h"
#include <algorithm>
#include <cmath>

Subwoofer::Subwoofer() {
    const uint32_t samplingRate = VIPER_DEFAULT_SAMPLING_RATE;
    this->peak[0].RefreshFilter(
        MultiBiquad::FilterType::PEAK, 0.0f, 37.0f, samplingRate, 1.0f, false
    );
    this->peak[1].RefreshFilter(
        MultiBiquad::FilterType::PEAK, 0.0f, 37.0f, samplingRate, 1.0f, false
    );
    this->peakLow[0].RefreshFilter(
        MultiBiquad::FilterType::PEAK, 0.0f, 75.0f, samplingRate, 1.0f, false
    );
    this->peakLow[1].RefreshFilter(
        MultiBiquad::FilterType::PEAK, 0.0f, 75.0f, samplingRate, 1.0f, false
    );
    this->lowpass[0].RefreshFilter(
        MultiBiquad::FilterType::LOW_PASS, 0.0f, 200.0f, samplingRate, 1.0f, false
    );
    this->lowpass[1].RefreshFilter(
        MultiBiquad::FilterType::LOW_PASS, 0.0f, 200.0f, samplingRate, 1.0f, false
    );
}

void Subwoofer::Process(double *samples, uint32_t size) {
    for (uint32_t i = 0; i < size * 2; i += 2) {
        double tmp = this->peak[0].ProcessSample(samples[i]);
        tmp = this->peakLow[0].ProcessSample(tmp);
        tmp = this->lowpass[0].ProcessSample(tmp - samples[i]);
        samples[i] = (samples[i] * 0.5) + (tmp * 0.6);

        tmp = this->peak[1].ProcessSample(samples[i + 1]);
        tmp = this->peakLow[1].ProcessSample(tmp);
        tmp = this->lowpass[1].ProcessSample(tmp - samples[i + 1]);
        samples[i + 1] = (samples[i + 1] * 0.5) + (tmp * 0.6);
    }
}

void Subwoofer::SetBassGain(uint32_t samplingRate, double gainDb) {
    // Guard against gainDb <= 0 (log10(0) = -inf -> NaN in PEAK biquad!).
    const double safeLinear = std::max(0.05, gainDb);
    const double gain = std::clamp(20.0 * std::log10(safeLinear), -24.0, 24.0);
    const double gainLower = std::clamp(20.0 * std::log10(safeLinear / 8.0), -24.0, 24.0);

    this->peak[0].RefreshFilter(
        MultiBiquad::FilterType::PEAK, gain, 44.0, samplingRate, 0.75, true
    );
    this->peak[1].RefreshFilter(
        MultiBiquad::FilterType::PEAK, gain, 44.0, samplingRate, 0.75, true
    );
    this->peakLow[0].RefreshFilter(
        MultiBiquad::FilterType::PEAK, gainLower, 80.0, samplingRate, 0.2, true
    );
    this->peakLow[1].RefreshFilter(
        MultiBiquad::FilterType::PEAK, gainLower, 80.0, samplingRate, 0.2, true
    );
    this->lowpass[0].RefreshFilter(
        MultiBiquad::FilterType::LOW_PASS, 0.0, 380.0, samplingRate, 0.6, false
    );
    this->lowpass[1].RefreshFilter(
        MultiBiquad::FilterType::LOW_PASS, 0.0, 380.0, samplingRate, 0.6, false
    );
}
