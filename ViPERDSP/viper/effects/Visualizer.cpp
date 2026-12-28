#include "Visualizer.h"
#include <algorithm>
#include <cmath>
#include <cstring>

namespace {
constexpr float kPi = 3.14159265358979323846f;
// Crossfade frequency bounds across hybrid multi-resolution FFT tiers:
// - Deep sub-bass (<= 38 Hz): Long tier (e.g. 64K -> 0.73 Hz/bin)
// - Kick & bass punch (55..220 Hz): Mid tier (~21 ms asymmetric peak latency)
// - Vocals, snares & highs (>= 320 Hz): Fast tier (~10.7 ms asymmetric peak latency)
constexpr float kLongToMidLoHz = 38.0f;
constexpr float kLongToMidHiHz = 55.0f;
constexpr float kMidToFastLoHz = 220.0f;
constexpr float kMidToFastHiHz = 320.0f;
} // namespace

int Visualizer::sizeToIndex(int fftSize) {
    if (fftSize <= 1024) return 0;
    if (fftSize <= 2048) return 1;
    if (fftSize <= 4096) return 2;
    if (fftSize <= 8192) return 3;
    if (fftSize <= 16384) return 4;
    if (fftSize <= 32768) return 5;
    return 6;
}

void Visualizer::resolveTierSizes(
    int requestedFftSize,
    int sampleRate,
    int &outFastSize,
    int &outMidSize,
    int &outLongSize
) {
    const int sr = std::max(8000, sampleRate);
    // Keep ~42.7 ms Fast window (~10.7 ms asymmetric peak latency) and ~85.3 ms Mid
    // window (~21.3 ms asymmetric peak latency) automatically across 44.1..768 kHz,
    // capping baseFast at 16384 so midSize <= 32768 and 64K remains interleaved at 768 kHz.
    int baseFast = 2048;
    if (sr > 52000) baseFast = 4096;
    if (sr > 104000) baseFast = 8192;
    if (sr > 208000) baseFast = 16384;

    outLongSize = requestedFftSize;
    outFastSize = std::min(requestedFftSize, baseFast);
    outMidSize = std::min(requestedFftSize, std::min(MAX_FFT_SIZE / 2, baseFast * 2));
}

Visualizer::Visualizer(bool storeComplexForMs) :
    m_storeComplexForMs(storeComplexForMs),
    m_fftIn(nullptr),
    m_fftOut(nullptr),
    m_fftOutFast(nullptr),
    m_fftOutMid(nullptr),
    m_fftWork(nullptr),
    m_lastMsLongEpoch(0),
    m_hasLongMsValid(false),
    m_inputBufferPos(0),
    m_requestedSizeIdx(sizeToIndex(DEFAULT_FFT_SIZE)),
    m_longPhaseOffset(0),
    m_hopIndex(0u),
    m_lastFastSize(DEFAULT_FFT_SIZE),
    m_lastMidSize(DEFAULT_FFT_SIZE),
    m_lastLongSize(DEFAULT_FFT_SIZE),
    m_lastSampleRate(48000),
    m_lastRequestedFftSize(DEFAULT_FFT_SIZE),
    m_longEpoch(0),
    m_hasLongValid(false),
    m_hopCounter(0),
    m_hasValidFft(false) {
    m_fftIn = static_cast<float *>(pffft_aligned_malloc(MAX_FFT_SIZE * sizeof(float)));
    m_fftOut = static_cast<float *>(pffft_aligned_malloc(MAX_FFT_SIZE * sizeof(float)));
    m_fftWork = static_cast<float *>(pffft_aligned_malloc(MAX_FFT_SIZE * sizeof(float)));
    if (m_storeComplexForMs) {
        m_fftOutFast = static_cast<float *>(pffft_aligned_malloc((MAX_FFT_SIZE / 2) * sizeof(float)));
        m_fftOutMid = static_cast<float *>(pffft_aligned_malloc(MAX_FFT_SIZE * sizeof(float)));
        m_msMidScratch.resize(MAX_FFT_SIZE / 2 + 1, 0.0f);
        m_msSideScratch.resize(MAX_FFT_SIZE / 2 + 1, 0.0f);
    }

    m_inputBuffer.resize(MAX_FFT_SIZE, 0.0f);
    m_magnitudes.resize(MAX_FFT_SIZE / 2 + 1, 0.0f);
    if (m_fftOut) memset(m_fftOut, 0, MAX_FFT_SIZE * sizeof(float));
    if (m_fftOutFast) memset(m_fftOutFast, 0, (MAX_FFT_SIZE / 2) * sizeof(float));
    if (m_fftOutMid) memset(m_fftOutMid, 0, MAX_FFT_SIZE * sizeof(float));

    // Pre-allocate all 7 PFFFT plans and right-skewed asymmetric Hann windows
    // (75% rising / 25% falling) up front so live resolution switches incur
    // ZERO allocations, clean sidelobe rejection, 2x lower group delay, and
    // exact 0.00 dB coherent gain calibration!
    for (int idx = 0; idx < NUM_FFT_SIZES; ++idx) {
        const int sz = kFftSizes[idx];
        m_pffftSetups[idx] = pffft_new_setup(sz, PFFFT_REAL);
        m_asymWindows[idx].resize(sz);
        const int peakIdx = std::clamp(static_cast<int>(roundf(0.75f * (sz - 1))), 1, sz - 2);
        const float riseDen = static_cast<float>(peakIdx);
        const float fallDen = static_cast<float>((sz - 1) - peakIdx);
        double winSum = 0.0;
        for (int i = 0; i < sz; ++i) {
            float w = 0.0f;
            if (i < peakIdx) {
                w = 0.5f * (1.0f - cosf(kPi * static_cast<float>(i) / riseDen));
            } else {
                w = 0.5f * (1.0f + cosf(kPi * static_cast<float>(i - peakIdx) / fallDen));
            }
            m_asymWindows[idx][i] = w;
            winSum += static_cast<double>(w);
        }
        m_windowNormFactors[idx] = (winSum > 1e-6) ? static_cast<float>(2.0 / winSum) : (4.0f / static_cast<float>(sz));
    }

    for (int i = 0; i < NUM_BANDS; ++i) {
        m_bands[i] = 0.0f;
        m_peaks[i] = 0.0f;
        m_peakHoldTimers[i] = 0;
    }
}

Visualizer::~Visualizer() {
    for (int idx = 0; idx < NUM_FFT_SIZES; ++idx) {
        if (m_pffftSetups[idx]) {
            pffft_destroy_setup(m_pffftSetups[idx]);
            m_pffftSetups[idx] = nullptr;
        }
    }
    if (m_fftIn) pffft_aligned_free(m_fftIn);
    if (m_fftOut) pffft_aligned_free(m_fftOut);
    if (m_fftOutFast) pffft_aligned_free(m_fftOutFast);
    if (m_fftOutMid) pffft_aligned_free(m_fftOutMid);
    if (m_fftWork) pffft_aligned_free(m_fftWork);
}

void Visualizer::setFftSize(int fftSize) {
    if (fftSize <= 0) return;
    m_requestedSizeIdx.store(sizeToIndex(fftSize), std::memory_order_relaxed);
}

int Visualizer::getFftSize() const {
    const int idx = std::clamp(
        m_requestedSizeIdx.load(std::memory_order_relaxed), 0, NUM_FFT_SIZES - 1
    );
    return kFftSizes[idx];
}

void Visualizer::setLongTierPhaseOffset(int offset) {
    m_longPhaseOffset = std::max(0, offset);
}

void Visualizer::reset() {
    m_inputBufferPos = 0;
    m_hopCounter = 0;
    m_hopIndex = 0u;
    m_hasValidFft = false;
    m_hasLongValid = false;
    m_longEpoch = 0;
    m_lastMsLongEpoch = 0;
    m_hasLongMsValid = false;
    m_cachedLongBands.fill(0.0f);
    m_cachedLongMid.fill(0.0f);
    m_cachedLongSide.fill(0.0f);
    for (int i = 0; i < NUM_BANDS; ++i) {
        m_bands[i] = 0.0f;
        m_peaks[i] = 0.0f;
        m_peakHoldTimers[i] = 0;
    }
    std::fill(m_inputBuffer.begin(), m_inputBuffer.end(), 0.0f);
    if (m_fftOut) memset(m_fftOut, 0, MAX_FFT_SIZE * sizeof(float));
    if (m_fftOutFast) memset(m_fftOutFast, 0, (MAX_FFT_SIZE / 2) * sizeof(float));
    if (m_fftOutMid) memset(m_fftOutMid, 0, MAX_FFT_SIZE * sizeof(float));
}

bool Visualizer::process(
    float *samples, int numSamples, int channels, int channelIndex, int sampleRate
) {
    if (!samples || numSamples <= 0 || channels <= 0 || channelIndex < -1 || sampleRate <= 0
        || !m_fftIn || !m_fftOut || !m_fftWork) {
        return false;
    }

    const int activeFftSize = getFftSize();
    int fastSize = activeFftSize;
    int midSize = activeFftSize;
    int longSize = activeFftSize;
    resolveTierSizes(activeFftSize, sampleRate, fastSize, midSize, longSize);

    // Steady >= 60 Hz refresh across 44.1..768 kHz even when 64K is selected,
    // while strictly preserving >= 50% overlap on the fast tier (no AM scalloping).
    const int targetHop = std::max(256, sampleRate / 60);
    const int hopSize = std::clamp(targetHop, 256, std::max(256, fastSize / 2));
    bool computed = false;

    for (int i = 0; i < numSamples; ++i) {
        float sample = 0.0f;
        if (channelIndex == -1) {
            for (int c = 0; c < channels; ++c) {
                sample += samples[i * channels + c];
            }
            sample /= static_cast<float>(channels);
        } else {
            const int c = (channelIndex < channels) ? channelIndex : (channels - 1);
            sample = samples[i * channels + c];
        }

        if (!std::isfinite(sample)) sample = 0.0f;
        m_inputBuffer[m_inputBufferPos] = sample;
        m_inputBufferPos = (m_inputBufferPos + 1) & (MAX_FFT_SIZE - 1);

        if (++m_hopCounter >= hopSize) {
            computeFFT(sampleRate, hopSize);
            m_hopCounter = 0;
            computed = true;
        }
    }
    return computed;
}

void Visualizer::mapMagnitudesToBands(
    const float *magnitudes, int numBins, int fftSize, int sampleRate, float *outBands
) {
    if (!magnitudes || !outBands || numBins <= 0 || fftSize <= 0 || sampleRate <= 0) {
        if (outBands) memset(outBands, 0, NUM_BANDS * sizeof(float));
        return;
    }
    const float fMin = 20.0f;
    float fMax = std::min(20000.0f, static_cast<float>(sampleRate) * 0.5f);
    if (fMax <= fMin) fMax = fMin + 1.0f;
    const float logRatio = fMax / fMin;
    const float binWidth = static_cast<float>(sampleRate) / static_cast<float>(fftSize);

    for (int i = 0; i < NUM_BANDS; ++i) {
        const float r1 = static_cast<float>(i) / NUM_BANDS;
        const float r2 = static_cast<float>(i + 1) / NUM_BANDS;
        const float f1 = fMin * powf(logRatio, r1);
        const float f2 = fMin * powf(logRatio, r2);
        const float fWidth = f2 - f1;
        float val = 0.0f;

        if (fWidth < binWidth) {
            const float fCenter = sqrtf(f1 * f2);
            const float binIdx = fCenter * static_cast<float>(fftSize) / static_cast<float>(sampleRate);
            int idxLo = static_cast<int>(floorf(binIdx));
            int idxHi = idxLo + 1;
            const float frac = binIdx - static_cast<float>(idxLo);
            idxLo = std::clamp(idxLo, 0, numBins - 1);
            idxHi = std::clamp(idxHi, 0, numBins - 1);
            val = magnitudes[idxLo] * (1.0f - frac) + magnitudes[idxHi] * frac;
        } else {
            int binStart = static_cast<int>(floorf(f1 * fftSize / static_cast<float>(sampleRate)));
            int binEnd = static_cast<int>(ceilf(f2 * fftSize / static_cast<float>(sampleRate)));
            binStart = std::clamp(binStart, 0, numBins - 1);
            binEnd = std::clamp(binEnd, binStart + 1, numBins);

            float maxMag = 0.0f;
            for (int b = binStart; b < binEnd; ++b) {
                if (magnitudes[b] > maxMag) maxMag = magnitudes[b];
            }
            val = maxMag;
        }

        if (!std::isfinite(val) || val < 0.0f) val = 0.0f;
        if (val > 4.0f) val = 4.0f; // ~+12 dBFS ceiling
        outBands[i] = val;
    }
}

void Visualizer::blendTierBands(
    const float *fastBands,
    const float *midBands,
    const float *longBands,
    bool hasMid,
    bool hasLong,
    int sampleRate,
    float *outBands
) {
    const float fMin = 20.0f;
    float fMax = std::min(20000.0f, static_cast<float>(sampleRate) * 0.5f);
    if (fMax <= fMin) fMax = fMin + 1.0f;
    const float logRatio = fMax / fMin;

    for (int i = 0; i < NUM_BANDS; ++i) {
        const float norm = (static_cast<float>(i) + 0.5f) / static_cast<float>(NUM_BANDS);
        const float fCenter = fMin * powf(logRatio, norm);

        float val = fastBands[i];
        if (hasMid) {
            if (fCenter <= kMidToFastLoHz) {
                val = midBands[i];
            } else if (fCenter < kMidToFastHiHz) {
                const float t = (fCenter - kMidToFastLoHz) / (kMidToFastHiHz - kMidToFastLoHz);
                val = midBands[i] * (1.0f - t) + fastBands[i] * t;
            }
        }
        if (hasLong) {
            if (fCenter <= kLongToMidLoHz) {
                val = longBands[i];
            } else if (fCenter < kLongToMidHiHz) {
                const float t = (fCenter - kLongToMidLoHz) / (kLongToMidHiHz - kLongToMidLoHz);
                val = longBands[i] * (1.0f - t) + val * t;
            }
        }
        outBands[i] = val;
    }
}

void Visualizer::runTierTransform(int fftSize, float *outComplex, float *outBands, int sampleRate) {
    const int sizeIdx = sizeToIndex(fftSize);
    PFFFT_Setup *setup = m_pffftSetups[sizeIdx];
    if (!setup || !outComplex) return;

    const auto &win = m_asymWindows[sizeIdx];
    const float normFactor = m_windowNormFactors[sizeIdx];
    const int startPos = (m_inputBufferPos - fftSize) & (MAX_FFT_SIZE - 1);

    float sumSamples = 0.0f;
    for (int i = 0; i < fftSize; ++i) {
        sumSamples += m_inputBuffer[(startPos + i) & (MAX_FFT_SIZE - 1)];
    }
    const float meanSample = sumSamples / static_cast<float>(fftSize);

    for (int i = 0; i < fftSize; ++i) {
        const int circIdx = (startPos + i) & (MAX_FFT_SIZE - 1);
        m_fftIn[i] = (m_inputBuffer[circIdx] - meanSample) * win[i];
    }

    pffft_transform_ordered(setup, m_fftIn, outComplex, m_fftWork, PFFFT_FORWARD);

    const int numBins = fftSize / 2 + 1;
    m_magnitudes[0] = fabsf(outComplex[0]) * normFactor;
    for (int i = 1; i < fftSize / 2; ++i) {
        const float re = outComplex[i * 2];
        const float im = outComplex[i * 2 + 1];
        m_magnitudes[i] = sqrtf(re * re + im * im) * normFactor;
    }
    m_magnitudes[fftSize / 2] = fabsf(outComplex[1]) * normFactor;

    mapMagnitudesToBands(m_magnitudes.data(), numBins, fftSize, sampleRate, outBands);
}

void Visualizer::computeFFT(int sampleRate, int hopSize) {
    const int requestedFftSize = getFftSize();
    if (sampleRate != m_lastSampleRate || requestedFftSize != m_lastRequestedFftSize) {
        m_hasLongValid = false;
        m_hasLongMsValid = false;
        m_longEpoch = 0;
        m_lastMsLongEpoch = 0;
        m_cachedLongBands.fill(0.0f);
        m_cachedLongMid.fill(0.0f);
        m_cachedLongSide.fill(0.0f);
        m_lastSampleRate = sampleRate;
        m_lastRequestedFftSize = requestedFftSize;
    }

    int fastSize = requestedFftSize;
    int midSize = requestedFftSize;
    int longSize = requestedFftSize;
    resolveTierSizes(requestedFftSize, sampleRate, fastSize, midSize, longSize);

    float fastBands[NUM_BANDS] = {};
    float midBands[NUM_BANDS] = {};
    float rawBands[NUM_BANDS] = {};

    // 1. Fast tier (vocals, snares, hi-hats >= 280 Hz): runs on EVERY 60 Hz hop!
    float *fastOut = (m_storeComplexForMs && m_fftOutFast && fastSize <= MAX_FFT_SIZE / 2)
        ? m_fftOutFast
        : m_fftOut;
    runTierTransform(fastSize, fastOut, fastBands, sampleRate);
    m_lastFastSize = fastSize;

    // 2. Mid tier (EDM kick & bass punch 55..280 Hz): runs on EVERY 60 Hz hop!
    const bool hasMid = (midSize > fastSize);
    if (hasMid) {
        float *midOut = (m_storeComplexForMs && m_fftOutMid) ? m_fftOutMid : m_fftOut;
        runTierTransform(midSize, midOut, midBands, sampleRate);
    } else {
        memcpy(midBands, fastBands, sizeof(midBands));
    }
    m_lastMidSize = midSize;

    // 3. Long tier (deep sub-bass 20..55 Hz): interleaved every 2nd/4th hop for
    // 16K/32K/64K with L+R always locked to the exact same hop (phase-coherent M/S)
    // and Pre-FX staggered cleanly onto the opposite half-phase (zero 3x spikes).
    const bool needLong = (longSize > midSize);
    if (needLong) {
        const uint32_t longDiv = (longSize >= 32768) ? 4u : ((longSize >= 16384) ? 2u : 1u);
        const uint32_t phase = (m_longPhaseOffset > 0 && longDiv > 1u) ? (longDiv / 2u) : 0u;
        if (((m_hopIndex + phase) % longDiv) == 0u) {
            runTierTransform(longSize, m_fftOut, m_cachedLongBands.data(), sampleRate);
            m_hasLongValid = true;
            m_longEpoch++;
        }
    }
    m_lastLongSize = longSize;
    m_hasValidFft = true;
    m_hopIndex++;

    blendTierBands(
        fastBands,
        midBands,
        m_cachedLongBands.data(),
        hasMid,
        needLong && m_hasLongValid,
        sampleRate,
        rawBands
    );

    // Zero artificial C++ band smoothing: publish exact instantaneous hybrid FFT
    // amplitudes directly so GUI Smoothing=0% is genuinely raw & responsive!
    // Rate-normalized peak hold (0.55 s) & decay (16 dB/s) across all hop rates.
    const float hopSec = static_cast<float>(hopSize) / static_cast<float>(std::max(8000, sampleRate));
    const float peakDecayFactor = powf(10.0f, -(16.0f * hopSec) / 20.0f);
    const int peakHoldHops = std::max(1, static_cast<int>(roundf(0.55f / std::max(0.001f, hopSec))));

    for (int i = 0; i < NUM_BANDS; ++i) {
        const float value = rawBands[i];
        m_bands[i] = value;

        if (m_bands[i] >= m_peaks[i]) {
            m_peaks[i] = m_bands[i];
            m_peakHoldTimers[i] = peakHoldHops;
        } else if (m_peakHoldTimers[i] > 0) {
            m_peakHoldTimers[i]--;
        } else {
            m_peaks[i] *= peakDecayFactor;
            if (m_peaks[i] < m_bands[i]) m_peaks[i] = m_bands[i];
        }
    }
}

void Visualizer::computeMidSideBands(
    const Visualizer &visL,
    const Visualizer &visR,
    float *outMidBands,
    float *outSideBands,
    int sampleRate
) {
    if (!visL.m_hasValidFft || !visR.m_hasValidFft
        || !visL.m_storeComplexForMs || !visR.m_storeComplexForMs
        || !visL.m_fftOutFast || !visR.m_fftOutFast
        || !visL.m_fftOutMid || !visR.m_fftOutMid
        || !visL.m_fftOut || !visR.m_fftOut
        || visL.m_lastFastSize != visR.m_lastFastSize
        || visL.m_lastMidSize != visR.m_lastMidSize
        || visL.m_lastLongSize != visR.m_lastLongSize) {
        memset(outMidBands, 0, NUM_BANDS * sizeof(float));
        memset(outSideBands, 0, NUM_BANDS * sizeof(float));
        return;
    }

    auto evalTierMs = [&](const float *L, const float *R, int fftSize, float *dstMid, float *dstSide) {
        const int sizeIdx = sizeToIndex(fftSize);
        const int numBins = fftSize / 2 + 1;
        const float normFactor = visL.m_windowNormFactors[sizeIdx];
        float *midMags = visL.m_msMidScratch.data();
        float *sideMags = visL.m_msSideScratch.data();

        midMags[0] = fabsf(0.5f * (L[0] + R[0])) * normFactor;
        sideMags[0] = fabsf(0.5f * (L[0] - R[0])) * normFactor;
        for (int i = 1; i < fftSize / 2; ++i) {
            const float reL = L[i * 2], imL = L[i * 2 + 1];
            const float reR = R[i * 2], imR = R[i * 2 + 1];
            const float mRe = 0.5f * (reL + reR), mIm = 0.5f * (imL + imR);
            const float sRe = 0.5f * (reL - reR), sIm = 0.5f * (imL - imR);
            midMags[i] = sqrtf(mRe * mRe + mIm * mIm) * normFactor;
            sideMags[i] = sqrtf(sRe * sRe + sIm * sIm) * normFactor;
        }
        midMags[fftSize / 2] = fabsf(0.5f * (L[1] + R[1])) * normFactor;
        sideMags[fftSize / 2] = fabsf(0.5f * (L[1] - R[1])) * normFactor;

        mapMagnitudesToBands(midMags, numBins, fftSize, sampleRate, dstMid);
        mapMagnitudesToBands(sideMags, numBins, fftSize, sampleRate, dstSide);
    };

    float fastMid[NUM_BANDS] = {}, fastSide[NUM_BANDS] = {};
    float midMid[NUM_BANDS] = {}, midSide[NUM_BANDS] = {};

    const int fastSize = visL.m_lastFastSize;
    const int midSize = visL.m_lastMidSize;
    const int longSize = visL.m_lastLongSize;

    const float *fastL = (fastSize <= MAX_FFT_SIZE / 2) ? visL.m_fftOutFast : visL.m_fftOut;
    const float *fastR = (fastSize <= MAX_FFT_SIZE / 2) ? visR.m_fftOutFast : visR.m_fftOut;
    evalTierMs(fastL, fastR, fastSize, fastMid, fastSide);

    const bool hasMid = (midSize > fastSize);
    if (hasMid) {
        evalTierMs(visL.m_fftOutMid, visR.m_fftOutMid, midSize, midMid, midSide);
    } else {
        memcpy(midMid, fastMid, sizeof(midMid));
        memcpy(midSide, fastSide, sizeof(midSide));
    }

    const bool needLong = (longSize > midSize);
    if (needLong && visL.m_longEpoch > 0 && visL.m_longEpoch == visR.m_longEpoch
        && visL.m_longEpoch != visL.m_lastMsLongEpoch) {
        evalTierMs(
            visL.m_fftOut,
            visR.m_fftOut,
            longSize,
            visL.m_cachedLongMid.data(),
            visL.m_cachedLongSide.data()
        );
        visL.m_lastMsLongEpoch = visL.m_longEpoch;
        visL.m_hasLongMsValid = true;
    }

    const bool useLong = needLong && visL.m_hasLongMsValid;
    blendTierBands(fastMid, midMid, visL.m_cachedLongMid.data(), hasMid, useLong, sampleRate, outMidBands);
    blendTierBands(fastSide, midSide, visL.m_cachedLongSide.data(), hasMid, useLong, sampleRate, outSideBands);
}

void Visualizer::getBandsAndPeaks(float *outBands, float *outPeaks) const {
    memcpy(outBands, m_bands, NUM_BANDS * sizeof(float));
    memcpy(outPeaks, m_peaks, NUM_BANDS * sizeof(float));
}
