#include "TubeSimulator.h"
#include "../constants.h"
#include <algorithm>

TubeSimulator::TubeSimulator() :
    enable(false),
    tubeType(0),
    drive(0.5f),
    mix(0.3f),
    samplingRate(VIPER_DEFAULT_SAMPLING_RATE) {
    Reset();
}

void TubeSimulator::Reset() {
    const float lpCutoff =
        std::clamp(static_cast<float>(this->samplingRate) / 2.0f - 2000.0f, 1000.0f, 22000.0f);

    for (uint32_t ch = 0; ch < 2; ch++) {
        this->highPass[ch].Reset();
        this->highPass[ch].RefreshFilter(
            MultiBiquad::FilterType::HIGH_PASS,
            0.0f,
            120.0f,
            this->samplingRate,
            0.717f,
            false
        );
        this->lowPass[ch].Reset();
        this->lowPass[ch].RefreshFilter(
            MultiBiquad::FilterType::LOW_PASS,
            0.0f,
            lpCutoff,
            this->samplingRate,
            0.717f,
            false
        );
        this->dryAllPassHigh[ch].Reset();
        this->dryAllPassHigh[ch].RefreshFilter(
            MultiBiquad::FilterType::ALL_PASS,
            0.0f,
            120.0f,
            this->samplingRate,
            0.717f,
            false
        );
        this->dryAllPassLow[ch].Reset();
        this->dryAllPassLow[ch].RefreshFilter(
            MultiBiquad::FilterType::ALL_PASS,
            0.0f,
            lpCutoff,
            this->samplingRate,
            0.717f,
            false
        );
        this->quadric[ch].Configure(this->tubeType, this->drive);
        this->quadric[ch].Reset();
    }
}

void TubeSimulator::SetEnable(bool enable) {
    if (this->enable != enable) {
        // Always reset on any enable/disable transition so filter/tube state
        // is flushed immediately when toggled.
        Reset();
        this->enable = enable;
    }
}

void TubeSimulator::SetSamplingRate(uint32_t samplingRate) {
    if (this->samplingRate != samplingRate && samplingRate > 0) {
        this->samplingRate = samplingRate;
        Reset();
    }
}

void TubeSimulator::SetTubeType(int tubeType) {
    const int clamped = (tubeType < 0 || tubeType > 2) ? 0 : tubeType;
    if (this->tubeType != clamped) {
        this->tubeType = clamped;
        Reset();
    }
}

void TubeSimulator::SetDrive(float drive) {
    const float clamped = std::clamp(drive, 0.0f, 1.0f);
    if (this->drive != clamped) {
        this->drive = clamped;
        for (uint32_t ch = 0; ch < 2; ch++) {
            this->quadric[ch].Configure(this->tubeType, this->drive);
        }
    }
}

void TubeSimulator::SetMix(float mix) {
    const float clamped = std::clamp(mix, 0.0f, 1.0f);
    if (this->mix != clamped) {
        this->mix = clamped;
    }
}

void TubeSimulator::TubeProcess(float *buffer, uint32_t size) {
    if (!this->enable) return;

    const double wetGain = this->mix;
    const double dryGain = 1.0 - wetGain;

    for (uint32_t i = 0; i < size; i++) {
        const double inL = buffer[i * 2];
        const double dryL = this->dryAllPassLow[0].ProcessSample(
            this->dryAllPassHigh[0].ProcessSample(inL)
        );
        double harmL = this->highPass[0].ProcessSample(inL);
        harmL = this->quadric[0].Process(harmL);
        harmL = this->lowPass[0].ProcessSample(harmL);
        buffer[i * 2] = static_cast<float>(dryL * dryGain + harmL * wetGain);

        const double inR = buffer[i * 2 + 1];
        const double dryR = this->dryAllPassLow[1].ProcessSample(
            this->dryAllPassHigh[1].ProcessSample(inR)
        );
        double harmR = this->highPass[1].ProcessSample(inR);
        harmR = this->quadric[1].Process(harmR);
        harmR = this->lowPass[1].ProcessSample(harmR);
        buffer[i * 2 + 1] = static_cast<float>(dryR * dryGain + harmR * wetGain);
    }
}
