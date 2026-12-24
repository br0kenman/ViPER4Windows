#ifndef _USE_MATH_DEFINES
#define _USE_MATH_DEFINES
#endif
#include "ViPERBassMono.h"
#include "../constants.h"
#include <cmath>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

ViPERBassMono::ViPERBassMono() :
    polyphase(2),
    waveBuffer(1, 4096),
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
    dcX1(0.0f),
    dcY1(0.0f) {
    this->biquad.Reset();
    this->biquad.SetLowPassParameter(
        static_cast<float>(this->speaker), this->samplingRate, 0.53f
    );
    this->subwoofer.SetBassGain(this->samplingRate, 0.0f);
    Reset();
}

void ViPERBassMono::Process(double *samples, uint32_t size) {
    if (!this->enable) return;
    if (size == 0) return;

    auto softClip = [](const double v, const double knee) {
        const double drive = std::fabs(v);
        if (drive <= knee) return v;
        const double over = drive - knee;
        const double shaped = knee + over / std::sqrt(1.0 + over * over);
        return v * (shaped / drive);
    };

    // Smooth 30ms wet bass fade-in (never mutes the dry music track on toggle!).
    const double rampStep = 1.0 / (0.030 * static_cast<double>(this->samplingRate));

    auto shapeMix = [&](double bass, const uint32_t i) {
        if (this->antiPop < 1.0) {
            bass *= this->antiPop;
            this->antiPop += rampStep;
            if (this->antiPop > 1.0) this->antiPop = 1.0;
        }
        const double y = this->dcBlockCoeff * (this->dcY1 + bass - this->dcX1);
        this->dcX1 = bass;
        this->dcY1 = y;
        bass = softClip(y, 0.8);
        samples[i] = softClip(samples[i] + bass, 0.95);
        samples[i + 1] = softClip(samples[i + 1] + bass, 0.95);
    };

    switch (this->processMode) {
        case ProcessMode::NATURAL_BASS: {
            for (uint32_t i = 0; i < size * 2; i += 2) {
                this->bassFactorSmoothed +=
                    (this->bassFactor - this->bassFactorSmoothed) * this->smoothingCoeff;
                const double sample = (samples[i] + samples[i + 1]) * 0.5;
                const double x = this->biquad.ProcessSample(sample)
                                 * this->bassFactorSmoothed;
                shapeMix(x, i);
            }
            break;
        }
        case ProcessMode::PURE_BASS_PLUS: {
            if (this->waveBuffer.PushSamples(samples, size)) {
                double *buffer = this->waveBuffer.GetBuffer();
                const uint32_t bufferOffset = this->waveBuffer.GetBufferOffset();

                for (uint32_t i = 0; i < size * 2; i += 2) {
                    const double sample = (samples[i] + samples[i + 1]) * 0.5;
                    buffer[bufferOffset - size + i / 2] = this->biquad.ProcessSample(sample);
                }

                if (this->polyphase.Process(samples, size) == size) {
                    for (uint32_t i = 0; i < size * 2; i += 2) {
                        this->bassFactorSmoothed +=
                            (this->bassFactor - this->bassFactorSmoothed)
                            * this->smoothingCoeff;
                        const double x = buffer[i / 2] * this->bassFactorSmoothed;
                        shapeMix(x, i);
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
                    this->antiPop += rampStep;
                    if (this->antiPop > 1.0) this->antiPop = 1.0;
                }
            } else {
                this->subwoofer.Process(samples, size);
            }
            break;
        }
    }
}

void ViPERBassMono::Reset() {
    this->polyphase.SetSamplingRate(this->samplingRate);
    this->polyphase.Reset();
    this->waveBuffer.Reset();
    this->waveBuffer.PushZeros(this->polyphase.GetLatency());
    this->subwoofer.SetBassGain(this->samplingRate, this->bassFactor * 2.5f);
    this->biquad.SetLowPassParameter(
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
    this->dcX1 = 0.0f;
    this->dcY1 = 0.0f;
}

void ViPERBassMono::SetBassFactor(float bassFactor) {
    if (this->bassFactor != bassFactor) {
        this->bassFactor = bassFactor;
        this->subwoofer.SetBassGain(this->samplingRate, this->bassFactor * 2.5f);
    }
}

void ViPERBassMono::SetEnable(bool enable) {
    if (this->enable != enable) {
        // Always reset on any enable/disable transition so stale samples in
        // internal buffers do not bleed into the dry signal.
        Reset();
        this->enable = enable;
    }
}

void ViPERBassMono::SetProcessMode(ProcessMode processMode) {
    if (this->processMode != processMode) {
        this->processMode = processMode;
        Reset();
    }
}

void ViPERBassMono::SetSamplingRate(uint32_t samplingRate) {
    if (this->samplingRate != samplingRate) {
        this->samplingRate = samplingRate;
        this->samplingRatePeriod = 1.0f / static_cast<float>(samplingRate);
        this->smoothingCoeff =
            1.0f - std::exp(-1.0f / (0.030f * static_cast<float>(samplingRate)));
        this->dcBlockCoeff = std::exp(
            -2.0f * static_cast<float>(M_PI) * 18.0f / static_cast<float>(samplingRate)
        );
        this->polyphase.SetSamplingRate(this->samplingRate);
        this->biquad.SetLowPassParameter(
            static_cast<float>(this->speaker), this->samplingRate, 0.53f
        );
        this->subwoofer.SetBassGain(this->samplingRate, this->bassFactor * 2.5f);
    }
}

void ViPERBassMono::SetSpeaker(uint32_t speaker) {
    if (this->speaker != speaker) {
        this->speaker = speaker;
        this->biquad.SetLowPassParameter(
            static_cast<float>(this->speaker), this->samplingRate, 0.53f
        );
    }
}

void ViPERBassMono::SetAntiPop(bool enabled) {
    if (enabled) {
        this->antiPop = 0.0f;
    } else {
        this->antiPop = 1.0f;
    }
}
