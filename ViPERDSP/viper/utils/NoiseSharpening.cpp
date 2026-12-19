#include "NoiseSharpening.h"
#include "../constants.h"
#include <algorithm>

NoiseSharpening::NoiseSharpening() {
    this->samplingRate = VIPER_DEFAULT_SAMPLING_RATE;
    this->gain = 0.0;
    Reset();
}

void NoiseSharpening::Process(double *buffer, uint32_t size) {
    // 1st-order differentiator (x[n] - x[n-1]) attenuates audible treble by 48000/Fs
    // at high sample rates; compensate above 48 kHz while the 22 kHz LPF caps HF!
    const double rateComp = (this->samplingRate > 48000u)
        ? (static_cast<double>(this->samplingRate) / 48000.0)
        : 1.0;
    const double effectiveGain = this->gain * rateComp;

    for (uint32_t i = 0; i < size; i++) {
        const double sampleLeft = buffer[i * 2];
        const double sampleRight = buffer[i * 2 + 1];
        const double prevLeft = this->in[0];
        const double prevRight = this->in[1];
        this->in[0] = sampleLeft;
        this->in[1] = sampleRight;
        const double diffLeft = (sampleLeft - prevLeft) * effectiveGain;
        const double diffRight = (sampleRight - prevRight) * effectiveGain;

        const double sampleLeftIn = sampleLeft + diffLeft;
        const double sampleRightIn = sampleRight + diffRight;

        const double left = do_filter(&this->filters[0], sampleLeftIn);
        const double right = do_filter(&this->filters[1], sampleRightIn);

        buffer[i * 2] = left;
        buffer[i * 2 + 1] = right;
    }
}

void NoiseSharpening::Reset() {
    const float lpCutoff = std::clamp(
        static_cast<float>(this->samplingRate) * 0.5f - 1000.0f, 1000.0f, 22000.0f
    );
    for (int i = 0; i < 2; i++) {
        this->filters[i].setLPF_BW(lpCutoff, this->samplingRate);
        this->filters[i].Mute();
        this->in[i] = 0.0;
    }
}

void NoiseSharpening::SetGain(float gain) {
    this->gain = static_cast<double>(gain);
}

void NoiseSharpening::SetSamplingRate(uint32_t samplingRate) {
    this->samplingRate = samplingRate;
    Reset();
}
