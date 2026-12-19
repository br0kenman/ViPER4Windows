#include "DynamicEQ.h"
#include "../constants.h"
#include <algorithm>
#include <cmath>

static constexpr float GAIN_CHANGE_THRESHOLD = 0.08f;
static constexpr float OVERSHOOT_RANGE_DB = 12.0f;
static constexpr double MIN_ENVELOPE = 1e-20;
static constexpr uint32_t CONTROL_BLOCK_FRAMES = 32;

DynamicEQ::DynamicEQ() {
    this->enable = false;
    this->samplingRate = VIPER_DEFAULT_SAMPLING_RATE;
    this->bandCount = 0;

    for (uint32_t i = 0; i < MAX_BANDS; i++) {
        this->params[i].frequency = 1000.0f;
        this->params[i].q = 1.0f;
        this->params[i].targetGainDb = 0.0f;
        this->params[i].thresholdDb = -24.0f;
        this->params[i].attackMs = 10.0f;
        this->params[i].releaseMs = 100.0f;
        this->params[i].filterType = DYN_PEAK;

        this->state[i].envelopeL = 0.0;
        this->state[i].envelopeR = 0.0;
        this->state[i].smoothedGainDb = 0.0;
        this->state[i].smoothedRatio = 0.0;
        this->state[i].lastAppliedGainDb = 0.0f;
        this->state[i].attackCoeff = 0.0;
        this->state[i].releaseCoeff = 0.0;
    }

    Reset();
}

void DynamicEQ::Process(float *samples, uint32_t size) {
    if (!this->enable || this->bandCount == 0 || size == 0) return;

    const uint32_t frameCount = size * 2;

    for (uint32_t b = 0; b < this->bandCount; b++) {
        const double attackCoeff = this->state[b].attackCoeff;
        const double releaseCoeff = this->state[b].releaseCoeff;
        double envL = this->state[b].envelopeL;
        double envR = this->state[b].envelopeR;
        double smoothedGain = this->state[b].smoothedGainDb;
        double smoothedRatio = this->state[b].smoothedRatio;
        float lastApplied = this->state[b].lastAppliedGainDb;
        const float targetGain = this->params[b].targetGainDb;
        const float threshold = this->params[b].thresholdDb;
        const DynFilterType ftype = this->params[b].filterType;

        const bool isGainModType =
            (ftype == DYN_PEAK || ftype == DYN_LOW_SHELF || ftype == DYN_HIGH_SHELF
             || ftype == DYN_TILT_SHELF);
        const bool isTilt = (ftype == DYN_TILT_SHELF);
        const bool useSidechain = (ftype != DYN_TILT_SHELF);

        // For non-gain filter topologies (LP, HP, BP, Notch), the amount of
        // dynamic blend is scaled by |targetGainDb| / 12 dB (or full 1.0 when
        // targetGainDb == 0 so Notch/LP/HP still work out-of-the-box without
        // requiring users to turn Target Gain away from 0!).
        const double wetDepth =
            (std::fabs(targetGain) < 0.05f)
                ? 1.0
                : std::clamp(std::fabs(static_cast<double>(targetGain)) / 12.0, 0.05, 1.0);
        const bool invertPolarity = (targetGain < -0.05f && ftype == DYN_BAND_PASS);

        for (uint32_t blockStart = 0; blockStart < frameCount;
             blockStart += CONTROL_BLOCK_FRAMES * 2) {
            uint32_t blockEnd = blockStart + CONTROL_BLOCK_FRAMES * 2;
            if (blockEnd > frameCount) blockEnd = frameCount;

            if (isGainModType) {
                const float currentGainDb = static_cast<float>(smoothedGain);
                if (std::fabs(currentGainDb - lastApplied) > GAIN_CHANGE_THRESHOLD) {
                    ConfigureApplicationFilter(b, currentGainDb);
                    lastApplied = currentGainDb;
                }
            }

            for (uint32_t i = blockStart; i < blockEnd; i += 2) {
                const double sL = static_cast<double>(samples[i]);
                const double sR = static_cast<double>(samples[i + 1]);

                // Per-band frequency-selective sidechain detection
                const double detL =
                    useSidechain ? this->sidechainL[b].ProcessSample(sL) : sL;
                const double detR =
                    useSidechain ? this->sidechainR[b].ProcessSample(sR) : sR;

                const double powerL = detL * detL;
                const double powerR = detR * detR;

                const double smoothCoeffL = (powerL > envL) ? attackCoeff : releaseCoeff;
                envL += smoothCoeffL * (powerL - envL);

                const double smoothCoeffR = (powerR > envR) ? attackCoeff : releaseCoeff;
                envR += smoothCoeffR * (powerR - envR);

                double rmsLinear = std::sqrt(std::max(envL, envR));
                if (rmsLinear < MIN_ENVELOPE) rmsLinear = MIN_ENVELOPE;

                const double envelopeDb = 20.0 * std::log10(rmsLinear);
                const double overshoot = envelopeDb - static_cast<double>(threshold);

                double ratio = 0.0;
                if (overshoot > 0.0) {
                    ratio = overshoot / static_cast<double>(OVERSHOOT_RANGE_DB);
                    if (ratio > 1.0) ratio = 1.0;
                }

                const double ratioCoeff =
                    (ratio > smoothedRatio) ? attackCoeff : releaseCoeff;
                smoothedRatio += ratioCoeff * (ratio - smoothedRatio);

                if (isGainModType) {
                    const double desiredGainDb = static_cast<double>(targetGain) * ratio;
                    const double gainCoeff =
                        (std::fabs(desiredGainDb) > std::fabs(smoothedGain))
                            ? attackCoeff
                            : releaseCoeff;
                    smoothedGain += gainCoeff * (desiredGainDb - smoothedGain);

                    double outL = this->applyL[b].ProcessSample(sL);
                    double outR = this->applyR[b].ProcessSample(sR);
                    if (isTilt) {
                        outL = this->tiltHiL[b].ProcessSample(outL);
                        outR = this->tiltHiR[b].ProcessSample(outR);
                    }
                    samples[i] = static_cast<float>(outL);
                    samples[i + 1] = static_cast<float>(outR);
                } else {
                    // Dynamic wet/dry modulation for LP / HP / BP / Notch:
                    // filter stays running continuously (zero zipper noise!)
                    // and blends smoothly according to envelope overshoot.
                    const double filtL = this->applyL[b].ProcessSample(sL);
                    const double filtR = this->applyR[b].ProcessSample(sR);
                    const double mix = smoothedRatio * wetDepth;
                    if (invertPolarity) {
                        // Band Pass with negative gain acts as dynamic band attenuation
                        samples[i] = static_cast<float>(sL - mix * filtL);
                        samples[i + 1] = static_cast<float>(sR - mix * filtR);
                    } else if (ftype == DYN_BAND_PASS) {
                        // Band Pass with positive/zero gain emphasizes the active band
                        samples[i] = static_cast<float>(sL + mix * filtL);
                        samples[i + 1] = static_cast<float>(sR + mix * filtR);
                    } else {
                        // Low Pass, High Pass, Notch: crossfade dry -> filtered
                        samples[i] = static_cast<float>(sL + mix * (filtL - sL));
                        samples[i + 1] = static_cast<float>(sR + mix * (filtR - sR));
                    }
                }
            }
        }

        this->state[b].envelopeL = envL;
        this->state[b].envelopeR = envR;
        this->state[b].smoothedGainDb = smoothedGain;
        this->state[b].smoothedRatio = smoothedRatio;
        this->state[b].lastAppliedGainDb = lastApplied;
    }
}

void DynamicEQ::Reset() {
    for (uint32_t i = 0; i < MAX_BANDS; i++) {
        this->state[i].envelopeL = 0.0;
        this->state[i].envelopeR = 0.0;
        this->state[i].smoothedGainDb = 0.0;
        this->state[i].smoothedRatio = 0.0;
        this->state[i].lastAppliedGainDb = 0.0f;

        this->sidechainL[i].Reset();
        this->sidechainR[i].Reset();
        this->applyL[i].Reset();
        this->applyR[i].Reset();
        this->tiltHiL[i].Reset();
        this->tiltHiR[i].Reset();

        RecalcAttackRelease(i);
        ConfigureSidechainFilter(i);
        ConfigureApplicationFilter(i, 0.0f);
    }
}

void DynamicEQ::SetEnable(bool en) {
    if (this->enable != en) {
        Reset();
        this->enable = en;
    }
}

void DynamicEQ::SetSamplingRate(uint32_t sr) {
    if (this->samplingRate != sr) {
        this->samplingRate = sr;
        Reset();
    }
}

void DynamicEQ::SetBandCount(uint32_t count) {
    if (count > MAX_BANDS) count = MAX_BANDS;
    if (this->bandCount != count) {
        this->bandCount = count;
        Reset();
    }
}

void DynamicEQ::SetBandParam(uint32_t band, int paramType, float value) {
    if (band >= MAX_BANDS) return;

    switch (static_cast<ParamType>(paramType)) {
        case FREQ:
            if (this->params[band].frequency == value) break;
            this->params[band].frequency = std::clamp(value, 20.0f, 20000.0f);
            ConfigureSidechainFilter(band);
            ConfigureApplicationFilter(band, static_cast<float>(this->state[band].smoothedGainDb));
            this->state[band].lastAppliedGainDb =
                static_cast<float>(this->state[band].smoothedGainDb);
            break;
        case Q:
            if (this->params[band].q == value) break;
            this->params[band].q = std::clamp(value, 0.1f, 20.0f);
            ConfigureSidechainFilter(band);
            ConfigureApplicationFilter(band, static_cast<float>(this->state[band].smoothedGainDb));
            this->state[band].lastAppliedGainDb =
                static_cast<float>(this->state[band].smoothedGainDb);
            break;
        case GAIN:
            this->params[band].targetGainDb = std::clamp(value, -24.0f, 24.0f);
            break;
        case THRESHOLD:
            this->params[band].thresholdDb = std::clamp(value, -60.0f, 0.0f);
            break;
        case ATTACK:
            if (this->params[band].attackMs == value) break;
            this->params[band].attackMs = std::clamp(value, 0.1f, 500.0f);
            RecalcAttackRelease(band);
            break;
        case RELEASE:
            if (this->params[band].releaseMs == value) break;
            this->params[band].releaseMs = std::clamp(value, 1.0f, 2000.0f);
            RecalcAttackRelease(band);
            break;
        case FILTER_TYPE: {
            int raw = static_cast<int>(value);
            if (raw < 0 || raw >= DYN_FILTER_COUNT) break;
            const auto mapped = static_cast<DynFilterType>(raw);
            // Guard against unchanged filter type so tweaking other sliders
            // never resets active band gain back to 0 dB (fixes pumping bug!).
            if (this->params[band].filterType == mapped) break;
            this->params[band].filterType = mapped;
            ConfigureSidechainFilter(band);
            ConfigureApplicationFilter(band, 0.0f);
            this->state[band].lastAppliedGainDb = 0.0f;
            break;
        }
    }
}

void DynamicEQ::RecalcAttackRelease(uint32_t band) {
    const double attackSec = static_cast<double>(this->params[band].attackMs) / 1000.0;
    const double releaseSec = static_cast<double>(this->params[band].releaseMs) / 1000.0;
    const double sr = static_cast<double>(this->samplingRate);

    if (attackSec > 0.0 && sr > 0.0) {
        this->state[band].attackCoeff = 1.0 - std::exp(-1.0 / (attackSec * sr));
    } else {
        this->state[band].attackCoeff = 1.0;
    }

    if (releaseSec > 0.0 && sr > 0.0) {
        this->state[band].releaseCoeff = 1.0 - std::exp(-1.0 / (releaseSec * sr));
    } else {
        this->state[band].releaseCoeff = 1.0;
    }
}

void DynamicEQ::ConfigureSidechainFilter(uint32_t band) {
    MultiBiquad::FilterType scType = MultiBiquad::BAND_PASS;
    float scQ = std::clamp(this->params[band].q, 0.5f, 8.0f);
    switch (this->params[band].filterType) {
        case DYN_LOW_SHELF:
        case DYN_HIGH_PASS:
            scType = MultiBiquad::LOW_PASS;
            scQ = 0.707f;
            break;
        case DYN_HIGH_SHELF:
        case DYN_LOW_PASS:
            scType = MultiBiquad::HIGH_PASS;
            scQ = 0.707f;
            break;
        case DYN_PEAK:
        case DYN_BAND_PASS:
        case DYN_NOTCH:
        default:
            scType = MultiBiquad::BAND_PASS;
            break;
    }

    this->sidechainL[band].RefreshFilter(
        scType, 0.0f, this->params[band].frequency, this->samplingRate, scQ, false
    );
    this->sidechainR[band].RefreshFilter(
        scType, 0.0f, this->params[band].frequency, this->samplingRate, scQ, false
    );
    this->sidechainL[band].SanitizeState();
    this->sidechainR[band].SanitizeState();
}

void DynamicEQ::ConfigureApplicationFilter(uint32_t band, float gainDb) {
    const DynFilterType ft = this->params[band].filterType;
    const float freq = this->params[band].frequency;
    const float q = this->params[band].q;

    if (ft == DYN_TILT_SHELF) {
        // Balanced Tilt Shelf: +gainDb/2 High Shelf paired with -gainDb/2 Low Shelf
        // around the pivot frequency (positive gain tilts bright, negative tilts warm).
        const float halfGain = gainDb * 0.5f;
        const float tiltQ = std::clamp(q, 0.3f, 2.0f);
        this->applyL[band].RefreshFilter(
            MultiBiquad::LOW_SHELF, -halfGain, freq, this->samplingRate, tiltQ, false
        );
        this->applyR[band].RefreshFilter(
            MultiBiquad::LOW_SHELF, -halfGain, freq, this->samplingRate, tiltQ, false
        );
        this->tiltHiL[band].RefreshFilter(
            MultiBiquad::HIGH_SHELF, halfGain, freq, this->samplingRate, tiltQ, false
        );
        this->tiltHiR[band].RefreshFilter(
            MultiBiquad::HIGH_SHELF, halfGain, freq, this->samplingRate, tiltQ, false
        );
        this->applyL[band].SanitizeState();
        this->applyR[band].SanitizeState();
        this->tiltHiL[band].SanitizeState();
        this->tiltHiR[band].SanitizeState();
        return;
    }

    MultiBiquad::FilterType mbType = MultiBiquad::PEAK;
    switch (ft) {
        case DYN_PEAK:       mbType = MultiBiquad::PEAK; break;
        case DYN_LOW_SHELF:  mbType = MultiBiquad::LOW_SHELF; break;
        case DYN_HIGH_SHELF: mbType = MultiBiquad::HIGH_SHELF; break;
        case DYN_LOW_PASS:   mbType = MultiBiquad::LOW_PASS; break;
        case DYN_HIGH_PASS:  mbType = MultiBiquad::HIGH_PASS; break;
        case DYN_BAND_PASS:  mbType = MultiBiquad::BAND_PASS; break;
        case DYN_NOTCH:      mbType = MultiBiquad::BAND_STOP; break;
        default:             mbType = MultiBiquad::PEAK; break;
    }

    this->applyL[band].RefreshFilter(mbType, gainDb, freq, this->samplingRate, q, false);
    this->applyR[band].RefreshFilter(mbType, gainDb, freq, this->samplingRate, q, false);
    this->applyL[band].SanitizeState();
    this->applyR[band].SanitizeState();
}
