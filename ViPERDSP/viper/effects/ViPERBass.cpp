#include "ViPERBass.h"
#include "../constants.h"
#include <cmath>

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

void ViPERBass::Process(float *samples, uint32_t size) {
    if (!this->enable) return;
    if (size == 0) return;

    auto softClip = [](const float v, const float knee) {
        const float drive = std::fabs(v);
        if (drive <= knee) return v;
        const float over = drive - knee;
        const float shaped = knee + over / std::sqrt(1.0f + over * over);
        return v * (shaped / drive);
    };

    auto dcBlock = [this](const float x, const int ch) {
        const float y = this->dcBlockCoeff * (this->dcY1[ch] + x - this->dcX1[ch]);
        this->dcX1[ch] = x;
        this->dcY1[ch] = y;
        return y;
    };

    auto shapeMix = [&](float bassL, float bassR, const uint32_t i) {
        bassL = softClip(dcBlock(bassL, 0), 0.8f);
        bassR = softClip(dcBlock(bassR, 1), 0.8f);
        samples[i] = softClip(samples[i] + bassL, 0.95f);
        samples[i + 1] = softClip(samples[i + 1] + bassR, 0.95f);
    };

    switch (this->processMode) {
        case ProcessMode::NATURAL_BASS: {
            for (uint32_t i = 0; i < size * 2; i += 2) {
                this->bassFactorSmoothed +=
                    (this->bassFactor - this->bassFactorSmoothed) * this->smoothingCoeff;
                float bassL = static_cast<float>(this->biquad[0].ProcessSample(samples[i]))
                              * this->bassFactorSmoothed;
                float bassR =
                    static_cast<float>(this->biquad[1].ProcessSample(samples[i + 1]))
                    * this->bassFactorSmoothed;
                if (this->antiPop < 1.0f) {
                    bassL *= this->antiPop;
                    bassR *= this->antiPop;
                    float x = this->antiPop + this->samplingRatePeriod;
                    if (x > 1.0f) x = 1.0f;
                    this->antiPop = x;
                }
                shapeMix(bassL, bassR, i);
            }
            break;
        }
        case ProcessMode::PURE_BASS_PLUS: {
            if (this->waveBuffer.PushSamples(samples, size)) {
                float *buffer = this->waveBuffer.GetBuffer();
                const uint32_t bufferOffset = this->waveBuffer.GetBufferOffset();

                // waveBuffer holds interleaved stereo frames, so frame offset
                // must be multiplied by 2 before adding the stereo index i.
                for (uint32_t i = 0; i < size * 2; i += 2) {
                    buffer[(bufferOffset - size) * 2 + i] =
                        static_cast<float>(this->biquad[0].ProcessSample(samples[i]));
                    buffer[(bufferOffset - size) * 2 + i + 1] =
                        static_cast<float>(this->biquad[1].ProcessSample(samples[i + 1]));
                }

                if (this->polyphase.Process(samples, size) == size) {
                    for (uint32_t i = 0; i < size * 2; i += 2) {
                        this->bassFactorSmoothed +=
                            (this->bassFactor - this->bassFactorSmoothed)
                            * this->smoothingCoeff;
                        float bassL = buffer[i] * this->bassFactorSmoothed;
                        float bassR = buffer[i + 1] * this->bassFactorSmoothed;
                        if (this->antiPop < 1.0f) {
                            bassL *= this->antiPop;
                            bassR *= this->antiPop;
                            float x = this->antiPop + this->samplingRatePeriod;
                            if (x > 1.0f) x = 1.0f;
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
            if (this->antiPop < 1.0f) {
                for (uint32_t i = 0; i < size * 2; i += 2) {
                    float dryL = samples[i];
                    float dryR = samples[i + 1];
                    float tmpSample[2] = {dryL, dryR};
                    this->subwoofer.Process(tmpSample, 1);
                    samples[i] = dryL + this->antiPop * (tmpSample[0] - dryL);
                    samples[i + 1] = dryR + this->antiPop * (tmpSample[1] - dryR);
                    float x = this->antiPop + this->samplingRatePeriod;
                    if (x > 1.0f) x = 1.0f;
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
