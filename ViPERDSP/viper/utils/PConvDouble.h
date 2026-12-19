#pragma once

#include "DoubleFft.h"
#include <cstdint>
#include <vector>

// 64-bit IEEE-754 double-precision Partitioned FFT Convolver.
// Combines zero-added-latency overlap-save streaming with planar 64-byte aligned
// frequency-domain segments, runtime-dispatched SSE2/AVX2+FMA/AVX-512 complex MAC
// with cache prefetch (inspired by TheFireKahuna/equalizerAPO64 libHybridConv),
// adaptive partition sizing, and an invariant tail-MAC cache that avoids rescanning
// segments k=1..M-1 across partial host callbacks.
class PConvDouble {
public:
    PConvDouble();
    ~PConvDouble();

    PConvDouble(const PConvDouble &) = delete;
    PConvDouble &operator=(const PConvDouble &) = delete;

    // Choose an optimal power-of-2 segment size for kernel length to avoid
    // running 8192-pt FFTs on short 256..4096-tap IRs.
    static int ChooseOptimalSegmentSize(int kernelSize) noexcept;

    void Reset() noexcept;
    void UnloadKernel();
    void ReleaseResources();

    int GetFFTSize() const noexcept { return fftSize_; }
    int GetSegmentCount() const noexcept { return segmentCount_; }
    int GetSegmentSize() const noexcept { return segmentSize_; }
    bool InstanceUsable() const noexcept { return instanceUsable_; }

    // 64-bit double convolution APIs (zero heap allocation in RT path)
    void Convolve(double *buffer, uint32_t n) noexcept;
    void ConvolveInterleaved(double *buffer, int channel, uint32_t n) noexcept;
    void ConvSegment(double *buffer, bool interleaved, int channel, uint32_t n) noexcept;

    // Load kernel directly in 64-bit double (or float32 upgraded cleanly to double).
    // If segmentSize == 0, ChooseOptimalSegmentSize(kernelSize) is used.
    int LoadKernel(const double *kernel, int kernelSize, int segmentSize = 0);
    int LoadKernel(const double *kernel, double gain, int kernelSize, int segmentSize = 0);
    int LoadKernel(const float *kernel, int kernelSize, int segmentSize = 0);
    int LoadKernel(const float *kernel, double gain, int kernelSize, int segmentSize = 0);

private:
    void ConvChunk(double *buffer, bool interleaved, int channel, uint32_t n) noexcept;
    void AdvanceNextTailAccum(int targetK) noexcept;

    bool instanceUsable_ = false;
    int segmentCount_ = 0;
    int segmentSize_ = 0;
    int fftSize_ = 0;
    int freqBins_ = 0;

    DoubleFft fft_;

    // Planar 64-byte aligned arrays (allocated off-RT in LoadKernel)
    std::vector<double *> filterRe_;
    std::vector<double *> filterIm_;
    std::vector<double *> historyRe_;
    std::vector<double *> historyIm_;

    double *overlapBuf_ = nullptr;
    double *monoBuf_ = nullptr;
    double *fftTimeBuf_ = nullptr;
    double *accumRe_ = nullptr;
    double *accumIm_ = nullptr;
    double *tailAccumRe_ = nullptr;
    double *tailAccumIm_ = nullptr;
    double *nextTailAccumRe_ = nullptr;
    double *nextTailAccumIm_ = nullptr;

    int delayLineIndex_ = 0;
    int nextTailK_ = 2;
    uint32_t inputFill_ = 0;
};
