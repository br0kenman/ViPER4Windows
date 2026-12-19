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

uint32_t VHE::Process(double *source, double *dest, uint32_t frameSize) {
    if (enabled && convSize > 0u && convLeft.InstanceUsable()
        && convRight.InstanceUsable()) {
        for (uint32_t off = 0; off < frameSize; off += convSize) {
            const uint32_t n =
                (frameSize - off < convSize) ? (frameSize - off) : convSize;

            if (source != dest) {
                memcpy(
                    dest + static_cast<size_t>(off) * 2u,
                    source + static_cast<size_t>(off) * 2u,
                    static_cast<size_t>(n) * 2u * sizeof(double)
                );
            }
            double *buffer = dest + static_cast<size_t>(off) * 2u;

            convLeft.ConvolveInterleaved(buffer, 0, n);
            convRight.ConvolveInterleaved(buffer, 1, n);
        }
        return frameSize;
    }

    if (source != dest && frameSize > 0u) {
        memcpy(dest, source, static_cast<size_t>(frameSize) * 2u * sizeof(double));
    }
    return frameSize;
}

void VHE::ReloadKernelIfNeeded() {
    if (this->kernelLoaded && this->loadedSamplingRate == this->samplingRate
        && this->loadedEffectLevel == this->effectLevel) {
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

    const bool use441Base = (this->samplingRate % 44100u == 0u);
    const uint32_t baseRate = use441Base ? 44100u : 48000u;

    const float *arrLeft = nullptr;
    const float *arrRight = nullptr;
    uint32_t arrSize = 0;
    double gain = 1.0;

    switch (this->effectLevel) {
        case 0:
            arrLeft = use441Base ? VHE_L0_44100_L : VHE_L0_48000_L;
            arrRight = use441Base ? VHE_L0_44100_R : VHE_L0_48000_R;
            gain = 2.94595;
            arrSize = 4096;
            break;
        case 1:
            arrLeft = use441Base ? VHE_L1_44100_L : VHE_L1_48000_L;
            arrRight = use441Base ? VHE_L1_44100_R : VHE_L1_48000_R;
            gain = 0.944061;
            arrSize = 2047;
            break;
        case 2:
            arrLeft = use441Base ? VHE_L2_44100_L : VHE_L2_48000_L;
            arrRight = use441Base ? VHE_L2_44100_R : VHE_L2_48000_R;
            gain = use441Base ? 1.544582 : 1.531516;
            arrSize = 4096;
            break;
        case 3:
            arrLeft = use441Base ? VHE_L3_44100_L : VHE_L3_48000_L;
            arrRight = use441Base ? VHE_L3_44100_R : VHE_L3_48000_R;
            gain = use441Base ? 1.584257 : 1.567789;
            arrSize = 4096;
            break;
        case 4:
            arrLeft = use441Base ? VHE_L4_44100_L : VHE_L4_48000_L;
            arrRight = use441Base ? VHE_L4_44100_R : VHE_L4_48000_R;
            gain = use441Base ? 1.466681 : 1.487227;
            arrSize = 4096;
            break;
    }

    if (arrLeft && arrRight && arrSize > 0) {
        std::vector<double> kernelL = LanczosResampler::ResampleImpulseInterleavedDouble(
            arrLeft, arrSize, 1u, baseRate, this->samplingRate, 65536u
        );
        std::vector<double> kernelR = LanczosResampler::ResampleImpulseInterleavedDouble(
            arrRight, arrSize, 1u, baseRate, this->samplingRate, 65536u
        );
        if (kernelL.size() < 2u || kernelR.size() != kernelL.size()) {
            return;
        }
        if (this->samplingRate != baseRate) {
            VIPER_LOGI(
                "VHE: Resampled L%u IR %u -> %u Hz (%u -> %zu samples, 64-bit Lanczos-3)",
                this->effectLevel,
                baseRate,
                this->samplingRate,
                arrSize,
                kernelL.size()
            );
        }

        const int segSize = PConvDouble::ChooseOptimalSegmentSize(static_cast<int>(kernelL.size()));
        if (this->convLeft.LoadKernel(kernelL.data(), gain, static_cast<int>(kernelL.size()), segSize)
            && this->convRight.LoadKernel(kernelR.data(), gain, static_cast<int>(kernelR.size()), segSize)) {
            this->convSize = static_cast<uint32_t>(segSize);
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
