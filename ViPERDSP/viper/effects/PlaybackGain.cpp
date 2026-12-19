#include "PlaybackGain.h"
#include "../constants.h"
#include <cmath>

static constexpr float kWarmupSeconds = 0.4f;

PlaybackGain::PlaybackGain() :
    ratio2(0.5f),
    logCoeff(0.4342945f),
    rampProgress(0),
    rampFrames(static_cast<uint32_t>(VIPER_DEFAULT_SAMPLING_RATE * kWarmupSeconds)),
    ratio1(2.0f),
    volume(1.0f),
    maxGainFactor(1.0f),
    currentGainL(1.0f),
    currentGainR(1.0f),
    samplingRate(VIPER_DEFAULT_SAMPLING_RATE),
    enable(false) {
    this->biquad1.SetBandPassParameter(2200.0f, this->samplingRate, 0.33f);
    this->biquad2.SetBandPassParameter(2200.0f, this->samplingRate, 0.33f);
}

double PlaybackGain::AnalyseWave(float *samples, uint32_t size) {
    double tmpL = 0.0;
    double tmpR = 0.0;

    for (uint32_t i = 0; i < size * 2; i += 2) {
        const double tmpL2 = this->biquad1.ProcessSample(samples[i]);
        tmpL += tmpL2 * tmpL2;

        const double tmpR2 = this->biquad2.ProcessSample(samples[i + 1]);
        tmpR += tmpR2 * tmpR2;
    }

    const double tmp = std::fmax(tmpL, tmpR);
    return tmp / static_cast<double>(size);
}

void PlaybackGain::Process(float *samples, uint32_t size) {
    if (!this->enable || size == 0) return;

    double analyzed = AnalyseWave(samples, size);
    if (analyzed < 1e-10) {
        analyzed = 1e-10;
    }
    const double a = std::log(analyzed);

    if (this->rampProgress < this->rampFrames) {
        this->rampProgress += size;
        if (this->rampProgress > this->rampFrames) {
            this->rampProgress = this->rampFrames;
        }
    }
    const double ramp = (this->rampFrames == 0)
                            ? 1.0
                            : static_cast<double>(this->rampProgress)
                                  / static_cast<double>(this->rampFrames);

    const double b = a * this->logCoeff * 10.0 + 23.0;
    const double c = ramp * (b * this->ratio2 - b);
    const double d = c / 100.0;
    const double e = std::pow(10.0, (c - d * d * 50.0) / 20.0);
    const uint32_t f = (size < this->samplingRate / 40) ? (this->samplingRate / 40) : size;

    const double target = e * this->volume;

    for (int ch = 0; ch < 2; ch++) {
        float &gain = (ch == 0) ? this->currentGainL : this->currentGainR;
        double g = (target - gain) / static_cast<double>(f);
        if (g >= 0.0) {
            g *= 0.0625;
        }
        for (uint32_t i = 0; i < size; i++) {
            samples[i * 2 + ch] *= gain;
            gain += static_cast<float>(g);
            if (gain > this->maxGainFactor) {
                gain = this->maxGainFactor;
            } else if (gain < -this->maxGainFactor) {
                gain = -this->maxGainFactor;
            }
        }
    }
}

void PlaybackGain::Reset() {
    this->biquad1.SetBandPassParameter(2200.0f, this->samplingRate, 0.33f);
    this->biquad2.SetBandPassParameter(2200.0f, this->samplingRate, 0.33f);
    this->currentGainL = 1.0f;
    this->currentGainR = 1.0f;
    this->rampProgress = 0;
}

void PlaybackGain::SetEnable(bool en) {
    if (this->enable != en) {
        Reset();
        this->enable = en;
    }
}

void PlaybackGain::SetMaxGainFactor(float maxFactor) {
    this->maxGainFactor = maxFactor;
}

void PlaybackGain::SetRatio(float ratio) {
    this->ratio1 = ratio + 1.0f;
    this->ratio2 = 1.0f / this->ratio1;
}

void PlaybackGain::SetSamplingRate(uint32_t sr) {
    if (this->samplingRate != sr) {
        this->samplingRate = sr;
        this->rampFrames = static_cast<uint32_t>(sr * kWarmupSeconds);
        Reset();
    }
}

void PlaybackGain::SetVolume(float vol) {
    this->volume = vol;
}
