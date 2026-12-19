#pragma once

#include "Biquad.h"
#include "TimeConstDelay.h"
#include <cstdint>

class DepthSurround {
public:
    DepthSurround();

    void Process(double *samples, uint32_t size);
    void RefreshStrength(short strength);
    void SetSamplingRate(uint32_t samplingRate);
    void SetStrength(short strength);

private:
    short strength;
    bool enabled;
    bool strengthAtLeast500;
    double gain;
    double prev[2];
    TimeConstDelay timeConstDelay[2];
    Biquad highpass;
};
