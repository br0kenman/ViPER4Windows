#include "SignalGenerator.h"
#include "../constants.h"
#include <algorithm>
#include <cmath>

namespace {
constexpr double kTwoPi = 6.28318530717958647692;
}

SignalGenerator::SignalGenerator() :
    samplingRate(VIPER_DEFAULT_SAMPLING_RATE),
    mode(MODE_OFF),
    activeMode(MODE_OFF),
    targetFreqHz(1000.0f),
    currentFreqHz(1000.0f),
    targetGain(0.12589f), // -18 dBFS safe default
    fadeEnv(0.0f),
    replaceAudio(true),
    phase(0.0),
    sweepTimeSec(0.0),
    rngState(0xD1B54A32D192ED03ULL),
    pkB0(0), pkB1(0), pkB2(0), pkB3(0), pkB4(0), pkB5(0), pkB6(0) {}

void SignalGenerator::Reset() {
    this->phase = 0.0;
    this->sweepTimeSec = 0.0;
    this->fadeEnv = 0.0f;
    this->pkB0 = this->pkB1 = this->pkB2 = this->pkB3 = this->pkB4 = this->pkB5 = this->pkB6 = 0.0f;
}

void SignalGenerator::SetSamplingRate(uint32_t sr) {
    if (sr >= 8000u) this->samplingRate = sr;
}

void SignalGenerator::SetConfig(uint32_t m, float freqHz, float levelDb, bool replace) {
    const uint32_t safeMode = (m <= MODE_SUB_RESONANCE) ? m : MODE_OFF;
    if (safeMode != MODE_OFF && safeMode != this->mode) {
        this->sweepTimeSec = 0.0;
        this->activeMode = safeMode;
    }
    this->mode = safeMode;
    this->targetFreqHz = std::clamp(std::isfinite(freqHz) ? freqHz : 1000.0f, 20.0f, 20000.0f);
    // Hard safety cap <= -3.0 dBFS to protect ears, IEMs & DACs
    const float safeDb = std::clamp(std::isfinite(levelDb) ? levelDb : -18.0f, -48.0f, -3.0f);
    this->targetGain = std::pow(10.0f, safeDb / 20.0f);
    this->replaceAudio = replace;
}

float SignalGenerator::NextWhite() {
    uint64_t x = this->rngState;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    this->rngState = x;
    const uint32_t u = static_cast<uint32_t>((x * 0x2545F4914F6CDD1DULL) >> 40);
    return static_cast<float>(u) * (1.0f / 8388608.0f) - 1.0f;
}

float SignalGenerator::NextPink() {
    // Paul Kellet economy-refined -3 dB/oct Pink Noise filter (±0.05 dB above 9.2 Hz)
    const float w = NextWhite();
    this->pkB0 = 0.99886f * this->pkB0 + w * 0.0555179f;
    this->pkB1 = 0.99332f * this->pkB1 + w * 0.0750759f;
    this->pkB2 = 0.96900f * this->pkB2 + w * 0.1538520f;
    this->pkB3 = 0.86650f * this->pkB3 + w * 0.3104856f;
    this->pkB4 = 0.55000f * this->pkB4 + w * 0.5329522f;
    this->pkB5 = -0.7616f * this->pkB5 - w * 0.0168980f;
    const float pink =
        (this->pkB0 + this->pkB1 + this->pkB2 + this->pkB3 + this->pkB4 + this->pkB5 + this->pkB6 + w * 0.5362f) * 0.11f;
    this->pkB6 = w * 0.115926f;
    return std::clamp(pink, -1.0f, 1.0f);
}

void SignalGenerator::Process(float *samples, uint32_t size) {
    if (!IsActive() || size == 0) return;

    const double sr = (this->samplingRate >= 8000u) ? static_cast<double>(this->samplingRate) : 48000.0;
    const double dt = 1.0 / sr;
    const float fadeStep = static_cast<float>(1.0 / (0.015 * sr)); // 15 ms clickless ramp
    const float tgtEnv = (this->mode != MODE_OFF) ? 1.0f : 0.0f;
    const uint32_t runMode = (this->mode != MODE_OFF) ? this->mode : this->activeMode;

    for (uint32_t i = 0; i < size; ++i) {
        if (this->fadeEnv < tgtEnv) {
            this->fadeEnv = std::min(tgtEnv, this->fadeEnv + fadeStep);
        } else if (this->fadeEnv > tgtEnv) {
            this->fadeEnv = std::max(tgtEnv, this->fadeEnv - fadeStep);
        }

        const float g = this->targetGain * this->fadeEnv;
        float outL = 0.0f, outR = 0.0f;

        switch (runMode) {
            case MODE_PINK_NOISE: {
                const float n = NextPink() * g;
                outL = n;
                outR = n;
                this->currentFreqHz = 0.0f;
                break;
            }
            case MODE_WHITE_NOISE: {
                const float n = NextWhite() * g;
                outL = n;
                outR = n;
                this->currentFreqHz = 0.0f;
                break;
            }
            case MODE_SINE: {
                this->currentFreqHz = this->targetFreqHz;
                const float s = static_cast<float>(std::sin(this->phase)) * g;
                this->phase += kTwoPi * static_cast<double>(this->targetFreqHz) * dt;
                if (this->phase >= kTwoPi) this->phase -= kTwoPi;
                outL = s;
                outR = s;
                break;
            }
            case MODE_LOG_SWEEP: {
                constexpr double kSweepSec = 6.0;
                const double t = std::fmod(this->sweepTimeSec, kSweepSec) / kSweepSec;
                const double f = 20.0 * std::pow(1000.0, t); // 20 Hz -> 20,000 Hz
                this->currentFreqHz = static_cast<float>(f);
                const float s = static_cast<float>(std::sin(this->phase)) * g;
                this->phase += kTwoPi * f * dt;
                if (this->phase >= kTwoPi) this->phase -= kTwoPi;
                this->sweepTimeSec += dt;
                outL = s;
                outR = s;
                break;
            }
            case MODE_POLARITY_LR: {
                // 4-second cycle: [0..1s] Left, [1..2s] Right, [2..3s] In-Phase, [3..4s] Out-of-Phase
                constexpr double kCycleSec = 4.0;
                const double cyc = std::fmod(this->sweepTimeSec, kCycleSec);
                const double sub = std::fmod(cyc, 1.0);
                // Smooth 50ms pulse envelope inside each 1s window
                const float pulse = (sub < 0.05)
                    ? static_cast<float>(sub / 0.05)
                    : (sub > 0.85 ? static_cast<float>(std::max(0.0, (0.95 - sub) / 0.10)) : 1.0f);
                const double f = 440.0;
                this->currentFreqHz = static_cast<float>(f);
                const float s = static_cast<float>(std::sin(this->phase)) * g * pulse;
                this->phase += kTwoPi * f * dt;
                if (this->phase >= kTwoPi) this->phase -= kTwoPi;
                this->sweepTimeSec += dt;
                if (cyc < 1.0) {
                    outL = s; outR = 0.0f;
                } else if (cyc < 2.0) {
                    outL = 0.0f; outR = s;
                } else if (cyc < 3.0) {
                    outL = s; outR = s;
                } else {
                    outL = s; outR = -s;
                }
                break;
            }
            case MODE_SUB_RESONANCE: {
                constexpr double kSubSec = 8.0;
                const double t = std::fmod(this->sweepTimeSec, kSubSec) / kSubSec;
                const double f = 20.0 * std::pow(8.0, t); // 20 Hz -> 160 Hz
                this->currentFreqHz = static_cast<float>(f);
                const float s = static_cast<float>(std::sin(this->phase)) * g;
                this->phase += kTwoPi * f * dt;
                if (this->phase >= kTwoPi) this->phase -= kTwoPi;
                this->sweepTimeSec += dt;
                outL = s;
                outR = s;
                break;
            }
            default:
                break;
        }

        if (this->replaceAudio) {
            const float dryKeep = 1.0f - this->fadeEnv;
            samples[i * 2] = samples[i * 2] * dryKeep + outL;
            samples[i * 2 + 1] = samples[i * 2 + 1] * dryKeep + outR;
        } else {
            samples[i * 2] += outL;
            samples[i * 2 + 1] += outR;
        }
    }
}
