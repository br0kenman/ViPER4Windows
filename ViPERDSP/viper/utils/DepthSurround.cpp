#include "DepthSurround.h"
#include "../constants.h"
#include <cmath>

DepthSurround::DepthSurround() {
    this->strength = 0;
    this->enabled = false;
    this->strengthAtLeast500 = false;
    this->gain = 0.0;
    for (auto &p : this->prev) {
        p = 0.0;
    }
    this->SetSamplingRate(VIPER_DEFAULT_SAMPLING_RATE);
    this->RefreshStrength(this->strength);
}

void DepthSurround::Process(double *samples, uint32_t size) {
    if (!this->enabled) return;

    const double gainR = this->strengthAtLeast500 ? -this->gain : this->gain;

    for (uint32_t i = 0; i < size; i++) {
        const double sampleLeft = samples[2 * i];
        const double sampleRight = samples[2 * i + 1];

        this->prev[0] =
            this->gain
            * this->timeConstDelay[0].ProcessSample(sampleLeft + this->prev[1]);
        this->prev[1] =
            gainR * this->timeConstDelay[1].ProcessSample(sampleRight + this->prev[0]);

        const double l = this->prev[0] + sampleLeft;
        const double r = this->prev[1] + sampleRight;

        const double diff = (l - r) * 0.5;
        const double avg = (l + r) * 0.5;
        const double avgOut = this->highpass.ProcessSample(diff);
        samples[2 * i] = avg + (diff - avgOut);
        samples[2 * i + 1] = avg - (diff - avgOut);
    }
}

void DepthSurround::RefreshStrength(short strength) {
    this->strengthAtLeast500 = strength >= 500;
    this->enabled = strength != 0;
    if (strength != 0) {
        double g = std::pow(10.0, ((strength / 1000.0) * 10.0 - 15.0) / 20.0);
        if (g > 1.0) {
            g = 1.0;
        }
        this->gain = g;
    } else {
        this->gain = 0.0;
    }
}

void DepthSurround::SetSamplingRate(uint32_t samplingRate) {
    this->timeConstDelay[0].SetParameters(samplingRate, 0.02f);
    this->timeConstDelay[1].SetParameters(samplingRate, 0.014f);
    this->highpass.SetHighPassParameter(800.0f, samplingRate, -11.0, 0.72f, 0.0);
    for (auto &p : this->prev) {
        p = 0.0;
    }
}

void DepthSurround::SetStrength(short strength) {
    this->strength = strength;
    this->RefreshStrength(strength);
}
