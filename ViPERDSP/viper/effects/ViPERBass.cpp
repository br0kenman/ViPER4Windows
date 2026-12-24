#ifndef _USE_MATH_DEFINES
#define _USE_MATH_DEFINES
#endif
#include "ViPERBass.h"
#include "../constants.h"
#include <cmath>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

ViPERBass::ViPERBass() :
    polyphase(2),
    waveBuffer(2, 4096),
    enable(false),
    processMode(ProcessMode::NATURAL_BASS),
    samplingRate(VIPER_DEFAULT_SAMPLING_RATE),
    samplingRatePeriod(1.0f / VIPER_DEFAULT_SAMPLING_RATE),
    antiPop(0.0f),
    speaker(60),
    bassFactor(0.0f),
    bassFactorSmoothed(0.0f),
    smoothingCoeff(0.0f),
    dcBlockCoeff(0.0f),
    dcX1{0.0f, 0.0f},
    dcY1{0.0f, 0.0f} {
    for (auto &b : this->biquad) {
        b.Reset();
        b.SetLowPassParameter(static_cast<float>(this->speaker), this->samplingRate, 0.53f);
    }
    this->subwoofer.SetBassGain(this->samplingRate, 0.0f);
    Reset();
}

void ViPERBass::Process(double *samples, uint32_t size) {
    if (!this->enable) return;
    if (size == 0) return;

    auto softClip = [](const double v, const double knee) {
        const double drive = std::fabs(v);
        if (drive <= knee) return v;
        const double over = drive - knee;
        const double shaped = knee + over / std::sqrt(1.0 + over * over);
        return v * (shaped / drive);
    };

    auto dcBlock = [this](const double x, const int ch) {
        const double y = this->dcBlockCoeff * (this->dcY1[ch] + x - this->dcX1[ch]);
        this->dcX1[ch] = x;
        this->dcY1[ch] = y;
        return y;
    };

    auto shapeMix = [&](double bassL, double bassR, const uint32_t i) {
        bassL = softClip(dcBlock(bassL, 0), 0.8);
        bassR = softClip(dcBlock(bassR, 1), 0.8);
        samples[i] = softClip(samples[i] + bassL, 0.95);
        samples[i + 1] = softClip(samples[i + 1] + bassR, 0.95);
    };

    switch (this->processMode) {
        case ProcessMode::NATURAL_BASS: {
            for (uint32_t i = 0; i < size * 2; i += 2) {
                this->bassFactorSmoothed +=
                    (this->bassFactor - this->bassFactorSmoothed) * this->smoothingCoeff;
                double bassL = this->biquad[0].ProcessSample(samples[i])
                               * this->bassFactorSmoothed;
                double bassR = this->biquad[1].ProcessSample(samples[i + 1])
                               * this->bassFactorSmoothed;
                if (this->antiPop < 1.0) {
                    bassL *= this->antiPop;
                    bassR *= this->antiPop;
                    double x = this->antiPop + this->samplingRatePeriod;
                    if (x > 1.0) x = 1.0;
                    this->antiPop = x;
                }
                shapeMix(bassL, bassR, i);
            }
            break;
        }
        case ProcessMode::PURE_BASS_PLUS: {
            if (this->waveBuffer.PushSamples(samples, size)) {
                double *buffer = this->waveBuffer.GetBuffer();
                const uint32_t bufferOffset = this->waveBuffer.GetBufferOffset();

                for (uint32_t i = 0; i < size * 2; i += 2) {
                    buffer[(bufferOffset - size) * 2 + i] =
                        this->biquad[0].ProcessSample(samples[i]);
                    buffer[(bufferOffset - size) * 2 + i + 1] =
                        this->biquad[1].ProcessSample(samples[i + 1]);
                }

                if (this->polyphase.Process(samples, size) == size) {
                    for (uint32_t i = 0; i < size * 2; i += 2) {
                        this->bassFactorSmoothed +=
                            (this->bassFactor - this->bassFactorSmoothed)
                            * this->smoothingCoeff;
                        double bassL = buffer[i] * this->bassFactorSmoothed;
                        double bassR = buffer[i + 1] * this->bassFactorSmoothed;
                        if (this->antiPop < 1.0) {
                            bassL *= this->antiPop;
                            bassR *= this->antiPop;
                            double x = this->antiPop + this->samplingRatePeriod;
                            if (x > 1.0) x = 1.0;
                            this->antiPop = x;
                        }
                        shapeMix(bassL, bassR, i);
                    }
                    this->waveBuffer.PopSamples(size, true);
                }
            }
            break;
        }
        case ProcessMode::SUBWOOFER: {
            if (this->antiPop < 1.0) {
                for (uint32_t i = 0; i < size * 2; i += 2) {
                    const double dryL = samples[i];
                    const double dryR = samples[i + 1];
                    double tmpSample[2] = {dryL, dryR};
                    this->subwoofer.Process(tmpSample, 1);
                    samples[i] = dryL + this->antiPop * (tmpSample[0] - dryL);
                    samples[i + 1] = dryR + this->antiPop * (tmpSample[1] - dryR);
                    double x = this->antiPop + this->samplingRatePeriod;
                    if (x > 1.0) x = 1.0;
                    this->antiPop = x;
                }
            } else {
                this->subwoofer.Process(samples, size);
            }
            break;
        }
    }
}

void ViPERBass::Reset() {
    this->polyphase.SetSamplingRate(this->samplingRate);
    this->polyphase.Reset();
    this->waveBuffer.Reset();
    this->waveBuffer.PushZeros(this->polyphase.GetLatency());
    this->subwoofer.SetBassGain(this->samplingRate, this->bassFactor * 2.5f);
    this->biquad[0].SetLowPassParameter(
        static_cast<float>(this->speaker), this->samplingRate, 0.53f
    );
    this->biquad[1].SetLowPassParameter(
        static_cast<float>(this->speaker), this->samplingRate, 0.53f
    );
    this->samplingRatePeriod = 1.0f / static_cast<float>(this->samplingRate);
    this->antiPop = 0.0f;
    this->smoothingCoeff =
        1.0f - std::exp(-1.0f / (0.030f * static_cast<float>(this->samplingRate)));
    this->bassFactorSmoothed = this->bassFactor;
    this->dcBlockCoeff = std::exp(
        -2.0f * static_cast<float>(M_PI) * 18.0f / static_cast<float>(this->samplingRate)
    );
    this->dcX1[0] = this->dcX1[1] = 0.0f;
    this->dcY1[0] = this->dcY1[1] = 0.0f;
}

void ViPERBass::SetBassFactor(float bassFactor) {
    if (this->bassFactor != bassFactor) {
        this->bassFactor = bassFactor;
        this->subwoofer.SetBassGain(this->samplingRate, this->bassFactor * 2.5f);
    }
}

void ViPERBass::SetEnable(bool enable) {
    if (this->enable != enable) {
        // Always reset on any enable/disable transition so stale samples
        // in internal buffers do not bleed into the dry signal.
        Reset();
        this->enable = enable;
    }
}

void ViPERBass::SetProcessMode(ProcessMode processMode) {
    if (this->processMode != processMode) {
        this->processMode = processMode;
        Reset();
    }
}

void ViPERBass::SetSamplingRate(uint32_t samplingRate) {
    if (this->samplingRate != samplingRate) {
        this->samplingRate = samplingRate;
        this->samplingRatePeriod = 1.0f / static_cast<float>(samplingRate);
        this->smoothingCoeff =
            1.0f - std::exp(-1.0f / (0.030f * static_cast<float>(samplingRate)));
        this->dcBlockCoeff = std::exp(
            -2.0f * static_cast<float>(M_PI) * 18.0f / static_cast<float>(samplingRate)
        );
        this->polyphase.SetSamplingRate(this->samplingRate);
        this->biquad[0].SetLowPassParameter(
            static_cast<float>(this->speaker), this->samplingRate, 0.53f
        );
        this->biquad[1].SetLowPassParameter(
            static_cast<float>(this->speaker), this->samplingRate, 0.53f
        );
        this->subwoofer.SetBassGain(this->samplingRate, this->bassFactor * 2.5f);
    }
}

void ViPERBass::SetSpeaker(uint32_t speaker) {
    if (this->speaker != speaker) {
        this->speaker = speaker;
        this->biquad[0].SetLowPassParameter(
            static_cast<float>(this->speaker), this->samplingRate, 0.53f
        );
        this->biquad[1].SetLowPassParameter(
            static_cast<float>(this->speaker), this->samplingRate, 0.53f
        );
    }
}

void ViPERBass::SetAntiPop(bool enabled) {
    if (enabled) {
        this->antiPop = 0.0f;
    } else {
        this->antiPop = 1.0f;
    }
}
