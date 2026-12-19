#include "ViPERBassMono.h"
#include "../constants.h"
#include <cmath>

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

void ViPERBassMono::Process(float *samples, uint32_t size) {
    if (!this->enable) return;
    if (size == 0) return;

    auto softClip = [](const float v, const float knee) {
        const float drive = std::fabs(v);
        if (drive <= knee) return v;
        const float over = drive - knee;
        const float shaped = knee + over / std::sqrt(1.0f + over * over);
        return v * (shaped / drive);
    };

    // Smooth 30ms wet bass fade-in (never mutes the dry music track on toggle!).
    const float rampStep = 1.0f / (0.030f * static_cast<float>(this->samplingRate));

    auto shapeMix = [&](float bass, const uint32_t i) {
        if (this->antiPop < 1.0f) {
            bass *= this->antiPop;
            this->antiPop += rampStep;
            if (this->antiPop > 1.0f) this->antiPop = 1.0f;
        }
        const float y = this->dcBlockCoeff * (this->dcY1 + bass - this->dcX1);
        this->dcX1 = bass;
        this->dcY1 = y;
        bass = softClip(y, 0.8f);
        samples[i] = softClip(samples[i] + bass, 0.95f);
        samples[i + 1] = softClip(samples[i + 1] + bass, 0.95f);
    };

    switch (this->processMode) {
        case ProcessMode::NATURAL_BASS: {
            for (uint32_t i = 0; i < size * 2; i += 2) {
                this->bassFactorSmoothed +=
                    (this->bassFactor - this->bassFactorSmoothed) * this->smoothingCoeff;
                double sample =
                    (static_cast<double>(samples[i]) + static_cast<double>(samples[i + 1]))
                    / 2.0;
                const float x = static_cast<float>(this->biquad.ProcessSample(sample))
                                * this->bassFactorSmoothed;
                shapeMix(x, i);
            }
            break;
        }
        case ProcessMode::PURE_BASS_PLUS: {
            if (this->waveBuffer.PushSamples(samples, size)) {
                float *buffer = this->waveBuffer.GetBuffer();
                const uint32_t bufferOffset = this->waveBuffer.GetBufferOffset();

                for (uint32_t i = 0; i < size * 2; i += 2) {
                    double sample = (static_cast<double>(samples[i])
                                     + static_cast<double>(samples[i + 1]))
                                    / 2.0;
                    auto x = static_cast<float>(this->biquad.ProcessSample(sample));
                    buffer[bufferOffset - size + i / 2] = x;
                }

                if (this->polyphase.Process(samples, size) == size) {
                    for (uint32_t i = 0; i < size * 2; i += 2) {
                        this->bassFactorSmoothed +=
                            (this->bassFactor - this->bassFactorSmoothed)
                            * this->smoothingCoeff;
                        const float x = buffer[i / 2] * this->bassFactorSmoothed;
                        shapeMix(x, i);
                    }
                    this->waveBuffer.PopSamples(size, true);
                }
            }
            break;
        }
        case ProcessMode::SUBWOOFER: {
            if (this->antiPop < 1.0f) {
                for (uint32_t i = 0; i < size * 2; i += 2) {
                    const float dryL = samples[i];
                    const float dryR = samples[i + 1];
                    float tmpSample[2] = {dryL, dryR};
                    this->subwoofer.Process(tmpSample, 1);
                    samples[i] = dryL + this->antiPop * (tmpSample[0] - dryL);
                    samples[i + 1] = dryR + this->antiPop * (tmpSample[1] - dryR);
                    this->antiPop += rampStep;
                    if (this->antiPop > 1.0f) this->antiPop = 1.0f;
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
