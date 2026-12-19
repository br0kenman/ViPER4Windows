#include "SpectrumExtend.h"
#include "../constants.h"
#include <algorithm>

static const float SPECTRUM_HARMONICS[10] = {
    0.02f,
    0.0f,
    0.02f,
    0.0f,
    0.02f,
    0.0f,
    0.02f,
    0.0f,
    0.02f,
    0.0f,
};

SpectrumExtend::SpectrumExtend() {
    this->samplingRate = VIPER_DEFAULT_SAMPLING_RATE;
    this->referenceFreq = 7600;
    this->enabled = false;
    this->exciter = 0.0;
    Reset();
}

void SpectrumExtend::Process(float *samples, uint32_t size) {
    if (!this->enabled) return;

    for (uint32_t i = 0; i < size * 2; i += 2) {
        double tmp;

        tmp = this->highpass[0].ProcessSample(samples[i]);
        tmp = this->harmonics[0].Process(tmp);
        tmp = this->lowpass[0].ProcessSample(tmp * this->exciter);
        samples[i] = samples[i] + (float) tmp;

        tmp = this->highpass[1].ProcessSample(samples[i + 1]);
        tmp = this->harmonics[1].Process(tmp);
        tmp = this->lowpass[1].ProcessSample(tmp * this->exciter);
        samples[i + 1] = samples[i + 1] + (float) tmp;
    }
}

void SpectrumExtend::Reset() {
    this->highpass[0].Reset();
    this->highpass[1].Reset();
    this->lowpass[0].Reset();
    this->lowpass[1].Reset();

    this->highpass[0].RefreshFilter(
        MultiBiquad::FilterType::HIGH_PASS,
        0.0,
        (float) this->referenceFreq,
        this->samplingRate,
        0.717,
        false
    );
    this->highpass[1].RefreshFilter(
        MultiBiquad::FilterType::HIGH_PASS,
        0.0,
        (float) this->referenceFreq,
        this->samplingRate,
        0.717,
        false
    );

    // Clamp upper harmonic LPF to 22 kHz so Hi-Res 192/384 kHz DACs don't receive
    // unconstrained ultrasonic harmonic IMD (bit-identical at 44.1 / 48 kHz).
    const float lpCutoff = std::clamp(
        static_cast<float>(this->samplingRate) * 0.5f - 2000.0f, 1000.0f, 22000.0f
    );
    this->lowpass[0].RefreshFilter(
        MultiBiquad::FilterType::LOW_PASS,
        0.0,
        lpCutoff,
        this->samplingRate,
        0.717,
        false
    );
    this->lowpass[1].RefreshFilter(
        MultiBiquad::FilterType::LOW_PASS,
        0.0,
        lpCutoff,
        this->samplingRate,
        0.717,
        false
    );

    this->harmonics[0].Reset();
    this->harmonics[1].Reset();

    this->harmonics[0].SetHarmonics(SPECTRUM_HARMONICS);
    this->harmonics[1].SetHarmonics(SPECTRUM_HARMONICS);
}

void SpectrumExtend::SetEnable(bool enable) {
    if (this->enabled != enable) {
        // Always reset on any enable/disable transition so filter/exciter
        // state does not bleed into the dry signal.
        Reset();
        this->enabled = enable;
    }
}

void SpectrumExtend::SetExciter(float value) {
    this->exciter = value;
}

void SpectrumExtend::SetReferenceFrequency(uint32_t freq) {
    if (this->samplingRate / 2 - 100 < freq) {
        freq = this->samplingRate / 2 - 100;
    }
    // Skip when unchanged: the full param re-apply resends this on every
    // sequence bump, and an unconditional Reset() flushes live filter state
    // (audible click/dip while the effect is active).
    if (this->referenceFreq == freq) return;
    this->referenceFreq = freq;
    Reset();
}

void SpectrumExtend::SetSamplingRate(uint32_t samplingRate) {
    if (this->samplingRate != samplingRate) {
        this->samplingRate = samplingRate;
        if (samplingRate / 2 - 100 < this->referenceFreq) {
            this->referenceFreq = samplingRate / 2 - 100;
        }
        Reset();
    }
}
