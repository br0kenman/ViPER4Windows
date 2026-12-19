#include "AnalogX.h"
#include "../constants.h"
#include <algorithm>
#include <cstring>

static const float ANALOGX_HARMONICS[] = {
    0.01f, 0.02f, 0.0001f, 0.001f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f
};

AnalogX::AnalogX() {
    this->samplingRate = VIPER_DEFAULT_SAMPLING_RATE;
    this->processingModel = 0;
    this->enable = false;
    this->gain = 0.0f;
    this->freqRange = 0;
    Reset();
}

void AnalogX::Process(float *samples, uint32_t size) {
    if (!this->enable || size == 0) return;

    // Smooth 10ms dry->wet crossfade after Reset/Enable instead of the old
    // 250ms hard silence mute (memset to zero), eliminating audible dropouts
    // and visualizer collapses when toggling AnalogX!
    const uint32_t fadeFrames = std::max(1u, this->samplingRate / 100u); // 10 ms

    for (uint32_t i = 0; i < size; ++i) {
        const double inL = samples[i * 2];
        double outL = this->highPass[0].ProcessSample(inL);
        outL = this->harmonic[0].Process(outL);
        outL = this->lowPass[0].ProcessSample(inL + outL * this->gain);
        outL = this->peak[0].ProcessSample(outL * 0.8);

        const double inR = samples[i * 2 + 1];
        double outR = this->highPass[1].ProcessSample(inR);
        outR = this->harmonic[1].Process(outR);
        outR = this->lowPass[1].ProcessSample(inR + outR * this->gain);
        outR = this->peak[1].ProcessSample(outR * 0.8);

        if (this->freqRange < fadeFrames) {
            const double w = static_cast<double>(this->freqRange) / static_cast<double>(fadeFrames);
            samples[i * 2] = static_cast<float>(inL + w * (outL - inL));
            samples[i * 2 + 1] = static_cast<float>(inR + w * (outR - inR));
            this->freqRange++;
        } else {
            samples[i * 2] = static_cast<float>(outL);
            samples[i * 2 + 1] = static_cast<float>(outR);
        }
    }
}

void AnalogX::Reset() {
    static const struct {
        float gain;
        float cutoff;
    } models[] = {{0.6f, 19650.0f}, {1.2f, 18233.0f}, {2.4f, 16307.0f}};

    this->highPass[0].RefreshFilter(
        MultiBiquad::FilterType::HIGH_PASS, 0.0, 240.0, this->samplingRate, 0.717, false
    );
    this->highPass[1].RefreshFilter(
        MultiBiquad::FilterType::HIGH_PASS, 0.0, 240.0, this->samplingRate, 0.717, false
    );

    this->peak[0].RefreshFilter(
        MultiBiquad::FilterType::PEAK, 0.58, 633.0, this->samplingRate, 6.28, true
    );
    this->peak[1].RefreshFilter(
        MultiBiquad::FilterType::PEAK, 0.58, 633.0, this->samplingRate, 6.28, true
    );

    this->harmonic[0].Reset();
    this->harmonic[1].Reset();

    if (this->processingModel >= 0 && this->processingModel <= 2) {
        this->harmonic[0].SetHarmonics(ANALOGX_HARMONICS);
        this->harmonic[1].SetHarmonics(ANALOGX_HARMONICS);
        this->gain = models[this->processingModel].gain;
        float cutoff = models[this->processingModel].cutoff;
        this->lowPass[0].RefreshFilter(
            MultiBiquad::FilterType::LOW_PASS,
            0.0,
            cutoff,
            this->samplingRate,
            0.717,
            false
        );
        this->lowPass[1].RefreshFilter(
            MultiBiquad::FilterType::LOW_PASS,
            0.0,
            cutoff,
            this->samplingRate,
            0.717,
            false
        );
    }

    this->freqRange = 0;
}

void AnalogX::SetEnable(bool en) {
    if (this->enable != en) {
        Reset();
        this->enable = en;
    }
}

void AnalogX::SetProcessingModel(int model) {
    if (this->processingModel != model) {
        this->processingModel = model;
        Reset();
    }
}

void AnalogX::SetSamplingRate(uint32_t sr) {
    if (this->samplingRate != sr) {
        this->samplingRate = sr;
        Reset();
    }
}
