#pragma once

#include "../utils/MultiBiquad.h"
#include "../utils/QuadricTube.h"
#include <array>
#include <cstdint>

// Upgraded from Referensi/ViPERDSP (QuadricTube triode harmonic saturation:
// 12AX7, 12AU7, 6N1P with phase-aligned dry/wet mix).
class TubeSimulator {
public:
    TubeSimulator();

    void Reset();
    void SetEnable(bool enable);
    void SetSamplingRate(uint32_t samplingRate);
    void SetTubeType(int tubeType);
    void SetDrive(float drive);
    void SetMix(float mix);
    void TubeProcess(double *buffer, uint32_t size);

private:
    bool enable;
    int tubeType;
    float drive;
    float mix;
    uint32_t samplingRate;

    std::array<MultiBiquad, 2> highPass;
    std::array<QuadricTube, 2> quadric;
    std::array<MultiBiquad, 2> lowPass;
    std::array<MultiBiquad, 2> dryAllPassHigh;
    std::array<MultiBiquad, 2> dryAllPassLow;
};
