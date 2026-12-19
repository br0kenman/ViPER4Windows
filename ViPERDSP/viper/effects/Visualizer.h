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

    Visualizer();
    ~Visualizer();

    void reset();
    // Lock-free real-time FFT size selector (1024, 2048, 4096, 8192, 16384, 32768).
    void setFftSize(int fftSize);
    int getFftSize() const;

    // Returns true whenever a fresh FFT frame was computed during this call.
    bool process(float *samples, int numSamples, int channels, int channelIndex, int sampleRate);

    // Retrieves the current 128 log-spaced bands and 128 peak-hold values.
    void getBandsAndPeaks(float *outBands, float *outPeaks) const;

    // Computes exact Mid ((L+R)/2) and Side ((L-R)/2) 128-band spectra directly
    // from the complex PFFFT spectra of L and R — zero extra FFTs required!
    static void computeMidSideBands(
        const Visualizer &visL,
        const Visualizer &visR,
        float *outMidBands,
        float *outSideBands,
        int sampleRate
    );

private:
    static constexpr std::array<int, NUM_FFT_SIZES> kFftSizes = {
        1024, 2048, 4096, 8192, 16384, 32768, 65536
    };
    static int sizeToIndex(int fftSize);

    std::array<PFFFT_Setup *, NUM_FFT_SIZES> m_pffftSetups{};
    std::array<std::vector<float>, NUM_FFT_SIZES> m_hannWindows;

    // Internal buffers aligned for PFFFT (sized to MAX_FFT_SIZE)
    float *m_fftIn;
    float *m_fftOut;
    float *m_fftWork;

    std::vector<float> m_inputBuffer;
    std::vector<float> m_magnitudes;
    int m_inputBufferPos;
    std::atomic<int> m_requestedSizeIdx;
    int m_lastFftSize;

    float m_bands[NUM_BANDS];
    float m_peaks[NUM_BANDS];
    int m_peakHoldTimers[NUM_BANDS];
    int m_hopCounter;
    bool m_hasValidFft;

    void computeFFT(int sampleRate);
    static void mapMagnitudesToBands(
        const float *magnitudes,
        int numBins,
        int fftSize,
        int sampleRate,
        float *outBands
    );
};

#endif // VIPER_VISUALIZER_H
