#pragma once

#include "../utils/PConvDouble.h"
#include <cstdint>

class VHE {
public:
    VHE();

    bool GetEnabled();
    uint32_t Process(double *source, double *dest, uint32_t frameSize);
    void Reset();
    void SetEffectLevel(uint32_t effectLevel);
    void SetEnable(bool enabled);
    void SetSamplingRate(uint32_t samplingRate);

private:
    void ReloadKernelIfNeeded();

    PConvDouble convLeft, convRight;
    uint32_t samplingRate;
    uint32_t loadedSamplingRate;
    uint32_t loadedEffectLevel;
    bool kernelLoaded;
    bool enabled;
    uint32_t effectLevel;
    uint32_t convSize;
};
