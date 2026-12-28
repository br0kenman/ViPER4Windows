#ifndef VIPER_VISUALIZER_H
#define VIPER_VISUALIZER_H

#include "../utils/pffft.h"
#include <array>
#include <atomic>
#include <vector>

class Visualizer {
public:
    static constexpr int MAX_FFT_SIZE = 65536;
    static constexpr int DEFAULT_FFT_SIZE = 4096;
    static constexpr int NUM_BANDS = 128;
    static constexpr int NUM_FFT_SIZES = 7; // 1024, 2048, 4096, 8192, 16384, 32768, 65536

    explicit Visualizer(bool storeComplexForMs = true);
    ~Visualizer();

    void reset();
    // Lock-free real-time FFT size selector (1024..65536).
    void setFftSize(int fftSize);
    int getFftSize() const;

    // Optional phase offset for staggering long-tier (32K/64K) FFT hops between
    // independent analyzers (e.g. L/R at offset 0, Pre-FX mono at offset 2) so
    // audiodg.exe never runs 3x 64K FFTs in a single 10 ms RT audio callback.
    void setLongTierPhaseOffset(int offset);

    // Returns true whenever a fresh FFT frame was computed during this call.
    bool process(float *samples, int numSamples, int channels, int channelIndex, int sampleRate);

    // Retrieves the current 128 log-spaced bands and 128 peak-hold values.
    void getBandsAndPeaks(float *outBands, float *outPeaks) const;

    // Computes phase-coherent Mid ((L+R)/2) and Side ((L-R)/2) 128-band spectra
    // directly from the preallocated multi-resolution complex PFFFT spectra of L
    // and R with zero extra FFTs and zero RT heap allocations.
    static void computeMidSideBands(
        const Visualizer &visL,
        const Visualizer &visR,
        float *outMidBands,
        float *outSideBands,
        int sampleRate
    );

    static void resolveTierSizes(
        int requestedFftSize,
        int sampleRate,
        int &outFastSize,
        int &outMidSize,
        int &outLongSize
    );

private:
    static constexpr std::array<int, NUM_FFT_SIZES> kFftSizes = {
        1024, 2048, 4096, 8192, 16384, 32768, 65536
    };
    static int sizeToIndex(int fftSize);
    static void blendTierBands(
        const float *fastBands,
        const float *midBands,
        const float *longBands,
        bool hasMid,
        bool hasLong,
        int sampleRate,
        float *outBands
    );
    static void mapMagnitudesToBands(
        const float *magnitudes,
        int numBins,
        int fftSize,
        int sampleRate,
        float *outBands
    );

    void runTierTransform(int fftSize, float *outComplex, float *outBands, int sampleRate);
    void computeFFT(int sampleRate, int hopSize);

    bool m_storeComplexForMs;
    std::array<PFFFT_Setup *, NUM_FFT_SIZES> m_pffftSetups{};
    // Right-skewed asymmetric Hann windows (75% rising / 25% falling):
    // 2x lower group delay than symmetric Hann with exact 0.00 dB calibration.
    std::array<std::vector<float>, NUM_FFT_SIZES> m_asymWindows;
    std::array<float, NUM_FFT_SIZES> m_windowNormFactors{};

    // Internal aligned PFFFT buffers (zero RT allocations)
    float *m_fftIn;
    float *m_fftOut;     // Long-tier complex spectrum (up to 65536)
    float *m_fftOutFast; // Fast-tier complex spectrum (up to 32768, L/R only)
    float *m_fftOutMid;  // Mid-tier complex spectrum (up to 65536, L/R only)
    float *m_fftWork;

    std::vector<float> m_inputBuffer;
    std::vector<float> m_magnitudes;
    // Preallocated scratch & long-tier M/S cache (eliminates thread_local allocs!)
    mutable std::vector<float> m_msMidScratch;
    mutable std::vector<float> m_msSideScratch;
    mutable std::array<float, NUM_BANDS> m_cachedLongMid{};
    mutable std::array<float, NUM_BANDS> m_cachedLongSide{};
    mutable uint64_t m_lastMsLongEpoch;
    mutable bool m_hasLongMsValid;

    int m_inputBufferPos;
    std::atomic<int> m_requestedSizeIdx;
    int m_longPhaseOffset;
    uint32_t m_hopIndex;
    int m_lastFastSize;
    int m_lastMidSize;
    int m_lastLongSize;
    int m_lastSampleRate;
    int m_lastRequestedFftSize;

    std::array<float, NUM_BANDS> m_cachedLongBands{};
    uint64_t m_longEpoch;
    bool m_hasLongValid;

    float m_bands[NUM_BANDS];
    float m_peaks[NUM_BANDS];
    int m_peakHoldTimers[NUM_BANDS];
    int m_hopCounter;
    bool m_hasValidFft;
};

#endif // VIPER_VISUALIZER_H
