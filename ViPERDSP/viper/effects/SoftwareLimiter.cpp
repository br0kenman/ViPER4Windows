#include "SoftwareLimiter.h"
#include "../constants.h"
#include <algorithm>
#include <cmath>
#include <cstring>

namespace {
constexpr uint32_t kLookahead = 256;
constexpr float kReleaseTauSec = 0.080f;
constexpr float kDenormFix = 1e-25f;

float CalcReleaseCoeff(uint32_t sr) {
    const float fs = (sr >= 8000u) ? static_cast<float>(sr)
                                   : static_cast<float>(VIPER_DEFAULT_SAMPLING_RATE);
    return 1.0f - std::exp(-1.0f / (kReleaseTauSec * fs));
}

// 4-point Catmull-Rom / cubic Hermite sub-sample interpolator for 4x ISP detection.
// Evaluates exact inter-sample peaks at fractional offsets t = 0.25, 0.50, 0.75.
inline float CubicInterp(float y0, float y1, float y2, float y3, float t) {
    const float a0 = -0.5f * y0 + 1.5f * y1 - 1.5f * y2 + 0.5f * y3;
    const float a1 = y0 - 2.5f * y1 + 2.0f * y2 - 0.5f * y3;
    const float a2 = -0.5f * y0 + 0.5f * y2;
    const float a3 = y1;
    return ((a0 * t + a1) * t + a2) * t + a3;
}
} // namespace

SoftwareLimiter::SoftwareLimiter() :
    gate(0.999999f),
    targetGain(1.0f),
    gainEnvelope(1.0f),
    smoothedGain(1.0f),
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
    lastTruePeakL(0.0f),
    lastTruePeakR(0.0f),
    lastGrDb(0.0f),
    ditherMode(DITHER_OFF),
    rngState(0x9E3779B97F4A7C15ULL),
    errHist{} {
    Reset();
}

float SoftwareLimiter::NextUniformNoise() {
    // xorshift64* -> [-1.0, +1.0)
    uint64_t x = this->rngState;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    this->rngState = x;
    const uint32_t u = static_cast<uint32_t>((x * 0x2545F4914F6CDD1DULL) >> 40);
    return static_cast<float>(u) * (1.0f / 8388608.0f) - 1.0f;
}

float SoftwareLimiter::Detect4xTruePeak(float x, float (&hist)[4]) {
    hist[0] = hist[1];
    hist[1] = hist[2];
    hist[2] = hist[3];
    hist[3] = x;

    float pk = std::max(std::fabs(hist[1]), std::fabs(hist[2]));
    const float s1 = std::fabs(CubicInterp(hist[0], hist[1], hist[2], hist[3], 0.25f));
    const float s2 = std::fabs(CubicInterp(hist[0], hist[1], hist[2], hist[3], 0.50f));
    const float s3 = std::fabs(CubicInterp(hist[0], hist[1], hist[2], hist[3], 0.75f));
    if (s1 > pk) pk = s1;
    if (s2 > pk) pk = s2;
    if (s3 > pk) pk = s3;
    return pk;
}

float SoftwareLimiter::ApplyDither(float sample, int ch) {
    if (this->ditherMode == DITHER_OFF) return sample;

    // Triangular PDF dither = sum of two independent uniform [-0.5, +0.5) sources
    const float tpdf = 0.5f * (NextUniformNoise() + NextUniformNoise());

    if (this->ditherMode == DITHER_TPDF_24) {
        constexpr float kLsb24 = 1.0f / 8388608.0f; // 2^-23
        return sample + tpdf * kLsb24;
    }

    constexpr float kScale16 = 32768.0f;
    constexpr float kInvScale16 = 1.0f / 32768.0f;

    if (this->ditherMode == DITHER_TPDF_16) {
        const float q = std::floor(sample * kScale16 + tpdf + 0.5f) * kInvScale16;
        return std::clamp(q, -1.0f, 1.0f);
    }

    // 3rd-order psychoacoustic E-weighted noise shaping (shifts quantization noise >14 kHz)
    auto &e = this->errHist[ch & 1];
    const float shapedIn =
        sample * kScale16 - (1.623f * e[0] - 0.982f * e[1] + 0.109f * e[2]);
    const float qVal = std::floor(shapedIn + tpdf + 0.5f);
    const float err = qVal - shapedIn;
    e[2] = e[1];
    e[1] = e[0];
    e[0] = std::clamp(err, -2.0f, 2.0f);
    return std::clamp(qVal * kInvScale16, -1.0f, 1.0f);
}

float SoftwareLimiter::Process(float sample) {
    if (!std::isfinite(sample)) sample = 0.0f;

    const uint32_t wi = this->writeIndex;
    const float delayed = this->arr256[wi];
    const float windowPeak = this->arr512[1];

    const float tgtGain = (windowPeak > this->gate) ? (this->gate / windowPeak) : 1.0f;
    const float released =
        this->gainEnvelope + this->releaseCoeff * (1.0f - this->gainEnvelope) + kDenormFix;
    float gain = (tgtGain < released) ? tgtGain : released;
    if (gain > 1.0f) gain = 1.0f;
    this->gainEnvelope = gain;

    const float detPeak = this->truePeakEnabled
        ? Detect4xTruePeak(sample, this->tpHistL)
        : std::fabs(sample);
    uint32_t node = kLookahead + wi;
    this->arr512[node] = detPeak;
    while (node > 1) {
        const uint32_t parent = node >> 1;
        const uint32_t sibling = node ^ 1;
        const float a = this->arr512[node];
        const float b = this->arr512[sibling];
        this->arr512[parent] = (a > b) ? a : b;
        node = parent;
    }
    this->arr256[wi] = sample;
    this->writeIndex = (wi + 1u) & (kLookahead - 1u);

    return ApplyDither(delayed * gain, 0);
}

void SoftwareLimiter::ProcessStereo(float &left, float &right) {
    if (!std::isfinite(left)) left = 0.0f;
    if (!std::isfinite(right)) right = 0.0f;

    const uint32_t wi = this->writeIndex;
    const float delayedL = this->arr256[wi];
    const float delayedR = this->arr256R[wi];
    const float windowPeak = this->arr512[1];

    const float tgtGain = (windowPeak > this->gate) ? (this->gate / windowPeak) : 1.0f;
    const float released =
        this->gainEnvelope + this->releaseCoeff * (1.0f - this->gainEnvelope) + kDenormFix;
    float gain = (tgtGain < released) ? tgtGain : released;
    if (gain > 1.0f) gain = 1.0f;
    this->gainEnvelope = gain;

    // Always track 4x True-Peak for metering, and feed it into the limiter detector
    // when truePeakEnabled is ON so inter-sample peaks NEVER exceed ceiling!
    const float tpL = Detect4xTruePeak(left, this->tpHistL);
    const float tpR = Detect4xTruePeak(right, this->tpHistR);
    const float samplePeak = std::max(std::fabs(left), std::fabs(right));
    const float linkedPeak = this->truePeakEnabled ? std::max(tpL, tpR) : samplePeak;

    uint32_t node = kLookahead + wi;
    this->arr512[node] = linkedPeak;
    while (node > 1) {
        const uint32_t parent = node >> 1;
        const uint32_t sibling = node ^ 1;
        const float a = this->arr512[node];
        const float b = this->arr512[sibling];
        this->arr512[parent] = (a > b) ? a : b;
        node = parent;
    }
    this->arr256[wi] = left;
    this->arr256R[wi] = right;
    this->writeIndex = (wi + 1u) & (kLookahead - 1u);

    const float outL = delayedL * gain;
    const float outR = delayedR * gain;
    this->lastTruePeakL = std::max(tpL * gain, this->lastTruePeakL * 0.9992f);
    this->lastTruePeakR = std::max(tpR * gain, this->lastTruePeakR * 0.9992f);
    this->lastGrDb = (gain < 0.9999f) ? (20.0f * std::log10(std::max(1e-5f, gain))) : 0.0f;

    left = ApplyDither(outL, 0);
    right = ApplyDither(outR, 1);
}

void SoftwareLimiter::Reset() {
    memset(this->arr256, 0, sizeof(this->arr256));
    memset(this->arr256R, 0, sizeof(this->arr256R));
    memset(this->arr512, 0, sizeof(this->arr512));
    memset(this->tpHistL, 0, sizeof(this->tpHistL));
    memset(this->tpHistR, 0, sizeof(this->tpHistR));
    memset(this->errHist, 0, sizeof(this->errHist));
    this->ready = false;
    this->writeIndex = 0;
    this->gainEnvelope = 1.0f;
    this->smoothedGain = 1.0f;
    this->targetGain = 1.0f;
    this->lastTruePeakL = 0.0f;
    this->lastTruePeakR = 0.0f;
    this->lastGrDb = 0.0f;
}

void SoftwareLimiter::SetGate(float g) {
    if (!std::isfinite(g) || g < 0.01f) g = 0.01f;
    if (g > 1.0f) g = 1.0f;
    this->gate = g;
}

void SoftwareLimiter::SetSamplingRate(uint32_t sr) {
    if (this->samplingRate != sr && sr >= 8000u) {
        this->samplingRate = sr;
        this->releaseCoeff = CalcReleaseCoeff(sr);
    }
}

void SoftwareLimiter::SetTruePeakMode(bool enabled) {
    this->truePeakEnabled = enabled;
}

void SoftwareLimiter::SetDitherMode(uint32_t mode) {
    this->ditherMode = (mode <= DITHER_SHAPED_16) ? mode : DITHER_OFF;
}
