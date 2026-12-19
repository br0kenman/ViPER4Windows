#include "VHE.h"
#include "../../include/log.h"
#include "../constants.h"
#include "../utils/LanczosResampler.h"
#include "VHE_L0.h"
#include "VHE_L1.h"
#include "VHE_L2.h"
#include "VHE_L3.h"
#include "VHE_L4.h"
#include <cstring>
#include <vector>

VHE::VHE() :
    samplingRate(VIPER_DEFAULT_SAMPLING_RATE),
    loadedSamplingRate(0),
    loadedEffectLevel(UINT32_MAX),
    kernelLoaded(false),
    enabled(false),
    effectLevel(0),
    convSize(0) {
    ReloadKernelIfNeeded();
}

uint32_t VHE::Process(float *source, float *dest, uint32_t frameSize) {
    if (enabled && convSize > 0 && convLeft.InstanceUsable()
        && convRight.InstanceUsable()) {
        for (uint32_t off = 0; off < frameSize; off += convSize) {
            const uint32_t n =
                (frameSize - off < convSize) ? (frameSize - off) : convSize;

            if (source != dest) {
                memcpy(dest + off * 2, source + off * 2, n * 2 * sizeof(float));
            }
            float *buffer = dest + off * 2;

            convLeft.ConvolveInterleaved(buffer, 0, n);
            convRight.ConvolveInterleaved(buffer, 1, n);
        }
        return frameSize;
    }

    if (source != dest && frameSize > 0) {
        memcpy(dest, source, frameSize * 2 * sizeof(float));
    }
    return frameSize;
}

void VHE::ReloadKernelIfNeeded() {
    if (this->kernelLoaded && this->loadedSamplingRate == this->samplingRate
        && this->loadedEffectLevel == this->effectLevel) {
        // Fast path: keep pffft plans cached and only flush delay state (<10us).
        this->convLeft.Reset();
        this->convRight.Reset();
        return;
    }

    this->convLeft.Reset();
    this->convLeft.UnloadKernel();
    this->convRight.Reset();
    this->convRight.UnloadKernel();
    this->convSize = 0;
    this->kernelLoaded = false;

    if (this->effectLevel > 4) {
        VIPER_LOGD("VHE: Invalid effect level %d", this->effectLevel);
        return;
    }

    if (this->samplingRate < 8000 || this->samplingRate > 768000) {
        VIPER_LOGD("VHE: Unsupported sampling rate %u", this->samplingRate);
        return;
    }

    // Prefer exact integer-multiple family (44.1/88.2/176.4/352.8 kHz -> 44100 table;
    // 48/96/128/192/384 kHz and all other rates -> 48000 table for wider HF bandwidth).
    const bool use441Base = (this->samplingRate % 44100u == 0u);
    const uint32_t baseRate = use441Base ? 44100u : 48000u;

    const float *arrLeft = nullptr;
    const float *arrRight = nullptr;
    uint32_t arrSize = 0;
    float gain = 1.0f;

    switch (this->effectLevel) {
        case 0:
            arrLeft = use441Base ? VHE_L0_44100_L : VHE_L0_48000_L;
            arrRight = use441Base ? VHE_L0_44100_R : VHE_L0_48000_R;
            gain = 2.94595f;
            arrSize = 4096;
            break;
        case 1:
            arrLeft = use441Base ? VHE_L1_44100_L : VHE_L1_48000_L;
            arrRight = use441Base ? VHE_L1_44100_R : VHE_L1_48000_R;
            gain = 0.944061f;
            arrSize = 2047;
            break;
        case 2:
            arrLeft = use441Base ? VHE_L2_44100_L : VHE_L2_48000_L;
            arrRight = use441Base ? VHE_L2_44100_R : VHE_L2_48000_R;
            gain = use441Base ? 1.544582f : 1.531516f;
            arrSize = 4096;
            break;
        case 3:
            arrLeft = use441Base ? VHE_L3_44100_L : VHE_L3_48000_L;
            arrRight = use441Base ? VHE_L3_44100_R : VHE_L3_48000_R;
            gain = use441Base ? 1.584257f : 1.567789f;
            arrSize = 4096;
            break;
        case 4:
            arrLeft = use441Base ? VHE_L4_44100_L : VHE_L4_48000_L;
            arrRight = use441Base ? VHE_L4_44100_R : VHE_L4_48000_R;
            gain = use441Base ? 1.466681f : 1.487227f;
            arrSize = 4096;
            break;
    }

    if (arrLeft && arrRight && arrSize > 0) {
        const float *kernelL = arrLeft;
        const float *kernelR = arrRight;
        uint32_t kernelLen = arrSize;
        std::vector<float> resampL;
        std::vector<float> resampR;

        if (this->samplingRate != baseRate) {
            resampL = LanczosResampler::ResampleImpulseInterleaved(
                arrLeft, arrSize, 1u, baseRate, this->samplingRate, 65536u
            );
            resampR = LanczosResampler::ResampleImpulseInterleaved(
                arrRight, arrSize, 1u, baseRate, this->samplingRate, 65536u
            );
            if (resampL.size() >= 2 && resampR.size() == resampL.size()) {
                kernelL = resampL.data();
                kernelR = resampR.data();
                kernelLen = static_cast<uint32_t>(resampL.size());
                VIPER_LOGI(
                    "VHE: Resampled L%u IR %u -> %u Hz (%u -> %u samples, Lanczos-3)",
                    this->effectLevel,
                    baseRate,
                    this->samplingRate,
                    arrSize,
                    kernelLen
                );
            } else {
                return;
            }
        }

        if (this->convLeft.LoadKernel(kernelL, gain, static_cast<int>(kernelLen), 4096)
            && this->convRight.LoadKernel(kernelR, gain, static_cast<int>(kernelLen), 4096)) {
            this->convSize = 4096;
            this->loadedSamplingRate = this->samplingRate;
            this->loadedEffectLevel = this->effectLevel;
            this->kernelLoaded = true;
        }
    }
}

void VHE::Reset() {
    ReloadKernelIfNeeded();
}

bool VHE::GetEnabled() {
    return enabled;
}

void VHE::SetEffectLevel(uint32_t level) {
    if (this->effectLevel != level && level < 5) {
        this->effectLevel = level;
        ReloadKernelIfNeeded();
    }
}

void VHE::SetEnable(bool en) {
    if (this->enabled != en) {
        this->enabled = en;
        // Fast reset only (never rebuilds 8192-pt pffft plans on toggle!)
        this->convLeft.Reset();
        this->convRight.Reset();
    }
}

void VHE::SetSamplingRate(uint32_t sr) {
    if (this->samplingRate != sr) {
        this->samplingRate = sr;
        ReloadKernelIfNeeded();
    }
}
