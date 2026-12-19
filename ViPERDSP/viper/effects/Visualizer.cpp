#include "Visualizer.h"
#include <algorithm>
#include <cmath>
#include <cstring>

int Visualizer::sizeToIndex(int fftSize) {
    if (fftSize <= 1024) return 0;
    if (fftSize <= 2048) return 1;
    if (fftSize <= 4096) return 2;
    if (fftSize <= 8192) return 3;
    if (fftSize <= 16384) return 4;
    if (fftSize <= 32768) return 5;
    return 6;
}

Visualizer::Visualizer() :
    m_fftIn(nullptr),
    m_fftOut(nullptr),
    m_fftWork(nullptr),
    m_inputBufferPos(0),
    m_requestedSizeIdx(sizeToIndex(DEFAULT_FFT_SIZE)),
    m_lastFftSize(DEFAULT_FFT_SIZE),
    m_hopCounter(0),
    m_hasValidFft(false) {
    m_fftIn = static_cast<float *>(pffft_aligned_malloc(MAX_FFT_SIZE * sizeof(float)));
    m_fftOut = static_cast<float *>(pffft_aligned_malloc(MAX_FFT_SIZE * sizeof(float)));
    m_fftWork = static_cast<float *>(pffft_aligned_malloc(MAX_FFT_SIZE * sizeof(float)));

    m_inputBuffer.resize(MAX_FFT_SIZE, 0.0f);
    m_magnitudes.resize(MAX_FFT_SIZE / 2 + 1, 0.0f);
    if (m_fftOut) {
        memset(m_fftOut, 0, MAX_FFT_SIZE * sizeof(float));
    }

    // Pre-allocate all 6 PFFFT plans and Hann windows up front so live
    // resolution switches (1024..32768) incur ZERO allocations and ZERO glitches!
    for (int idx = 0; idx < NUM_FFT_SIZES; ++idx) {
        const int sz = kFftSizes[idx];
        m_pffftSetups[idx] = pffft_new_setup(sz, PFFFT_REAL);
        m_hannWindows[idx].resize(sz);
        for (int i = 0; i < sz; ++i) {
            m_hannWindows[idx][i] =
                0.5f * (1.0f - cosf(2.0f * 3.14159265358979323846f * i / (sz - 1)));
        }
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

void Visualizer::reset() {
    m_inputBufferPos = 0;
    m_hopCounter = 0;
    m_hasValidFft = false;
    for (int i = 0; i < NUM_BANDS; ++i) {
        m_bands[i] = 0.0f;
        m_peaks[i] = 0.0f;
        m_peakHoldTimers[i] = 0;
    }
    std::fill(m_inputBuffer.begin(), m_inputBuffer.end(), 0.0f);
    if (m_fftOut) {
        memset(m_fftOut, 0, MAX_FFT_SIZE * sizeof(float));
    }
}

bool Visualizer::process(
    float *samples, int numSamples, int channels, int channelIndex, int sampleRate
) {
    if (!samples || numSamples <= 0 || channels <= 0 || !m_fftIn || !m_fftOut || !m_fftWork) {
        return false;
    }

    // Scale hop size with actual stream sample rate (~60 Hz FFT updates across
    // 44.1..768 kHz) while guaranteeing >= 50% Hann window overlap for small FFT
    // sizes at Hi-Res rates (prevents non-overlapping blind gaps at 192/384 kHz!)
    // and capping 64K FFT hop so audiodg RT thread stays ultra-smooth.
    const int activeFftSize = getFftSize();
    const int targetHop = std::max(256, sampleRate / 60);
    const int hopSize = (activeFftSize >= 65536)
        ? std::max(targetHop, 4096)
        : std::clamp(targetHop, 256, std::max(256, activeFftSize / 2));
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

        m_inputBuffer[m_inputBufferPos] = sample;
        m_inputBufferPos = (m_inputBufferPos + 1) & (MAX_FFT_SIZE - 1);

        if (++m_hopCounter >= hopSize) {
            computeFFT(sampleRate);
            m_hopCounter = 0;
            computed = true;
        }
    }
    return computed;
}

void Visualizer::mapMagnitudesToBands(
    const float *magnitudes, int numBins, int fftSize, int sampleRate, float *outBands
) {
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
            // Sub-bin low-frequency resolution: linear interpolation around band center.
            const float fCenter = sqrtf(f1 * f2);
            const float binIdx = fCenter * static_cast<float>(fftSize) / static_cast<float>(sampleRate);
            int idxLo = static_cast<int>(floorf(binIdx));
            int idxHi = idxLo + 1;
            const float frac = binIdx - static_cast<float>(idxLo);
            idxLo = std::clamp(idxLo, 0, numBins - 1);
            idxHi = std::clamp(idxHi, 0, numBins - 1);
            val = magnitudes[idxLo] * (1.0f - frac) + magnitudes[idxHi] * frac;
        } else {
            // Peak-preserving bin aggregation: a 0 dBFS sine anywhere from 20 Hz
            // to 20 kHz reads ~0 dBFS instead of losing -37 dB under arithmetic mean!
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

        if (val > 4.0f) val = 4.0f; // ~+12 dBFS ceiling
        outBands[i] = val;
    }
}

void Visualizer::computeFFT(int sampleRate) {
    const int sizeIdx = std::clamp(
        m_requestedSizeIdx.load(std::memory_order_relaxed), 0, NUM_FFT_SIZES - 1
    );
    PFFFT_Setup *setup = m_pffftSetups[sizeIdx];
    if (!setup) return;

    const int fftSize = kFftSizes[sizeIdx];
    const auto &hann = m_hannWindows[sizeIdx];
    // Read the most recent `fftSize` samples ending at m_inputBufferPos
    const int startPos = (m_inputBufferPos - fftSize) & (MAX_FFT_SIZE - 1);

    // Subtract DC offset over the active FFT window
    float sumSamples = 0.0f;
    for (int i = 0; i < fftSize; ++i) {
        sumSamples += m_inputBuffer[(startPos + i) & (MAX_FFT_SIZE - 1)];
    }
    const float meanSample = sumSamples / static_cast<float>(fftSize);

    // Unwrap circular buffer & apply precomputed Hann window
    for (int i = 0; i < fftSize; ++i) {
        const int circIdx = (startPos + i) & (MAX_FFT_SIZE - 1);
        m_fftIn[i] = (m_inputBuffer[circIdx] - meanSample) * hann[i];
    }

    pffft_transform_ordered(setup, m_fftIn, m_fftOut, m_fftWork, PFFFT_FORWARD);
    m_lastFftSize = fftSize;
    m_hasValidFft = true;

    // PFFFT ordered real-FFT layout: [DC, Nyquist, Re1, Im1, ..., Re_{N/2-1}, Im_{N/2-1}]
    const int numBins = fftSize / 2 + 1;
    const float normFactor = 4.0f / static_cast<float>(fftSize);

    m_magnitudes[0] = fabsf(m_fftOut[0]) * normFactor;
    for (int i = 1; i < fftSize / 2; ++i) {
        const float re = m_fftOut[i * 2];
        const float im = m_fftOut[i * 2 + 1];
        m_magnitudes[i] = sqrtf(re * re + im * im) * normFactor;
    }
    m_magnitudes[fftSize / 2] = fabsf(m_fftOut[1]) * normFactor;

    float rawBands[NUM_BANDS];
    mapMagnitudesToBands(m_magnitudes.data(), numBins, fftSize, sampleRate, rawBands);

    // Zero artificial C++ band smoothing: publish exact instantaneous FFT
    // amplitudes directly so GUI Smoothing=0% is genuinely raw & aggressive!
    // Exponential dB-uniform peak decay (~12 dB/sec at 60 Hz FFT rate).
    constexpr float peakDecayFactor = 0.968f;

    for (int i = 0; i < NUM_BANDS; ++i) {
        const float value = rawBands[i];
        m_bands[i] = value;

        if (m_bands[i] >= m_peaks[i]) {
            m_peaks[i] = m_bands[i];
            m_peakHoldTimers[i] = 48; // ~0.8 sec hold at 60 Hz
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
    if (!visL.m_hasValidFft || !visR.m_hasValidFft || !visL.m_fftOut || !visR.m_fftOut
        || visL.m_lastFftSize != visR.m_lastFftSize || visL.m_lastFftSize < 1024) {
        memset(outMidBands, 0, NUM_BANDS * sizeof(float));
        memset(outSideBands, 0, NUM_BANDS * sizeof(float));
        return;
    }

    const int fftSize = visL.m_lastFftSize;
    const int numBins = fftSize / 2 + 1;
    // Thread-local reusable buffers avoid 64 KB stack allocations on audiodg RT thread!
    thread_local std::vector<float> midMags(MAX_FFT_SIZE / 2 + 1);
    thread_local std::vector<float> sideMags(MAX_FFT_SIZE / 2 + 1);

    const float normFactor = 4.0f / static_cast<float>(fftSize);
    const float *L = visL.m_fftOut;
    const float *R = visR.m_fftOut;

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

    mapMagnitudesToBands(midMags.data(), numBins, fftSize, sampleRate, outMidBands);
    mapMagnitudesToBands(sideMags.data(), numBins, fftSize, sampleRate, outSideBands);
}

void Visualizer::getBandsAndPeaks(float *outBands, float *outPeaks) const {
    memcpy(outBands, m_bands, NUM_BANDS * sizeof(float));
    memcpy(outPeaks, m_peaks, NUM_BANDS * sizeof(float));
}
