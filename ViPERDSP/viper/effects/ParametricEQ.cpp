#include "ParametricEQ.h"
#include "../constants.h"
#include "../utils/simd/SimdDouble.h"
#include <algorithm>
#include <cmath>
#include <complex>
#include <cstring>

namespace {
constexpr double kPi = 3.1415926535897932384626433832795;

// 15-tap linear-phase half-band FIR (Blackman-windowed sinc) for clean 2x Natural-Phase OS.
// Sum of even taps = 0.5 (center), sum of odd taps = 0.5 -> unity DC gain, >70 dB image rejection.
constexpr double kHalfBandTaps[15] = {
    -0.002975, 0.0, 0.016964, 0.0, -0.062857, 0.0, 0.298868,
     0.500000,
     0.298868, 0.0, -0.062857, 0.0, 0.016964, 0.0, -0.002975
};

inline double RunHalfBand15(double x, std::array<double, 15> &h) {
    for (int i = 14; i > 0; --i) h[i] = h[i - 1];
    h[0] = x;
    double acc = h[7] * kHalfBandTaps[7];
    acc += (h[6] + h[8]) * kHalfBandTaps[6];
    acc += (h[4] + h[10]) * kHalfBandTaps[4];
    acc += (h[2] + h[12]) * kHalfBandTaps[2];
    acc += (h[0] + h[14]) * kHalfBandTaps[0];
    return acc;
}

// Butterworth cascaded Q tables for 24 / 36 / 48 dB/oct LP/HP slopes
inline float ButterworthStageQ(uint8_t slope, uint32_t stageIdx, float userQ) {
    if (stageIdx == 0) return std::clamp(userQ, 0.1f, 12.0f);
    switch (slope) {
        case ParametricEQ::SLOPE_24DB: return 0.70710678f;
        case ParametricEQ::SLOPE_36DB: return (stageIdx == 1) ? 0.51763809f : 1.93185165f;
        case ParametricEQ::SLOPE_48DB:
            if (stageIdx == 1) return 0.50979558f;
            if (stageIdx == 2) return 0.89997622f;
            return 2.56291545f;
        default: return 0.70710678f;
    }
}

inline uint8_t ComputeStageCount(uint32_t typeCode, uint8_t slope) {
    if (typeCode == ParametricEQ::TYPE_TILT_SHELF) return 2;
    switch (slope) {
        case ParametricEQ::SLOPE_24DB: return 2;
        case ParametricEQ::SLOPE_36DB: return 3;
        case ParametricEQ::SLOPE_48DB: return 4;
        case ParametricEQ::SLOPE_6DB:
        case ParametricEQ::SLOPE_12DB:
        default: return 1;
    }
}

// Compute exact magnitude |H(e^{jw})| of one single RBJ/1st-order biquad stage.
double EvalSingleStageMag(
    MultiBiquad::FilterType type,
    double freqHz,
    double fc,
    double q,
    double gDb,
    double fs
) {
    if (type == MultiBiquad::ALL_PASS) return 1.0;
    const double safeFc = std::clamp(std::isfinite(fc) ? fc : 1000.0, 10.0, fs * 0.495);
    const double safeQ = std::clamp(std::isfinite(q) ? q : 0.7071067811865476, 0.05, 40.0);
    const double safeG = std::clamp(std::isfinite(gDb) ? gDb : 0.0, -36.0, 36.0);
    const double w0 = 2.0 * kPi * safeFc / fs;
    const double cs = std::cos(w0);
    const double sn = std::sin(w0);
    const double A = std::pow(10.0, safeG / 40.0);
    const double alpha = sn / (2.0 * safeQ);

    double b0 = 1, b1 = 0, b2 = 0, a0 = 1, a1 = 0, a2 = 0;
    switch (type) {
        case MultiBiquad::PEAK:
            b0 = 1.0 + alpha * A; b1 = -2.0 * cs; b2 = 1.0 - alpha * A;
            a0 = 1.0 + alpha / A; a1 = -2.0 * cs; a2 = 1.0 - alpha / A;
            break;
        case MultiBiquad::LOW_SHELF: {
            const double sq = 2.0 * std::sqrt(A) * alpha;
            b0 = A * ((A + 1.0) - (A - 1.0) * cs + sq);
            b1 = 2.0 * A * ((A - 1.0) - (A + 1.0) * cs);
            b2 = A * ((A + 1.0) - (A - 1.0) * cs - sq);
            a0 = (A + 1.0) + (A - 1.0) * cs + sq;
            a1 = -2.0 * ((A - 1.0) + (A + 1.0) * cs);
            a2 = (A + 1.0) + (A - 1.0) * cs - sq;
            break;
        }
        case MultiBiquad::HIGH_SHELF: {
            const double sq = 2.0 * std::sqrt(A) * alpha;
            b0 = A * ((A + 1.0) + (A - 1.0) * cs + sq);
            b1 = -2.0 * A * ((A - 1.0) + (A + 1.0) * cs);
            b2 = A * ((A + 1.0) + (A - 1.0) * cs - sq);
            a0 = (A + 1.0) - (A - 1.0) * cs + sq;
            a1 = 2.0 * ((A - 1.0) - (A + 1.0) * cs);
            a2 = (A + 1.0) - (A - 1.0) * cs - sq;
            break;
        }
        case MultiBiquad::LOW_PASS:
            b0 = (1.0 - cs) * 0.5; b1 = 1.0 - cs; b2 = (1.0 - cs) * 0.5;
            a0 = 1.0 + alpha; a1 = -2.0 * cs; a2 = 1.0 - alpha;
            break;
        case MultiBiquad::HIGH_PASS:
            b0 = (1.0 + cs) * 0.5; b1 = -(1.0 + cs); b2 = (1.0 + cs) * 0.5;
            a0 = 1.0 + alpha; a1 = -2.0 * cs; a2 = 1.0 - alpha;
            break;
        case MultiBiquad::LOW_PASS_6DB: {
            const double k = std::tan(w0 * 0.5);
            b0 = k; b1 = k; b2 = 0.0;
            a0 = k + 1.0; a1 = k - 1.0; a2 = 0.0;
            break;
        }
        case MultiBiquad::HIGH_PASS_6DB: {
            const double k = std::tan(w0 * 0.5);
            b0 = 1.0; b1 = -1.0; b2 = 0.0;
            a0 = k + 1.0; a1 = k - 1.0; a2 = 0.0;
            break;
        }
        case MultiBiquad::BAND_PASS:
            b0 = alpha; b1 = 0.0; b2 = -alpha;
            a0 = 1.0 + alpha; a1 = -2.0 * cs; a2 = 1.0 - alpha;
            break;
        case MultiBiquad::BAND_STOP:
            b0 = 1.0; b1 = -2.0 * cs; b2 = 1.0;
            a0 = 1.0 + alpha; a1 = -2.0 * cs; a2 = 1.0 - alpha;
            break;
        default:
            return 1.0;
    }

    const double w = 2.0 * kPi * freqHz / fs;
    const std::complex<double> z1(std::cos(w), -std::sin(w));
    const std::complex<double> z2 = z1 * z1;
    const std::complex<double> num = b0 + b1 * z1 + b2 * z2;
    const std::complex<double> den = a0 + a1 * z1 + a2 * z2;
    const double d = std::abs(den);
    return (d > 1e-18) ? std::clamp(std::abs(num) / d, 1e-5, 64.0) : 1.0;
}

inline double EffectiveGainDb(const ParametricEQ::BandConfig &cfg, int32_t scalePct, bool invert) {
    const double rawGain = std::isfinite(cfg.gain) ? static_cast<double>(cfg.gain) : 0.0;
    const double mult = (static_cast<double>(scalePct) / 100.0) * (invert ? -1.0 : 1.0);
    return std::clamp(rawGain * mult, -36.0, 36.0);
}

inline bool IsBandActive(const ParametricEQ::BandConfig &c, int32_t scalePct, bool invert) {
    if (!c.enabled) return false;
    if (c.typeCode == ParametricEQ::TYPE_TILT_SHELF) {
        return std::abs(EffectiveGainDb(c, scalePct, invert)) > 1e-3;
    }
    const bool isGainBased =
        (c.type == MultiBiquad::PEAK ||
         c.type == MultiBiquad::LOW_SHELF ||
         c.type == MultiBiquad::HIGH_SHELF);
    if (isGainBased) {
        return std::abs(EffectiveGainDb(c, scalePct, invert)) > 1e-3;
    }
    return true;
}

double ComputeBandMagnitudeAt(
    const ParametricEQ::BandConfig &cfg,
    int32_t scalePct,
    bool invert,
    double freqHz,
    double fs
) {
    if (!IsBandActive(cfg, scalePct, invert)) return 1.0;
    const double gDb = EffectiveGainDb(cfg, scalePct, invert);

    if (cfg.typeCode == ParametricEQ::TYPE_TILT_SHELF) {
        const double tiltQ = std::clamp(static_cast<double>(cfg.q) * 0.55, 0.35, 1.2);
        const double mLo = EvalSingleStageMag(MultiBiquad::LOW_SHELF, freqHz, cfg.frequency, tiltQ, -gDb * 0.5, fs);
        const double mHi = EvalSingleStageMag(MultiBiquad::HIGH_SHELF, freqHz, cfg.frequency, tiltQ, +gDb * 0.5, fs);
        return std::clamp(mLo * mHi, 1e-5, 64.0);
    }

    if (cfg.slope == ParametricEQ::SLOPE_6DB) {
        if (cfg.type == MultiBiquad::LOW_PASS) {
            return EvalSingleStageMag(MultiBiquad::LOW_PASS_6DB, freqHz, cfg.frequency, cfg.q, 0.0, fs);
        }
        if (cfg.type == MultiBiquad::HIGH_PASS) {
            return EvalSingleStageMag(MultiBiquad::HIGH_PASS_6DB, freqHz, cfg.frequency, cfg.q, 0.0, fs);
        }
        if (cfg.type == MultiBiquad::LOW_SHELF || cfg.type == MultiBiquad::HIGH_SHELF) {
            return EvalSingleStageMag(cfg.type, freqHz, cfg.frequency, 0.5, gDb, fs);
        }
    }

    const uint32_t stages = std::clamp<uint32_t>(cfg.stageCount, 1u, ParametricEQ::MAX_STAGES);
    const bool splitGain = (cfg.type == MultiBiquad::PEAK ||
                            cfg.type == MultiBiquad::LOW_SHELF ||
                            cfg.type == MultiBiquad::HIGH_SHELF);
    const double stageGain = splitGain ? (gDb / static_cast<double>(stages)) : gDb;

    double mag = 1.0;
    for (uint32_t s = 0; s < stages; ++s) {
        const double sq = (cfg.type == MultiBiquad::LOW_PASS || cfg.type == MultiBiquad::HIGH_PASS)
            ? static_cast<double>(ButterworthStageQ(cfg.slope, s, cfg.q))
            : static_cast<double>(cfg.q);
        mag *= EvalSingleStageMag(cfg.type, freqHz, cfg.frequency, sq, stageGain, fs);
    }
    return std::clamp(mag, 1e-5, 64.0);
}
} // namespace

ParametricEQ::ParametricEQ() :
    enable(false),
    samplingRate(VIPER_DEFAULT_SAMPLING_RATE),
    bandCount(10),
    phaseMode(PHASE_ZERO_LATENCY),
    gainScalePct(100),
    autoGainEnabled(false),
    invertCurve(false),
    autoGainDb(0.0),
    autoGainTargetLinear(1.0),
    autoGainCurrentLinear(1.0),
    firDirty(true),
    firHasCrossTerms(false),
    firInPos(0),
    firOutReadPos(0),
    firOutCount(0) {
    for (uint32_t i = 0; i < MAX_BANDS; i++) {
        this->configs[i].type = MultiBiquad::PEAK;
        this->configs[i].typeCode = static_cast<uint32_t>(MultiBiquad::PEAK);
        this->configs[i].frequency = 1000.0f;
        this->configs[i].q = 1.0f;
        this->configs[i].gain = 0.0f;
        this->configs[i].channelMode = CH_STEREO;
        this->configs[i].enabled = true;
        this->configs[i].slope = SLOPE_12DB;
        this->configs[i].stageCount = 1;
    }

    this->firFft.Init(kFftSize);
    Reset();
}

ParametricEQ::~ParametricEQ() = default;

void ParametricEQ::RecomputeAutoGain() {
    if (!this->autoGainEnabled) {
        this->autoGainDb = 0.0;
        this->autoGainTargetLinear = 1.0;
        return;
    }
    const double fs = (this->samplingRate >= 8000u) ? static_cast<double>(this->samplingRate) : 48000.0;
    constexpr int kPts = 32;
    const double logLo = std::log(80.0);
    const double logHi = std::log(std::min(8000.0, fs * 0.45));
    double weightedPower = 0.0;
    double weightSum = 0.0;
    for (int i = 0; i < kPts; ++i) {
        const double t = static_cast<double>(i) / static_cast<double>(kPts - 1);
        const double f = std::exp(logLo + t * (logHi - logLo));
        const double w = 1.0 + 0.5 * std::exp(-0.5 * std::pow((std::log10(f) - 3.0) / 0.55, 2.0));
        double magL = 1.0;
        double magR = 1.0;
        for (uint32_t b = 0; b < this->bandCount; ++b) {
            const auto &c = this->configs[b];
            if (!IsBandActive(c, this->gainScalePct, this->invertCurve)) continue;
            const double m = ComputeBandMagnitudeAt(c, this->gainScalePct, this->invertCurve, f, fs);
            if (c.channelMode == CH_STEREO || c.channelMode == CH_MID) {
                magL *= m;
                magR *= m;
            } else if (c.channelMode == CH_LEFT) {
                magL *= m;
            } else if (c.channelMode == CH_RIGHT) {
                magR *= m;
            }
        }
        const double pwr = 0.5 * (magL * magL + magR * magR);
        weightedPower += w * pwr;
        weightSum += w;
    }
    const double avgPwr = (weightSum > 0.0) ? (weightedPower / weightSum) : 1.0;
    const double gainDb = (avgPwr > 1e-6) ? (-10.0 * std::log10(avgPwr)) : 0.0;
    const double clampedDb = std::clamp(gainDb, -18.0, 18.0);
    this->autoGainDb = clampedDb;
    this->autoGainTargetLinear = std::pow(10.0, clampedDb / 20.0);
}

void ParametricEQ::Process(double *samples, uint32_t size) {
    if (!this->enable || size == 0u) return;

    switch (this->phaseMode) {
        case PHASE_NATURAL_2X:
            ProcessNaturalPhase2x(samples, size);
            break;
        case PHASE_LINEAR_FIR:
            ProcessLinearPhaseFir(samples, size);
            break;
        case PHASE_ZERO_LATENCY:
        default:
            ProcessMinimumPhase(samples, size);
            break;
    }

    // Smooth click-free perceptual Auto-Gain trim (tau ~ 15 ms)
    const double target = this->autoGainEnabled ? this->autoGainTargetLinear : 1.0;
    if (std::abs(this->autoGainCurrentLinear - target) > 1e-7 || std::abs(target - 1.0) > 1e-7) {
        const double alpha = 1.0 - std::exp(-1.0 / (0.015 * static_cast<double>(std::max(8000u, this->samplingRate))));
        double g = this->autoGainCurrentLinear;
        for (uint32_t i = 0; i < size * 2u; i += 2u) {
            g += (target - g) * alpha;
            samples[i] *= g;
            samples[i + 1u] *= g;
        }
        this->autoGainCurrentLinear = g;
    }
}

void ParametricEQ::ProcessMinimumPhase(double *samples, uint32_t size) {
    for (uint32_t i = 0; i < size * 2u; i += 2u) {
        double sL = samples[i];
        double sR = samples[i + 1u];

        for (uint32_t b = 0; b < this->bandCount; b++) {
            const auto &cfg = this->configs[b];
            if (!IsBandActive(cfg, this->gainScalePct, this->invertCurve)) continue;
            const uint32_t stages = std::clamp<uint32_t>(cfg.stageCount, 1u, MAX_STAGES);

            switch (cfg.channelMode) {
                case CH_MID: {
                    double mid = 0.5 * (sL + sR);
                    const double side = 0.5 * (sL - sR);
                    for (uint32_t st = 0; st < stages; ++st) {
                        mid = this->biquadsL[b][st].ProcessSample(mid);
                    }
                    sL = mid + side;
                    sR = mid - side;
                    break;
                }
                case CH_SIDE: {
                    const double mid = 0.5 * (sL + sR);
                    double side = 0.5 * (sL - sR);
                    for (uint32_t st = 0; st < stages; ++st) {
                        side = this->biquadsR[b][st].ProcessSample(side);
                    }
                    sL = mid + side;
                    sR = mid - side;
                    break;
                }
                case CH_LEFT:
                    for (uint32_t st = 0; st < stages; ++st) {
                        sL = this->biquadsL[b][st].ProcessSample(sL);
                    }
                    break;
                case CH_RIGHT:
                    for (uint32_t st = 0; st < stages; ++st) {
                        sR = this->biquadsR[b][st].ProcessSample(sR);
                    }
                    break;
                case CH_STEREO:
                default:
                    for (uint32_t st = 0; st < stages; ++st) {
                        MultiBiquad::ProcessStereoPair(
                            this->biquadsL[b][st], this->biquadsR[b][st], sL, sR
                        );
                    }
                    break;
            }
        }

        samples[i] = sL;
        samples[i + 1u] = sR;
    }
}

void ParametricEQ::ProcessNaturalPhase2x(double *samples, uint32_t size) {
    for (uint32_t i = 0; i < size * 2u; i += 2u) {
        double subL[2] = {
            2.0 * RunHalfBand15(samples[i], this->upHistL),
            2.0 * RunHalfBand15(0.0, this->upHistL)
        };
        double subR[2] = {
            2.0 * RunHalfBand15(samples[i + 1u], this->upHistR),
            2.0 * RunHalfBand15(0.0, this->upHistR)
        };

        for (int k = 0; k < 2; ++k) {
            double sL = subL[k];
            double sR = subR[k];
            for (uint32_t b = 0; b < this->bandCount; b++) {
                const auto &cfg = this->configs[b];
                if (!IsBandActive(cfg, this->gainScalePct, this->invertCurve)) continue;
                const uint32_t stages = std::clamp<uint32_t>(cfg.stageCount, 1u, MAX_STAGES);

                switch (cfg.channelMode) {
                    case CH_MID: {
                        double mid = 0.5 * (sL + sR);
                        const double side = 0.5 * (sL - sR);
                        for (uint32_t st = 0; st < stages; ++st) {
                            mid = this->biquads2xL[b][st].ProcessSample(mid);
                        }
                        sL = mid + side;
                        sR = mid - side;
                        break;
                    }
                    case CH_SIDE: {
                        const double mid = 0.5 * (sL + sR);
                        double side = 0.5 * (sL - sR);
                        for (uint32_t st = 0; st < stages; ++st) {
                            side = this->biquads2xR[b][st].ProcessSample(side);
                        }
                        sL = mid + side;
                        sR = mid - side;
                        break;
                    }
                    case CH_LEFT:
                        for (uint32_t st = 0; st < stages; ++st) {
                            sL = this->biquads2xL[b][st].ProcessSample(sL);
                        }
                        break;
                    case CH_RIGHT:
                        for (uint32_t st = 0; st < stages; ++st) {
                            sR = this->biquads2xR[b][st].ProcessSample(sR);
                        }
                        break;
                    case CH_STEREO:
                    default:
                        for (uint32_t st = 0; st < stages; ++st) {
                            MultiBiquad::ProcessStereoPair(
                                this->biquads2xL[b][st], this->biquads2xR[b][st], sL, sR
                            );
                        }
                        break;
                }
            }
            subL[k] = RunHalfBand15(sL, this->dnHistL);
            subR[k] = RunHalfBand15(sR, this->dnHistR);
        }

        samples[i] = subL[0];
        samples[i + 1u] = subR[0];
    }
}

void ParametricEQ::BeginBatchUpdate() {
    this->batchUpdating = true;
}

void ParametricEQ::EndBatchUpdate() {
    if (!this->batchUpdating) return;
    this->batchUpdating = false;
    RecomputeAutoGain();
    if (this->firDirty && this->phaseMode == PHASE_LINEAR_FIR) {
        RebuildLinearPhaseKernels();
    }
}

void ParametricEQ::MarkFirDirtyAndRebuildIfActive() {
    this->firDirty = true;
    if (this->batchUpdating) return;
    // Rebuild immediately off-RT (called under mEngineLock from ParamWatchThread)
    // so the RT audio callback never stalls synthesizing FFT kernels.
    if (this->phaseMode == PHASE_LINEAR_FIR) {
        RebuildLinearPhaseKernels();
    }
}

void ParametricEQ::RebuildLinearPhaseKernels() {
    if (!this->firFft.IsReady()) return;
    const double fs = (this->samplingRate >= 8000u) ? static_cast<double>(this->samplingRate) : 48000.0;

    bool hasCross = false;
    for (uint32_t b = 0; b < this->bandCount; ++b) {
        if (IsBandActive(this->configs[b], this->gainScalePct, this->invertCurve)
            && (this->configs[b].channelMode == CH_MID || this->configs[b].channelMode == CH_SIDE)) {
            hasCross = true;
            break;
        }
    }
    this->firHasCrossTerms = hasCross;

    // Evaluate EXACT ordered 2x2 zero-phase frequency-response matrix [mLL, mLR; mRL, mRR]
    // by left-multiplying each band 0..bandCount-1 in exact index order (matches
    // Minimum-Phase & Natural-Phase 2x even when asymmetric L/R and M/S bands mix!).
    std::array<double, kFreqBins> magLL{}, magLR{}, magRL{}, magRR{};
    for (uint32_t k = 0; k < kFreqBins; ++k) {
        const double f = static_cast<double>(k) * fs / static_cast<double>(kFftSize);
        double mLL = 1.0, mLR = 0.0;
        double mRL = 0.0, mRR = 1.0;
        for (uint32_t b = 0; b < this->bandCount; ++b) {
            const auto &c = this->configs[b];
            if (!IsBandActive(c, this->gainScalePct, this->invertCurve)) continue;
            const double m = ComputeBandMagnitudeAt(c, this->gainScalePct, this->invertCurve, f, fs);
            switch (c.channelMode) {
                case CH_LEFT:
                    mLL *= m;
                    mLR *= m;
                    break;
                case CH_RIGHT:
                    mRL *= m;
                    mRR *= m;
                    break;
                case CH_MID: {
                    const double a = 0.5 * (m + 1.0);
                    const double d = 0.5 * (m - 1.0);
                    const double nLL = a * mLL + d * mRL;
                    const double nLR = a * mLR + d * mRR;
                    const double nRL = d * mLL + a * mRL;
                    const double nRR = d * mLR + a * mRR;
                    mLL = nLL; mLR = nLR; mRL = nRL; mRR = nRR;
                    break;
                }
                case CH_SIDE: {
                    const double a = 0.5 * (1.0 + m);
                    const double d = 0.5 * (1.0 - m);
                    const double nLL = a * mLL + d * mRL;
                    const double nLR = a * mLR + d * mRR;
                    const double nRL = d * mLL + a * mRL;
                    const double nRR = d * mLR + a * mRR;
                    mLL = nLL; mLR = nLR; mRL = nRL; mRR = nRR;
                    break;
                }
                case CH_STEREO:
                default:
                    mLL *= m;
                    mLR *= m;
                    mRL *= m;
                    mRR *= m;
                    break;
            }
        }
        magLL[k] = mLL;
        magRR[k] = mRR;
        if (hasCross) {
            magLR[k] = mLR;
            magRL[k] = mRL;
        }
    }

    auto synthesizeWindowedSpec = [&](
        const std::array<double, kFreqBins> &magRe,
        std::array<double, kFreqBins> &outSpecRe,
        std::array<double, kFreqBins> &outSpecIm
    ) {
        std::array<double, kFreqBins> zeroIm{};
        this->firFft.InverseReal(magRe.data(), zeroIm.data(), this->firOutLScratch.data());

        SimdDouble::ZeroDouble(this->firTimeScratch.data(), kFftSize);
        const int half = static_cast<int>(kFirTaps >> 1);
        for (uint32_t n = 0; n < kFirTaps; ++n) {
            const int srcIdx = (static_cast<int>(n) - half) & static_cast<int>(kFftSize - 1u);
            // Periodic Hann window ensures win[kFirTaps / 2] == 1.0 exact unity at center tap
            const double win = 0.5 * (1.0 - std::cos(2.0 * kPi * static_cast<double>(n) / static_cast<double>(kFirTaps)));
            this->firTimeScratch[n] = this->firOutLScratch[srcIdx] * win;
        }
        this->firFft.ForwardReal(this->firTimeScratch.data(), outSpecRe.data(), outSpecIm.data());
    };

    synthesizeWindowedSpec(magLL, this->firSpecLLRe, this->firSpecLLIm);
    synthesizeWindowedSpec(magRR, this->firSpecRRRe, this->firSpecRRIm);
    if (hasCross) {
        synthesizeWindowedSpec(magLR, this->firSpecLRRe, this->firSpecLRIm);
        synthesizeWindowedSpec(magRL, this->firSpecRLRe, this->firSpecRLIm);
    } else {
        SimdDouble::ZeroDouble(this->firSpecLRRe.data(), kFreqBins);
        SimdDouble::ZeroDouble(this->firSpecLRIm.data(), kFreqBins);
        SimdDouble::ZeroDouble(this->firSpecRLRe.data(), kFreqBins);
        SimdDouble::ZeroDouble(this->firSpecRLIm.data(), kFreqBins);
    }

    this->firDirty = false;
}

void ParametricEQ::ProcessLinearPhaseFir(double *samples, uint32_t size) {
    if (!this->firFft.IsReady()) {
        ProcessMinimumPhase(samples, size);
        return;
    }
    if (this->firDirty) {
        RebuildLinearPhaseKernels();
    }

    constexpr uint32_t qMask = kOutQueueSize - 1u;

    for (uint32_t i = 0; i < size; ++i) {
        this->firInRingL[this->firInPos] = samples[i * 2u];
        this->firInRingR[this->firInPos] = samples[i * 2u + 1u];
        this->firInPos++;

        if (this->firInPos >= kFirTaps) {
            this->firInPos = 0u;

            // Forward FFT L block
            memcpy(this->firTimeScratch.data(), this->firInRingL.data(), kFirTaps * sizeof(double));
            SimdDouble::ZeroDouble(this->firTimeScratch.data() + kFirTaps, kFirTaps);
            this->firFft.ForwardReal(
                this->firTimeScratch.data(), this->firInSpecLRe.data(), this->firInSpecLIm.data()
            );

            // Forward FFT R block
            memcpy(this->firTimeScratch.data(), this->firInRingR.data(), kFirTaps * sizeof(double));
            SimdDouble::ZeroDouble(this->firTimeScratch.data() + kFirTaps, kFirTaps);
            this->firFft.ForwardReal(
                this->firTimeScratch.data(), this->firInSpecRRe.data(), this->firInSpecRIm.data()
            );

            // Fused 2x2 frequency-domain multiply-accumulate (handles L/R + M/S in 1 OLA pass!)
            SimdDouble::ZeroDouble(this->firAccLRe.data(), kFreqBins);
            SimdDouble::ZeroDouble(this->firAccLIm.data(), kFreqBins);
            SimdDouble::ZeroDouble(this->firAccRRe.data(), kFreqBins);
            SimdDouble::ZeroDouble(this->firAccRIm.data(), kFreqBins);

            SimdDouble::ComplexMacPlanarDouble(
                this->firAccLRe.data(), this->firAccLIm.data(),
                this->firInSpecLRe.data(), this->firInSpecLIm.data(),
                this->firSpecLLRe.data(), this->firSpecLLIm.data(),
                kFreqBins
            );
            SimdDouble::ComplexMacPlanarDouble(
                this->firAccRRe.data(), this->firAccRIm.data(),
                this->firInSpecRRe.data(), this->firInSpecRIm.data(),
                this->firSpecRRRe.data(), this->firSpecRRIm.data(),
                kFreqBins
            );
            if (this->firHasCrossTerms) {
                SimdDouble::ComplexMacPlanarDouble(
                    this->firAccLRe.data(), this->firAccLIm.data(),
                    this->firInSpecRRe.data(), this->firInSpecRIm.data(),
                    this->firSpecLRRe.data(), this->firSpecLRIm.data(),
                    kFreqBins
                );
                SimdDouble::ComplexMacPlanarDouble(
                    this->firAccRRe.data(), this->firAccRIm.data(),
                    this->firInSpecLRe.data(), this->firInSpecLIm.data(),
                    this->firSpecRLRe.data(), this->firSpecRLIm.data(),
                    kFreqBins
                );
            }

            // Inverse FFT L & R + exact overlap-add into circular output queue
            this->firFft.InverseReal(
                this->firAccLRe.data(), this->firAccLIm.data(), this->firOutLScratch.data()
            );
            this->firFft.InverseReal(
                this->firAccRRe.data(), this->firAccRIm.data(), this->firOutRScratch.data()
            );

            for (uint32_t k = 0; k < kFirTaps; ++k) {
                const uint32_t wIdx = (this->firOutReadPos + this->firOutCount) & qMask;
                this->firOutQueueL[wIdx] = this->firOutLScratch[k] + this->firOverlapL[k];
                this->firOutQueueR[wIdx] = this->firOutRScratch[k] + this->firOverlapR[k];
                this->firOverlapL[k] = this->firOutLScratch[k + kFirTaps];
                this->firOverlapR[k] = this->firOutRScratch[k + kFirTaps];
                if (this->firOutCount < kOutQueueSize) {
                    this->firOutCount++;
                }
            }
        }

        if (this->firOutCount > 0u) {
            samples[i * 2u] = this->firOutQueueL[this->firOutReadPos];
            samples[i * 2u + 1u] = this->firOutQueueR[this->firOutReadPos];
            this->firOutReadPos = (this->firOutReadPos + 1u) & qMask;
            this->firOutCount--;
        } else {
            samples[i * 2u] = 0.0;
            samples[i * 2u + 1u] = 0.0;
        }
    }
}

void ParametricEQ::Reset() {
    for (uint32_t i = 0; i < MAX_BANDS; i++) {
        for (uint32_t s = 0; s < MAX_STAGES; ++s) {
            this->biquadsL[i][s].Reset();
            this->biquadsR[i][s].Reset();
            this->biquads2xL[i][s].Reset();
            this->biquads2xR[i][s].Reset();
        }
        RefreshBand(i);
    }
    this->upHistL.fill(0.0);
    this->upHistR.fill(0.0);
    this->dnHistL.fill(0.0);
    this->dnHistR.fill(0.0);
    this->firInRingL.fill(0.0);
    this->firInRingR.fill(0.0);
    this->firOverlapL.fill(0.0);
    this->firOverlapR.fill(0.0);
    this->firOutQueueL.fill(0.0);
    this->firOutQueueR.fill(0.0);
    this->firInPos = 0;
    this->firOutReadPos = 0;
    this->firOutCount = 0;
    RecomputeAutoGain();
    this->autoGainCurrentLinear = this->autoGainEnabled ? this->autoGainTargetLinear : 1.0;
    MarkFirDirtyAndRebuildIfActive();
}

void ParametricEQ::SetEnable(bool enable) {
    if (this->enable != enable) {
        Reset();
        this->enable = enable;
    }
}

void ParametricEQ::SetSamplingRate(uint32_t samplingRate) {
    if (this->samplingRate != samplingRate) {
        this->samplingRate = samplingRate;
        RefreshAllBands();
    }
}

void ParametricEQ::SetBandCount(uint32_t count) {
    if (count > MAX_BANDS) count = MAX_BANDS;
    if (this->bandCount != count) {
        this->bandCount = count;
        RecomputeAutoGain();
        MarkFirDirtyAndRebuildIfActive();
    }
}

void ParametricEQ::SetBand(uint32_t band, MultiBiquad::FilterType type, float frequency, float q, float gain) {
    SetBandTypeCode(band, static_cast<uint32_t>(type), frequency, q, gain);
}

void ParametricEQ::SetBandTypeCode(uint32_t band, uint32_t typeCode, float frequency, float q, float gain) {
    if (band >= MAX_BANDS) return;
    const uint32_t safeCode = (typeCode <= TYPE_TILT_SHELF) ? typeCode : static_cast<uint32_t>(MultiBiquad::PEAK);
    const MultiBiquad::FilterType mappedType = (safeCode <= static_cast<uint32_t>(MultiBiquad::HIGH_SHELF))
        ? static_cast<MultiBiquad::FilterType>(safeCode)
        : MultiBiquad::HIGH_SHELF;

    const float safeFreq = std::clamp(std::isfinite(frequency) ? frequency : 1000.0f, 1.0f, 384000.0f);
    const float safeQ = std::clamp(std::isfinite(q) ? q : 0.70710678f, 0.05f, 40.0f);
    const float safeGain = std::clamp(std::isfinite(gain) ? gain : 0.0f, -60.0f, 60.0f);

    if (this->configs[band].typeCode == safeCode &&
        this->configs[band].frequency == safeFreq &&
        this->configs[band].q == safeQ &&
        this->configs[band].gain == safeGain) {
        return;
    }

    this->configs[band].type = mappedType;
    this->configs[band].typeCode = safeCode;
    this->configs[band].frequency = safeFreq;
    this->configs[band].q = safeQ;
    this->configs[band].gain = safeGain;

    RefreshBand(band);
    if (!this->batchUpdating) {
        RecomputeAutoGain();
    }
    MarkFirDirtyAndRebuildIfActive();
}

void ParametricEQ::SetBandChannelMode(uint32_t band, uint32_t mode) {
    if (band >= MAX_BANDS) return;
    const ChannelMode cm = (mode <= CH_RIGHT) ? static_cast<ChannelMode>(mode) : CH_STEREO;
    if (this->configs[band].channelMode == cm) return;
    this->configs[band].channelMode = cm;
    for (uint32_t s = 0; s < MAX_STAGES; ++s) {
        this->biquadsL[band][s].ClearState();
        this->biquadsR[band][s].ClearState();
        this->biquads2xL[band][s].ClearState();
        this->biquads2xR[band][s].ClearState();
    }
    RecomputeAutoGain();
    MarkFirDirtyAndRebuildIfActive();
}

void ParametricEQ::SetBandEnabled(uint32_t band, bool enabled) {
    if (band >= MAX_BANDS) return;
    if (this->configs[band].enabled == enabled) return;
    this->configs[band].enabled = enabled;
    if (!enabled) {
        for (uint32_t s = 0; s < MAX_STAGES; ++s) {
            this->biquadsL[band][s].ClearState();
            this->biquadsR[band][s].ClearState();
            this->biquads2xL[band][s].ClearState();
            this->biquads2xR[band][s].ClearState();
        }
    }
    RecomputeAutoGain();
    MarkFirDirtyAndRebuildIfActive();
}

void ParametricEQ::SetBandSlope(uint32_t band, uint8_t slope) {
    if (band >= MAX_BANDS) return;
    const uint8_t safeSlope = (slope <= SLOPE_48DB) ? slope : SLOPE_12DB;
    if (this->configs[band].slope == safeSlope) return;
    this->configs[band].slope = safeSlope;
    RefreshBand(band);
    RecomputeAutoGain();
    MarkFirDirtyAndRebuildIfActive();
}

void ParametricEQ::SetPhaseMode(uint32_t mode) {
    const PhaseMode pm = (mode <= PHASE_LINEAR_FIR) ? static_cast<PhaseMode>(mode) : PHASE_ZERO_LATENCY;
    if (this->phaseMode == pm) return;
    this->phaseMode = pm;
    Reset();
}

void ParametricEQ::SetProMasteringOptions(int32_t scalePct, bool autoGain, bool invert) {
    const int32_t safeScale = std::clamp(scalePct, -200, 200);
    if (this->gainScalePct == safeScale &&
        this->autoGainEnabled == autoGain &&
        this->invertCurve == invert) {
        return;
    }
    const bool coeffsChanged = (this->gainScalePct != safeScale) || (this->invertCurve != invert);
    this->gainScalePct = safeScale;
    this->autoGainEnabled = autoGain;
    this->invertCurve = invert;
    if (coeffsChanged) {
        RefreshAllBands();
    } else {
        RecomputeAutoGain();
    }
}

bool ParametricEQ::GetBandConfig(uint32_t band, BandConfig &outConfig) const {
    if (band >= this->bandCount || band >= MAX_BANDS) return false;
    outConfig = this->configs[band];
    return true;
}

void ParametricEQ::RefreshAllBands() {
    for (uint32_t i = 0; i < MAX_BANDS; ++i) {
        RefreshBand(i);
    }
    RecomputeAutoGain();
    MarkFirDirtyAndRebuildIfActive();
}

void ParametricEQ::RefreshBand(uint32_t band) {
    auto &cfg = this->configs[band];
    const float effGain = static_cast<float>(EffectiveGainDb(cfg, this->gainScalePct, this->invertCurve));
    float freq = cfg.frequency;
    if (freq >= (this->samplingRate / 2.0f)) {
        freq = (this->samplingRate / 2.0f) - 1.0f;
    }
    if (freq <= 1.0f) {
        freq = 1.0f;
    }

    const uint8_t stages = ComputeStageCount(cfg.typeCode, cfg.slope);
    cfg.stageCount = stages;

    auto applyStage = [&](uint32_t st, MultiBiquad::FilterType ft, float g, float q) {
        this->biquadsL[band][st].RefreshFilter(ft, g, freq, this->samplingRate, q, false);
        this->biquadsR[band][st].RefreshFilter(ft, g, freq, this->samplingRate, q, false);
        this->biquads2xL[band][st].RefreshFilter(ft, g, freq, this->samplingRate * 2u, q, false);
        this->biquads2xR[band][st].RefreshFilter(ft, g, freq, this->samplingRate * 2u, q, false);
        this->biquadsL[band][st].SanitizeState();
        this->biquadsR[band][st].SanitizeState();
        this->biquads2xL[band][st].SanitizeState();
        this->biquads2xR[band][st].SanitizeState();
    };

    if (cfg.typeCode == TYPE_TILT_SHELF) {
        const float tiltQ = std::clamp(cfg.q * 0.55f, 0.35f, 1.2f);
        applyStage(0, MultiBiquad::LOW_SHELF, -effGain * 0.5f, tiltQ);
        applyStage(1, MultiBiquad::HIGH_SHELF, +effGain * 0.5f, tiltQ);
        return;
    }

    if (cfg.slope == SLOPE_6DB) {
        if (cfg.type == MultiBiquad::LOW_PASS) {
            applyStage(0, MultiBiquad::LOW_PASS_6DB, 0.0f, cfg.q);
            return;
        }
        if (cfg.type == MultiBiquad::HIGH_PASS) {
            applyStage(0, MultiBiquad::HIGH_PASS_6DB, 0.0f, cfg.q);
            return;
        }
        if (cfg.type == MultiBiquad::LOW_SHELF || cfg.type == MultiBiquad::HIGH_SHELF) {
            applyStage(0, cfg.type, effGain, 0.5f);
            return;
        }
    }

    const bool splitGain = (cfg.type == MultiBiquad::PEAK ||
                            cfg.type == MultiBiquad::LOW_SHELF ||
                            cfg.type == MultiBiquad::HIGH_SHELF);
    const float stageGain = splitGain ? (effGain / static_cast<float>(stages)) : effGain;

    for (uint32_t st = 0; st < stages; ++st) {
        const float sq = (cfg.type == MultiBiquad::LOW_PASS || cfg.type == MultiBiquad::HIGH_PASS)
            ? ButterworthStageQ(cfg.slope, st, cfg.q)
            : cfg.q;
        applyStage(st, cfg.type, stageGain, sq);
    }
}
