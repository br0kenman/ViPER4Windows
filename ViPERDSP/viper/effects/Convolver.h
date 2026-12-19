#pragma once

#include "../utils/PConvSingle.h"
#include <array>
#include <cstdint>
#include <memory>
#include <mutex>

class Convolver {
public:
    Convolver();
    ~Convolver();

    // Direct single-shot lock-minimized kernel loader (BulkData v2).
    // Builds PConvSingle FFT plans outside swapMutex and swaps atomically so
    // the RT audio thread experiences zero glitches.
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
    uint32_t Process(float *source, float *dest, uint32_t frameSize);
    void Reset();
    void SetCrossChannel(float crossChannel);
    void SetGainDb(float gainDb);
    void SetEnable(bool enabled);
    void SetKernel(const char *path);
    void SetKernel(float *buf, uint32_t len);
    void SetKernelStereo(float *param_1, float *param_2, uint32_t param_3);
    void SetSamplingRate(uint32_t samplingRate);

private:
    static constexpr uint32_t kConvSegmentSize = 0x1000;

    struct KernelState {
        PConvSingle ch1;
        PConvSingle ch2;
        PConvSingle ch3;
        PConvSingle ch4;
        bool isQuad = false;
        bool usable = false;
        uint32_t crc = 0;
        uint32_t channels = 0;
        uint32_t frames = 0;

        void ResetState() {
            ch1.Reset();
            ch2.Reset();
            ch3.Reset();
            ch4.Reset();
        }
    };

    std::unique_ptr<KernelState> BuildKernelState(
        const float *interleavedSamples,
        uint32_t frameCount,
        uint32_t channels,
        uint32_t crc
    );

    // Preallocated scratch buffers for 4-channel true-stereo convolution
    // (LL, LR, RL, RR) so the real-time audio path never allocates on the heap.
    std::array<float, kConvSegmentSize> quadBufL1;
    std::array<float, kConvSegmentSize> quadBufL2;
    std::array<float, kConvSegmentSize> quadBufR1;
    std::array<float, kConvSegmentSize> quadBufR2;

    std::mutex swapMutex;
    std::unique_ptr<KernelState> activeState;
    std::unique_ptr<KernelState> retiredState; // Freed off RT path

    char kernelFilePath[256];
    uint32_t kernelId;
    float *kernelBuffer;
    uint32_t expectedSize;
    uint32_t currentSize;
    uint32_t channelCount;
    uint32_t currentKernelBufferCrc;
    float crossChannel;
    bool isValidCrossChannel;
    float outputGain;
    float smoothedGain;
    uint32_t samplingRate;
    bool enable;

    void ClearKernelBuffer();
};
