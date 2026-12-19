#include "PsychoacousticBass.h"
#include "../constants.h"
#include <algorithm>
#include <cmath>

static const float HARMONIC_ORDER_2[10] = {
    0.0f,
    1.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
};

static const float HARMONIC_ORDER_3[10] = {
    0.0f,
    0.7f,
    0.3f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
};

static const float HARMONIC_ORDER_4[10] = {
    0.0f,
    0.5f,
    0.3f,
    0.2f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
};

static const float HARMONIC_ORDER_5[10] = {
    0.0f,
    0.4f,
    0.25f,
    0.2f,
    0.15f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
};

PsychoacousticBass::PsychoacousticBass() {
    this->samplingRate = VIPER_DEFAULT_SAMPLING_RATE;
    this->cutoff = 80;
    this->harmonicOrder = 3;
    this->intensity = 0.5f;
    this->originalBassLevel = 1.0f;
    this->envelope = 1e-10;
    this->envAttackCoeff = 0.01;
    this->envReleaseCoeff = 0.0001;
    this->enabled = false;
    Reset();
}

void PsychoacousticBass::Process(double *samples, uint32_t size) {
    if (!this->enabled) return;

    for (uint32_t i = 0; i < size * 2; i += 2) {
        double bassL = this->lowpass[0].ProcessSample(samples[i]);
        double bassR = this->lowpass[1].ProcessSample(samples[i + 1]);

        double absL = fabs(bassL);
        double absR = fabs(bassR);
        double peak = (absL > absR) ? absL : absR;
        if (peak > this->envelope) {
            this->envelope += this->envAttackCoeff * (peak - this->envelope);
        } else {
            this->envelope += this->envReleaseCoeff * (peak - this->envelope);
        }
        if (this->envelope < 1e-10) this->envelope = 1e-10;

        double normL = bassL / this->envelope;
        double normR = bassR / this->envelope;
        if (normL > 1.0) normL = 1.0;
        if (normL < -1.0) normL = -1.0;
        if (normR > 1.0) normR = 1.0;
        if (normR < -1.0) normR = -1.0;

        double harmonicL = this->harmonics[0].Process(normL) * this->envelope;
        double harmonicR = this->harmonics[1].Process(normR) * this->envelope;

        harmonicL = this->highpass[0].ProcessSample(harmonicL);
        harmonicR = this->highpass[1].ProcessSample(harmonicR);

        samples[i] = samples[i] + harmonicL * static_cast<double>(this->intensity);
        samples[i + 1] = samples[i + 1] + harmonicR * static_cast<double>(this->intensity);

        if (this->originalBassLevel < 1.0f) {
            const double dryL = samples[i] - bassL;
            const double dryR = samples[i + 1] - bassR;
            samples[i] = dryL + bassL * static_cast<double>(this->originalBassLevel);
            samples[i + 1] = dryR + bassR * static_cast<double>(this->originalBassLevel);
        }
    }
}

void PsychoacousticBass::Reset() {
    this->envelope = 1e-10;
    const double sr = static_cast<double>(std::max<uint32_t>(8000u, this->samplingRate));
    // Matches 48 kHz attack (~2.08 ms) and release (~208 ms) across 8..384 kHz!
    this->envAttackCoeff = 1.0 - std::exp(-1.0 / (0.00208 * sr));
    this->envReleaseCoeff = 1.0 - std::exp(-1.0 / (0.208 * sr));
    for (uint32_t ch = 0; ch < 2; ch++) {
        this->lowpass[ch].Reset();
        this->highpass[ch].Reset();
    }
    RefreshFilters();
    ApplyHarmonicCoeffs();
}

void PsychoacousticBass::SetEnable(bool enable) {
    if (this->enabled != enable) {
        // Always reset on any enable/disable transition so internal filter
        // state does not bleed into the dry signal.
        Reset();
        this->enabled = enable;
    }
}

void PsychoacousticBass::SetSamplingRate(uint32_t samplingRate) {
    if (this->samplingRate != samplingRate) {
        this->samplingRate = samplingRate;
        Reset();
    }
}

void PsychoacousticBass::SetCutoff(uint32_t cutoff) {
    if (cutoff < 60) cutoff = 60;
    if (cutoff > 150) cutoff = 150;
    if (this->cutoff != cutoff) {
        this->cutoff = cutoff;
        RefreshFilters();
    }
}

void PsychoacousticBass::SetIntensity(uint32_t intensity) {
    if (intensity > 100) intensity = 100;
    this->intensity = (float) intensity / 100.0f;
}

void PsychoacousticBass::SetHarmonicOrder(uint32_t order) {
    if (order < 2) order = 2;
    if (order > 5) order = 5;
    if (this->harmonicOrder != order) {
        this->harmonicOrder = order;
        ApplyHarmonicCoeffs();
    }
}

void PsychoacousticBass::SetOriginalBassLevel(uint32_t level) {
    if (level > 100) level = 100;
    this->originalBassLevel = (float) level / 100.0f;
}

void PsychoacousticBass::RefreshFilters() {
    for (uint32_t ch = 0; ch < 2; ch++) {
        this->lowpass[ch].RefreshFilter(
            MultiBiquad::FilterType::LOW_PASS,
            0.0,
            (float) this->cutoff,
            this->samplingRate,
            0.717,
            false
        );
        this->highpass[ch].RefreshFilter(
            MultiBiquad::FilterType::HIGH_PASS,
            0.0,
            (float) this->cutoff,
            this->samplingRate,
            0.717,
            false
        );
    }
}

void PsychoacousticBass::ApplyHarmonicCoeffs() {
    const float *coeffs;
    switch (this->harmonicOrder) {
        case 2:
            coeffs = HARMONIC_ORDER_2;
            break;
        case 3:
            coeffs = HARMONIC_ORDER_3;
            break;
        case 4:
            coeffs = HARMONIC_ORDER_4;
            break;
        case 5:
            coeffs = HARMONIC_ORDER_5;
            break;
        default:
            coeffs = HARMONIC_ORDER_3;
            break;
    }
    this->harmonics[0].Reset();
    this->harmonics[1].Reset();
    this->harmonics[0].SetHarmonics(coeffs);
    this->harmonics[1].SetHarmonics(coeffs);
}
