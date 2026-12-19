#pragma once

#include <array>
#include <cstdint>
#include <vector>

class ViPERDDC {
public:
    ViPERDDC();

    void Process(double *samples, uint32_t size);
    void Reset();
    void SetCoeffs(uint32_t newCoeffsSize, float *newCoeffs44100, float *newCoeffs48000);
    void SetEnable(bool enable);
    void SetSamplingRate(uint32_t samplingRate);
    bool HasCoeffs() const { return setCoeffsOk && arrSize > 0; }

private:
    struct SosSection {
        double b0, b1, b2, a1, a2; // ViPER convention: y = b0*x + b1*x1 + b2*x2 + a1*y1 + a2*y2
    };

    void RebuildActiveCoeffs();
    static SosSection WarpBiquad(const SosSection &src, double inFs, double outFs);
    static bool IsValidSection(const SosSection &s);
    void ReleaseResources();

    bool enable;
    bool setCoeffsOk;
    uint32_t samplingRate;
    uint32_t arrSize;

    std::vector<SosSection> coeffsArr44100;
    std::vector<SosSection> coeffsArr48000;
    std::vector<SosSection> activeCoeffs;

    // Double-precision Direct Form II Transposed delay states per section
    std::vector<double> z1L;
    std::vector<double> z2L;
    std::vector<double> z1R;
    std::vector<double> z2R;

    // Clickless 10ms wet/dry crossfade on enable transitions
    double wetMix;
};
