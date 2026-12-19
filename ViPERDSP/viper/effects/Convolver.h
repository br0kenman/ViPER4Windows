#pragma once

#include "../utils/PConvDouble.h"
#include <array>
#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>

class Convolver {
public:
    Convolver();
    ~Convolver();

    // Direct single-shot lock-minimized 64-bit double kernel loader.
    // Builds PConvDouble FFT plans outside swapMutex and swaps with a click-free
    // 10ms cosine crossfade (zero heap allocation/deallocation on RT thread).
    bool LoadKernelDirectDouble(
        const double *interleavedSamples,
        uint32_t frameCount,
        uint32_t channels,
        uint32_t crc
    );

    // Float32 BulkData v2 loader (promotes cleanly to 64-bit double via SIMD).
    bool LoadKernelDirect(
        const float *interleavedSamples,
        uint32_t frameCount,
        uint32_t channels,
        uint32_t crc
    );
    void UnloadKernel();

    // Legacy chunked API (retained for unit tests & compatibility).
    void CommitKernelBuffer(uint32_t param_1, uint32_t param_2, uint32_t kernelId);
    void PrepareKernelBuffer(uint32_t param_1, uint32_t param_2, int32_t param_3);
    void SetKernelBuffer(uint32_t param_1, float *buf, uint32_t len);

    bool GetEnabled();
    bool HasUsableKernel();
    uint32_t GetKernelID();
    uint32_t Process(double *source, double *dest, uint32_t frameSize);
    void Reset();
    void SetCrossChannel(float crossChannel);
    void SetGainDb(float gainDb);
    void SetEnable(bool enabled);
    void SetKernel(const char *path);
    void SetKernel(float *buf, uint32_t len);
    void SetKernelStereo(float *param_1, float *param_2, uint32_t param_3);
    void SetSamplingRate(uint32_t samplingRate);

private:
    static constexpr uint32_t kConvChunkFrames = 4096u;

    struct KernelState {
        PConvDouble ch1;
        PConvDouble ch2;
        PConvDouble ch3;
        PConvDouble ch4;
        bool isQuad = false;
        bool usable = false;
        uint32_t crc = 0;
        uint32_t channels = 0;
        uint32_t frames = 0;

        void ResetState() noexcept {
            ch1.Reset();
            ch2.Reset();
            ch3.Reset();
            ch4.Reset();
        }
    };

    std::unique_ptr<KernelState> BuildKernelStateDouble(
        const double *interleavedSamples,
        uint32_t frameCount,
        uint32_t channels,
        uint32_t crc
    );
    void ProcessKernelChunk(
        KernelState &state, const double *srcPtr, double *dstPtr, uint32_t n
    ) noexcept;
    void DrainRetiredOffRt() noexcept;
    void RetireOnRt(std::unique_ptr<KernelState> &state) noexcept;
    void ApplyPendingSwapOnRt() noexcept;

    // Preallocated scratch buffers (zero RT heap allocations)
    std::array<double, kConvChunkFrames> quadBufL1;
    std::array<double, kConvChunkFrames> quadBufL2;
    std::array<double, kConvChunkFrames> quadBufR1;
    std::array<double, kConvChunkFrames> quadBufR2;
    std::array<double, kConvChunkFrames * 2u> fadeInputCopy;
    std::array<double, kConvChunkFrames * 2u> fadeOldOut;

    // Off-RT writer serialization only (RT Process() is 100% wait-free!)
    std::mutex writerMutex;
    std::atomic<KernelState *> pendingState{nullptr};
    std::atomic<KernelState *> retiredSlots[2]{};
    std::atomic<bool> hasUsableKernelFlag{false};
    uint32_t lastPublishedCrc = 0;
    uint32_t lastPublishedChannels = 0;
    uint32_t lastPublishedFrames = 0;

    // RT-owned playback state (accessed strictly on RT / mEngineLock thread)
    std::unique_ptr<KernelState> activeState;
    std::unique_ptr<KernelState> fadingOutState;
    uint32_t fadePos;
    uint32_t fadeLen;

    char kernelFilePath[256];
    std::atomic<uint32_t> kernelId{0};
    float *kernelBuffer;
    uint32_t expectedSize;
    uint32_t currentSize;
    uint32_t channelCount;
    uint32_t currentKernelBufferCrc;
    std::atomic<double> crossChannel{0.0};
    std::atomic<bool> isValidCrossChannel{false};
    std::atomic<double> outputGain{1.0};
    double smoothedGain;
    std::atomic<uint32_t> samplingRate{44100};
    std::atomic<bool> enable{false};

    void ClearKernelBuffer();
};
