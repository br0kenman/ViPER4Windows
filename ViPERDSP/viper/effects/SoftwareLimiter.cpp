#include "SoftwareLimiter.h"
#include "../constants.h"
#include <algorithm>
#include <cmath>
#include <cstring>

namespace {
constexpr uint32_t kLookahead = 256;
constexpr double kReleaseTauSec = 0.080;
constexpr double kDenormFix = 1e-30;

double CalcReleaseCoeff(uint32_t sr) {
    const double fs = (sr >= 8000u) ? static_cast<double>(sr)
                                    : static_cast<double>(VIPER_DEFAULT_SAMPLING_RATE);
    return 1.0 - std::exp(-1.0 / (kReleaseTauSec * fs));
}

double CalcTpMeterDecay(uint32_t sr) {
    const double fs = (sr >= 8000u) ? static_cast<double>(sr)
                                    : static_cast<double>(VIPER_DEFAULT_SAMPLING_RATE);
    return std::exp(-1.0 / (0.025 * fs));
}

// 4-point Catmull-Rom / cubic Hermite sub-sample interpolator for 4x ISP detection.
inline double CubicInterp(double y0, double y1, double y2, double y3, double t) {
    const double a0 = -0.5 * y0 + 1.5 * y1 - 1.5 * y2 + 0.5 * y3;
    const double a1 = y0 - 2.5 * y1 + 2.0 * y2 - 0.5 * y3;
    const double a2 = -0.5 * y0 + 0.5 * y2;
    const double a3 = y1;
    return ((a0 * t + a1) * t + a2) * t + a3;
}
} // namespace

SoftwareLimiter::SoftwareLimiter() :
    gate(0.999999),
    targetGain(1.0),
    gainEnvelope(1.0),
    smoothedGain(1.0),
    releaseCoeff(CalcReleaseCoeff(VIPER_DEFAULT_SAMPLING_RATE)),
    arr256{},
    arr256R{},
    arr512{},
    writeIndex(0),
    samplingRate(VIPER_DEFAULT_SAMPLING_RATE),
    ready(false),
    truePeakEnabled(false),
    tpHistL{},
    tpHistR{},
    postTpHistL{},
    postTpHistR{},
    tpMeterDecay(CalcTpMeterDecay(VIPER_DEFAULT_SAMPLING_RATE)),
    lastTruePeakL(0.0),
    lastTruePeakR(0.0),
    lastGrDb(0.0),
    ditherMode(DITHER_OFF),
    rngState(0x9E3779B97F4A7C15ULL),
    errHist{} {
    Reset();
}

double SoftwareLimiter::NextUniformNoise() {
    // xorshift64* -> [-1.0, +1.0) with full 53-bit double precision
    uint64_t x = this->rngState;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    this->rngState = x;
    const uint64_t u = (x * 0x2545F4914F6CDD1DULL) >> 11;
    return static_cast<double>(u) * (1.0 / 4503599627370496.0) - 1.0;
}

double SoftwareLimiter::Detect4xTruePeak(double x, double (&hist)[4]) {
    hist[0] = hist[1];
    hist[1] = hist[2];
    hist[2] = hist[3];
    hist[3] = x;

    double pk = std::max(std::fabs(hist[1]), std::fabs(hist[2]));
    const double s1 = std::fabs(CubicInterp(hist[0], hist[1], hist[2], hist[3], 0.25));
    const double s2 = std::fabs(CubicInterp(hist[0], hist[1], hist[2], hist[3], 0.50));
    const double s3 = std::fabs(CubicInterp(hist[0], hist[1], hist[2], hist[3], 0.75));
    if (s1 > pk) pk = s1;
    if (s2 > pk) pk = s2;
    if (s3 > pk) pk = s3;
    return pk;
}

double SoftwareLimiter::ApplyDither(double sample, int ch) {
    if (this->ditherMode == DITHER_OFF) return sample;

    // Triangular PDF dither = sum of two independent uniform [-0.5, +0.5) sources
    const double tpdf = 0.5 * (NextUniformNoise() + NextUniformNoise());

    if (this->ditherMode == DITHER_TPDF_24) {
        constexpr double kLsb24 = 1.0 / 8388608.0; // 2^-23
        return sample + tpdf * kLsb24;
    }

    constexpr double kScale16 = 32768.0;
    constexpr double kInvScale16 = 1.0 / 32768.0;

    if (this->ditherMode == DITHER_TPDF_16) {
        const double q = std::floor(sample * kScale16 + tpdf + 0.5) * kInvScale16;
        return std::clamp(q, -1.0, 1.0);
    }

    // 3rd-order psychoacoustic E-weighted noise shaping (shifts quantization noise >14 kHz)
    auto &e = this->errHist[ch & 1];
    const double shapedIn =
        sample * kScale16 - (1.623 * e[0] - 0.982 * e[1] + 0.109 * e[2]);
    const double qVal = std::floor(shapedIn + tpdf + 0.5);
    const double err = qVal - shapedIn;
    e[2] = e[1];
    e[1] = e[0];
    e[0] = std::clamp(err, -2.0, 2.0);
    return std::clamp(qVal * kInvScale16, -1.0, 1.0);
}

double SoftwareLimiter::Process(double sample) {
    if (!std::isfinite(sample)) sample = 0.0;

    const uint32_t wi = this->writeIndex;
    const double delayed = this->arr256[wi];
    const double windowPeak = this->arr512[1];

    const double tgtGain = (windowPeak > this->gate) ? (this->gate / windowPeak) : 1.0;
    const double released =
        this->gainEnvelope + this->releaseCoeff * (1.0 - this->gainEnvelope) + kDenormFix;
    double gain = (tgtGain < released) ? tgtGain : released;
    if (gain > 1.0) gain = 1.0;
    this->gainEnvelope = gain;

    const double detPeak = this->truePeakEnabled
        ? Detect4xTruePeak(sample, this->tpHistL)
        : std::fabs(sample);
    uint32_t node = kLookahead + wi;
    this->arr512[node] = detPeak;
    while (node > 1) {
        const uint32_t parent = node >> 1;
        const uint32_t sibling = node ^ 1;
        const double a = this->arr512[node];
        const double b = this->arr512[sibling];
        this->arr512[parent] = (a > b) ? a : b;
        node = parent;
    }
    this->arr256[wi] = sample;
    this->writeIndex = (wi + 1u) & (kLookahead - 1u);

    return ApplyDither(delayed * gain, 0);
}

void SoftwareLimiter::ProcessStereo(double &left, double &right) {
    if (!std::isfinite(left)) left = 0.0;
    if (!std::isfinite(right)) right = 0.0;

    const uint32_t wi = this->writeIndex;
    const double delayedL = this->arr256[wi];
    const double delayedR = this->arr256R[wi];
    const double windowPeak = this->arr512[1];

    const double tgtGain = (windowPeak > this->gate) ? (this->gate / windowPeak) : 1.0;
    const double released =
        this->gainEnvelope + this->releaseCoeff * (1.0 - this->gainEnvelope) + kDenormFix;
    double gain = (tgtGain < released) ? tgtGain : released;
    if (gain > 1.0) gain = 1.0;
    this->gainEnvelope = gain;

    const double tpL = Detect4xTruePeak(left, this->tpHistL);
    const double tpR = Detect4xTruePeak(right, this->tpHistR);
    const double samplePeak = std::max(std::fabs(left), std::fabs(right));
    const double linkedPeak = this->truePeakEnabled ? std::max(tpL, tpR) : samplePeak;

    uint32_t node = kLookahead + wi;
    this->arr512[node] = linkedPeak;
    while (node > 1) {
        const uint32_t parent = node >> 1;
        const uint32_t sibling = node ^ 1;
        const double a = this->arr512[node];
        const double b = this->arr512[sibling];
        this->arr512[parent] = (a > b) ? a : b;
        node = parent;
    }
    this->arr256[wi] = left;
    this->arr256R[wi] = right;
    this->writeIndex = (wi + 1u) & (kLookahead - 1u);

    const double outL = delayedL * gain;
    const double outR = delayedR * gain;
    const double postTpL = Detect4xTruePeak(outL, this->postTpHistL);
    const double postTpR = Detect4xTruePeak(outR, this->postTpHistR);
    this->lastTruePeakL = std::max(postTpL, this->lastTruePeakL * this->tpMeterDecay);
    this->lastTruePeakR = std::max(postTpR, this->lastTruePeakR * this->tpMeterDecay);
    this->lastGrDb = (gain < 0.9999) ? (20.0 * std::log10(std::max(1e-6, gain))) : 0.0;

    left = ApplyDither(outL, 0);
    right = ApplyDither(outR, 1);
}

void SoftwareLimiter::Reset() {
    memset(this->arr256, 0, sizeof(this->arr256));
    memset(this->arr256R, 0, sizeof(this->arr256R));
    memset(this->arr512, 0, sizeof(this->arr512));
    memset(this->tpHistL, 0, sizeof(this->tpHistL));
    memset(this->tpHistR, 0, sizeof(this->tpHistR));
    memset(this->postTpHistL, 0, sizeof(this->postTpHistL));
    memset(this->postTpHistR, 0, sizeof(this->postTpHistR));
    memset(this->errHist, 0, sizeof(this->errHist));
    this->ready = false;
    this->writeIndex = 0;
    this->gainEnvelope = 1.0;
    this->smoothedGain = 1.0;
    this->targetGain = 1.0;
    this->lastTruePeakL = 0.0;
    this->lastTruePeakR = 0.0;
    this->lastGrDb = 0.0;
}

void SoftwareLimiter::SetGate(float g) {
    if (!std::isfinite(g) || g < 0.01f) g = 0.01f;
    if (g > 1.0f) g = 1.0f;
    this->gate = static_cast<double>(g);
}

void SoftwareLimiter::SetSamplingRate(uint32_t sr) {
    if (this->samplingRate != sr && sr >= 8000u) {
        this->samplingRate = sr;
        this->releaseCoeff = CalcReleaseCoeff(sr);
        this->tpMeterDecay = CalcTpMeterDecay(sr);
    }
}

void SoftwareLimiter::SetTruePeakMode(bool enabled) {
    this->truePeakEnabled = enabled;
}

void SoftwareLimiter::SetDitherMode(uint32_t mode) {
    this->ditherMode = (mode <= DITHER_SHAPED_16) ? mode : DITHER_OFF;
}
