#pragma once

#include <cstdint>
#include <vector>

class FIR {
public:
    FIR();

    void FilterSamples(double *samples, uint32_t size);
    void FilterSamplesInterleaved(double *samples, uint32_t size, uint32_t channels);
    uint32_t GetBlockLength();
    int LoadCoefficients(const float *coeffs, uint32_t coeffsSize, uint32_t blockLength);
    int LoadCoefficients(const double *coeffs, uint32_t coeffsSize, uint32_t blockLength);
    void Reset();

private:
    std::vector<double> offsetBlock;
    std::vector<double> coeffs;
    std::vector<double> block;
    uint32_t coeffsSize;
    uint32_t blockLength;
    bool hasCoefficients;
};
