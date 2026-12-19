#include "FIR.h"
#include <algorithm>
#include <cstring>

FIR::FIR() {
    this->coeffsSize = 0;
    this->blockLength = 0;
    this->hasCoefficients = false;
}

void FIR::FilterSamples(double *samples, uint32_t size) {
    this->FilterSamplesInterleaved(samples, size, 1);
}

void FIR::FilterSamplesInterleaved(double *samples, uint32_t size, uint32_t channels) {
    if (!this->hasCoefficients || size == 0) return;

    const uint32_t copyLen = std::min(size, this->blockLength);
    for (uint32_t i = 0; i < copyLen; i++) {
        this->block[i] = samples[i * channels];
    }

    if (this->blockLength > copyLen) {
        memset(
            this->block.data() + copyLen,
            0,
            (this->blockLength - copyLen) * sizeof(double)
        );
    }

    memcpy(
        this->offsetBlock.data() + this->coeffsSize - 1,
        this->block.data(),
        this->blockLength * sizeof(double)
    );

    for (uint32_t i = 0; i < this->blockLength; i++) {
        double sample = 0.0;

        for (uint32_t j = 0; j < this->coeffsSize; j++) {
            sample += this->coeffs[j] * this->offsetBlock[this->coeffsSize + i - j - 1];
        }

        if (i < copyLen) {
            samples[i * channels] = sample;
        }
    }

    if (this->coeffsSize > 1) {
        const uint32_t carryCount = this->coeffsSize - 1;
        for (uint32_t i = 0; i < carryCount; i++) {
            this->offsetBlock[i] = this->block[this->blockLength - carryCount + i];
        }
    }
}

uint32_t FIR::GetBlockLength() {
    return this->blockLength;
}

int FIR::LoadCoefficients(
    const float *coeffs, uint32_t coeffsSize, uint32_t blockLength
) {
    if (coeffs == nullptr || coeffsSize == 0 || blockLength == 0) return 0;

    std::vector<double> promoted(coeffsSize);
    for (uint32_t i = 0; i < coeffsSize; ++i) {
        promoted[i] = static_cast<double>(coeffs[i]);
    }
    return LoadCoefficients(promoted.data(), coeffsSize, blockLength);
}

int FIR::LoadCoefficients(
    const double *coeffs, uint32_t coeffsSize, uint32_t blockLength
) {
    if (coeffs == nullptr || coeffsSize == 0 || blockLength == 0) return 0;

    this->offsetBlock = std::vector<double>(coeffsSize + blockLength + 1, 0.0);
    this->coeffs = std::vector<double>(coeffsSize);
    this->block = std::vector<double>(blockLength, 0.0);

    this->coeffsSize = coeffsSize;
    this->blockLength = blockLength;

    memcpy(this->coeffs.data(), coeffs, coeffsSize * sizeof(double));

    Reset();
    this->hasCoefficients = true;

    return 1;
}

void FIR::Reset() {
    if (this->coeffsSize + this->blockLength > 0) {
        memset(
            this->offsetBlock.data(),
            0,
            (this->coeffsSize + this->blockLength + 1) * sizeof(double)
        );
    }
}
